//! Stateful danmaku layout. The caller owns both the state and the batch;
//! there are no global playback sessions, heap allocations or retained pointers.

#![cfg_attr(all(any(target_os = "android", target_os = "ios"), not(test)), no_std)]

use core::{mem, slice};

// Mobile builds use only caller-owned slices. Keep the abort-on-panic
// contract without shipping std's formatting, I/O and backtrace runtime.
#[cfg(all(any(target_os = "android", target_os = "ios"), not(test)))]
#[panic_handler]
fn panic(_: &core::panic::PanicInfo<'_>) -> ! {
    #[cfg_attr(target_os = "android", link(name = "c"))]
    extern "C" {
        fn abort() -> !;
    }
    // SAFETY: libc / libSystem expose abort() without arguments; it never returns.
    unsafe { abort() }
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Row {
    offset_ms: i64,
    width: f64,
    lane: i32,
}

fn schedule(state: &mut [Row], cues: &mut [Row], travel: i64, viewport: f64, fixed: bool) {
    for cue in cues {
        cue.lane = -1;
        if !cue.width.is_finite() || cue.width <= 0.0 {
            continue;
        }
        for (index, previous) in state.iter_mut().enumerate() {
            if previous.width > 0.0 {
                let elapsed = cue.offset_ms.saturating_sub(previous.offset_ms);
                // Match the Dart renderer: allow entry at the exact boundary.
                let busy = if fixed {
                    elapsed < travel
                } else {
                    let clear_ms =
                        (previous.width + 24.0) * travel as f64 / (viewport + previous.width);
                    (elapsed as f64) < clear_ms
                };
                if busy {
                    continue;
                }
            }
            cue.lane = index as i32;
            *previous = *cue;
            break;
        }
    }
}

/// First `lanes` rows hold the last accepted cue on each lane (zero width =
/// unused). Remaining rows are sorted input; lane -1 means skip this cue.
///
/// # Safety
/// `rows` must point to `len` initialized, contiguous, writable Row values
/// exclusively borrowed for this call. The buffer must start zeroed for a new
/// layout and its lane prefix must survive between consecutive batches.
#[no_mangle]
pub unsafe extern "C" fn apex_danmaku_schedule_v1(
    rows: *mut Row,
    stride: u32,
    len: u32,
    lanes: u32,
    travel_ms: i64,
    viewport: f64,
    fixed: u32,
) -> i32 {
    if rows.is_null()
        || !rows.is_aligned()
        || stride as usize != mem::size_of::<Row>()
        || !(1..=5).contains(&lanes)
        || len < lanes
        || len - lanes > 64
        || fixed > 1
        || travel_ms <= 0
        || !viewport.is_finite()
        || viewport < 0.0
    {
        return -1;
    }
    // SAFETY: caller contract above, with alignment, ABI and length checked.
    let buffer = unsafe { slice::from_raw_parts_mut(rows, len as usize) };
    let (state, cues) = buffer.split_at_mut(lanes as usize);
    schedule(state, cues, travel_ms, viewport, fixed != 0);
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cue(offset_ms: i64, width: f64) -> Row {
        Row {
            offset_ms,
            width,
            lane: -1,
        }
    }

    #[test]
    fn fixed_lanes_fill_drop_and_reopen_in_order() {
        let mut state = [Row::default(); 2];
        let mut batch = [0, 0, 1, 7999, 8000, 8000].map(|t| cue(t, 40.0));
        schedule(&mut state, &mut batch, 8000, 320.0, true);
        assert_eq!(batch.map(|x| x.lane), [0, 1, -1, -1, 0, 1]);
    }

    #[test]
    fn scroll_carries_previous_width_across_batches() {
        let mut state = [Row::default()];
        schedule(&mut state, &mut [cue(0, 76.0)], 8000, 324.0, false);
        let mut batch = [cue(1999, 2.0), cue(2000, 15.0)];
        schedule(&mut state, &mut batch, 8000, 324.0, false);
        assert_eq!(batch.map(|x| x.lane), [-1, 0]);
    }

    #[test]
    fn invalid_width_never_occupies_a_lane() {
        let mut batch = [0.0, f64::NAN, -2.0, 9.0].map(|w| cue(1, w));
        schedule(&mut [Row::default()], &mut batch, 1, 3.0, true);
        assert_eq!(batch.map(|x| x.lane), [-1, -1, -1, 0]);
    }

    #[test]
    fn ffi_rejects_invalid_layouts_before_access() {
        let mut rows = [Row::default(), cue(0, 8.0)];
        let ptr = rows.as_mut_ptr();
        let stride = mem::size_of::<Row>() as u32;
        unsafe {
            assert_eq!(
                apex_danmaku_schedule_v1(std::ptr::null_mut(), stride, 2, 1, 1, 1.0, 0),
                -1
            );
            assert_eq!(apex_danmaku_schedule_v1(ptr, 8, 2, 1, 1, 1.0, 0), -1);
            assert_eq!(apex_danmaku_schedule_v1(ptr, stride, 2, 0, 1, 1.0, 0), -1);
            assert_eq!(apex_danmaku_schedule_v1(ptr, stride, 2, 1, 1, 1.0, 0), 0);
        }
        assert_eq!(rows[1].lane, 0);
    }
}
