// One outstanding range per lane. Faster links claim more work without a fixed split.
// No payload or per-file-size work list lives in the scheduler.
use std::sync::Mutex;
const TAIL: u64 = 1 << 20;
const LANES: usize = 32;
type Chunk = (u64, u64);

pub struct Schedule {
    size: u64,
    next: u64,
    step: u64,
    tail: u64,
    reuse: Vec<u8>,
    pending: [Option<Chunk>; LANES],
    retry: Vec<Chunk>,
    completed: u64,
    wired: u64,
    chunks: u64,
    total: u64,
}

impl Schedule {
    fn new(size: u64, hybrid: bool, reuse: &[u8]) -> Option<Self> {
        let step = crate::ls_block_size(size);
        if size > i64::MAX as u64
            || (!reuse.is_empty()
                && (reuse.len() as u64 != size.div_ceil(step) || reuse.iter().any(|&x| x > 1)))
        {
            return None;
        }
        // Never split a resume block, even if the last lane would otherwise idle.
        let tail = if hybrid && reuse.is_empty() && step > TAIL {
            (size / step).saturating_sub(2) * step
        } else {
            size
        };
        let mut s = Self {
            size,
            next: 0,
            step,
            tail,
            reuse: reuse.to_vec(),
            pending: [None; LANES],
            retry: vec![],
            completed: 0,
            wired: 0,
            chunks: 0,
            total: tail.div_ceil(step) + (size - tail).div_ceil(TAIL),
        };
        for (i, &valid) in reuse.iter().enumerate() {
            if valid == 1 {
                s.completed += step.min(size - i as u64 * step);
                s.chunks += 1;
            }
        }
        Some(s)
    }
    fn claim(&mut self, lane: usize) -> Option<Chunk> {
        if self.pending.get(lane)?.is_some() {
            return None;
        }
        let range = loop {
            if let Some(r) = self.retry.pop() {
                break r;
            }
            if self.next == self.size {
                return None;
            }
            let start = self.next;
            let len = (self.size - start).min(if start >= self.tail { TAIL } else { self.step });
            self.next += len;
            if self.reuse.get((start / self.step) as usize) != Some(&1) {
                break (start, len);
            }
        };
        self.pending[lane] = Some(range);
        Some(range)
    }
    fn finish(&mut self, lane: usize, success: bool) -> bool {
        let Some(range) = self.pending.get_mut(lane).and_then(Option::take) else {
            return false;
        };
        if success {
            self.completed += range.1;
            if lane == 1 {
                self.wired += range.1;
            }
            self.chunks += 1;
        } else {
            self.retry.push(range);
        }
        true
    }
}

// The caller owns the opaque handle until all workers have joined.
// Lane 1 denotes USB. The counter snapshot is taken under the same lock as the operation.
#[no_mangle]
pub unsafe extern "C" fn ls_schedule_new(
    size: u64,
    hybrid: u8,
    mask: *const u8,
    len: usize,
) -> *mut Mutex<Schedule> {
    let reuse = if len == 0 {
        &[]
    } else if mask.is_null() {
        return std::ptr::null_mut();
    } else {
        std::slice::from_raw_parts(mask, len)
    };
    Schedule::new(size, hybrid != 0, reuse).map_or(std::ptr::null_mut(), |s| {
        Box::into_raw(Box::new(Mutex::new(s)))
    })
}

#[repr(C)]
#[derive(Default)]
pub struct Progress {
    offset: u64,
    length: u64,
    completed: u64,
    wired: u64,
    chunks: u64,
    total: u64,
}

#[no_mangle]
pub unsafe extern "C" fn ls_schedule(
    handle: *const Mutex<Schedule>,
    lane: u32,
    operation: u8,
    out: *mut Progress,
) -> u8 {
    if handle.is_null() || out.is_null() || lane as usize >= LANES {
        return 0;
    }
    let Ok(mut s) = (*handle).lock() else {
        return 0;
    };
    let lane = lane as usize;
    let mut p = Progress::default();
    match operation {
        0 => {}
        1 => {
            if s.pending[lane].is_some() {
                return 0;
            }
            if let Some((offset, length)) = s.claim(lane) {
                p.offset = offset;
                p.length = length;
            }
        }
        2 | 3 => {
            if !s.finish(lane, operation == 2) {
                return 0;
            }
        }
        _ => return 0,
    }
    p.completed = s.completed;
    p.wired = s.wired;
    p.chunks = s.chunks;
    p.total = s.total;
    out.write(p);
    1
}

#[no_mangle]
pub unsafe extern "C" fn ls_schedule_free(handle: *mut Mutex<Schedule>) {
    if !handle.is_null() {
        drop(Box::from_raw(handle));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn late_cable_failure_requeues_only_the_missing_range() {
        let mut s = Schedule::new((65 << 20) + 13, true, &[]).unwrap();
        let lost = s.claim(1).unwrap();
        assert!(s.claim(1).is_none());
        while s.claim(0).is_some() {
            assert!(s.finish(0, true));
        }
        assert!(s.finish(1, false));
        assert!(!s.finish(1, true));
        assert_eq!(s.claim(0), Some(lost));
        assert!(s.finish(0, true));
        assert_eq!((s.completed, s.chunks, s.wired), (s.size, s.total, 0));
    }
    #[test]
    fn resumed_blocks_are_never_split_or_counted_twice() {
        let size = 24 * TAIL + 7;
        let step = crate::ls_block_size(size);
        let mut s = Schedule::new(size, true, &[1, 0, 1, 1, 1]).unwrap();
        assert_eq!(s.claim(1), Some((step, step)));
        assert!(s.finish(1, true));
        assert_eq!(s.claim(0), None);
        assert_eq!((s.completed, s.wired, s.chunks), (size, step, 5));
        assert!(Schedule::new(size, true, &[1, 0]).is_none());
        assert!(Schedule::new(1, false, &[2]).is_none());
    }
}
