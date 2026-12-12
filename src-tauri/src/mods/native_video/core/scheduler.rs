//! 唯一呈现调度与治理核心：维护四代际、双模式策略、固定前瞻时间轴、成本与显存预算、回执配平与诊断投影。

use std::collections::VecDeque;

use crate::mods::native_video::core::{
    budget::{CostWindow, MemoryBudget},
    clock::{DisplayClockBridge, PresentationClock},
    frame_generation::{
        fixed_hold_ms, BudgetGovernor, FixedPlayoutTimeline, FrameGenerationMode, PhaseCorrection,
        PlayoutFrameKind, PlayoutTicket, PreparePairJob, TimelinePlan,
    },
    ingress::{FrameHistoryWindow, IngressWindowMode},
    render_plan::FrameExecutionPlan,
    source_descriptor::SourceDescriptor,
};
use crate::mods::native_video::types::{
    DisplayClockSnapshot, NativeVideoRenderConfig, PipelineDiagnosticsSnapshot, PipelineEpochs,
    PresentReceipt, ShaderRenderParams,
};

/// 调度模式：Phase 0–3 使用 `DirectImmediate`；Phase 4 开启 `FixedPlayout`。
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

/// 4 槽 RTP 排序窗口中的解码源帧元数据。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct DecodedSourceMeta {
    pub rtp: u32,
    pub ssrc: u32,
    pub width: u32,
    pub height: u32,
    pub arrival_ms: f64,
    pub format_epoch: u32,
}

/// 单次源帧准入后的排程结果：原帧必定入队，生成帧与光流准备作业按资格与预算可选签发。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct AdmittedFramePlan {
    pub mode: FrameGenerationMode,
    pub timeline: Option<TimelinePlan>,
    pub generated_ticket: Option<PlayoutTicket>,
    pub prepare_job: Option<PreparePairJob>,
    pub original_ticket: PlayoutTicket,
    pub evicted_rtp: Option<u32>,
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
    pub fg_mode: FrameGenerationMode,
    pub fg_timeline: FixedPlayoutTimeline,
    pub fg_governor: BudgetGovernor,
    pub fg_ingress: FrameHistoryWindow<DecodedSourceMeta>,
    pub fg_tickets: VecDeque<PlayoutTicket>,
    next_ticket_id: u64,
    last_committed_target_ms: Option<f64>,
    last_scheduled_source: Option<(u32, u32, f64)>,
    last_dimensions: Option<(u32, u32)>,
    last_sr_active: u32,
    last_allocated_texture_bytes: u64,
    last_fg_work_height: u32,
    pub fg_reanchor_ahead_count: u64,
    pub fg_reanchor_behind_count: u64,
    pub fg_scene_cut_count: u64,
    pub fg_generated_presented_count: u64,
    pub fg_original_presented_count: u64,
    fg_generated_failed_count: u64,
    fg_last_gpu_ms: f64,
    params_dirty: bool,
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
        let mut fg_governor = BudgetGovernor::default();
        fg_governor.reset_for_config(render_config.frame_generation_resolution());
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
            fg_mode: FrameGenerationMode::Off,
            fg_timeline: FixedPlayoutTimeline::default(),
            fg_governor,
            fg_ingress: FrameHistoryWindow::new(IngressWindowMode::LatestOnly),
            fg_tickets: VecDeque::with_capacity(8),
            next_ticket_id: 1,
            last_committed_target_ms: None,
            last_scheduled_source: None,
            last_dimensions: None,
            last_sr_active: 0,
            last_allocated_texture_bytes: 0,
            last_fg_work_height: 0,
            fg_reanchor_ahead_count: 0,
            fg_reanchor_behind_count: 0,
            fg_scene_cut_count: 0,
            fg_generated_presented_count: 0,
            fg_original_presented_count: 0,
            fg_generated_failed_count: 0,
            fg_last_gpu_ms: 0.0,
            params_dirty: false,
        }
    }
    fn alloc_ticket_id(&mut self) -> u64 {
        let id = self.next_ticket_id;
        self.next_ticket_id = self.next_ticket_id.wrapping_add(1).max(1);
        id
    }

    /// 将治理器当前的生效工作高度与降级档位同步到下发给后端的 `ShaderRenderParams`。
    pub fn effective_shader_params(&self) -> ShaderRenderParams {
        let mut params = self.render_plan.params;
        if !self.render_config.frame_generation_enabled {
            params.fg_enabled = 0;
            params.fg_work_height = 0;
            params.fg_degrade_level = 0;
            return params;
        }
        let src_h = self.last_dimensions.map(|(_, h)| h).unwrap_or(1080);
        params.fg_degrade_level = u32::from(self.fg_governor.degrade_level());
        params.fg_work_height = self
            .fg_governor
            .effective_work_height(self.render_config.frame_generation_resolution(), src_h);
        params
    }

    /// 若治理器导致运行时工作高度或降级档位变化，取出最新参数供后端更新。
    pub fn take_dirty_shader_params(&mut self) -> Option<ShaderRenderParams> {
        if self.params_dirty {
            self.params_dirty = false;
            Some(self.effective_shader_params())
        } else {
            None
        }
    }

    /// 重置帧生成队列并立即切回零前瞻直通（用于关闭 FG 或模式退出时的平滑交还）。
    pub fn reset_frame_generation_state(&mut self) {
        self.fg_mode = FrameGenerationMode::Off;
        self.mode = SchedulerMode::DirectImmediate { max_in_flight: 2 };
        self.fg_ingress.set_mode(IngressWindowMode::LatestOnly);
        self.fg_timeline.reset();
        self.fg_tickets.clear();
        self.last_committed_target_ms = None;
        self.last_scheduled_source = None;
        self.last_fg_work_height = 0;
    }

    /// 强制将帧生成降级为仅直通原帧（用于热/功耗压力或显式降级测试）。
    pub fn set_forced_fg_degraded(&mut self, degraded: bool) {
        self.fg_governor.set_forced_degraded(degraded);
        self.render_plan.params = self.effective_shader_params();
        self.params_dirty = true;
        if degraded {
            self.fg_tickets
                .retain(|ticket| ticket.kind == PlayoutFrameKind::Original);
        }
    }

    /// 更新画质、画幅、超分与帧生成配置；仅配置实际变化时递增 `effect_epoch` 并重编译执行计划。
    pub fn update_config(&mut self, next: NativeVideoRenderConfig) -> Option<&FrameExecutionPlan> {
        let candidate = FrameExecutionPlan::compile(&next, self.epochs.effect);
        if candidate.params == self.render_plan.params && next == self.render_config {
            return None;
        }
        let prev_fg_enabled = self.render_config.frame_generation_enabled;
        let prev_fg_res = self.render_config.frame_generation_resolution();
        let next_fg_enabled = next.frame_generation_enabled;
        let next_fg_res = next.frame_generation_resolution();

        self.epochs.effect = self.epochs.effect.wrapping_add(1).max(1);
        self.render_config = next;
        self.render_plan = FrameExecutionPlan::compile(&self.render_config, self.epochs.effect);

        if !next_fg_enabled {
            self.reset_frame_generation_state();
            self.fg_governor.reset_for_config(next_fg_res);
        } else if !prev_fg_enabled || prev_fg_res != next_fg_res {
            self.fg_governor.reset_for_config(next_fg_res);
            self.fg_timeline.reset();
            self.last_scheduled_source = None;
        }

        // 将治理器初始化档位回写到编译后的参数，确保 Auto 冷启动从 540p 起步。
        self.render_plan.params = self.effective_shader_params();
        self.params_dirty = false;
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

    /// 按当前配置、已确认的源传输节奏与只读显示时钟刷新率解析运行模式并切换 1 槽 / 4 槽窗口。
    pub fn resolve_mode(&mut self, now_ms: f64) -> FrameGenerationMode {
        let refresh_hz = self.display_clock.refresh_hz(now_ms);
        let next_mode = FrameGenerationMode::resolve(
            self.render_config.frame_generation_enabled,
            self.source.cadence,
            refresh_hz,
        );
        if next_mode != self.fg_mode {
            self.fg_mode = next_mode;
            match next_mode {
                FrameGenerationMode::Off => {
                    self.mode = SchedulerMode::DirectImmediate { max_in_flight: 2 };
                    self.fg_ingress.set_mode(IngressWindowMode::LatestOnly);
                    self.fg_tickets
                        .retain(|ticket| ticket.kind == PlayoutFrameKind::Original);
                    self.fg_timeline.reset();
                    self.last_scheduled_source = None;
                }
                active => {
                    self.mode = SchedulerMode::FixedPlayout {
                        hold_slots: self.render_config.frame_generation_preset().hold_slots(),
                        target_fps: active.target_fps(),
                    };
                    self.fg_ingress
                        .set_mode(IngressWindowMode::OrderedRtpWindow { capacity: 4 });
                    self.fg_timeline.reset();
                    self.last_scheduled_source = None;
                }
            }
        } else if let FrameGenerationMode::Fps30To60 | FrameGenerationMode::Fps60To120 = next_mode {
            self.mode = SchedulerMode::FixedPlayout {
                hold_slots: self.render_config.frame_generation_preset().hold_slots(),
                target_fps: next_mode.target_fps(),
            };
        }
        next_mode
    }

    /// 计算当前生效的帧生成工作高度（0 表示仅直通原帧）。
    pub fn effective_fg_work_height(&self, source_height: u32) -> u32 {
        if !self.render_config.frame_generation_enabled || self.fg_mode == FrameGenerationMode::Off
        {
            return 0;
        }
        self.fg_governor.effective_work_height(
            self.render_config.frame_generation_resolution(),
            source_height,
        )
    }

    /// 准入一张解码完成源帧：在直通模式返回立即呈现票据；在固定前瞻模式维护 4 槽 RTP 窗口、
    /// 推进 90 kHz 统一时间轴、双向越界重定锚并按预算签发 `(G(A,B), B)` 有序票据与光流作业。
    pub fn admit_decoded_frame(
        &mut self,
        ssrc: u32,
        rtp: u32,
        width: u32,
        height: u32,
        arrival_ms: f64,
    ) -> AdmittedFramePlan {
        if width > 0 && height > 0 {
            let dims = (width, height);
            if self.last_dimensions.is_some_and(|prev| prev != dims) {
                // RFC §2.3：分辨率切换仅递增 format_epoch 并退役旧帧对，保留 RTP 时间轴与显示相位。
                self.epochs.format = self.epochs.format.wrapping_add(1).max(1);
                self.fg_tickets
                    .retain(|ticket| ticket.kind == PlayoutFrameKind::Original);
                self.last_scheduled_source = None;
            }
            self.last_dimensions = Some(dims);
        }

        let obs = self.source.observe_decoded(ssrc, rtp);
        let mode = self.resolve_mode(arrival_ms);

        let evicted_rtp = self
            .fg_ingress
            .push(
                rtp,
                DecodedSourceMeta {
                    rtp,
                    ssrc,
                    width,
                    height,
                    arrival_ms,
                    format_epoch: self.epochs.format,
                },
            )
            .map(|meta| meta.rtp);

        if mode == FrameGenerationMode::Off {
            let original_ticket = PlayoutTicket {
                ticket_id: self.alloc_ticket_id(),
                kind: PlayoutFrameKind::Original,
                rtp,
                pair_prev_rtp: None,
                format_epoch: self.epochs.format,
                effect_epoch: self.epochs.effect,
                display_clock_epoch: self.epochs.display_clock,
                target_present_ms: arrival_ms,
                requested_present_ms: arrival_ms,
                submit_deadline_ms: arrival_ms,
                prepare_deadline_ms: arrival_ms,
                work_height: 0,
                phase: 0.0,
            };
            self.fg_tickets.clear();
            self.fg_tickets.push_back(original_ticket);
            return AdmittedFramePlan {
                mode,
                timeline: None,
                generated_ticket: None,
                prepare_job: None,
                original_ticket,
                evicted_rtp,
            };
        }

        let preset = self.render_config.frame_generation_preset();
        let hold_ms = fixed_hold_ms(preset, mode);
        let advance_ms = self.presentation_clock.advance_ms();
        let prepare_p95 = self.prepare_cost.estimate(arrival_ms, 2.0, 1_000.0);
        let display_interval = self
            .display_clock
            .snapshot()
            .interval_ms
            .max(mode.slot_interval_ms());
        let direct_earliest_ms = arrival_ms + prepare_p95 + advance_ms;
        let earliest_request_ms = arrival_ms + prepare_p95;
        // 双向越界上界：交付时刻 + 直通成本 + 固定前瞻 + 刷新量化 + 1 格抖动上界。
        let latest_target_ms =
            direct_earliest_ms + hold_ms + display_interval + mode.slot_interval_ms();

        let timeline = self.fg_timeline.schedule(
            rtp,
            mode,
            arrival_ms,
            direct_earliest_ms,
            hold_ms,
            earliest_request_ms,
            self.last_committed_target_ms,
            latest_target_ms,
            &self.display_clock,
            advance_ms,
        );

        match timeline.phase_correction {
            Some(PhaseCorrection::Ahead) => self.fg_reanchor_ahead_count += 1,
            Some(PhaseCorrection::Behind) => self.fg_reanchor_behind_count += 1,
            None => {}
        }

        let work_height = self.effective_fg_work_height(height);
        let mut generated_ticket = None;
        let mut prepare_job = None;

        if let Some((prev_rtp, prev_format_epoch, prev_original_at_ms)) = self.last_scheduled_source
        {
            let gen_req_ms = timeline.generated_request_at_ms();
            let gen_feasible = !timeline.reanchored
                && !obs.source_gap
                && prev_format_epoch == self.epochs.format
                && work_height > 0
                && timeline.generated_at_ms > prev_original_at_ms
                && timeline.generated_at_ms < timeline.original_at_ms
                && gen_req_ms >= arrival_ms + 0.5;

            if gen_feasible {
                // 锁定正在配对的 (A, B)，防止 4 槽窗口突发入队将其误淘汰。
                self.fg_ingress.pin_rtp(prev_rtp, true);
                self.fg_ingress.pin_rtp(rtp, true);

                let gen_id = self.alloc_ticket_id();
                let prepare_deadline_ms = (gen_req_ms - 1.0).max(arrival_ms);
                let g_ticket = PlayoutTicket {
                    ticket_id: gen_id,
                    kind: PlayoutFrameKind::Generated,
                    rtp,
                    pair_prev_rtp: Some(prev_rtp),
                    format_epoch: self.epochs.format,
                    effect_epoch: self.epochs.effect,
                    display_clock_epoch: self.epochs.display_clock,
                    target_present_ms: timeline.generated_at_ms,
                    requested_present_ms: gen_req_ms,
                    submit_deadline_ms: gen_req_ms,
                    prepare_deadline_ms,
                    work_height,
                    phase: 0.5,
                };
                let job = PreparePairJob {
                    ticket_id: gen_id,
                    prev_rtp,
                    curr_rtp: rtp,
                    format_epoch: self.epochs.format,
                    work_height,
                    phase: 0.5,
                    prepare_deadline_ms,
                    submit_deadline_ms: gen_req_ms,
                };
                self.fg_tickets.push_back(g_ticket);
                generated_ticket = Some(g_ticket);
                prepare_job = Some(job);
            }
        }

        let orig_req_ms = timeline.original_request_at_ms();
        let original_ticket = PlayoutTicket {
            ticket_id: self.alloc_ticket_id(),
            kind: PlayoutFrameKind::Original,
            rtp,
            pair_prev_rtp: None,
            format_epoch: self.epochs.format,
            effect_epoch: self.epochs.effect,
            display_clock_epoch: self.epochs.display_clock,
            target_present_ms: timeline.original_at_ms,
            requested_present_ms: orig_req_ms,
            submit_deadline_ms: orig_req_ms,
            prepare_deadline_ms: (orig_req_ms - 1.0).max(arrival_ms),
            work_height: 0,
            phase: 0.0,
        };
        self.fg_tickets.push_back(original_ticket);
        self.last_scheduled_source = Some((rtp, self.epochs.format, timeline.original_at_ms));

        AdmittedFramePlan {
            mode,
            timeline: Some(timeline),
            generated_ticket,
            prepare_job,
            original_ticket,
            evicted_rtp,
        }
    }

    /// 弹出队首已到期可提交的票据并更新顺序下界；若生成帧已超期则仅跳过该中间帧，不拖垮后续原帧。
    pub fn pop_due_ticket(&mut self, now_ms: f64) -> Option<PlayoutTicket> {
        while let Some(front) = self.fg_tickets.front().copied() {
            if front.kind == PlayoutFrameKind::Generated && now_ms > front.submit_deadline_ms {
                let expired = self.fg_tickets.pop_front()?;
                if let Some(prev_rtp) = expired.pair_prev_rtp {
                    self.fg_ingress.pin_rtp(prev_rtp, false);
                }
                self.fg_ingress.pin_rtp(expired.rtp, false);
                continue;
            }
            if now_ms + 0.001 < front.requested_present_ms {
                return None;
            }
            let ticket = self.fg_tickets.pop_front()?;
            self.last_committed_target_ms = Some(
                self.last_committed_target_ms
                    .map_or(ticket.target_present_ms, |prev| {
                        prev.max(ticket.target_present_ms)
                    }),
            );
            if let Some(prev_rtp) = ticket.pair_prev_rtp {
                self.fg_ingress.pin_rtp(prev_rtp, false);
            }
            self.fg_ingress.pin_rtp(ticket.rtp, false);
            return Some(ticket);
        }
        None
    }

    /// 在准备阶段检测到场景切换或生成失败时，仅跳过对应的生成帧票据，保留后续原帧与时间轴。
    pub fn skip_generated_ticket(&mut self, ticket_id: u64, scene_cut: bool) -> bool {
        if let Some(pos) = self
            .fg_tickets
            .iter()
            .position(|t| t.ticket_id == ticket_id && t.kind == PlayoutFrameKind::Generated)
        {
            if let Some(removed) = self.fg_tickets.remove(pos) {
                if let Some(prev_rtp) = removed.pair_prev_rtp {
                    self.fg_ingress.pin_rtp(prev_rtp, false);
                }
                self.fg_ingress.pin_rtp(removed.rtp, false);
            }
            if scene_cut {
                self.fg_scene_cut_count += 1;
            }
            return true;
        }
        false
    }

    /// 在回执回传前端前统一补全代际、学习源节奏/呈现成本，并驱动帧生成 3s/5s 预算治理。
    /// 返回 `true` 表示治理档位发生变化，调用方应同步刷新平台侧 `ShaderRenderParams`。
    pub fn observe_receipt(&mut self, receipt: &mut PresentReceipt) -> bool {
        let is_generated = receipt.frame_kind != 0;

        if receipt.width > 0 && receipt.height > 0 {
            let dims = (receipt.width, receipt.height);
            if self.last_dimensions.is_some_and(|prev| prev != dims) {
                self.epochs.format = self.epochs.format.wrapping_add(1).max(1);
                self.fg_tickets
                    .retain(|ticket| ticket.kind == PlayoutFrameKind::Original);
                self.last_scheduled_source = None;
            }
            self.last_dimensions = Some(dims);
        }

        let now_ms = if receipt.presented > 0.0 {
            receipt.presented
        } else if receipt.gpu_completed > 0.0 {
            receipt.gpu_completed
        } else {
            receipt.submitted
        };

        if !is_generated {
            self.source.observe_decoded(receipt.ssrc, receipt.rtp);
            if receipt.status == 0 && receipt.presented > 0.0 {
                self.fg_original_presented_count += 1;
            }
        } else if receipt.status == 0 && receipt.presented > 0.0 {
            self.fg_generated_presented_count += 1;
        } else {
            self.fg_generated_failed_count += 1;
        }

        if receipt.fg_scene_cut != 0 {
            self.fg_scene_cut_count += 1;
        }

        if receipt.gpu_completed > 0.0 && receipt.submitted > 0.0 {
            let gpu_ms = (receipt.gpu_completed - receipt.submitted).max(0.0);
            self.prepare_cost.observe(gpu_ms, now_ms);
        }
        if receipt.status == 0 && receipt.presented > 0.0 && receipt.submitted > 0.0 {
            let tail_ms = (receipt.presented - receipt.submitted).max(0.0);
            self.present_tail.observe(tail_ms, now_ms);
            if !is_generated {
                self.presentation_clock
                    .observe(receipt.submitted, receipt.presented);
            }
        }

        let mode = self.resolve_mode(now_ms);
        let mut ladder_changed = !is_generated
            && self.fg_governor.tick_recovery(
                now_ms,
                self.render_config.frame_generation_enabled
                    && mode != FrameGenerationMode::Off
                    && receipt.status == 0
                    && receipt.presented > 0.0,
                self.render_config.frame_generation_resolution(),
            );
        if self.render_config.frame_generation_enabled && is_generated {
            if receipt.fg_work_height > 0 {
                self.last_fg_work_height = receipt.fg_work_height;
            }
            let slot_ms = if mode != FrameGenerationMode::Off {
                mode.slot_interval_ms()
            } else {
                // 尚未达到 3 样本时钟确认但后端已上报生成帧时，按 60 Hz 目标保守兜底预算。
                1000.0 / 60.0
            };
            let fg_budget_ms = (slot_ms * 0.55).max(3.5);
            let gpu_ms = if receipt.fg_gpu_ms > 0.0 && receipt.fg_gpu_ms.is_finite() {
                f64::from(receipt.fg_gpu_ms)
            } else if receipt.gpu_completed > 0.0 && receipt.submitted > 0.0 {
                (receipt.gpu_completed - receipt.submitted).max(0.0)
            } else {
                0.0
            };
            self.fg_last_gpu_ms = gpu_ms;
            let deadline_missed = receipt.status != 0
                || receipt.presented <= 0.0
                || (receipt.target > 0.0
                    && receipt.presented > 0.0
                    && receipt.presented > receipt.target + slot_ms * 0.75);
            // 恢复信用只取光流工作成本，最终绘制 CB 的低成本保留为诊断。
            let governor_gpu_ms = if receipt.fg_gpu_ms > 0.0 && receipt.fg_gpu_ms.is_finite() {
                f64::from(receipt.fg_gpu_ms)
            } else {
                f64::NAN
            };
            ladder_changed |= self.fg_governor.observe(
                now_ms,
                governor_gpu_ms,
                fg_budget_ms,
                deadline_missed,
                self.render_config.frame_generation_resolution(),
            );
        } else if !self.render_config.frame_generation_enabled {
            self.last_fg_work_height = 0;
        }
        if ladder_changed {
            self.render_plan.params = self.effective_shader_params();
            self.params_dirty = true;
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
        ladder_changed
    }

    pub fn diagnostics(&self, now_ms: f64) -> PipelineDiagnosticsSnapshot {
        let src_h = self.last_dimensions.map(|(_, h)| h).unwrap_or(1080);
        let projected_work_height = if !self.render_config.frame_generation_enabled {
            0
        } else if self.last_fg_work_height > 0 && !self.fg_governor.is_source_only() {
            self.last_fg_work_height
        } else {
            self.effective_fg_work_height(src_h)
        };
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
            fg_enabled: self.render_config.frame_generation_enabled,
            fg_mode: self.fg_mode.as_str(),
            fg_hold_slots: self.render_config.frame_generation_preset().hold_slots(),
            fg_work_height: projected_work_height,
            fg_degrade_level: self.fg_governor.degrade_level(),
            fg_reanchor_ahead_count: self.fg_reanchor_ahead_count,
            fg_reanchor_behind_count: self.fg_reanchor_behind_count,
            fg_scene_cut_count: self.fg_scene_cut_count,
            fg_generated_presented_count: self.fg_generated_presented_count,
            fg_original_presented_count: self.fg_original_presented_count,
            fg_generated_failed_count: self.fg_generated_failed_count,
            fg_last_gpu_ms: self.fg_last_gpu_ms,
        }
    }
}
