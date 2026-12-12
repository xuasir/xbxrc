//! Phase 4 固定前瞻帧生成核心：90 kHz RTP 统一播放时间轴、双向越界重定锚、按时隙倒排截止时间与 3s/5s 预算治理。

use crate::mods::native_video::core::clock::DisplayClockBridge;
use crate::mods::native_video::core::source_descriptor::TransportCadence;
use crate::mods::native_video::types::{FrameGenerationPreset, FrameGenerationResolution};

/// 帧生成激活模式（按源传输节奏与只读屏幕刷新率自动识别）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum FrameGenerationMode {
    #[default]
    Off,
    Fps30To60,
    Fps60To120,
}

impl FrameGenerationMode {
    /// 根据确认后的源节奏与屏幕刷新率识别 30→60 或 60→120 模式。
    pub fn resolve(enabled: bool, cadence: TransportCadence, display_refresh_hz: u32) -> Self {
        if !enabled {
            return Self::Off;
        }
        match cadence {
            TransportCadence::Fps30 if display_refresh_hz >= 58 => Self::Fps30To60,
            TransportCadence::Fps60 if display_refresh_hz >= 115 => Self::Fps60To120,
            _ => Self::Off,
        }
    }

    pub fn target_fps(self) -> u16 {
        match self {
            Self::Off => 0,
            Self::Fps30To60 => 60,
            Self::Fps60To120 => 120,
        }
    }

    /// 目标输出周期 S = 1000 / targetFps（ms）。
    pub fn slot_interval_ms(self) -> f64 {
        match self {
            Self::Off => 0.0,
            Self::Fps30To60 => 1000.0 / 60.0,
            Self::Fps60To120 => 1000.0 / 120.0,
        }
    }

    /// 标称原帧周期 T = 2 × S（ms）。
    pub fn source_nominal_ms(self) -> f64 {
        self.slot_interval_ms() * 2.0
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Off => "off",
            Self::Fps30To60 => "30->60",
            Self::Fps60To120 => "60->120",
        }
    }
}

/// 双向越界重定锚方向：
/// - `Behind`：RTP 推算目标落后于最早可提交时刻或上一张已提交票据顺序下界；
/// - `Ahead`：RTP 推算目标超过交付时刻 + 直通成本 + 固定前瞻 + 刷新量化 + 1 格抖动上界。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PhaseCorrection {
    Ahead,
    Behind,
}

/// 单次源帧排程产物（原帧与前导生成帧共用同一 90 kHz 显示时间轴）。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct TimelinePlan {
    pub rtp: u32,
    pub mode: FrameGenerationMode,
    pub original_at_ms: f64,
    pub generated_at_ms: f64,
    pub interval_ms: f64,
    pub reanchored: bool,
    pub phase_correction: Option<PhaseCorrection>,
    pub presentation_advance_ms: f64,
}

impl TimelinePlan {
    pub fn original_request_at_ms(&self) -> f64 {
        self.original_at_ms - self.presentation_advance_ms
    }

    pub fn generated_request_at_ms(&self) -> f64 {
        self.generated_at_ms - self.presentation_advance_ms
    }
}

/// 有界 90 kHz 固定前瞻播放时间轴：保留分数余量以适配 60/120/144/165/240 Hz 与 VRR。
#[derive(Clone, Debug, Default)]
pub struct FixedPlayoutTimeline {
    last_plan: Option<TimelinePlan>,
    last_rtp: u32,
    logical_ms: f64,
    last_delivery_ms: f64,
    anchor_age_ms: f64,
    drift_start_ms: f64,
    drift_sum_ms: f64,
    drift_count: u32,
}

impl FixedPlayoutTimeline {
    pub fn reset(&mut self) {
        *self = Self::default();
    }

    pub fn last_plan(&self) -> Option<TimelinePlan> {
        self.last_plan
    }

    #[allow(clippy::too_many_arguments)]
    pub fn schedule(
        &mut self,
        rtp: u32,
        mode: FrameGenerationMode,
        arrival_ms: f64,
        direct_earliest_ms: f64,
        hold_ms: f64,
        earliest_request_ms: f64,
        last_committed_target_ms: Option<f64>,
        latest_target_ms: f64,
        display: &DisplayClockBridge,
        presentation_advance_ms: f64,
    ) -> TimelinePlan {
        let nominal = mode.source_nominal_ms().max(16.666_667);
        let snap = display.snapshot();
        let display_interval_ms = if snap.interval_ms > 0.0 {
            snap.interval_ms
        } else {
            mode.slot_interval_ms().max(8.333_333)
        };
        let slot_at_or_after = |t: f64| display.slot_at_or_after(t).unwrap_or(t);
        let nearest_slot = |t: f64| display.nearest_slot(t).unwrap_or(t);

        let ticks = rtp.wrapping_sub(self.last_rtp);
        // 连续性判定：同模式、32 位回绕后正推进且不超过 500 ms (45_000 ticks)、且本地到达间隔 < 500 ms。
        let continuing = self.last_plan.is_some_and(|prev| prev.mode == mode)
            && ticks > 0
            && ticks <= 45_000
            && arrival_ms >= self.last_delivery_ms
            && (arrival_ms - self.last_delivery_ms) < 500.0;

        let previous_logical = self.logical_ms;
        let mut target = 0.0;
        let mut advance = presentation_advance_ms;
        let mut correction = None;

        if continuing {
            if let Some(previous) = self.last_plan {
                self.logical_ms += (ticks as f64) / 90.0;
                // 长期 RTP 与显示时钟漂移只在 ≥ 2 秒完整长窗内平滑吸收，单帧抖动不改锚。
                self.drift_sum_ms += arrival_ms + self.anchor_age_ms - self.logical_ms;
                self.drift_count += 1;
                if arrival_ms - self.drift_start_ms >= 2_000.0 && self.drift_count > 0 {
                    let mean_drift = self.drift_sum_ms / (self.drift_count as f64);
                    if mean_drift.abs() >= display_interval_ms {
                        self.logical_ms +=
                            mean_drift.clamp(-display_interval_ms, display_interval_ms);
                    }
                    self.drift_start_ms = arrival_ms;
                    self.drift_sum_ms = 0.0;
                    self.drift_count = 0;
                }
                advance = previous.presentation_advance_ms
                    + (presentation_advance_ms - previous.presentation_advance_ms)
                        .clamp(-display_interval_ms * 0.25, display_interval_ms * 0.25);

                target = nearest_slot(self.logical_ms)
                    .max(previous.original_at_ms + display_interval_ms);

                if target - advance < earliest_request_ms
                    || last_committed_target_ms.is_some_and(|committed| target <= committed)
                {
                    correction = Some(PhaseCorrection::Behind);
                } else if target > latest_target_ms {
                    correction = Some(PhaseCorrection::Ahead);
                }
            }
        }

        let reanchored = !continuing || correction.is_some();
        if reanchored {
            // 前瞻只加在当前帧的交付基准上，队列晚醒和已签发票据只提供顺序下界。
            let fixed = slot_at_or_after(slot_at_or_after(direct_earliest_ms) + hold_ms);
            advance = presentation_advance_ms;
            let lower_bound = (earliest_request_ms + advance).max(
                last_committed_target_ms
                    .map(|c| c + 0.001)
                    .unwrap_or(f64::NEG_INFINITY),
            );
            target = fixed.max(slot_at_or_after(lower_bound));
            self.logical_ms = target;
            self.anchor_age_ms = fixed - arrival_ms;
            self.drift_start_ms = arrival_ms;
            self.drift_sum_ms = 0.0;
            self.drift_count = 0;
        }

        let mid_logical = if reanchored {
            self.logical_ms - nominal * 0.5
        } else {
            (previous_logical + self.logical_ms) * 0.5
        };
        let mut generated = nearest_slot(mid_logical);
        if let Some(prev) = self.last_plan {
            if !reanchored {
                // 严格保证 prev.original_at_ms < generated < target。
                if generated <= prev.original_at_ms {
                    generated = slot_at_or_after(prev.original_at_ms + 0.001);
                }
                if generated >= target {
                    generated = (prev.original_at_ms + target) * 0.5;
                }
            }
        }

        let plan = TimelinePlan {
            rtp,
            mode,
            original_at_ms: target,
            generated_at_ms: generated,
            interval_ms: if reanchored {
                nominal
            } else {
                (ticks as f64) / 90.0
            },
            reanchored,
            phase_correction: correction,
            presentation_advance_ms: advance,
        };
        self.last_plan = Some(plan);
        self.last_rtp = rtp;
        self.last_delivery_ms = arrival_ms;
        plan
    }
}

/// 票据类型：严格区分原帧（进入 Xbox 反馈与 FPS）与生成帧（仅本地显示与 Gen FPS）。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PlayoutFrameKind {
    Original,
    Generated,
}

impl PlayoutFrameKind {
    pub fn as_u32(self) -> u32 {
        match self {
            Self::Original => 0,
            Self::Generated => 1,
        }
    }
}

/// 有序呈现票据：按时隙倒排冻结目标上屏时间、最早提交时刻与提交/开工绝对截止。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PlayoutTicket {
    pub ticket_id: u64,
    pub kind: PlayoutFrameKind,
    pub rtp: u32,
    pub pair_prev_rtp: Option<u32>,
    pub format_epoch: u32,
    pub effect_epoch: u32,
    pub display_clock_epoch: u32,
    pub target_present_ms: f64,
    pub requested_present_ms: f64,
    pub submit_deadline_ms: f64,
    pub prepare_deadline_ms: f64,
    pub work_height: u32,
    pub phase: f32,
}

/// 离屏光流准备工作项：B 到达即可基于 (A, B) 异步开算，与 A 的送显完全解耦。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PreparePairJob {
    pub ticket_id: u64,
    pub prev_rtp: u32,
    pub curr_rtp: u32,
    pub format_epoch: u32,
    pub work_height: u32,
    pub phase: f32,
    pub prepare_deadline_ms: f64,
    pub submit_deadline_ms: f64,
}

#[derive(Clone, Debug)]
struct RecoveryProbe {
    started_ms: f64,
    ladder_index: usize,
    healthy_samples: u8,
}

/// 帧生成工作分辨率阶梯与 3s 降档 / 5s 升档预算治理器。
#[derive(Clone, Debug)]
pub struct BudgetGovernor {
    /// Auto 模式质量阶梯索引：0 = 1080p, 1 = 720p, 2 = 540p, 3 = SourceOnly(停插帧)
    ladder_index: usize,
    over_budget_since_ms: Option<f64>,
    healthy_since_ms: Option<f64>,
    source_only_since_ms: Option<f64>,
    recovery_probe: Option<RecoveryProbe>,
    pub forced_degraded: bool,
    pub downgrade_count: u64,
    pub upgrade_count: u64,
}

const AUTO_LADDER_HEIGHTS: [u32; 4] = [1080, 720, 540, 0];
pub const GOVERNOR_DOWNGRADE_WINDOW_MS: f64 = 3_000.0;
pub const GOVERNOR_UPGRADE_WINDOW_MS: f64 = 5_000.0;
const RECOVERY_PROBE_WINDOW_MS: f64 = 250.0;

impl Default for BudgetGovernor {
    fn default() -> Self {
        // 冷启动从 720p（桌面默认平衡点）起步，Auto 可根据 5s 稳定窗口升至 1080p 或 3s 超预算降至 540p/0。
        Self {
            ladder_index: 1,
            over_budget_since_ms: None,
            healthy_since_ms: None,
            source_only_since_ms: None,
            recovery_probe: None,
            forced_degraded: false,
            downgrade_count: 0,
            upgrade_count: 0,
        }
    }
}

impl BudgetGovernor {
    pub fn reset_for_config(&mut self, resolution: FrameGenerationResolution) {
        self.ladder_index = match resolution {
            // Auto 冷启动从 540p 起步，在 5s 稳定达标后平滑升至 720p / 1080p。
            FrameGenerationResolution::Auto => 2,
            FrameGenerationResolution::P1080 => 0,
            FrameGenerationResolution::P720 => 1,
            FrameGenerationResolution::P540 => 2,
        };
        self.over_budget_since_ms = None;
        self.healthy_since_ms = None;
        self.source_only_since_ms = None;
        self.recovery_probe = None;
    }

    pub fn set_forced_degraded(&mut self, degraded: bool) {
        self.forced_degraded = degraded;
        self.recovery_probe = None;
        if degraded {
            self.over_budget_since_ms = None;
            self.healthy_since_ms = None;
        }
    }

    pub fn degrade_level(&self) -> u8 {
        if self.forced_degraded {
            return 3;
        }
        self.effective_ladder_index() as u8
    }

    fn effective_ladder_index(&self) -> usize {
        self.recovery_probe
            .as_ref()
            .map_or(self.ladder_index, |probe| probe.ladder_index)
    }

    pub fn is_source_only(&self) -> bool {
        self.forced_degraded || self.effective_ladder_index() >= AUTO_LADDER_HEIGHTS.len() - 1
    }

    /// 结合用户分辨率偏好、当前治理档位与源图像高度，返回最终工作高度（0 表示仅直通原帧）。
    pub fn effective_work_height(
        &self,
        pref: FrameGenerationResolution,
        source_height: u32,
    ) -> u32 {
        if self.is_source_only() || source_height < 180 {
            return 0;
        }
        let requested = match pref {
            FrameGenerationResolution::Auto => AUTO_LADDER_HEIGHTS[self.effective_ladder_index()],
            manual => manual.work_height_hint(),
        };
        if requested == 0 {
            return 0;
        }
        requested.min(source_height) & !1
    }

    /// 原帧推进冷却时钟；SourceOnly 每 5s 给真实生成工作一次有界采样机会。
    /// 两份合格生成回执决定恢复，原帧成本只提供时钟推进。
    pub fn tick_recovery(
        &mut self,
        now_ms: f64,
        can_probe: bool,
        pref: FrameGenerationResolution,
    ) -> bool {
        if !now_ms.is_finite() || self.forced_degraded {
            return false;
        }
        if self.recovery_probe.as_ref().is_some_and(|probe| {
            !can_probe || now_ms - probe.started_ms >= RECOVERY_PROBE_WINDOW_MS
        }) {
            return self.finish_failed_probe(now_ms);
        }
        if can_probe
            && self.ladder_index == 3
            && self.recovery_probe.is_none()
            && self
                .source_only_since_ms
                .is_some_and(|since| now_ms - since >= GOVERNOR_UPGRADE_WINDOW_MS)
        {
            let ladder_index = match pref {
                FrameGenerationResolution::Auto | FrameGenerationResolution::P540 => 2,
                FrameGenerationResolution::P720 => 1,
                FrameGenerationResolution::P1080 => 0,
            };
            self.recovery_probe = Some(RecoveryProbe {
                started_ms: now_ms,
                ladder_index,
                healthy_samples: 0,
            });
            return true;
        }
        false
    }

    fn finish_failed_probe(&mut self, now_ms: f64) -> bool {
        self.recovery_probe = None;
        self.source_only_since_ms = Some(now_ms);
        true
    }

    /// 观测单次生成帧成本与期限达成情况，按 3s 降档 / 5s 升档窗口平滑演进。
    /// 返回是否发生了档位变化。
    pub fn observe(
        &mut self,
        now_ms: f64,
        gpu_ms: f64,
        budget_ms: f64,
        deadline_missed: bool,
        pref: FrameGenerationResolution,
    ) -> bool {
        if !now_ms.is_finite() || self.forced_degraded {
            return false;
        }
        let healthy = gpu_ms.is_finite()
            && gpu_ms > 0.0
            && budget_ms.is_finite()
            && budget_ms > 0.0
            && gpu_ms <= budget_ms * 0.78
            && !deadline_missed;
        if self.ladder_index == 3 {
            let Some(probe) = self.recovery_probe.as_mut() else {
                return false;
            };
            if !healthy || now_ms - probe.started_ms >= RECOVERY_PROBE_WINDOW_MS {
                return self.finish_failed_probe(now_ms);
            }
            probe.healthy_samples += 1;
            if probe.healthy_samples >= 2 {
                self.ladder_index = probe.ladder_index;
                self.recovery_probe = None;
                self.source_only_since_ms = None;
                self.healthy_since_ms = Some(now_ms);
                self.over_budget_since_ms = None;
                self.upgrade_count += 1;
                return true;
            }
            return false;
        }
        let over = deadline_missed || (gpu_ms.is_finite() && gpu_ms > budget_ms);
        if over {
            self.healthy_since_ms = None;
            let since = *self.over_budget_since_ms.get_or_insert(now_ms);
            if now_ms - since >= GOVERNOR_DOWNGRADE_WINDOW_MS {
                self.over_budget_since_ms = None;
                let max_idx = AUTO_LADDER_HEIGHTS.len() - 1;
                if self.ladder_index < max_idx {
                    // 手动分辨率仅在持续 3s 超预算时直降到 SourceOnly 止损；Auto 按 1080->720->540->0 逐级降档。
                    self.ladder_index = if pref == FrameGenerationResolution::Auto {
                        (self.ladder_index + 1).min(max_idx)
                    } else {
                        max_idx
                    };
                    self.downgrade_count += 1;
                    if self.ladder_index == max_idx {
                        self.source_only_since_ms = Some(now_ms);
                    }
                    return true;
                }
            }
            return false;
        }

        // 健康样本：GPU 耗时低于预算 78% 且无超期。
        if healthy {
            self.over_budget_since_ms = None;
            let since = *self.healthy_since_ms.get_or_insert(now_ms);
            if now_ms - since >= GOVERNOR_UPGRADE_WINDOW_MS {
                self.healthy_since_ms = None;
                let min_idx = match pref {
                    FrameGenerationResolution::Auto | FrameGenerationResolution::P1080 => 0,
                    FrameGenerationResolution::P720 => 1,
                    FrameGenerationResolution::P540 => 2,
                };
                if self.ladder_index > min_idx {
                    self.ladder_index = if pref == FrameGenerationResolution::Auto {
                        self.ladder_index - 1
                    } else {
                        min_idx
                    };
                    self.upgrade_count += 1;
                    return true;
                }
            }
        } else {
            self.healthy_since_ms = None;
        }
        false
    }
}

/// 结合源尺寸与工作高度，按原纵横比计算 16 像素对齐（至少偶数）的离屏光流工作尺寸。
pub fn resolve_fg_work_size(src_w: u32, src_h: u32, work_height: u32) -> Option<(u32, u32)> {
    if src_w < 64 || src_h < 64 || work_height < 180 {
        return None;
    }
    let clamped_h = work_height.min(src_h).max(180) & !1;
    let aspect = (src_w as f64) / (src_h as f64);
    let clamped_w = (((clamped_h as f64) * aspect).round() as u32)
        .min(src_w)
        .max(64)
        & !1;
    Some((clamped_w, clamped_h))
}

/// 根据固定前瞻档位与目标模式计算计划前瞻时间 H = N × S（ms）。
pub fn fixed_hold_ms(preset: FrameGenerationPreset, mode: FrameGenerationMode) -> f64 {
    f64::from(preset.hold_slots()) * mode.slot_interval_ms()
}
