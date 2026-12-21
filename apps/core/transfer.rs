// C ABI shared by the Swift and Windows clients. No allocator crosses the ABI.
#[no_mangle]
pub extern "C" fn ls_block_size(size: u64) -> u64 {
    (size / 4).clamp(1 << 20, 8 << 20)
}

// Source and partial manifests contain consecutive 32-byte SHA-256 hashes.
// The caller supplies valid disjoint buffers of the indicated lengths.
// A short final block can only match another block of the same length.
#[no_mangle]
pub unsafe extern "C" fn ls_plan(
    size: u64, partial: u64, source: *const u8, source_len: usize,
    saved: *const u8, saved_len: usize, reuse: *mut u8, capacity: usize,
) -> i32 {
    let block = ls_block_size(size);
    let count = size.div_ceil(block) as usize;
    if partial > size || capacity != count || source_len != count * 32
        || saved_len != partial.div_ceil(block) as usize * 32
        || (count != 0 && (source.is_null() || reuse.is_null()))
        || (saved_len != 0 && saved.is_null()) {
        return -1;
    }
    for i in 0..count {
        let end = size.min((i as u64 + 1) * block);
        let matches = end <= partial &&
            std::slice::from_raw_parts(source.add(i * 32), 32) ==
            std::slice::from_raw_parts(saved.add(i * 32), 32);
        reuse.add(i).write(matches as u8);
    }
    0
}

#[no_mangle]
pub extern "C" fn ls_segment(index: u32, count: u32, fraction: f64, usb_share: f64) -> u8 {
    let filled = (fraction.clamp(0., 1.) * count as f64).floor() as u32;
    if index < filled {
        if index < (filled as f64 * usb_share.clamp(0., 1.)).round() as u32 { 2 } else { 3 }
    } else if index == filled && fraction > 0. { 1 } else { 0 }
}
