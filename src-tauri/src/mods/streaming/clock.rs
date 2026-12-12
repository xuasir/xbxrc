//! 进程内统一单调时钟权威：贯通 `native_rtc`、`native_video`、`video_bridge`、`input_bridge` 与监督器，
//! 消除跨模块时钟起点不一致导致的动态 offset 估算漂移。

use std::sync::OnceLock;
use std::time::Instant;

static PROCESS_CLOCK_ORIGIN: OnceLock<Instant> = OnceLock::new();

#[inline]
fn origin() -> Instant {
    *PROCESS_CLOCK_ORIGIN.get_or_init(Instant::now)
}

/// 返回自进程统一单调时钟起点以来的微秒数（严格单调非递减）。
#[inline]
pub fn monotonic_now_us() -> u64 {
    origin().elapsed().as_micros().min(u128::from(u64::MAX)) as u64
}

/// 返回自进程统一单调时钟起点以来的毫秒数（亚毫秒精度）。
#[inline]
pub fn monotonic_now_ms() -> f64 {
    origin().elapsed().as_secs_f64() * 1000.0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn monotonic_clock_is_non_decreasing() {
        let a_us = monotonic_now_us();
        let a_ms = monotonic_now_ms();
        let b_us = monotonic_now_us();
        let b_ms = monotonic_now_ms();
        assert!(b_us >= a_us);
        assert!(b_ms >= a_ms);
    }
}
