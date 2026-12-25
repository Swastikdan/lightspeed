// Digest state belongs to one reader. Payloads are borrowed only during update.
use sha2::{Digest, Sha256};
use std::{
    ffi::{c_char, CStr},
    fs::{self, OpenOptions},
    io::{self, Write},
    path::Path,
    sync::atomic::{AtomicU64, Ordering},
};

#[no_mangle]
pub extern "C" fn ls_hash_new() -> *mut Sha256 {
    Box::into_raw(Box::new(Sha256::new()))
}

/// # Safety
/// h is a live, exclusively borrowed context and data is readable for len bytes.
#[no_mangle]
pub unsafe extern "C" fn ls_hash_update(h: *mut Sha256, data: *const u8, len: usize) {
    if len != 0 {
        (*h).update(std::slice::from_raw_parts(data, len));
    }
}

/// # Safety
/// h is exclusively borrowed, out has 32 writable bytes. Reset for the next block.
#[no_mangle]
pub unsafe extern "C" fn ls_hash_finish(h: *mut Sha256, out: *mut u8) {
    std::ptr::copy_nonoverlapping((*h).finalize_reset().as_ptr(), out, 32);
}

/// # Safety
/// h must have been returned by ls_hash_new and must be released once.
#[no_mangle]
pub unsafe extern "C" fn ls_hash_free(h: *mut Sha256) {
    drop(Box::from_raw(h));
}

static NEXT: AtomicU64 = AtomicU64::new(0);

// Keep the existing native JSON schemas. A crash before rename leaves the old
// job readable. Never follow an old staging link or overwrite a competing writer.
fn save(path: &Path, bytes: &[u8]) -> io::Result<()> {
    if path.extension().and_then(|s| s.to_str()) != Some("lsresume") || bytes.is_empty() {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    replace(path, bytes)
}

pub(crate) fn replace(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    for _ in 0..64 {
        let n = NEXT.fetch_add(1, Ordering::Relaxed);
        let temp = path.with_extension(format!("{}.{}.tmp", std::process::id(), n));
        let mut file = match options.open(&temp) {
            Ok(f) => f,
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e),
        };
        let write = file.write_all(bytes).and_then(|_| file.sync_all());
        drop(file);
        if let Err(e) = write.and_then(|_| fs::rename(&temp, path)) {
            let _ = fs::remove_file(&temp);
            return Err(e);
        }
        return Ok(());
    }
    Err(io::ErrorKind::AlreadyExists.into())
}

/// # Safety
/// path is NUL-terminated UTF-8 and data points to len initialized bytes.
#[no_mangle]
pub unsafe extern "C" fn ls_save_job(path: *const c_char, data: *const u8, len: usize) -> u8 {
    if path.is_null() || data.is_null() {
        return 0;
    }
    let Ok(name) = CStr::from_ptr(path).to_str() else {
        return 0;
    };
    save(Path::new(name), std::slice::from_raw_parts(data, len)).is_ok() as u8
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn digest_boundaries_and_reset() {
        let h = ls_hash_new();
        let mut out = [0; 32];
        unsafe {
            for part in [b"abc".as_slice(), b"", b"def"] {
                ls_hash_update(h, part.as_ptr(), part.len());
            }
            ls_hash_finish(h, out.as_mut_ptr());
            assert_eq!(out[..], Sha256::digest(b"abcdef")[..]);
            ls_hash_finish(h, out.as_mut_ptr());
            assert_eq!(out[..], Sha256::digest([])[..]);
            ls_hash_free(h);
        }
    }
    #[test]
    fn journal_replaces_only_after_complete_write() {
        let dir = std::env::temp_dir().join(format!(
            "ls-journal-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir(&dir).unwrap();
        let path = dir.join("queue.lsresume");
        save(&path, b"first").unwrap();
        assert!(save(&path, b"").is_err());
        assert_eq!(fs::read(&path).unwrap(), b"first");
        save(&path, b"replacement").unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"replacement");
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 1);
        fs::remove_file(path).unwrap();
        fs::remove_dir(dir).unwrap();
    }
}
