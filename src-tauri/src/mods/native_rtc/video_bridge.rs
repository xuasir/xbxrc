//! `native_rtc` ↔ `native_video` 直连桥接层（需同时启用 `native-rtc` 与 `native-hybrid`）。
//!
//! 职责：
//! 1. 下行：将 `xbox-native-rtc` 透传出的 H.264 编码帧零阻塞转为 4 字节大端 AVCC 并直喂 `native_video::Sessions`；
//! 2. 反压：仅当 `native_video` 活跃会话返回真实硬解失败时，触发切入点 #1 的冷却节流 PLI；
//! 3. 上行回执：监听 `native_video` 的 `PresentReceipt`，严格过滤生成中间帧（`frame_kind != 0`）与未呈现帧，
//!    将真实原帧上屏时间对齐到 `native_rtc` 会话单调时钟域并回灌 28B Xbox 帧反馈元数据。

use std::collections::VecDeque;
use std::sync::{Arc, Weak};

use parking_lot::Mutex;
use xbox_native_rtc::EncodedVideoFrame;

use crate::mods::native_rtc::service::{NativeRtcService, NativeRtcServiceRef};
use crate::mods::native_rtc::types::{
    EncodedVideoSink, NativeRtcRenderedFrameMetadata, NativeRtcReportRenderedFrameParams,
    NativeVideoDiagnosticsSource, NativeVideoDiagnosticsSummary,
};
use crate::mods::native_video::{clock_ms, NativeVideoIngressOutcome, Sessions};

const MAX_TRACKED_FRAME_TIMINGS: usize = 64;

#[derive(Default)]
struct PacketArrivalCache {
    /// `(rtp_timestamp, first_packet_arrival_video_clock_ms)` 有界环缓存。
    entries: VecDeque<(u32, f64)>,
}

impl PacketArrivalCache {
    fn record(&mut self, rtp: u32, first_packet_video_ms: f64) {
        if let Some(existing) = self.entries.iter_mut().find(|(k, _)| *k == rtp) {
            existing.1 = first_packet_video_ms;
            return;
        }
        if self.entries.len() >= MAX_TRACKED_FRAME_TIMINGS {
            self.entries.pop_front();
        }
        self.entries.push_back((rtp, first_packet_video_ms));
    }

    fn take(&mut self, rtp: u32) -> Option<f64> {
        let pos = self.entries.iter().position(|(k, _)| *k == rtp)?;
        self.entries.remove(pos).map(|(_, ts)| ts)
    }
}

struct NativeVideoPipelineSink {
    sessions: Sessions,
    native_rtc: Weak<NativeRtcService>,
    packet_arrivals: Arc<Mutex<PacketArrivalCache>>,
}

impl EncodedVideoSink for NativeVideoPipelineSink {
    fn on_encoded_video_frame(&self, _session_id: &str, frame: EncodedVideoFrame) {
        let avcc = frame.to_length_prefixed_nalus();
        if avcc.is_empty() {
            return;
        }

        let now_video_ms = clock_ms();
        let assembly_span_ms = frame
            .timing
            .assembly_span_ms()
            .unwrap_or(0.0)
            .clamp(0.0, 250.0);
        let first_packet_video_ms = (now_video_ms - assembly_span_ms).max(0.0);
        self.packet_arrivals
            .lock()
            .record(frame.rtp_timestamp, first_packet_video_ms);

        match self.sessions.submit_encoded_frame(
            frame.rtp_timestamp,
            frame.ssrc,
            frame.is_keyframe,
            now_video_ms,
            now_video_ms,
            avcc,
        ) {
            NativeVideoIngressOutcome::Submitted | NativeVideoIngressOutcome::NoActiveSession => {}
            NativeVideoIngressOutcome::DecodeFailed(err) => {
                if let Some(service) = self.native_rtc.upgrade() {
                    let _ = service.report_video_decode_error(&err);
                }
            }
        }
    }
}

/// 将 `NativeRtcService` 与 `native_video::Sessions` 双向直连。
///
/// 使用 `Weak<NativeRtcService>` 避免两者之间形成强引用环。
pub fn attach_native_video_pipeline(native_rtc: &NativeRtcServiceRef, video_sessions: &Sessions) {
    let packet_arrivals = Arc::new(Mutex::new(PacketArrivalCache::default()));

    let sink = Arc::new(NativeVideoPipelineSink {
        sessions: video_sessions.clone(),
        native_rtc: Arc::downgrade(native_rtc),
        packet_arrivals: Arc::clone(&packet_arrivals),
    });
    native_rtc.set_video_sink(sink);

    struct SessionsDiagnosticsSource(Sessions);
    impl NativeVideoDiagnosticsSource for SessionsDiagnosticsSource {
        fn current_diagnostics(&self) -> Option<NativeVideoDiagnosticsSummary> {
            let d = self.0.active_diagnostics()?;
            Some(NativeVideoDiagnosticsSummary {
                render_epoch: d.epochs.session,
                surface_revision: d.epochs.format,
                overlay_visible: d.overlay_visible,
                sr_active_backend: d.sr_active_backend.to_string(),
                source_fps_estimate: d.source_fps_estimate,
                source_gap_count: d.source_gap_count,
                display_refresh_hz: d.display_refresh_hz,
                present_tail_p95_ms: d.present_tail_p95_ms,
                prepare_cost_p95_ms: d.prepare_cost_p95_ms,
                allocated_texture_bytes: d.allocated_texture_bytes,
                texture_budget_bytes: d.texture_budget_bytes,
                fg_enabled: d.fg_enabled,
                fg_mode: d.fg_mode.to_string(),
                fg_work_height: d.fg_work_height,
                fg_degrade_level: d.fg_degrade_level,
                fg_generated_presented_count: d.fg_generated_presented_count,
                fg_original_presented_count: d.fg_original_presented_count,
                fg_generated_failed_count: d.fg_generated_failed_count,
                fg_last_gpu_ms: d.fg_last_gpu_ms,
            })
        }
    }
    native_rtc
        .set_video_diagnostics_source(Arc::new(SessionsDiagnosticsSource(video_sessions.clone())));

    let rtc_weak = Arc::downgrade(native_rtc);
    video_sessions.set_receipt_observer(Some(Arc::new(move |receipt| {
        // 仅真实原帧（frame_kind == 0）且确认完成呈现（presented > 0）才进入 Xbox 28B 反馈。
        if receipt.frame_kind != 0 || receipt.presented <= 0.0 || !receipt.presented.is_finite() {
            return;
        }
        let Some(service) = rtc_weak.upgrade() else {
            return;
        };
        let Some(rtc_now_ms) = service.current_session_elapsed_ms() else {
            return;
        };

        let video_now_ms = clock_ms();
        let clock_offset = video_now_ms - rtc_now_ms;
        let to_rtc_clock = |video_ts: f64| -> f64 {
            if video_ts > 0.0 && video_ts.is_finite() {
                (video_ts - clock_offset).clamp(0.0, rtc_now_ms)
            } else {
                rtc_now_ms
            }
        };

        let first_video_ms = packet_arrivals
            .lock()
            .take(receipt.rtp)
            .unwrap_or(receipt.ingress);
        // Xbox 帧反馈契约要求严格单调：arrival <= submitted(送交解码) <= decoded(解码完成) <= rendered(上屏呈现)。
        let first_arrival = to_rtc_clock(first_video_ms);
        let submitted = to_rtc_clock(if receipt.decode_start > 0.0 {
            receipt.decode_start
        } else {
            receipt.ingress
        })
        .max(first_arrival);
        let decoded = to_rtc_clock(if receipt.decoded > 0.0 {
            receipt.decoded
        } else {
            receipt.decode_start
        })
        .max(submitted);
        let rendered = to_rtc_clock(receipt.presented).max(decoded);

        let _ = service.report_rendered_frame(NativeRtcReportRenderedFrameParams {
            metadata: NativeRtcRenderedFrameMetadata {
                server_data_key: receipt.rtp,
                arrival_time_ms: first_arrival,
                submitted_time_ms: submitted,
                decoded_time_ms: decoded,
                rendered_time_ms: rendered,
            },
        });
    })));
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::Arc;

    use async_trait::async_trait;
    use xbox_native_rtc::{
        DataChannelState, EncodedVideoFrame, MockRtcBackend, RtcEvent, VideoPacketTiming,
        XboxDataChannelKind,
    };

    use crate::error::{AppError, AppResult};
    use crate::mods::config::ConfigProvider;
    use crate::mods::native_rtc::types::{NativeRtcSendInputParams, NativeRtcStartParams};
    use crate::mods::native_video::backend::NativeVideoBackend;
    use crate::mods::native_video::types::{
        CaptureFrame, DisplayClockSnapshot, EncodedAccessUnit, PresentReceipt, ShaderRenderParams,
    };
    use crate::mods::runtime_trace::RuntimeTraceRecorder;
    use crate::mods::streaming::{
        StreamingAnswerPayload, StreamingCancelStartupParams, StreamingCancelStartupResult,
        StreamingCloseSessionParams, StreamingCloseSessionResult, StreamingConfigSnapshot,
        StreamingDecideRecoveryParams, StreamingDecideRecoveryResult, StreamingDisplayOptionsValue,
        StreamingExchangeOfferParams, StreamingExchangeOfferResult,
        StreamingGetSessionProgressParams, StreamingListActiveSessionsParams,
        StreamingListActiveSessionsResult, StreamingPollIceParams, StreamingPollIceResult,
        StreamingProvider, StreamingSessionProgressSnapshot, StreamingStartSessionParams,
        StreamingStartSessionResult, StreamingSubmitIceParams, StreamingSubmitIceResult,
    };

    struct DummyConfigProvider;

    impl ConfigProvider for DummyConfigProvider {
        fn get_force_region_ip(&self) -> String {
            String::new()
        }
        fn get_streaming_config(&self) -> StreamingConfigSnapshot {
            StreamingConfigSnapshot {
                resolution: 720,
                xhome_resolution: 1080,
                preferred_game_language: "en-US".to_string(),
                ipv6: false,
                force_region_ip: String::new(),
                xcloud_region_name: String::new(),
                prevent_resolution_drops: false,
                xhome_bitrate_mode: "Auto".to_string(),
                xhome_bitrate: 20,
                xcloud_bitrate_mode: "Auto".to_string(),
                xcloud_bitrate: 20,
                audio_bitrate_mode: "Auto".to_string(),
                audio_bitrate: 20,
                codec: String::new(),
                polling_rate: 250,
                vibration: true,
                vibration_strength: "realistic".to_string(),
                stream_runtime_mode: "auto".to_string(),
                power_on: false,
                server_url: String::new(),
                server_username: String::new(),
                server_credential: String::new(),
                xhome_turn_fallback: false,
                enable_audio_control: false,
                video_format: String::new(),
                display_options: StreamingDisplayOptionsValue {
                    sharpness: 0,
                    saturation: 100,
                    contrast: 100,
                    brightness: 100,
                    debanding: false,
                },
                super_resolution_experimental: false,
                render_compatibility_mode: false,
            }
        }
        fn get_by_keys(&self, _keys: &[String]) -> Result<serde_json::Value, String> {
            Ok(serde_json::json!({}))
        }
        fn set_by_patch(
            &self,
            _patch: &serde_json::Map<String, serde_json::Value>,
        ) -> Result<serde_json::Value, String> {
            Ok(serde_json::json!({}))
        }
        fn get_groups(&self) -> Result<serde_json::Value, String> {
            Ok(serde_json::json!({}))
        }
    }

    struct DummyStreamingProvider;

    #[async_trait]
    impl StreamingProvider for DummyStreamingProvider {
        async fn start_session(
            &self,
            _params: StreamingStartSessionParams,
        ) -> AppResult<StreamingStartSessionResult> {
            Err(AppError::Internal("unused".to_string()))
        }
        async fn cancel_startup(
            &self,
            _params: StreamingCancelStartupParams,
        ) -> AppResult<StreamingCancelStartupResult> {
            Err(AppError::Internal("unused".to_string()))
        }
        async fn get_session_progress(
            &self,
            _params: StreamingGetSessionProgressParams,
        ) -> AppResult<Option<StreamingSessionProgressSnapshot>> {
            Ok(None)
        }
        async fn close_session(
            &self,
            _params: StreamingCloseSessionParams,
        ) -> AppResult<StreamingCloseSessionResult> {
            Ok(StreamingCloseSessionResult { closed: true })
        }
        async fn send_keepalive(&self, _session_id: String) -> AppResult<bool> {
            Ok(true)
        }
        async fn exchange_offer(
            &self,
            _params: StreamingExchangeOfferParams,
        ) -> AppResult<StreamingExchangeOfferResult> {
            Ok(StreamingExchangeOfferResult {
                answer: StreamingAnswerPayload {
                    sdp: "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n".to_string(),
                    message_type: Some("answer".to_string()),
                },
            })
        }
        async fn submit_ice(
            &self,
            _params: StreamingSubmitIceParams,
        ) -> AppResult<StreamingSubmitIceResult> {
            Ok(StreamingSubmitIceResult { accepted: true })
        }
        async fn poll_ice(
            &self,
            _params: StreamingPollIceParams,
        ) -> AppResult<StreamingPollIceResult> {
            Ok(StreamingPollIceResult {
                candidates: Vec::new(),
                configuration_pending: false,
            })
        }
        async fn list_active_sessions(
            &self,
            _params: StreamingListActiveSessionsParams,
        ) -> AppResult<StreamingListActiveSessionsResult> {
            Ok(StreamingListActiveSessionsResult {
                sessions: Vec::new(),
            })
        }
        async fn decide_recovery(
            &self,
            _params: StreamingDecideRecoveryParams,
        ) -> AppResult<StreamingDecideRecoveryResult> {
            Err(AppError::Internal("unused".to_string()))
        }
        async fn shutdown(&self) {}
    }

    struct FakeVideoBackend {
        received: Mutex<Vec<EncodedAccessUnit>>,
        fail_decode: AtomicBool,
    }

    impl FakeVideoBackend {
        fn new() -> Self {
            Self {
                received: Mutex::new(Vec::new()),
                fail_decode: AtomicBool::new(false),
            }
        }
    }

    impl NativeVideoBackend for FakeVideoBackend {
        fn decode_frame(
            &self,
            au: &EncodedAccessUnit,
            _seed: &PresentReceipt,
        ) -> Result<(), String> {
            self.received.lock().push(au.clone());
            if self.fail_decode.load(Ordering::Relaxed) {
                return Err("mock hardware decode failure".to_owned());
            }
            Ok(())
        }

        fn update_render_params(&self, _params: &ShaderRenderParams) -> Result<(), String> {
            Ok(())
        }

        fn set_overlay_visible(&self, _visible: bool) -> Result<bool, String> {
            Ok(false)
        }

        fn capture_frame(&self) -> Result<CaptureFrame, String> {
            Err("unsupported in test".to_owned())
        }

        fn display_clock_snapshot(&self) -> DisplayClockSnapshot {
            DisplayClockSnapshot::default()
        }

        fn close(&self) {}
    }

    #[tokio::test]
    async fn native_rtc_bridges_h264_to_native_video_feedback_and_pli() {
        let trace = Arc::new(RuntimeTraceRecorder::new_with_config("off", None).unwrap());
        let backend = Arc::new(MockRtcBackend::new());
        let streaming = Arc::new(DummyStreamingProvider);
        let config = Arc::new(DummyConfigProvider);
        let service: NativeRtcServiceRef = Arc::new(NativeRtcService::with_backend(
            Arc::clone(&backend) as Arc<dyn xbox_native_rtc::NativeRtcBackend>,
            streaming,
            config,
            trace,
        ));
        let sessions = Sessions::default();
        attach_native_video_pipeline(&service, &sessions);

        let _started = service
            .start_session(NativeRtcStartParams {
                session_id: "bridge-e2e-1".to_owned(),
                channel: Some("xhome".to_owned()),
                viewport_width: 1920,
                viewport_height: 1080,
                auto_signal: false,
                remote_answer_sdp: None,
                config: None,
            })
            .await
            .expect("start_session");

        // 完成 message 握手并打开 input，验证 28B 帧反馈合并发送。
        backend.emit_event_for_latest(RtcEvent::DataChannelStateChanged {
            channel: XboxDataChannelKind::Control,
            state: DataChannelState::Open,
        });
        backend.emit_event_for_latest(RtcEvent::DataChannelStateChanged {
            channel: XboxDataChannelKind::Input,
            state: DataChannelState::Open,
        });
        backend.emit_event_for_latest(RtcEvent::DataChannelStateChanged {
            channel: XboxDataChannelKind::Message,
            state: DataChannelState::Open,
        });
        backend.emit_event_for_latest(RtcEvent::DataChannelMessage(
            xbox_native_rtc::DataChannelMessage {
                channel: XboxDataChannelKind::Message,
                is_binary: false,
                data: br#"{"type":"HandshakeAck","version":"messageV1"}"#.to_vec(),
            },
        ));

        let annex_b_frame = EncodedVideoFrame {
            local_frame_id: 1,
            rtp_timestamp: 90_000,
            ssrc: 0x1234_5678,
            is_keyframe: true,
            encoded_width: 1920,
            encoded_height: 1080,
            qp: 24,
            timing: VideoPacketTiming {
                packet_count: 4,
                first_packet_received_ms: 100.0,
                last_packet_received_ms: 103.5,
                decoder_ingress_ms: 104.0,
            },
            // 4B start code + IDR NAL (0x65 0x88 0x84)
            annex_b_payload: vec![0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84],
        };

        // 1. native_video 会话尚未打开时收到帧：不崩溃，也不误触发 PLI
        backend.emit_event_for_latest(RtcEvent::EncodedVideoFrame(annex_b_frame.clone()));
        assert_eq!(backend.latest_decoder_error_count(), 0);

        // 2. 安装模拟 native_video 后端，验证 Annex-B → AVCC 转换与字段直传
        let video_backend = Arc::new(FakeVideoBackend::new());
        let backend_trait: Arc<dyn NativeVideoBackend> = video_backend.clone();
        sessions.install_test_backend(7, backend_trait);
        backend.emit_event_for_latest(RtcEvent::EncodedVideoFrame(annex_b_frame.clone()));

        {
            let received = video_backend.received.lock();
            assert_eq!(received.len(), 1);
            assert_eq!(received[0].epoch, 7);
            assert_eq!(received[0].rtp, 90_000);
            assert_eq!(received[0].ssrc, 0x1234_5678);
            assert!(received[0].is_key);
            // 4 字节大端长度前缀 (3) + NAL 负载
            assert_eq!(
                received[0].data,
                vec![0x00, 0x00, 0x00, 0x03, 0x65, 0x88, 0x84]
            );
        }

        // 3. 模拟真实原帧上屏回执 + 生成中间帧回执：只回灌原帧，忽略生成帧
        let now_video = clock_ms();
        sessions.emit_test_receipt(&PresentReceipt {
            rtp: 90_000,
            ssrc: 0x1234_5678,
            frame_kind: 0,
            ingress: now_video - 4.0,
            decode_start: now_video - 3.0,
            decoded: now_video - 2.0,
            submitted: now_video - 1.0,
            presented: now_video,
            ..Default::default()
        });
        sessions.emit_test_receipt(&PresentReceipt {
            rtp: 91_500,
            ssrc: 0x1234_5678,
            frame_kind: 1, // 生成中间帧必须被过滤
            ingress: now_video - 2.0,
            decoded: now_video - 1.0,
            submitted: now_video - 0.5,
            presented: now_video,
            ..Default::default()
        });

        let before_count = backend.latest_sent_messages().len();
        let mut base_gamepad = vec![0u8; 38];
        base_gamepad[..2].copy_from_slice(&2u16.to_le_bytes());
        base_gamepad[14] = 1;
        let sent = service
            .send_input_packet(NativeRtcSendInputParams {
                payload: base_gamepad.clone(),
            })
            .expect("send_input_packet");
        assert!(sent);

        let sent_msgs = backend.latest_sent_messages();
        assert_eq!(sent_msgs.len(), before_count + 1);
        let (_, is_binary, merged_payload) = sent_msgs.last().unwrap();
        assert!(*is_binary);
        // 精确附带 1 条 28B 原帧反馈（+1B count + 28B metadata），确认生成中间帧已被过滤
        assert_eq!(merged_payload.len(), base_gamepad.len() + 1 + 28);

        // 4. 模拟硬解失败：自动触发切入点 #1 的解码异常反压（PLI）
        video_backend.fail_decode.store(true, Ordering::Relaxed);
        backend.emit_event_for_latest(RtcEvent::EncodedVideoFrame(annex_b_frame));
        assert_eq!(backend.latest_decoder_error_count(), 1);

        service.shutdown().await;
    }
}
