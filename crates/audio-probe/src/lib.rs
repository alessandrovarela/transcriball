//! Bounded SPSC audio handoff across a C ABI.
//! Exactly one producer and one consumer per queue; destroy only after both stop.
use std::cell::UnsafeCell;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};

const FRAMES: usize = 4096;
const SLOTS: usize = 64;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct BlockInfo {
    pub frames: u32,
    pub sample_rate: f64,
    pub host_time: u64,
    pub peak: f32,
    pub rms: f32,
}

struct Block {
    info: BlockInfo,
    samples: [f32; FRAMES],
}

pub struct Queue {
    blocks: Box<[UnsafeCell<Block>]>,
    read: AtomicUsize,
    write: AtomicUsize,
    dropped: AtomicU64,
}

// Safety: publication uses release/acquire; the C contract enforces SPSC.
unsafe impl Sync for Queue {}
unsafe impl Send for Queue {}

#[no_mangle]
pub extern "C" fn tx_probe_abi_version() -> u32 { 1 }

#[no_mangle]
pub extern "C" fn tx_probe_queue_new() -> *mut Queue {
    let blocks = (0..SLOTS).map(|_| UnsafeCell::new(Block {
        info: BlockInfo::default(), samples: [0.0; FRAMES],
    })).collect::<Vec<_>>().into_boxed_slice();
    Box::into_raw(Box::new(Queue {
        blocks, read: AtomicUsize::new(0), write: AtomicUsize::new(0),
        dropped: AtomicU64::new(0),
    }))
}

/// # Safety
/// q must be live; input must expose frames * stride floats (channel zero used).
/// Only the one capture producer may call push. No allocations, locks or I/O.
#[no_mangle]
pub unsafe extern "C" fn tx_probe_push(q: *mut Queue, input: *const f32,
    frames: u32, stride: u32, sample_rate: f64, host_time: u64) -> bool {
    if q.is_null() { return false; }
    let q = &*q;
    if input.is_null() || frames == 0 || frames as usize > FRAMES || stride == 0
        || !sample_rate.is_finite() || sample_rate <= 0.0 {
        q.dropped.fetch_add(1, Ordering::Relaxed);
        return false;
    }
    let write = q.write.load(Ordering::Relaxed);
    let next = (write + 1) % SLOTS;
    if next == q.read.load(Ordering::Acquire) {
        q.dropped.fetch_add(1, Ordering::Relaxed);
        return false;
    }
    let block = &mut *q.blocks[write].get();
    let mut sum = 0.0_f64;
    let mut peak = 0.0_f32;
    for i in 0..frames as usize {
        let sample = *input.add(i * stride as usize);
        // Fail explicitly instead of writing invalid floating point PCM.
        if !sample.is_finite() {
            q.dropped.fetch_add(1, Ordering::Relaxed);
            return false;
        }
        block.samples[i] = sample;
        peak = peak.max(sample.abs());
        sum += f64::from(sample) * f64::from(sample);
    }
    block.info = BlockInfo { frames, sample_rate, host_time, peak,
        rms: (sum / f64::from(frames)).sqrt() as f32 };
    q.write.store(next, Ordering::Release);
    true
}

/// # Safety
/// Single consumer; output has at least capacity floats, info is writable.
#[no_mangle]
pub unsafe extern "C" fn tx_probe_pop(q: *mut Queue, output: *mut f32,
    capacity: u32, info: *mut BlockInfo) -> bool {
    if q.is_null() || output.is_null() || info.is_null() { return false; }
    let q = &*q;
    let read = q.read.load(Ordering::Relaxed);
    if read == q.write.load(Ordering::Acquire) { return false; }
    let block = &*q.blocks[read].get();
    if capacity < block.info.frames { return false; }
    std::ptr::copy_nonoverlapping(block.samples.as_ptr(), output, block.info.frames as usize);
    *info = block.info;
    q.read.store((read + 1) % SLOTS, Ordering::Release);
    true
}

/// # Safety
/// q must remain alive during this call.
#[no_mangle]
pub unsafe extern "C" fn tx_probe_dropped(q: *mut Queue) -> u64 {
    if q.is_null() { return 0; }
    (&*q).dropped.load(Ordering::Relaxed)
}

/// # Safety
/// Must be called exactly once, after producer and consumer have stopped.
#[no_mangle]
pub unsafe extern "C" fn tx_probe_queue_free(q: *mut Queue) {
    if !q.is_null() { drop(Box::from_raw(q)); }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn strided_audio_retains_timing_and_levels() { unsafe {
        let q = tx_probe_queue_new();
        let mut out = [0.; 4]; let mut info = BlockInfo::default();
        assert!(tx_probe_push(q, [0.5, 9., -0.5, 8.].as_ptr(), 2, 2, 48000., 1234));
        assert!(!tx_probe_pop(q, out.as_mut_ptr(), 1, &mut info));
        assert!(tx_probe_pop(q, out.as_mut_ptr(), 4, &mut info));
        assert_eq!(&out[..2], &[0.5, -0.5]);
        assert_eq!(info.host_time, 1234); assert_eq!(info.rms, 0.5);
        assert!(!tx_probe_pop(q, out.as_mut_ptr(), 4, &mut info));
        tx_probe_queue_free(q);
    }}
    #[test]
    fn bounded_queue_wraps_without_overwriting_unread_audio() { unsafe {
        let q = tx_probe_queue_new(); let mut out = [0.]; let mut info = BlockInfo::default();
        for round in 0..3 {
            for i in 0..SLOTS-1 { assert!(tx_probe_push(q, [i as f32].as_ptr(), 1, 1, 16000., round)); }
            assert!(!tx_probe_push(q, [99.].as_ptr(), 1, 1, 16000., 0));
            for i in 0..SLOTS-1 {
                assert!(tx_probe_pop(q, out.as_mut_ptr(), 1, &mut info));
                assert_eq!(out[0], i as f32); assert_eq!(info.host_time, round);
            }
        }
        assert_eq!(tx_probe_dropped(q), 3); tx_probe_queue_free(q);
    }}
    #[test]
    fn invalid_audio_is_rejected_and_counted() { unsafe {
        let q = tx_probe_queue_new();
        assert!(!tx_probe_push(q, [f32::NAN].as_ptr(), 1, 1, 16000., 0));
        assert!(!tx_probe_push(q, [0.].as_ptr(), 5000, 1, 16000., 0));
        assert_eq!(tx_probe_dropped(q), 2); tx_probe_queue_free(q);
    }}
    #[test]
    fn concurrent_producer_and_consumer_preserve_order() {
        let pointer = tx_probe_queue_new();
        let queue = unsafe { &*pointer };
        std::thread::scope(|scope| {
            scope.spawn(|| {
                let ptr = queue as *const Queue as *mut Queue;
                for i in 0..10000_u64 {
                    while !unsafe { tx_probe_push(ptr, [i as f32].as_ptr(), 1, 1, 48000., i) } {
                        std::thread::yield_now();
                    }
                }
            });
            let mut output = [0.]; let mut info = BlockInfo::default();
            for i in 0..10000_u64 {
                while !unsafe { tx_probe_pop(pointer, output.as_mut_ptr(), 1, &mut info) } {
                    std::thread::yield_now();
                }
                assert_eq!(output[0], i as f32); assert_eq!(info.host_time, i);
            }
        });
        unsafe { tx_probe_queue_free(pointer); }
    }
}
