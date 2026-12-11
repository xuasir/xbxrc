//! 只读显示刷新时钟桥与真实呈现提前量自校准（兼容合成态 ~24 ms 与直显态 ~7.7 ms）。

use crate::mods::native_video::types::DisplayClockSnapshot;

/// 只读刷新时钟桥：3 样本确认刷新率切换，250 ms 新鲜度校验，零渲染派发。
#[derive(Clone, Debug)]
pub struct DisplayClockBridge {
    snapshot: DisplayClockSnapshot,
    proposed_interval_ms: f64,
    proposed_count: u32,
}

impl Default for DisplayClockBridge {
    fn default() -> Self {
        Self {
            snapshot: DisplayClockSnapshot {
                epoch: 1,
                maximum_hz: 60,
                ..Default::default()
            },
            proposed_interval_ms: 0.0,
            proposed_count: 0,
        }
    }
}

impl DisplayClockBridge {
    pub fn reset(&mut self, maximum_hz: u32) -> u32 {
        let next_epoch = self.snapshot.epoch.wrapping_add(1).max(1);
        self.snapshot = DisplayClockSnapshot {
            epoch: next_epoch,
            maximum_hz: maximum_hz.max(30),
            ..Default::default()
        };
        self.proposed_interval_ms = 0.0;
        self.proposed_count = 0;
        next_epoch
    }

    pub fn bump_epoch(&mut self) -> u32 {
        self.snapshot.epoch = self.snapshot.epoch.wrapping_add(1).max(1);
        self.snapshot.epoch
    }

    pub fn observe(&mut self, timestamp_ms: f64, target_ms: f64) -> u32 {
        let interval = target_ms - timestamp_ms;
        if !timestamp_ms.is_finite()
            || !target_ms.is_finite()
            || !(3.0..=50.0).contains(&interval)
            || timestamp_ms <= self.snapshot.sampled_at_ms
        {
            return self.snapshot.epoch;
        }
        if self.snapshot.interval_ms > 0.0
            && (interval - self.snapshot.interval_ms).abs() < self.snapshot.interval_ms * 0.08
        {
            self.snapshot.sample_count = (self.snapshot.sample_count + 1).min(8);
            self.proposed_count = 0;
        } else {
            if self.proposed_interval_ms > 0.0
                && (interval - self.proposed_interval_ms).abs() < interval * 0.08
            {
                self.proposed_count += 1;
            } else {
                self.proposed_interval_ms = interval;
                self.proposed_count = 1;
            }
            if self.proposed_count >= 3 {
                self.snapshot.epoch = self.snapshot.epoch.wrapping_add(1).max(1);
                self.snapshot.interval_ms = interval;
                self.snapshot.sample_count = 3;
                self.proposed_count = 0;
            }
        }
        self.snapshot.sampled_at_ms = timestamp_ms;
        self.snapshot.next_display_at_ms = target_ms;
        self.snapshot.epoch
    }

    pub fn import_platform_snapshot(&mut self, incoming: DisplayClockSnapshot) {
        if incoming.sampled_at_ms > self.snapshot.sampled_at_ms && incoming.interval_ms > 0.0 {
            if incoming.maximum_hz > 0 {
                self.snapshot.maximum_hz = incoming.maximum_hz;
            }
            self.observe(
                incoming.sampled_at_ms,
                incoming.sampled_at_ms + incoming.interval_ms,
            );
        }
    }

    pub fn snapshot(&self) -> DisplayClockSnapshot {
        self.snapshot
    }

    pub fn refresh_hz(&self, now_ms: f64) -> u32 {
        let s = self.snapshot;
        if s.sample_count < 3
            || s.interval_ms <= 0.0
            || !now_ms.is_finite()
            || now_ms < s.sampled_at_ms
            || now_ms - s.sampled_at_ms > 250.0
        {
            return 0;
        }
        let hz = (1000.0 / s.interval_ms).round().max(1.0) as u32;
        hz.min(s.maximum_hz.max(hz))
    }

    pub fn slot_at_or_after(&self, time_ms: f64) -> Option<f64> {
        let s = self.snapshot;
        if s.interval_ms <= 0.0 || s.sample_count < 3 {
            return None;
        }
        let pos = (time_ms - s.next_display_at_ms) / s.interval_ms;
        Some(s.next_display_at_ms + (pos - 1e-7).ceil() * s.interval_ms)
    }

    pub fn nearest_slot(&self, time_ms: f64) -> Option<f64> {
        let s = self.snapshot;
        if s.interval_ms <= 0.0 || s.sample_count < 3 {
            return None;
        }
        let pos = (time_ms - s.next_display_at_ms) / s.interval_ms;
        Some(s.next_display_at_ms + pos.round() * s.interval_ms)
    }
}

/// 学习真实 `presented - requested` 提前量（8 样本中位数），吸收合成态与直显态尾段差异。
#[derive(Clone, Debug, Default)]
pub struct PresentationClock {
    samples: Vec<f64>,
    last_presented_ms: f64,
    cached_advance_ms: f64,
}

impl PresentationClock {
    pub fn reset(&mut self) {
        self.samples.clear();
        self.last_presented_ms = 0.0;
        self.cached_advance_ms = 0.0;
    }

    pub fn observe(&mut self, requested_ms: f64, presented_ms: f64) {
        let delay = presented_ms - requested_ms;
        // 过滤负值与 >45 ms 堵塞长尾，覆盖 macOS 合成态 (~24 ms) 与直显态 (~7.7 ms)。
        if !requested_ms.is_finite()
            || !presented_ms.is_finite()
            || presented_ms <= self.last_presented_ms
            || !(0.0..=45.0).contains(&delay)
        {
            return;
        }
        self.last_presented_ms = presented_ms;
        if self.samples.len() == 8 {
            self.samples.remove(0);
        }
        self.samples.push(delay);
        let mut sorted = self.samples.clone();
        sorted.sort_by(|a, b| a.total_cmp(b));
        self.cached_advance_ms = sorted[sorted.len() / 2];
    }

    pub fn advance_ms(&self) -> f64 {
        if self.samples.len() < 3 {
            0.0
        } else {
            self.cached_advance_ms
        }
    }

    pub fn sample_count(&self) -> usize {
        self.samples.len()
    }
}
