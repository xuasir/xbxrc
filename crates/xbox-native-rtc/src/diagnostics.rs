//! 切入点 6：统一单调时钟与六维只读观测（承接旧 `rust` 诊断语义但不干预底层状态机）。

use serde::{Deserialize, Serialize};

use crate::types::{EncodedVideoFrame, RtcConnectionState, RtcStatsSnapshot};

/// 只读参考链健康观测（不再篡改底层接收状态机，仅用于取证与上层会话监督）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ReferenceChainObservation {
    /// 尚未收到首张关键帧。
    #[default]
    AwaitingInitialIdr,
    /// 已建立干净关键帧锚点，持续推进中。
    Healthy,
    /// 出现硬解/连续性异常，等待 libwebrtc 关键帧恢复。
    AwaitingRecoveryIdr,
}

/// 恢复账本摘要（只读记账）。
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RecoveryLedgerSummary {
    pub reference_state: ReferenceChainObservation,
    pub clean_anchor_committed: bool,
    pub display_stable: bool,
    pub total_key_frames_observed: u64,
    pub decoder_error_reports: u64,
    pub last_key_frame_at_ms: Option<f64>,
    pub last_frame_at_ms: Option<f64>,
    pub last_recovery_duration_ms: Option<f64>,
}

/// 六维聚合诊断快照（网络、恢复、media supply、steady supply、帧跨度、音视频对账）。
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcHealthSnapshot {
    pub connection_state: RtcConnectionState,
    pub frames_delivered_to_decoder: u64,
    pub frames_presented: u64,
    pub last_rtp_timestamp: Option<u32>,
    pub last_packet_count: u32,
    pub last_assembly_span_ms: Option<f64>,
    pub max_inter_frame_gap_ms: f64,
    pub recovery: RecoveryLedgerSummary,
    pub stats: RtcStatsSnapshot,
}

/// 只读诊断跟踪器。
pub struct RtcDiagnosticsTracker {
    display_stable_window_ms: f64,
    frames_delivered: u64,
    frames_presented: u64,
    first_continuous_present_ms: Option<f64>,
    last_rtp_timestamp: Option<u32>,
    last_packet_count: u32,
    last_assembly_span_ms: Option<f64>,
    max_inter_frame_gap_ms: f64,
    recovery_started_at_ms: Option<f64>,
    recovery: RecoveryLedgerSummary,
    last_stats: RtcStatsSnapshot,
}

impl RtcDiagnosticsTracker {
    pub fn new(display_stable_window_ms: u32) -> Self {
        Self {
            display_stable_window_ms: f64::from(display_stable_window_ms.max(250)),
            frames_delivered: 0,
            frames_presented: 0,
            first_continuous_present_ms: None,
            last_rtp_timestamp: None,
            last_packet_count: 0,
            last_assembly_span_ms: None,
            max_inter_frame_gap_ms: 0.0,
            recovery_started_at_ms: None,
            recovery: RecoveryLedgerSummary::default(),
            last_stats: RtcStatsSnapshot::default(),
        }
    }

    pub fn record_encoded_frame(&mut self, frame: &EncodedVideoFrame) {
        self.frames_delivered += 1;
        let now = frame.timing.decoder_ingress_ms;
        if let Some(prev) = self.recovery.last_frame_at_ms {
            let gap = (now - prev).max(0.0);
            if gap > self.max_inter_frame_gap_ms {
                self.max_inter_frame_gap_ms = gap;
            }
        }
        self.recovery.last_frame_at_ms = Some(now);
        self.last_rtp_timestamp = Some(frame.rtp_timestamp);
        self.last_packet_count = frame.timing.packet_count;
        self.last_assembly_span_ms = frame.timing.assembly_span_ms();

        if frame.is_keyframe {
            self.recovery.total_key_frames_observed += 1;
            self.recovery.last_key_frame_at_ms = Some(now);
            self.recovery.clean_anchor_committed = true;
            if let Some(started) = self.recovery_started_at_ms.take() {
                self.recovery.last_recovery_duration_ms = Some((now - started).max(0.0));
            }
            self.recovery.reference_state = ReferenceChainObservation::Healthy;
        }
    }

    /// 记录下游 `native_video` 硬件解码异常（触发向 libwebrtc 汇报需要关键帧）。
    pub fn record_decoder_error(&mut self, now_ms: f64) {
        self.recovery.decoder_error_reports += 1;
        self.recovery.reference_state = ReferenceChainObservation::AwaitingRecoveryIdr;
        self.recovery.display_stable = false;
        self.first_continuous_present_ms = None;
        if self.recovery_started_at_ms.is_none() {
            self.recovery_started_at_ms = Some(now_ms);
        }
    }

    /// 记录原帧真实上屏，达到连续稳定窗口后置位 `display_stable`。
    pub fn record_original_frame_presented(&mut self, now_ms: f64) {
        self.frames_presented += 1;
        if self.recovery.reference_state != ReferenceChainObservation::Healthy {
            return;
        }
        let start = *self.first_continuous_present_ms.get_or_insert(now_ms);
        if now_ms - start >= self.display_stable_window_ms {
            self.recovery.display_stable = true;
        }
    }

    pub fn update_stats(&mut self, stats: RtcStatsSnapshot) {
        self.last_stats = stats;
    }

    pub fn snapshot(&self, connection_state: RtcConnectionState) -> NativeRtcHealthSnapshot {
        NativeRtcHealthSnapshot {
            connection_state,
            frames_delivered_to_decoder: self.frames_delivered,
            frames_presented: self.frames_presented,
            last_rtp_timestamp: self.last_rtp_timestamp,
            last_packet_count: self.last_packet_count,
            last_assembly_span_ms: self.last_assembly_span_ms,
            max_inter_frame_gap_ms: self.max_inter_frame_gap_ms,
            recovery: self.recovery.clone(),
            stats: self.last_stats.clone(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::VideoPacketTiming;

    fn sample_frame(id: u64, rtp: u32, key: bool, ingress_ms: f64) -> EncodedVideoFrame {
        EncodedVideoFrame {
            local_frame_id: id,
            rtp_timestamp: rtp,
            ssrc: 42,
            is_keyframe: key,
            encoded_width: 1920,
            encoded_height: 1080,
            qp: 24,
            timing: VideoPacketTiming {
                packet_count: 8,
                first_packet_received_ms: ingress_ms - 1.5,
                last_packet_received_ms: ingress_ms - 0.2,
                decoder_ingress_ms: ingress_ms,
            },
            annex_b_payload: vec![0, 0, 0, 1, 0x65],
        }
    }

    #[test]
    fn tracks_reference_chain_recovery_and_display_stable() {
        let mut tracker = RtcDiagnosticsTracker::new(1000);
        tracker.record_encoded_frame(&sample_frame(1, 9000, true, 100.0));
        assert!(
            tracker
                .snapshot(RtcConnectionState::Connected)
                .recovery
                .clean_anchor_committed
        );
        assert_eq!(
            tracker
                .snapshot(RtcConnectionState::Connected)
                .recovery
                .reference_state,
            ReferenceChainObservation::Healthy
        );

        tracker.record_original_frame_presented(110.0);
        assert!(
            !tracker
                .snapshot(RtcConnectionState::Connected)
                .recovery
                .display_stable
        );
        tracker.record_original_frame_presented(1150.0);
        assert!(
            tracker
                .snapshot(RtcConnectionState::Connected)
                .recovery
                .display_stable
        );

        tracker.record_decoder_error(1200.0);
        assert!(
            !tracker
                .snapshot(RtcConnectionState::Connected)
                .recovery
                .display_stable
        );
        tracker.record_encoded_frame(&sample_frame(2, 18000, true, 1280.0));
        let snap = tracker.snapshot(RtcConnectionState::Connected);
        assert_eq!(snap.recovery.last_recovery_duration_ms, Some(80.0));
        assert_eq!(
            snap.recovery.reference_state,
            ReferenceChainObservation::Healthy
        );
    }
}
