//! 纯原生串流统一监督与 L0–L3 恢复协调器（`NativeStreamCoordinator`）。
//!
//! 职责：
//! - 作为纯原生引擎唯一恢复仲裁出口，消除 `xbox-native-rtc` 与 `xbox-streaming` 之间的“两张皮”；
//! - 以 250ms 内部监控采集 `native_rtc`（网络/RTP/TWCC/NACK/PLI/音频隐蔽）与 `native_video`
//!   （提交/上屏尾延/SR/FG）真实事实，按 1Hz 节拍统一喂入 `xbox_streaming::RuntimeSupervisionState`；
//! - 将 `RuntimeSupervisionDecision` 翻译为 L0–L3 闭环动作（冷却门控 PLI、音视频抖动缓冲动态调整、
//!   显示管线软重建、自动会话重连），并投影标准六维诊断快照供 UI 与分层 Trace 消费。

use xbox_native_rtc::{
    DataChannelState, NativeRtcHealthSnapshot, ReferenceChainObservation, RtcConnectionState,
    XboxChannelStateSnapshot,
};
use xbox_streaming::{
    decide_runtime_supervision, RuntimeAudioBufferCompletion, RuntimeAudioObservation,
    RuntimeAudioRecoveryWindow, RuntimeDisplayObservation, RuntimeDisplayRecoveryCompletion,
    RuntimeMediaCounters, RuntimeObservationWindow, RuntimeSupervisionDecision,
    RuntimeSupervisionSample, RuntimeSupervisionState, SUPERVISION_INTERVAL_MS,
};

use crate::mods::native_rtc::types::{
    NativeRecoveryAction, NativeRecoveryLevel, NativeSupervisionSnapshot,
    NativeVideoDiagnosticsSummary,
};

/// 内部监控采样周期（毫秒）。
pub const NATIVE_MONITOR_INTERVAL_MS: u64 = 250;
/// 权威监督决策周期（毫秒，与 `xbox_streaming::SUPERVISION_INTERVAL_MS` 对齐）。
pub const NATIVE_SUPERVISION_INTERVAL_MS: u64 = SUPERVISION_INTERVAL_MS;
/// 冷却门控 PLI 最小间隔（毫秒），防止连续丢包引发关键帧风暴。
pub const NATIVE_KEYFRAME_COOLDOWN_MS: u64 = 1_500;
/// 连续网络拥塞触发视频抖动下限的阈值（毫秒）。
const CONGESTED_VIDEO_JITTER_THRESHOLD_MS: f64 = 25.0;
/// 传输失败/断链持续超过该阈值允许向 L3 升级重连（毫秒）。
const TRANSPORT_RECONNECT_STALL_MS: u64 = 4_000;

/// 单次协调器观测输入。
#[derive(Debug, Clone)]
pub struct CoordinatorTickInput {
    pub now_ms: u64,
    pub visible: bool,
    pub is_closing: bool,
    pub health: NativeRtcHealthSnapshot,
    pub channels: XboxChannelStateSnapshot,
    pub video_pipeline: Option<NativeVideoDiagnosticsSummary>,
    pub pending_decoder_error: bool,
}

/// 单次协调器评估输出。
#[derive(Debug, Clone)]
pub struct CoordinatorTickOutput {
    pub evaluated_supervision: bool,
    pub snapshot: NativeSupervisionSnapshot,
    pub actions: Vec<NativeRecoveryAction>,
}

/// 进程内原生串流监督协调器（唯一事实源：`xbox_streaming::RuntimeSupervisionState`）。
pub struct NativeStreamCoordinator {
    supervision: RuntimeSupervisionState,
    peer_generation: u64,
    video_generation: u64,
    sample_seq: u64,
    last_supervision_at_ms: Option<u64>,
    connected_at_ms: Option<u64>,
    first_presented_at_ms: Option<u64>,
    disconnected_since_ms: Option<u64>,
    last_frame_received_count: u64,
    last_frame_received_at_ms: Option<u64>,
    last_frame_presented_count: u64,
    last_frame_presented_at_ms: Option<u64>,
    last_packet_count: u64,
    last_packet_at_ms: Option<u64>,
    prev_sample_ms: Option<u64>,
    prev_frames_received: u64,
    prev_frames_decoded: u64,
    prev_frames_presented: u64,
    prev_audio_concealed: u64,
    prev_audio_total: u64,
    audio_window_started_ms: Option<u64>,
    audio_sample_count: u64,
    audio_max_concealed_ratio: f64,
    rtt_baseline_ms: Option<f64>,
    last_keyframe_at_ms: Option<u64>,
    last_action_at_ms: Option<u64>,
    last_action_level: Option<NativeRecoveryLevel>,
    last_action_kind: Option<String>,
    last_action_reason: Option<String>,
    last_action_effect: Option<String>,
    total_recovery_actions: u64,
    active_audio_jitter_min_ms: Option<f64>,
    active_video_jitter_min_ms: Option<f64>,
    pending_display_completion: Option<RuntimeDisplayRecoveryCompletion>,
    pending_audio_completion: Option<RuntimeAudioBufferCompletion>,
    connection_recovery_requested: bool,
    last_snapshot: NativeSupervisionSnapshot,
}

impl Default for NativeStreamCoordinator {
    fn default() -> Self {
        Self::new()
    }
}

impl NativeStreamCoordinator {
    pub fn new() -> Self {
        Self {
            supervision: RuntimeSupervisionState::default(),
            peer_generation: 1,
            video_generation: 1,
            sample_seq: 0,
            last_supervision_at_ms: None,
            connected_at_ms: None,
            first_presented_at_ms: None,
            disconnected_since_ms: None,
            last_frame_received_count: 0,
            last_frame_received_at_ms: None,
            last_frame_presented_count: 0,
            last_frame_presented_at_ms: None,
            last_packet_count: 0,
            last_packet_at_ms: None,
            prev_sample_ms: None,
            prev_frames_received: 0,
            prev_frames_decoded: 0,
            prev_frames_presented: 0,
            prev_audio_concealed: 0,
            prev_audio_total: 0,
            audio_window_started_ms: None,
            audio_sample_count: 0,
            audio_max_concealed_ratio: 0.0,
            rtt_baseline_ms: None,
            last_keyframe_at_ms: None,
            last_action_at_ms: None,
            last_action_level: None,
            last_action_kind: None,
            last_action_reason: None,
            last_action_effect: None,
            total_recovery_actions: 0,
            active_audio_jitter_min_ms: None,
            active_video_jitter_min_ms: None,
            pending_display_completion: None,
            pending_audio_completion: None,
            connection_recovery_requested: false,
            last_snapshot: NativeSupervisionSnapshot::default(),
        }
    }

    pub fn last_snapshot(&self) -> NativeSupervisionSnapshot {
        self.last_snapshot.clone()
    }

    /// 250ms 内部监控采集 + 1Hz（或解码/断链突发时立即）权威监督决策。
    pub fn evaluate(&mut self, input: &CoordinatorTickInput) -> CoordinatorTickOutput {
        let now_ms = input.now_ms;
        let stats = &input.health.stats;
        let conn = input.health.connection_state;

        // 1. 250ms 级实时进度与基线追踪
        if conn == RtcConnectionState::Connected {
            self.connected_at_ms.get_or_insert(now_ms);
            self.disconnected_since_ms = None;
        } else if matches!(
            conn,
            RtcConnectionState::Disconnected | RtcConnectionState::Failed
        ) {
            self.disconnected_since_ms.get_or_insert(now_ms);
        }

        let frames_received = stats
            .video_frames_received
            .max(input.health.frames_delivered_to_decoder);
        let frames_decoded = stats
            .video_frames_decoded
            .max(input.health.frames_delivered_to_decoder);
        let frames_presented =
            input
                .health
                .frames_presented
                .max(input.video_pipeline.as_ref().map_or(0, |v| {
                    v.fg_original_presented_count + v.fg_generated_presented_count
                }));

        if frames_received > self.last_frame_received_count {
            self.last_frame_received_count = frames_received;
            self.last_frame_received_at_ms = Some(now_ms);
        }
        if frames_presented > self.last_frame_presented_count {
            self.last_frame_presented_count = frames_presented;
            self.last_frame_presented_at_ms = Some(now_ms);
            self.first_presented_at_ms.get_or_insert(now_ms);
        }
        if stats.video_packets_received > self.last_packet_count {
            self.last_packet_count = stats.video_packets_received;
            self.last_packet_at_ms = Some(now_ms);
        }

        if let Some(rtt) = stats.current_rtt_ms.filter(|v| v.is_finite() && *v >= 0.0) {
            self.rtt_baseline_ms = Some(match self.rtt_baseline_ms {
                Some(prev) => prev.min(rtt) * 0.8 + rtt * 0.2,
                None => rtt,
            });
        }

        // 2. 判断本轮是否达到 1Hz 监督节拍（或突发硬解失败/传输故障即时触发）
        let due_for_supervision = match self.last_supervision_at_ms {
            None => true,
            Some(prev) => now_ms.saturating_sub(prev) >= NATIVE_SUPERVISION_INTERVAL_MS,
        };
        let acute_trigger = input.pending_decoder_error
            || matches!(
                conn,
                RtcConnectionState::Failed | RtcConnectionState::Disconnected
            );

        if !due_for_supervision && !acute_trigger {
            let mut snapshot = self.last_snapshot.clone();
            snapshot.video_pipeline = input.video_pipeline.clone();
            self.last_snapshot = snapshot.clone();
            return CoordinatorTickOutput {
                evaluated_supervision: false,
                snapshot,
                actions: Vec::new(),
            };
        }

        let dt_ms = self
            .prev_sample_ms
            .map(|p| now_ms.saturating_sub(p))
            .unwrap_or(NATIVE_SUPERVISION_INTERVAL_MS)
            .max(1);
        let dt_sec = dt_ms as f64 / 1_000.0;

        let inbound_fps = if self.prev_sample_ms.is_some() {
            Some(frames_received.saturating_sub(self.prev_frames_received) as f64 / dt_sec)
        } else {
            None
        };
        let decode_fps = if self.prev_sample_ms.is_some() {
            Some(frames_decoded.saturating_sub(self.prev_frames_decoded) as f64 / dt_sec)
        } else {
            None
        };
        let present_fps = if self.prev_sample_ms.is_some() {
            Some(frames_presented.saturating_sub(self.prev_frames_presented) as f64 / dt_sec)
        } else {
            None
        };

        let audio_total_delta = stats
            .audio_total_samples_received
            .saturating_sub(self.prev_audio_total);
        let audio_concealed_delta = stats
            .audio_concealed_samples
            .saturating_sub(self.prev_audio_concealed);
        let concealed_ratio = if audio_total_delta > 0 {
            Some((audio_concealed_delta as f64 / audio_total_delta as f64).clamp(0.0, 1.0))
        } else if stats.audio_total_samples_received > 0 {
            Some(
                (stats.audio_concealed_samples as f64 / stats.audio_total_samples_received as f64)
                    .clamp(0.0, 1.0),
            )
        } else {
            None
        };
        if let Some(ratio) = concealed_ratio {
            self.audio_window_started_ms.get_or_insert(now_ms);
            self.audio_sample_count = self.audio_sample_count.saturating_add(1);
            if ratio > self.audio_max_concealed_ratio {
                self.audio_max_concealed_ratio = ratio;
            }
        }

        self.prev_sample_ms = Some(now_ms);
        self.prev_frames_received = frames_received;
        self.prev_frames_decoded = frames_decoded;
        self.prev_frames_presented = frames_presented;
        self.prev_audio_concealed = stats.audio_concealed_samples;
        self.prev_audio_total = stats.audio_total_samples_received;
        self.last_supervision_at_ms = Some(now_ms);
        self.sample_seq = self.sample_seq.saturating_add(1);

        let connected_elapsed_ms = self
            .connected_at_ms
            .map(|c| now_ms.saturating_sub(c))
            .unwrap_or(0);
        let last_activity_ms = self
            .last_frame_presented_at_ms
            .or(self.last_frame_received_at_ms)
            .or(self.connected_at_ms)
            .unwrap_or(now_ms);
        let inactivity_elapsed_ms = now_ms.saturating_sub(last_activity_ms);

        let video_present_age_ms = self
            .last_frame_presented_at_ms
            .map(|t| now_ms.saturating_sub(t) as f64);
        let packet_age_ms = self
            .last_packet_at_ms
            .map(|t| now_ms.saturating_sub(t) as f64);

        let jitter_buffer_ms = if stats.video_jitter_buffer_emitted_count > 0 {
            Some(
                stats.video_jitter_buffer_delay_ms / stats.video_jitter_buffer_emitted_count as f64,
            )
        } else if stats.video_jitter_buffer_delay_ms > 0.0 {
            Some(stats.video_jitter_buffer_delay_ms)
        } else {
            None
        };

        let counters = RuntimeMediaCounters {
            received: Some(frames_received),
            decoded: Some(frames_decoded),
            presented: Some(frames_presented),
            packets_received: Some(stats.video_packets_received),
            packets_lost: Some(stats.video_packets_lost),
        };

        let display_observation = Some(self.build_display_observation(
            now_ms,
            frames_decoded,
            frames_presented,
            input.video_pipeline.as_ref(),
        ));
        let audio_observation = self.build_audio_observation(now_ms, stats, concealed_ratio);

        let transport_stalled = self
            .disconnected_since_ms
            .is_some_and(|since| now_ms.saturating_sub(since) >= TRANSPORT_RECONNECT_STALL_MS)
            || conn == RtcConnectionState::Failed;

        let sample = RuntimeSupervisionSample {
            now_ms,
            sampled_at_ms: Some(now_ms),
            sample_id: Some(format!("native-{}", self.sample_seq)),
            observation_fresh: true,
            visible: input.visible,
            is_closing: input.is_closing,
            connection_state: connection_state_wire(conn).to_string(),
            control_channel_state: channel_state_wire(input.channels.control).to_string(),
            connected_elapsed_ms,
            inactivity_elapsed_ms,
            frame_interval_ms: input
                .video_pipeline
                .as_ref()
                .and_then(|v| v.source_fps_estimate)
                .filter(|fps| *fps > 1.0)
                .map(|fps| 1_000.0 / fps),
            inbound_bytes_total: Some(stats.video_bytes_received + stats.audio_bytes_received),
            inbound_video_packet_count_total: Some(stats.video_packets_received),
            inbound_video_fps: inbound_fps,
            decode_fps,
            video_present_age_ms,
            packet_age_ms,
            peer_generation: self.peer_generation,
            video_generation: self.video_generation,
            warmup_until_ms: self.connected_at_ms.unwrap_or(0).saturating_add(1_500),
            previous_action_at_ms: self.last_action_at_ms,
            previous_action_kind: self.last_action_kind.clone(),
            previous_action_effect: self.last_action_effect.clone(),
            has_presented_media: self.first_presented_at_ms.is_some(),
            local_counters: Some(counters.clone()),
            renderer_generation: Some(
                input
                    .video_pipeline
                    .as_ref()
                    .map_or(1, |v| u64::from(v.render_epoch.max(1))),
            ),
            renderer_kind: Some("native-video".to_string()),
            renderer_submitted_total: Some(frames_presented),
            renderer_submit_age_ms: video_present_age_ms,
            renderer_present_fps: present_fps,
            renderer_present_coverage_ms: Some(dt_ms),
            eligible_since_ms: self.connected_at_ms.unwrap_or(0),
            short: RuntimeObservationWindow::default(),
            long: RuntimeObservationWindow::default(),
            probe: None,
            rtt_baseline_ms: self.rtt_baseline_ms,
            counters: Some(counters),
            rtt_ms: stats.current_rtt_ms,
            jitter_ms: Some(stats.video_jitter_ms),
            jitter_buffer_ms,
            path_id: stats.selected_candidate_pair_id.clone(),
            quality_level: 0,
            quality_supported: false,
            quality_completion: None,
            request_connection_recovery: transport_stalled,
            connection_recovery_followup: self.connection_recovery_requested,
            connection_recovery_action_completed: false,
            connection_recovery_fact_key: if transport_stalled {
                Some(format!("transport:{}", connection_state_wire(conn)))
            } else {
                None
            },
            display_observation,
            display_recovery_completion: self.pending_display_completion.take(),
            audio_observation,
            audio_buffer_completion: self.pending_audio_completion.take(),
        };

        // 3. 调用唯一的权威监督状态机（xbox-streaming）
        let decision = decide_runtime_supervision(&sample, &mut self.supervision);

        // 4. 将决策翻译为分级 L0–L3 闭环动作
        let actions = self.derive_recovery_actions(now_ms, input, &decision, transport_stalled);

        // 5. 投影六维诊断快照（G6 + G8 + G9 唯一真源）
        let snapshot = self.project_snapshot(input, &decision, &actions, transport_stalled);
        self.last_snapshot = snapshot.clone();

        CoordinatorTickOutput {
            evaluated_supervision: true,
            snapshot,
            actions,
        }
    }

    fn build_display_observation(
        &self,
        now_ms: u64,
        frames_decoded: u64,
        frames_presented: u64,
        pipeline: Option<&NativeVideoDiagnosticsSummary>,
    ) -> RuntimeDisplayObservation {
        let render_epoch = pipeline.map_or(1, |v| u64::from(v.render_epoch.max(1)));
        let surface_revision = pipeline.map_or(1, |v| u64::from(v.surface_revision.max(1)));
        let submit_to_present_p95_ms = pipeline.map(|v| v.present_tail_p95_ms);
        let frame_interval_ms = pipeline
            .and_then(|v| v.source_fps_estimate)
            .filter(|fps| *fps > 1.0)
            .map(|fps| 1_000.0 / fps);
        RuntimeDisplayObservation {
            source: "drawablePresented".to_string(),
            active: true,
            surface_ready: true,
            render_epoch,
            surface_revision,
            sampled_at_ms: now_ms,
            submitted: frames_decoded,
            gpu_completed: frames_presented,
            displayed: frames_presented,
            last_submit_at_ms: self.last_frame_received_at_ms.map(|v| v as f64),
            last_completed_at_ms: self.last_frame_presented_at_ms.map(|v| v as f64),
            last_displayed_at_ms: self.last_frame_presented_at_ms.map(|v| v as f64),
            first_displayed_at_ms: self.first_presented_at_ms.map(|v| v as f64),
            last_frame_id: Some(frames_presented),
            drawable_acquire_age_ms: None,
            inflight_age_ms: None,
            frame_interval_ms,
            submit_to_present_p95_ms,
            submit_to_present_p99_ms: submit_to_present_p95_ms,
        }
    }

    fn build_audio_observation(
        &self,
        now_ms: u64,
        stats: &xbox_native_rtc::RtcStatsSnapshot,
        concealed_ratio: Option<f64>,
    ) -> Option<RuntimeAudioObservation> {
        if stats.audio_packets_received == 0 && stats.audio_total_samples_received == 0 {
            return None;
        }
        let coverage_ms = self
            .audio_window_started_ms
            .map(|start| now_ms.saturating_sub(start))
            .unwrap_or(0);
        Some(RuntimeAudioObservation {
            identity: "native-audio".to_string(),
            generation: self.peer_generation,
            sampled_at_ms: now_ms,
            coverage_ms,
            ready: true,
            progress: stats.audio_packets_received > 0,
            hint_supported: true,
            buffer_ms: Some(stats.audio_jitter_ms.max(0.0)),
            target_ms: self.active_audio_jitter_min_ms,
            minimum_ms: self.active_audio_jitter_min_ms,
            concealed_ratio,
            window: Some(RuntimeAudioRecoveryWindow {
                coverage_ms,
                sample_count: self.audio_sample_count,
                max_sample_gap_ms: NATIVE_SUPERVISION_INTERVAL_MS,
                concealed_ratio,
                max_concealed_ratio: Some(self.audio_max_concealed_ratio),
            }),
        })
    }

    fn derive_recovery_actions(
        &mut self,
        now_ms: u64,
        input: &CoordinatorTickInput,
        decision: &RuntimeSupervisionDecision,
        transport_stalled: bool,
    ) -> Vec<NativeRecoveryAction> {
        if input.is_closing {
            return Vec::new();
        }
        let mut actions = Vec::new();

        // L3：传输断链或持续无供给，由权威监督放行重连
        let l3_needed = (transport_stalled || decision.media_connection_eligible)
            && decision.connection_recovery_allowed
            && !decision.connection_recovery_exhausted;
        if l3_needed && !self.connection_recovery_requested {
            let reason = if transport_stalled {
                format!(
                    "transport-{}",
                    connection_state_wire(input.health.connection_state)
                )
            } else {
                "media-supply-stalled".to_string()
            };
            self.connection_recovery_requested = true;
            self.record_action(now_ms, NativeRecoveryLevel::L3, "triggerReconnect", &reason);
            actions.push(NativeRecoveryAction::TriggerReconnect { reason });
            return actions;
        }

        // L2：显示管线/上屏停滞（权威 display_recovery 或 renderer/display local_stall）
        if let Some(display_action) = decision
            .display_recovery
            .as_ref()
            .and_then(|d| d.action.as_ref())
        {
            self.pending_display_completion = Some(RuntimeDisplayRecoveryCompletion {
                id: display_action.id,
                result: "acknowledged".to_string(),
                completed_at_ms: now_ms,
                render_epoch: display_action.render_epoch,
            });
            self.record_action(
                now_ms,
                NativeRecoveryLevel::L2,
                "rebuildDisplayPipeline",
                &display_action.reason,
            );
            actions.push(NativeRecoveryAction::RebuildDisplayPipeline {
                render_epoch: display_action.render_epoch as u32,
                reason: display_action.reason.clone(),
            });
        } else if let Some(stall) = decision.local_stall.as_ref().filter(|s| {
            s.eligible && matches!(s.domain.as_str(), "renderer" | "display" | "present")
        }) {
            let epoch = input
                .video_pipeline
                .as_ref()
                .map_or(1, |v| v.render_epoch.max(1));
            self.record_action(
                now_ms,
                NativeRecoveryLevel::L2,
                "rebuildDisplayPipeline",
                &stall.reason,
            );
            actions.push(NativeRecoveryAction::RebuildDisplayPipeline {
                render_epoch: epoch,
                reason: stall.reason.clone(),
            });
        }

        // L1：冷却门控 PLI（硬解失败 / decode 恢复资格 / decode local_stall）
        let decode_stall_eligible = decision
            .local_stall
            .as_ref()
            .is_some_and(|s| s.eligible && (s.domain == "decode" || s.action == "requestKeyframe"));
        let need_keyframe = input.pending_decoder_error
            || decision.decode_recovery_eligible
            || decode_stall_eligible
            || input.health.recovery.reference_state
                == ReferenceChainObservation::AwaitingRecoveryIdr;
        if need_keyframe {
            let cooldown_ok = self
                .last_keyframe_at_ms
                .is_none_or(|prev| now_ms.saturating_sub(prev) >= NATIVE_KEYFRAME_COOLDOWN_MS);
            if cooldown_ok {
                let reason = if input.pending_decoder_error {
                    "decoder-error".to_string()
                } else if decode_stall_eligible {
                    decision
                        .local_stall
                        .as_ref()
                        .map(|s| s.reason.clone())
                        .unwrap_or_else(|| "decode-stall".to_string())
                } else {
                    "supervision-decode-recovery".to_string()
                };
                self.last_keyframe_at_ms = Some(now_ms);
                self.record_action(now_ms, NativeRecoveryLevel::L1, "requestKeyframe", &reason);
                actions.push(NativeRecoveryAction::RequestKeyframe { reason });
            }
        }

        // L1：音频抖动缓冲动态调整（完全服从 xbox-streaming AudioBufferState）
        if let Some(audio_action) = decision
            .audio_buffer
            .as_ref()
            .and_then(|a| a.action.as_ref())
        {
            let target_ms = match audio_action.kind.as_str() {
                "apply" => audio_action.target_ms.map(|v| v as f64).or(Some(40.0)),
                "restore" => None,
                _ => self.active_audio_jitter_min_ms,
            };
            if target_ms != self.active_audio_jitter_min_ms {
                self.active_audio_jitter_min_ms = target_ms;
                self.pending_audio_completion = Some(RuntimeAudioBufferCompletion {
                    id: audio_action.id,
                    result: "applied".to_string(),
                    identity: "native-audio".to_string(),
                    generation: self.peer_generation,
                });
                let reason = format!("audio-buffer-{}", audio_action.kind);
                self.record_action(
                    now_ms,
                    NativeRecoveryLevel::L1,
                    "setAudioJitterMinDelayMs",
                    &reason,
                );
                actions.push(NativeRecoveryAction::SetAudioJitterMinDelayMs { target_ms });
            }
        }

        // L1：视频抖动缓冲动态调整（仅在拥塞且高抖动时加保底，恢复稳定后自动撤销）
        let jitter_ms = input.health.stats.video_jitter_ms;
        if matches!(
            decision.network_pressure.as_str(),
            "congested" | "severe" | "high"
        ) && jitter_ms >= CONGESTED_VIDEO_JITTER_THRESHOLD_MS
        {
            let target = Some((jitter_ms * 1.5).clamp(20.0, 80.0).round());
            if target != self.active_video_jitter_min_ms {
                self.active_video_jitter_min_ms = target;
                self.record_action(
                    now_ms,
                    NativeRecoveryLevel::L1,
                    "setVideoJitterMinDelayMs",
                    "network-jitter-floor",
                );
                actions.push(NativeRecoveryAction::SetVideoJitterMinDelayMs { target_ms: target });
            }
        } else if decision.healthy_episode_complete && self.active_video_jitter_min_ms.is_some() {
            self.active_video_jitter_min_ms = None;
            self.record_action(
                now_ms,
                NativeRecoveryLevel::L1,
                "setVideoJitterMinDelayMs",
                "network-jitter-restore",
            );
            actions.push(NativeRecoveryAction::SetVideoJitterMinDelayMs { target_ms: None });
        }

        actions
    }

    fn record_action(&mut self, now_ms: u64, level: NativeRecoveryLevel, kind: &str, reason: &str) {
        self.last_action_at_ms = Some(now_ms);
        self.last_action_level = Some(level);
        self.last_action_kind = Some(kind.to_string());
        self.last_action_reason = Some(reason.to_string());
        self.last_action_effect = Some("dispatched".to_string());
        self.total_recovery_actions = self.total_recovery_actions.saturating_add(1);
    }

    fn project_snapshot(
        &self,
        input: &CoordinatorTickInput,
        decision: &RuntimeSupervisionDecision,
        actions: &[NativeRecoveryAction],
        transport_stalled: bool,
    ) -> NativeSupervisionSnapshot {
        let has_presented = self.first_presented_at_ms.is_some();
        let display_starved = decision
            .display_recovery
            .as_ref()
            .is_some_and(|d| d.active || d.action.is_some())
            || decision.local_stall.as_ref().is_some_and(|s| {
                s.eligible && matches!(s.domain.as_str(), "renderer" | "display" | "present")
            });
        let decode_recovering = input.pending_decoder_error
            || decision.decode_recovery_eligible
            || input.health.recovery.reference_state
                == ReferenceChainObservation::AwaitingRecoveryIdr
            || decision
                .local_stall
                .as_ref()
                .is_some_and(|s| s.eligible && s.domain == "decode");
        let transport_recovering = transport_stalled
            || decision.connection_recovery_active
            || actions
                .iter()
                .any(|a| matches!(a, NativeRecoveryAction::TriggerReconnect { .. }));

        let (
            recovery_owner_state,
            recovery_rfc_fault_domain,
            primary_issue_chain,
            video_health,
            presentation_health,
        ) = if decision.connection_recovery_exhausted {
            (
                "recovery-exhausted",
                "transport",
                "recovery:connectionExhausted",
                "stalled",
                "stalled",
            )
        } else if transport_recovering {
            (
                "transport-recovering",
                "transport",
                "recovery:connectionReconnect",
                "stalled",
                "stalled",
            )
        } else if !has_presented {
            (
                "startup-priming",
                "startup",
                "startup:priming",
                "startupPriming",
                "startupPriming",
            )
        } else if display_starved {
            (
                "supply-starved",
                "display",
                "display:supplyStarved",
                "displaySupplyStarved",
                "displaySupplyStarved",
            )
        } else if decode_recovering {
            (
                "rebuilding-supply",
                "decode",
                "recovery:transportAwaitRecoveryAnchor",
                "waitingKeyframe",
                "degraded",
            )
        } else if matches!(
            decision.network_pressure.as_str(),
            "congested" | "severe" | "high" | "degraded"
        ) {
            (
                "rebuilding-supply",
                "network",
                "network:congested",
                "recovering",
                "healthy",
            )
        } else if decision
            .audio_buffer
            .as_ref()
            .is_some_and(|a| a.phase == "active" || a.action.is_some())
        {
            (
                "stable-serving",
                "audio",
                "audio:bufferCatchup",
                "healthy",
                "healthy",
            )
        } else {
            (
                "stable-serving",
                "healthy",
                "steady:healthy",
                "healthy",
                "healthy",
            )
        };

        NativeSupervisionSnapshot {
            recovery_owner_state: recovery_owner_state.to_string(),
            recovery_rfc_fault_domain: recovery_rfc_fault_domain.to_string(),
            primary_issue_chain: primary_issue_chain.to_string(),
            video_health: video_health.to_string(),
            presentation_health: presentation_health.to_string(),
            network_pressure: decision.network_pressure.clone(),
            stall_threshold_ms: decision.stall_threshold_ms,
            decode_pressure_sustained_ms: decision.decode_pressure_sustained_ms,
            has_inbound_progress: decision.has_inbound_progress,
            display_recovery_active: decision.display_recovery.as_ref().is_some_and(|d| d.active),
            connection_recovery_active: decision.connection_recovery_active || transport_recovering,
            connection_recovery_exhausted: decision.connection_recovery_exhausted,
            active_audio_jitter_min_ms: self.active_audio_jitter_min_ms,
            active_video_jitter_min_ms: self.active_video_jitter_min_ms,
            last_action_level: self.last_action_level,
            last_action_kind: self.last_action_kind.clone(),
            last_action_reason: self.last_action_reason.clone(),
            total_recovery_actions: self.total_recovery_actions,
            inbound_fps_avg: decision.short.inbound_fps_avg,
            decode_fps_avg: decision.short.decode_fps_avg,
            present_fps_avg: decision.short.video_present_fps_avg,
            loss_avg: decision.short.loss_avg,
            rtt_ms_avg: decision.short.rtt_ms_avg,
            jitter_ms_avg: decision.short.jitter_ms_avg,
            video_pipeline: input.video_pipeline.clone(),
        }
    }
}

fn connection_state_wire(state: RtcConnectionState) -> &'static str {
    match state {
        RtcConnectionState::New => "new",
        RtcConnectionState::Connecting => "connecting",
        RtcConnectionState::Connected => "connected",
        RtcConnectionState::Disconnected => "disconnected",
        RtcConnectionState::Failed => "failed",
        RtcConnectionState::Closed => "closed",
    }
}

fn channel_state_wire(state: DataChannelState) -> &'static str {
    match state {
        DataChannelState::Connecting => "connecting",
        DataChannelState::Open => "open",
        DataChannelState::Closing => "closing",
        DataChannelState::Closed => "closed",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use xbox_native_rtc::{AudioPlayoutTelemetry, RecoveryLedgerSummary, RtcStatsSnapshot};

    fn base_channels() -> XboxChannelStateSnapshot {
        XboxChannelStateSnapshot {
            input: DataChannelState::Open,
            control: DataChannelState::Open,
            chat: DataChannelState::Open,
            message: DataChannelState::Open,
            message_handshake_sent: true,
            message_handshake_acked: true,
            control_authorized: true,
            input_bootstrapped: true,
            ..Default::default()
        }
    }

    fn make_health(
        conn: RtcConnectionState,
        received: u64,
        decoded: u64,
        presented: u64,
        packets_received: u64,
        packets_lost: i64,
    ) -> NativeRtcHealthSnapshot {
        NativeRtcHealthSnapshot {
            connection_state: conn,
            frames_delivered_to_decoder: decoded,
            frames_presented: presented,
            last_rtp_timestamp: Some(received as u32 * 1500),
            last_packet_count: 8,
            last_assembly_span_ms: Some(1.2),
            max_inter_frame_gap_ms: 16.7,
            recovery: RecoveryLedgerSummary {
                reference_state: if decoded > 0 {
                    ReferenceChainObservation::Healthy
                } else {
                    ReferenceChainObservation::AwaitingInitialIdr
                },
                clean_anchor_committed: decoded > 0,
                display_stable: presented > 30,
                total_key_frames_observed: if decoded > 0 { 1 } else { 0 },
                ..Default::default()
            },
            stats: RtcStatsSnapshot {
                captured_at_ms: 0.0,
                connection_state: conn,
                video_packets_received: packets_received,
                video_packets_lost: packets_lost,
                video_bytes_received: packets_received * 1200,
                video_frames_received: received,
                video_frames_decoded: decoded,
                video_frames_dropped: 0,
                video_key_frames_decoded: if decoded > 0 { 1 } else { 0 },
                video_pli_count: 0,
                video_nack_count: 0,
                video_jitter_ms: 2.0,
                video_jitter_buffer_delay_ms: 120.0,
                video_jitter_buffer_emitted_count: decoded.max(1),
                audio_packets_received: packets_received / 2,
                audio_packets_lost: 0,
                audio_bytes_received: packets_received * 160,
                audio_jitter_ms: 4.0,
                audio_concealed_samples: 0,
                audio_total_samples_received: packets_received * 480,
                current_rtt_ms: Some(12.0),
                available_incoming_bitrate_bps: Some(15_000_000.0),
                selected_candidate_pair_id: Some("pair-1".to_string()),
                audio_playout: AudioPlayoutTelemetry::default(),
                input_channel_buffered_bytes: 0,
            },
        }
    }

    #[test]
    fn transitions_from_startup_priming_to_steady_healthy_l0() {
        let mut coord = NativeStreamCoordinator::new();
        let priming = coord.evaluate(&CoordinatorTickInput {
            now_ms: 1_000,
            visible: true,
            is_closing: false,
            health: make_health(RtcConnectionState::Connected, 0, 0, 0, 0, 0),
            channels: base_channels(),
            video_pipeline: None,
            pending_decoder_error: false,
        });
        assert!(priming.evaluated_supervision);
        assert_eq!(priming.snapshot.recovery_owner_state, "startup-priming");
        assert_eq!(priming.snapshot.video_health, "startupPriming");
        assert!(priming.actions.is_empty());

        // 250ms 内部采样跳过 1Hz 重决策
        let mid = coord.evaluate(&CoordinatorTickInput {
            now_ms: 1_250,
            visible: true,
            is_closing: false,
            health: make_health(RtcConnectionState::Connected, 15, 15, 15, 120, 0),
            channels: base_channels(),
            video_pipeline: None,
            pending_decoder_error: false,
        });
        assert!(!mid.evaluated_supervision);

        // 下一个 1Hz 节拍进入稳态健康
        let steady = coord.evaluate(&CoordinatorTickInput {
            now_ms: 2_000,
            visible: true,
            is_closing: false,
            health: make_health(RtcConnectionState::Connected, 60, 60, 60, 480, 0),
            channels: base_channels(),
            video_pipeline: None,
            pending_decoder_error: false,
        });
        assert!(steady.evaluated_supervision);
        assert_eq!(steady.snapshot.recovery_owner_state, "stable-serving");
        assert_eq!(steady.snapshot.primary_issue_chain, "steady:healthy");
        assert_eq!(steady.snapshot.video_health, "healthy");
        assert_eq!(steady.snapshot.presentation_health, "healthy");
        assert!(steady.actions.is_empty());
    }

    #[test]
    fn decoder_error_triggers_l1_keyframe_with_cooldown_gate() {
        let mut coord = NativeStreamCoordinator::new();
        // 先进入稳态
        coord.evaluate(&CoordinatorTickInput {
            now_ms: 1_000,
            visible: true,
            is_closing: false,
            health: make_health(RtcConnectionState::Connected, 60, 60, 60, 480, 0),
            channels: base_channels(),
            video_pipeline: None,
            pending_decoder_error: false,
        });

        let first = coord.evaluate(&CoordinatorTickInput {
            now_ms: 2_000,
            visible: true,
            is_closing: false,
            health: make_health(RtcConnectionState::Connected, 90, 85, 85, 720, 5),
            channels: base_channels(),
            video_pipeline: None,
            pending_decoder_error: true,
        });
        assert_eq!(first.snapshot.recovery_rfc_fault_domain, "decode");
        assert_eq!(first.snapshot.video_health, "waitingKeyframe");
        assert!(first
            .actions
            .iter()
            .any(|a| matches!(a, NativeRecoveryAction::RequestKeyframe { .. })));

        // 500ms 后再次报告硬解异常，受 1500ms 冷却门控不重复发 PLI
        let cooled = coord.evaluate(&CoordinatorTickInput {
            now_ms: 2_500,
            visible: true,
            is_closing: false,
            health: make_health(RtcConnectionState::Connected, 95, 85, 85, 760, 6),
            channels: base_channels(),
            video_pipeline: None,
            pending_decoder_error: true,
        });
        assert!(!cooled
            .actions
            .iter()
            .any(|a| matches!(a, NativeRecoveryAction::RequestKeyframe { .. })));

        // 超过冷却期（3_600ms >= 2_000 + 1_500）再次放行 L1 PLI
        let second = coord.evaluate(&CoordinatorTickInput {
            now_ms: 3_600,
            visible: true,
            is_closing: false,
            health: make_health(RtcConnectionState::Connected, 120, 85, 85, 900, 10),
            channels: base_channels(),
            video_pipeline: None,
            pending_decoder_error: true,
        });
        assert!(second
            .actions
            .iter()
            .any(|a| matches!(a, NativeRecoveryAction::RequestKeyframe { .. })));
    }

    #[test]
    fn sustained_display_stall_triggers_l2_rebuild_and_supply_starved_domain() {
        let mut coord = NativeStreamCoordinator::new();
        // 首帧建立
        coord.evaluate(&CoordinatorTickInput {
            now_ms: 1_000,
            visible: true,
            is_closing: false,
            health: make_health(RtcConnectionState::Connected, 60, 60, 60, 480, 0),
            channels: base_channels(),
            video_pipeline: None,
            pending_decoder_error: false,
        });

        // 随后持续收帧并解码，但 presented 卡死在 60 超过停滞窗口
        let mut triggered_l2 = false;
        let mut last_snap = NativeSupervisionSnapshot::default();
        for step in 2..=12u64 {
            let out = coord.evaluate(&CoordinatorTickInput {
                now_ms: step * 1_000,
                visible: true,
                is_closing: false,
                health: make_health(
                    RtcConnectionState::Connected,
                    step * 60,
                    step * 60,
                    60,
                    step * 480,
                    0,
                ),
                channels: base_channels(),
                video_pipeline: None,
                pending_decoder_error: false,
            });
            last_snap = out.snapshot;
            if out
                .actions
                .iter()
                .any(|a| matches!(a, NativeRecoveryAction::RebuildDisplayPipeline { .. }))
            {
                triggered_l2 = true;
                break;
            }
        }
        assert!(triggered_l2, "持续解码但零上屏应触发 L2 显示重建");
        assert_eq!(last_snap.recovery_rfc_fault_domain, "display");
        assert_eq!(last_snap.presentation_health, "displaySupplyStarved");
    }

    #[test]
    fn transport_failure_triggers_l3_reconnect_action() {
        let mut coord = NativeStreamCoordinator::new();
        coord.evaluate(&CoordinatorTickInput {
            now_ms: 1_000,
            visible: true,
            is_closing: false,
            health: make_health(RtcConnectionState::Connected, 60, 60, 60, 480, 0),
            channels: base_channels(),
            video_pipeline: None,
            pending_decoder_error: false,
        });

        let out = coord.evaluate(&CoordinatorTickInput {
            now_ms: 6_000,
            visible: true,
            is_closing: false,
            health: make_health(RtcConnectionState::Failed, 60, 60, 60, 480, 0),
            channels: base_channels(),
            video_pipeline: None,
            pending_decoder_error: false,
        });
        assert_eq!(out.snapshot.recovery_owner_state, "transport-recovering");
        assert_eq!(out.snapshot.recovery_rfc_fault_domain, "transport");
        assert!(out
            .actions
            .iter()
            .any(|a| matches!(a, NativeRecoveryAction::TriggerReconnect { .. })));
    }
}
