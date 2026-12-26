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

pub(crate) fn id(s: &str) -> bool {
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
#[derive(PartialEq)]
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
    fn local_discovery_and_sync() {
        for address in [
            "127.0.0.1",
            "169.254.5.1",
            "10.1.1.1",
            "172.31.1.2",
            "192.168.1.2",
        ] {
            assert_eq!(
                ls_nearby_ipv4(u32::from(address.parse::<std::net::Ipv4Addr>().unwrap())),
                1
            );
        }
        for address in ["0.0.0.0", "172.32.0.1", "8.8.8.8", "224.0.0.1"] {
            assert_eq!(
                ls_nearby_ipv4(u32::from(address.parse::<std::net::Ipv4Addr>().unwrap())),
                0
            );
        }
        let value = unsafe { ls_sync_key([b'a'; 64].as_ptr(), [b'b'; 64].as_ptr()) };
        assert_eq!(value, 0xfa0dafbf43f1f551);
    }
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

/// Validate a decoded desktop offer and return the historical receipt key.
/// The sender must be the authenticated peer, never an advertised identity.
///
/// # Safety
/// sender points to 64 bytes, json to len bytes and out to 64 disjoint writable bytes.
#[no_mangle]
pub unsafe extern "C" fn ls_receipt(
    sender: *const u8,
    json: *const u8,
    len: usize,
    out: *mut u8,
) -> u8 {
    if sender.is_null() || json.is_null() || out.is_null() || len > 32 << 20 {
        return 0;
    }
    let Ok(peer) = std::str::from_utf8(std::slice::from_raw_parts(sender, 64)) else {
        return 0;
    };
    let Ok(offer) = serde_json::from_slice::<Offer>(std::slice::from_raw_parts(json, len)) else {
        return 0;
    };
    let Some(key) = offer.receipt(peer) else {
        return 0;
    };
    std::ptr::copy_nonoverlapping(key.as_ptr(), out, 64);
    1
}

/// IPv4 address in network order, identical to Go's private, link-local and loopback ranges.
#[no_mangle]
pub extern "C" fn ls_nearby_ipv4(value: u32) -> u8 {
    let ip = std::net::Ipv4Addr::from(value);
    (ip.is_private() || ip.is_link_local() || ip.is_loopback()) as u8
}

/// # Safety
/// Both arguments point to validated 64-byte lowercase hexadecimal IDs.
#[no_mangle]
pub unsafe extern "C" fn ls_sync_key(sender: *const u8, rule: *const u8) -> u64 {
    let mut h = Sha256::new();
    h.update(std::slice::from_raw_parts(sender, 64));
    h.update(std::slice::from_raw_parts(rule, 64));
    u64::from_be_bytes(h.finalize()[..8].try_into().unwrap())
}

// Zero means dispatch now, positive values are remaining milliseconds.
// A blocked sync must be reconsidered only after checking the current grant and rule.
#[no_mangle]
pub extern "C" fn ls_queue_delay(sync: u8, known: u8, matches: u8, elapsed_ms: u64) -> u32 {
    if sync != 0 && (known != 1 || matches != 1) {
        return u32::MAX;
    }
    8000u64.saturating_sub(elapsed_ms) as u32
}

#[no_mangle]
pub extern "C" fn ls_nearby_frame(length: u64, limit: u32) -> u8 {
    (length > 0 && length <= u64::from(limit.min(16 << 20))) as u8
}

#[no_mangle]
pub extern "C" fn ls_peer_returned(changed_address: u8, elapsed_ms: u64) -> u8 {
    (changed_address != 0 || elapsed_ms >= 10_000) as u8
}

#[test]
fn queue_and_wire_boundaries() {
    for known in [0, 1] {
        for matched in [0, 1] {
            assert_eq!(ls_queue_delay(0, known, matched, 7999), 1);
            assert_eq!(
                ls_queue_delay(1, known, matched, u64::MAX) == 0,
                known == 1 && matched == 1
            );
        }
    }
    assert_eq!(ls_queue_delay(1, 1, 1, 8000), 0);
    assert_eq!(ls_peer_returned(0, 9999), 0);
    assert_eq!(ls_peer_returned(0, 10000), 1);
    assert_eq!(ls_peer_returned(1, 0), 1);
    assert_eq!(ls_nearby_frame(0, 4096), 0);
    assert_eq!(ls_nearby_frame(4096, 4096), 1);
    assert_eq!(ls_nearby_frame(4097, 4096), 0);
    assert_eq!(ls_nearby_frame((16 << 20) + 1, u32::MAX), 0);
}

/// Validate the complete snapshot before filtering. Receivers retain versions of
/// removed files, so only new or modified entries generate work, never deletions.
/// # Safety
/// Inputs are readable for their supplied lengths. A non-null mask is writable
/// for capacity bytes and does not alias either input.
#[no_mangle]
pub unsafe extern "C" fn ls_nearby_plan(
    data: *const u8,
    len: usize,
    previous: *const u8,
    previous_len: usize,
    mask: *mut u8,
    capacity: usize,
) -> i64 {
    if data.is_null() || len > 32 << 20 || previous_len > 32 << 20 {
        return -1;
    }
    let Ok(offer) = serde_json::from_slice::<Offer>(std::slice::from_raw_parts(data, len)) else {
        return -1;
    };
    let Some(total) = offer.validate() else {
        return -1;
    };
    if mask.is_null() {
        return total as i64;
    }
    if capacity != offer.files.len() || previous.is_null() || offer.sync.is_empty() {
        return -1;
    }
    let Ok(delivered) = serde_json::from_slice::<std::collections::HashMap<String, Entry>>(
        std::slice::from_raw_parts(previous, previous_len),
    ) else {
        return -1;
    };
    for (slot, entry) in std::slice::from_raw_parts_mut(mask, capacity)
        .iter_mut()
        .zip(offer.files)
    {
        *slot = (delivered.get(&entry.path) != Some(&entry)) as u8;
    }
    total as i64
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Beacon {
    lightspeed: u8,
    #[serde(rename = "ID")]
    id: String,
    name: String,
    #[serde(default)]
    query: bool,
}

/// # Safety
/// Input and output are disjoint buffers with the indicated capacities.
#[no_mangle]
pub unsafe extern "C" fn ls_beacon(
    encode: u8,
    input: *const u8,
    len: usize,
    out: *mut u8,
    cap: usize,
) -> usize {
    if input.is_null() || out.is_null() || len > 1024 {
        return 0;
    }
    let bytes = std::slice::from_raw_parts(input, len);
    let packet = if encode != 0 {
        if bytes.len() < 66 || bytes[64] > 1 {
            return 0;
        }
        let (Ok(peer), Ok(name)) = (
            std::str::from_utf8(&bytes[..64]),
            std::str::from_utf8(&bytes[65..]),
        ) else {
            return 0;
        };
        Beacon {
            lightspeed: 1,
            id: peer.into(),
            query: bytes[64] != 0,
            name: name.into(),
        }
    } else {
        let Ok(packet) = serde_json::from_slice::<Beacon>(bytes) else {
            return 0;
        };
        packet
    };
    if packet.lightspeed != 1 || !id(&packet.id) || packet.name.trim().is_empty() {
        return 0;
    }
    let payload = if encode != 0 {
        let Ok(json) = serde_json::to_vec(&packet) else {
            return 0;
        };
        json
    } else {
        let mut record = packet.id.into_bytes();
        record.push(packet.query as u8);
        record.extend_from_slice(packet.name.as_bytes());
        record
    };
    if payload.len() > cap.min(1024) {
        return 0;
    }
    std::ptr::copy_nonoverlapping(payload.as_ptr(), out, payload.len());
    payload.len()
}

/// A zero length selects decoding. Zero is never a legal frame.
/// # Safety
/// Header points to four readable (decode) or writable (encode) bytes.
#[no_mangle]
pub unsafe extern "C" fn ls_frame_header(header: *mut u8, length: u32, limit: u32) -> u32 {
    if header.is_null() {
        return 0;
    }
    let n = if length == 0 {
        u32::from_be_bytes(header.cast::<[u8; 4]>().read())
    } else {
        length
    };
    if ls_nearby_frame(n.into(), limit) == 0 {
        return 0;
    }
    if length != 0 {
        header.cast::<[u8; 4]>().write(n.to_be_bytes());
    }
    n
}

#[test]
fn discovery_and_frames() {
    let mut record = vec![b'a'; 64];
    record.extend_from_slice("\x01Téléphone".as_bytes());
    let mut json = [0; 1024];
    let mut out = [0; 1024];
    unsafe {
        let n = ls_beacon(1, record.as_ptr(), record.len(), json.as_mut_ptr(), 1024);
        assert!(n > 0);
        let m = ls_beacon(0, json.as_ptr(), n, out.as_mut_ptr(), 1024);
        assert_eq!(&out[..m], record);
        assert_eq!(
            ls_beacon(0, json.as_ptr(), n - 1, out.as_mut_ptr(), 1024),
            0
        );
        assert_eq!(ls_beacon(0, json.as_ptr(), n, out.as_mut_ptr(), 1), 0);
        let mut h = [0; 4];
        assert_eq!(ls_frame_header(h.as_mut_ptr(), 65537, 1 << 20), 65537);
        assert_eq!(h, [0, 1, 0, 1]);
        assert_eq!(ls_frame_header(h.as_mut_ptr(), 0, 65536), 0);
        assert_eq!(ls_frame_header(h.as_mut_ptr(), 0, 65537), 65537);
    }
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "PascalCase")]
struct SyncRule {
    #[serde(rename = "ID")]
    id: String,
    #[serde(rename = "PeerID")]
    peer: String,
    folder: String,
    delivered: std::collections::BTreeMap<String, Entry>,
    pending: String,
}

impl SyncRule {
    // A rescan cannot displace an in-flight job. Late acknowledgements must
    // never advance a recreated rule or a newer selection.
    fn advance(&mut self, peer: &str, offer: Offer, confirmed: bool) -> bool {
        if self.id != offer.sync
            || self.peer != peer
            || !id(peer)
            || offer.sync.is_empty()
            || offer.validate().is_none()
        {
            return false;
        }
        if confirmed {
            if self.pending != offer.id {
                return false;
            }
            for entry in offer.files {
                self.delivered.insert(entry.path.clone(), entry);
            }
            self.pending.clear();
        } else {
            if !self.pending.is_empty() {
                return false;
            }
            self.pending = offer.id;
        }
        true
    }
}

/// # Safety
/// Path is NUL-terminated UTF-8, peer has 64 bytes and offer has len bytes.
/// The caller serializes operations with grant changes, stop and discard.
#[no_mangle]
pub unsafe extern "C" fn ls_sync_update(
    path: *const std::ffi::c_char,
    peer: *const u8,
    offer: *const u8,
    len: usize,
    confirmed: u8,
) -> i32 {
    if path.is_null() || peer.is_null() || offer.is_null() || len > 32 << 20 || confirmed > 1 {
        return -1;
    }
    let Ok(path) = std::ffi::CStr::from_ptr(path).to_str() else {
        return -1;
    };
    let path = std::path::Path::new(path);
    let Ok(peer) = std::str::from_utf8(std::slice::from_raw_parts(peer, 64)) else {
        return -1;
    };
    let Ok(offer) = serde_json::from_slice::<Offer>(std::slice::from_raw_parts(offer, len)) else {
        return -1;
    };
    if !id(&offer.sync)
        || path.file_name() != Some(std::ffi::OsStr::new(&format!("{}.sync", offer.sync)))
    {
        return -1;
    }
    let bytes = match std::fs::read(path) {
        Ok(b) => b,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return 0,
        Err(_) => return -1,
    };
    let Ok(mut rule) = serde_json::from_slice::<SyncRule>(&bytes) else {
        return -1;
    };
    if !rule.advance(peer, offer, confirmed == 1) {
        return 0;
    }
    let Ok(updated) = serde_json::to_vec(&rule) else {
        return -1;
    };
    if crate::storage::replace(path, &updated).is_ok() {
        1
    } else {
        -1
    }
}

#[test]
fn sync_advances_only_on_matching_ack() {
    let mut rule = SyncRule {
        id: "a".repeat(64),
        peer: "b".repeat(64),
        pending: String::new(),
        folder: "source".into(),
        delivered: Default::default(),
    };
    let offer = |c: &str| Offer {
        sync: "a".repeat(64),
        id: c.repeat(64),
        files: vec![Entry {
            path: "docs".into(),
            hash: String::new(),
            directory: true,
            size: 0,
        }],
    };
    let peer = rule.peer.clone();
    assert!(!rule.advance(&"e".repeat(64), offer("c"), false));
    assert!(rule.advance(&peer, offer("c"), false));
    assert!(!rule.advance(&peer, offer("d"), false));
    assert!(!rule.advance(&peer, offer("d"), true));
    assert!(rule.delivered.is_empty());
    assert!(rule.advance(&peer, offer("c"), true));
    assert!(rule.pending.is_empty());
    assert!(rule.delivered.contains_key("docs"));
    assert!(!rule.advance(&peer, offer("c"), true));
}
