//! 唯一呈现调度与治理核心：维护四代际、双模式策略、成本与显存预算、回执配平与诊断投影。

use crate::mods::native_video::core::{
    budget::{CostWindow, MemoryBudget},
    clock::{DisplayClockBridge, PresentationClock},
    render_plan::FrameExecutionPlan,
    source_descriptor::SourceDescriptor,
};
use crate::mods::native_video::types::{
    DisplayClockSnapshot, NativeVideoRenderConfig, PipelineDiagnosticsSnapshot, PipelineEpochs,
    PresentReceipt,
};

/// 调度模式：Phase 0–2 使用 `DirectImmediate`；Phase 4 开启 `FixedPlayout`。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SchedulerMode {
    DirectImmediate { max_in_flight: u8 },
    FixedPlayout { hold_slots: u8, target_fps: u16 },
}

impl Default for SchedulerMode {
    fn default() -> Self {
        Self::DirectImmediate { max_in_flight: 2 }
    }
}

/// 统一调度与运行态事实所有者（运行在 Rust 侧，跨 macOS/Windows 共用）。
pub struct UnifiedPresentationScheduler {
    pub mode: SchedulerMode,
    pub epochs: PipelineEpochs,
    pub overlay_visible: bool,
    pub render_config: NativeVideoRenderConfig,
    pub render_plan: FrameExecutionPlan,
    pub source: SourceDescriptor,
    pub display_clock: DisplayClockBridge,
    pub presentation_clock: PresentationClock,
    pub prepare_cost: CostWindow,
    pub present_tail: CostWindow,
    pub memory_budget: MemoryBudget,
    last_dimensions: Option<(u32, u32)>,
    last_sr_active: u32,
    last_allocated_texture_bytes: u64,
}

impl UnifiedPresentationScheduler {
    pub fn new(session_epoch: u32) -> Self {
        let render_config = NativeVideoRenderConfig::default();
        let render_plan = FrameExecutionPlan::compile(&render_config, 1);
        let epochs = PipelineEpochs {
            session: session_epoch,
            format: 1,
            effect: 1,
            display_clock: 1,
        };
        Self {
            mode: SchedulerMode::default(),
            epochs,
            overlay_visible: true,
            render_config,
            render_plan,
            source: SourceDescriptor::default(),
            display_clock: DisplayClockBridge::default(),
            presentation_clock: PresentationClock::default(),
            prepare_cost: CostWindow::default(),
            present_tail: CostWindow::default(),
            memory_budget: MemoryBudget::default(),
            last_dimensions: None,
            last_sr_active: 0,
            last_allocated_texture_bytes: 0,
        }
    }

    /// 更新画质与画幅配置；仅配置实际变化时递增 `effect_epoch` 并重编译执行计划。
    pub fn update_config(&mut self, next: NativeVideoRenderConfig) -> Option<&FrameExecutionPlan> {
        let candidate = FrameExecutionPlan::compile(&next, self.epochs.effect);
        if candidate.params == self.render_plan.params && next == self.render_config {
            return None;
        }
        self.epochs.effect = self.epochs.effect.wrapping_add(1).max(1);
        self.render_config = next;
        self.render_plan = FrameExecutionPlan::compile(&self.render_config, self.epochs.effect);
        Some(&self.render_plan)
    }

    /// 切换顶层 WebView 覆盖层显隐：合成态 ↔ 直显态切换会递增 `display_clock_epoch` 并重置呈现相位学习。
    pub fn set_overlay_visible(&mut self, visible: bool) -> bool {
        if self.overlay_visible == visible {
            return false;
        }
        self.overlay_visible = visible;
        self.epochs.display_clock = self.display_clock.bump_epoch();
        self.presentation_clock.reset();
        true
    }

    /// 同步平台只读显示时钟快照。
    pub fn sync_display_clock(&mut self, snapshot: DisplayClockSnapshot) {
        self.display_clock.import_platform_snapshot(snapshot);
        self.epochs.display_clock = self.display_clock.snapshot().epoch;
    }

    /// 在回执回传前端前统一补全代际、学习源节奏与呈现成本。
    pub fn observe_receipt(&mut self, receipt: &mut PresentReceipt) {
        if receipt.width > 0 && receipt.height > 0 {
            let dims = (receipt.width, receipt.height);
            if self.last_dimensions.is_some_and(|prev| prev != dims) {
                self.epochs.format = self.epochs.format.wrapping_add(1).max(1);
            }
            self.last_dimensions = Some(dims);
        }

        self.source.observe_decoded(receipt.ssrc, receipt.rtp);

        let now_ms = if receipt.presented > 0.0 {
            receipt.presented
        } else if receipt.gpu_completed > 0.0 {
            receipt.gpu_completed
        } else {
            receipt.submitted
        };

        if receipt.gpu_completed > 0.0 && receipt.submitted > 0.0 {
            let gpu_ms = (receipt.gpu_completed - receipt.submitted).max(0.0);
            self.prepare_cost.observe(gpu_ms, now_ms);
        }
        if receipt.status == 0 && receipt.presented > 0.0 && receipt.submitted > 0.0 {
            let tail_ms = (receipt.presented - receipt.submitted).max(0.0);
            self.present_tail.observe(tail_ms, now_ms);
            self.presentation_clock
                .observe(receipt.submitted, receipt.presented);
        }

        if receipt.format_epoch == 0 {
            receipt.format_epoch = self.epochs.format;
        }
        if receipt.effect_epoch == 0 {
            receipt.effect_epoch = self.epochs.effect;
        }
        if receipt.display_clock_epoch == 0 {
            receipt.display_clock_epoch = self.epochs.display_clock;
        }
        self.last_sr_active = receipt.sr_active;
        self.last_allocated_texture_bytes = receipt.allocated_texture_bytes;
    }

    pub fn diagnostics(&self, now_ms: f64) -> PipelineDiagnosticsSnapshot {
        PipelineDiagnosticsSnapshot {
            epochs: self.epochs,
            overlay_visible: self.overlay_visible,
            render_plan_key: self.render_plan.program_key.clone(),
            sr_active_backend: match self.last_sr_active {
                1 => "metalfx",
                2 => "fsr1",
                _ => "off",
            },
            source_fps_estimate: self.source.estimated_fps,
            source_gap_count: self.source.source_gap_count,
            display_refresh_hz: self.display_clock.refresh_hz(now_ms),
            presentation_advance_ms: self.presentation_clock.advance_ms(),
            present_tail_p95_ms: self.present_tail.estimate(now_ms, 0.0, 1_000.0),
            prepare_cost_p95_ms: self.prepare_cost.estimate(now_ms, 0.0, 1_000.0),
            allocated_texture_bytes: self
                .memory_budget
                .allocated_bytes()
                .max(self.last_allocated_texture_bytes),
            texture_budget_bytes: self.memory_budget.capacity(),
        }
    }
}
