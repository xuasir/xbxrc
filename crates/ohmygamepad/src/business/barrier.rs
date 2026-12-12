//! 5 路独立释放屏障与 128 容量 / 64ms 过期数字边沿保真 FIFO。

use crate::types::{ButtonKey, LogicalPadState, LogicalStick, RawPadState};
use std::collections::{HashMap, HashSet, VecDeque};

pub const DIGITAL_EDGE_FIFO_CAPACITY: usize = 128;
pub const DIGITAL_EDGE_FIFO_TTL_MS: u64 = 64;

/// 逻辑控件释放屏障：交接瞬间屏蔽当时按住的控件，各自归位后独立恢复。
#[derive(Clone, Debug)]
pub struct PadReleaseBarrier {
    left_deadzone: f32,
    right_deadzone: f32,
    held_buttons: HashSet<ButtonKey>,
    held_left_stick: bool,
    held_right_stick: bool,
    held_left_trigger: bool,
    held_right_trigger: bool,
}

impl Default for PadReleaseBarrier {
    fn default() -> Self {
        Self::new(0.1, 0.1)
    }
}

impl PadReleaseBarrier {
    pub fn new(left_deadzone: f32, right_deadzone: f32) -> Self {
        Self {
            left_deadzone,
            right_deadzone,
            held_buttons: HashSet::new(),
            held_left_stick: false,
            held_right_stick: false,
            held_left_trigger: false,
            held_right_trigger: false,
        }
    }

    fn effective_left_deadzone(&self) -> f32 {
        // 归位容差保留 0.03 下限，允许用户将游戏死区设为零。
        self.left_deadzone.max(0.03)
    }

    fn effective_right_deadzone(&self) -> f32 {
        self.right_deadzone.max(0.03)
    }

    pub fn capture(&mut self, state: &LogicalPadState) {
        self.held_buttons = ButtonKey::ALL
            .into_iter()
            .filter(|k| state.buttons.get(*k) > 0.5)
            .collect();
        self.held_left_stick =
            state.left_stick.x.hypot(state.left_stick.y) > self.effective_left_deadzone();
        self.held_right_stick =
            state.right_stick.x.hypot(state.right_stick.y) > self.effective_right_deadzone();
        self.held_left_trigger = state.left_trigger > 0.03;
        self.held_right_trigger = state.right_trigger > 0.03;
    }

    pub fn apply(&mut self, state: &LogicalPadState) -> LogicalPadState {
        let mut result = *state;
        self.held_buttons.retain(|key| {
            let still_held = state.buttons.get(*key) > 0.5;
            result.buttons.set(*key, 0.0);
            still_held
        });

        if self.held_left_stick {
            if state.left_stick.x.hypot(state.left_stick.y) <= self.effective_left_deadzone() {
                self.held_left_stick = false;
            }
            result.left_stick = LogicalStick::default();
        }
        if self.held_right_stick {
            if state.right_stick.x.hypot(state.right_stick.y) <= self.effective_right_deadzone() {
                self.held_right_stick = false;
            }
            result.right_stick = LogicalStick::default();
        }

        if self.held_left_trigger {
            if state.left_trigger <= 0.03 {
                self.held_left_trigger = false;
            }
            result.left_trigger = 0.0;
            result.buttons.l2 = 0.0;
        }
        if self.held_right_trigger {
            if state.right_trigger <= 0.03 {
                self.held_right_trigger = false;
            }
            result.right_trigger = 0.0;
            result.buttons.r2 = 0.0;
        }

        result
    }
}

/// 原始按钮与原始轴释放屏障：扩展按键与自定义轴在输入交接时独立等待归位。
#[derive(Clone, Debug, Default)]
pub struct RawButtonReleaseBarrier {
    held_buttons: HashSet<usize>,
    held_axes: HashMap<usize, f32>,
    axis_thresholds: HashMap<usize, f32>,
}

impl RawButtonReleaseBarrier {
    pub fn capture(
        &mut self,
        raw: Option<&RawPadState>,
        axis_rests: &HashMap<usize, f32>,
        axis_thresholds: &HashMap<usize, f32>,
    ) {
        self.held_buttons.clear();
        if let Some(raw_state) = raw {
            for (idx, &val) in raw_state.buttons.iter().enumerate() {
                if val > 0.03 {
                    self.held_buttons.insert(idx);
                }
            }
        }
        self.axis_thresholds = axis_thresholds.clone();
        self.held_axes.clear();
        for (&idx, &rest) in axis_rests {
            let current = raw.and_then(|r| r.axes.get(idx).copied()).unwrap_or(rest);
            let threshold = self.axis_thresholds.get(&idx).copied().unwrap_or(0.15);
            if (current - rest).abs() > threshold {
                self.held_axes.insert(idx, rest);
            }
        }
    }

    pub fn apply(&mut self, raw: Option<&RawPadState>) -> Option<RawPadState> {
        let raw_state = raw?;
        let mut buttons = raw_state.buttons.clone();
        self.held_buttons.retain(|&idx| {
            let keep = idx < buttons.len() && buttons[idx] > 0.03;
            if idx < buttons.len() {
                buttons[idx] = 0.0;
            }
            keep
        });

        let mut axes = raw_state.axes.clone();
        self.held_axes.retain(|&idx, &mut rest| {
            let threshold = self.axis_thresholds.get(&idx).copied().unwrap_or(0.15);
            let keep = idx < axes.len() && (axes[idx] - rest).abs() > threshold;
            if idx < axes.len() {
                axes[idx] = rest;
            }
            keep
        });

        Some(RawPadState { buttons, axes })
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct EdgeEntry {
    state: LogicalPadState,
    recorded_at_ms: u64,
}

/// 128 容量 / 64ms 过期数字边沿保真 FIFO：保证高频采样中的瞬态按键跳变在低频发送窗口不丢失。
#[derive(Clone, Debug, Default)]
pub struct DigitalEdgeFifo {
    entries: VecDeque<EdgeEntry>,
    last_digital_mask: Option<u32>,
    max_depth: usize,
    expired_count: u64,
}

impl DigitalEdgeFifo {
    pub fn clear(&mut self) {
        self.entries.clear();
        self.last_digital_mask = None;
    }

    pub fn record(&mut self, state: &LogicalPadState, now_ms: u64) {
        self.prune_expired(now_ms);
        let mask = state.buttons.digital_mask();
        let changed = self
            .last_digital_mask
            .map(|prev| prev != mask)
            .unwrap_or(false);
        self.last_digital_mask = Some(mask);
        if !changed {
            return;
        }
        if self.entries.len() >= DIGITAL_EDGE_FIFO_CAPACITY {
            self.entries.pop_front();
            self.expired_count = self.expired_count.saturating_add(1);
        }
        self.entries.push_back(EdgeEntry {
            state: *state,
            recorded_at_ms: now_ms,
        });
        if self.entries.len() > self.max_depth {
            self.max_depth = self.entries.len();
        }
    }

    /// 消费一个未过期的边沿快照；若队列为空，返回当前实时态。
    pub fn pop_or_latest(&mut self, latest: &LogicalPadState, now_ms: u64) -> LogicalPadState {
        self.prune_expired(now_ms);
        if let Some(entry) = self.entries.pop_front() {
            entry.state
        } else {
            *latest
        }
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    pub fn max_depth(&self) -> usize {
        self.max_depth
    }

    pub fn expired_count(&self) -> u64 {
        self.expired_count
    }

    pub fn reset_metrics(&mut self) {
        self.max_depth = self.entries.len();
        self.expired_count = 0;
    }

    fn prune_expired(&mut self, now_ms: u64) {
        while let Some(front) = self.entries.front() {
            if now_ms.saturating_sub(front.recorded_at_ms) > DIGITAL_EDGE_FIFO_TTL_MS {
                self.entries.pop_front();
                self.expired_count = self.expired_count.saturating_add(1);
            } else {
                break;
            }
        }
    }
}
