// Android Server.java reads one bounded six-field request followed by the payload.
// TLS and payload buffers remain owned by the client.
use base64::{engine::general_purpose::STANDARD, Engine};
use sha2::{Digest, Sha256};
use std::ffi::{c_char, CStr};
use std::io::Write;

const MAX_HEADER: usize = 96 * 1024;

/// # Safety
/// The input points to the concatenated fingerprint and token for len bytes.
#[no_mangle]
pub unsafe extern "C" fn ls_phone_code(input: *const u8, len: usize) -> u32 {
    if input.is_null() || len > 1024 {
        return u32::MAX;
    }
    let h = Sha256::digest(std::slice::from_raw_parts(input, len));
    u32::from_be_bytes([0, h[0], h[1], h[2]]) % 10_000
}

#[no_mangle]
pub extern "C" fn ls_response_valid(length: i32) -> u8 {
    (-65536..=67108864).contains(&length) as u8
}

fn frame(mut dest: &mut [u8], fields: [&[u8]; 4], offset: u64, count: u64) -> Option<usize> {
    let [op, token, path, to] = fields;
    if op.is_empty()
        || op.contains(&10)
        || token.contains(&10)
        || fields.iter().any(|x| x.len() > MAX_HEADER)
        || offset > i64::MAX as u64
        || count > i32::MAX as u64
    {
        return None;
    }
    let capacity = dest.len();
    for part in [op, token] {
        dest.write_all(part).ok()?;
        dest.write_all(b"\n").ok()?;
    }
    for part in [path, to] {
        let n = STANDARD.encode_slice(part, &mut *dest).ok()?;
        dest = &mut dest[n..];
        dest.write_all(b"\n").ok()?;
    }
    write!(dest, "{offset}\n{count}").ok()?;
    Some(capacity - dest.len())
}

/// # Safety
/// Inputs are NUL-terminated UTF-8 strings. Output is a distinct writable buffer
/// of capacity bytes. No pointers survive the call. Zero indicates invalid input.
#[no_mangle]
pub unsafe extern "C" fn ls_phone_frame(
    op: *const c_char,
    token: *const c_char,
    path: *const c_char,
    to: *const c_char,
    offset: u64,
    count: u64,
    out: *mut u8,
    capacity: usize,
) -> usize {
    let args = [op, token, path, to];
    if out.is_null() || capacity < 4 || args.iter().any(|p| p.is_null()) {
        return 0;
    }
    let buf = std::slice::from_raw_parts_mut(out, capacity.min(MAX_HEADER + 4));
    let Some(n) = frame(
        &mut buf[4..],
        args.map(|p| CStr::from_ptr(p).to_bytes()),
        offset,
        count,
    ) else {
        return 0;
    };
    buf[..4].copy_from_slice(&(n as u32).to_be_bytes());
    n + 4
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn wire_format() {
        let mut buf = [0; 128];
        let args: [&[u8]; 4] = [b"read", b"token", b"dir/a", b""];
        let n = frame(&mut buf, args, 4294967296, 17).unwrap();
        assert_eq!(&buf[..n], b"read\ntoken\nZGlyL2E=\n\n4294967296\n17");
        assert!(frame(&mut buf[..n - 1], args, 4294967296, 17).is_none());
        assert!(frame(&mut buf, [b"a\nb", b"", b"", b""], 0, 0).is_none());
    }
    #[test]
    fn response_bounds() {
        for n in [i32::MIN, -65537, 67108865] {
            assert_eq!(ls_response_valid(n), 0);
        }
        for n in [-65536, 0, 67108864] {
            assert_eq!(ls_response_valid(n), 1);
        }
    }
}
