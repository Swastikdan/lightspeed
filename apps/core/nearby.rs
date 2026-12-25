use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

#[no_mangle]
pub extern "C" fn ls_approval_code(material: u32) -> u32 {
    material % 1_000_000
}

fn portable(path: &str) -> bool {
    path.len() <= 4096
        && !path.contains([':', '\\'])
        && !path.chars().any(char::is_control)
        && path
            .split('/')
            .all(|s| !s.is_empty() && !s.ends_with(['.', ' ']))
}

/// # Safety
/// The caller owns a readable UTF-8 buffer for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn ls_portable_path(ptr: *const u8, len: usize) -> u8 {
    if ptr.is_null() || len > 4096 {
        return 0;
    }
    std::str::from_utf8(std::slice::from_raw_parts(ptr, len)).is_ok_and(portable) as u8
}

fn id(s: &str) -> bool {
    s.len() == 64
        && s.bytes()
            .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
}

// Field order is part of the Go receipt format.
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "PascalCase")]
pub struct Offer {
    #[serde(default, skip_serializing_if = "String::is_empty")]
    sync: String,
    #[serde(rename = "ID")]
    id: String,
    files: Vec<Entry>,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Entry {
    path: String,
    hash: String,
    size: u64,
    directory: bool,
}

impl Offer {
    pub fn validate(&self) -> Option<u64> {
        if !id(&self.id)
            || (!self.sync.is_empty() && !id(&self.sync))
            || !(1..=50_000).contains(&self.files.len())
        {
            return None;
        }
        let mut total = 0;
        let mut paths = Vec::with_capacity(self.files.len());
        for f in &self.files {
            if !portable(&f.path)
                || f.size > 1 << 50
                || f.size > (1 << 55) - total
                || (f.directory && (f.size != 0 || !f.hash.is_empty()))
                || (!f.directory && !id(&f.hash))
            {
                return None;
            }
            total += f.size;
            paths.push((f.path.to_lowercase() + "/", f.directory));
        }
        paths.sort_unstable();
        for pair in paths.windows(2) {
            let (name, dir) = &pair[0];
            if name == &pair[1].0 || (!dir && pair[1].0.starts_with(name)) {
                return None;
            }
        }
        Some(total)
    }

    pub fn receipt(&self, sender: &str) -> Option<String> {
        if !id(sender) {
            return None;
        }
        self.validate()?;
        let json = serde_json::to_string(self).ok()?;
        let mut sha = Sha256::new();
        sha.update(sender);
        let mut start = 0;
        for (i, ch) in json.char_indices() {
            let escape = match ch {
                '<' => r"\u003c",
                '>' => r"\u003e",
                '&' => r"\u0026",
                '\u{2028}' => r"\u2028",
                '\u{2029}' => r"\u2029",
                _ => continue,
            };
            sha.update(&json.as_bytes()[start..i]);
            sha.update(escape);
            start = i + ch.len_utf8();
        }
        sha.update(&json.as_bytes()[start..]);
        Some(format!("{:x}", sha.finalize()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn parity() {
        let v: serde_json::Value =
            serde_json::from_str(include_str!("../../tests/vectors/core.json")).unwrap();
        let mut offer: Offer = serde_json::from_value(v["offer"].clone()).unwrap();
        assert_eq!(offer.validate(), Some(7));
        assert_eq!(
            offer.receipt(v["sender"].as_str().unwrap()).unwrap(),
            v["receipt"]
        );
        for (path, expected) in v["paths"].as_object().unwrap() {
            assert_eq!(portable(path), expected.as_bool().unwrap(), "{path}");
        }
        for (n, expected) in v["codes"].as_object().unwrap() {
            assert_eq!(
                format!("{:06}", ls_approval_code(n.parse().unwrap())),
                *expected
            );
        }
        for (n, expected) in v["blocks"].as_object().unwrap() {
            assert_eq!(
                crate::ls_block_size(n.parse().unwrap()),
                expected.as_u64().unwrap()
            );
        }
        offer.files[0].path = "CAFÉ/A&B".into();
        assert_eq!(offer.validate(), None);
        offer.files[0].path = "CAFÉ/A&B/child".into();
        assert_eq!(offer.validate(), None);
    }
}
