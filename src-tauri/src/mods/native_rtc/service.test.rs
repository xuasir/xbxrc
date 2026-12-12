use std::sync::Arc;

use async_trait::async_trait;
use parking_lot::Mutex;
use serde_json::{json, Map, Value};
use tokio::sync::watch;
use xbox_native_rtc::{
    DataChannelMessage, DataChannelState, EncodedVideoFrame, MockRtcBackend, RtcConnectionState,
    RtcEvent, VideoPacketTiming, XboxDataChannelKind,
};

use crate::error::{AppError, AppResult};
use crate::mods::config::{ConfigProvider, ConfigSnapshot};
use crate::mods::native_rtc::service::NativeRtcService;
use crate::mods::native_rtc::types::*;
use crate::mods::runtime_trace::RuntimeTraceRecorder;
use crate::mods::streaming::{
    StreamingAnswerPayload, StreamingCancelStartupParams, StreamingCancelStartupResult,
    StreamingCloseSessionParams, StreamingCloseSessionResult, StreamingConfigSnapshot,
    StreamingDecideRecoveryParams, StreamingDecideRecoveryResult, StreamingDisplayOptionsValue,
    StreamingExchangeOfferParams, StreamingExchangeOfferResult, StreamingGetSessionProgressParams,
    StreamingListActiveSessionsParams, StreamingListActiveSessionsResult, StreamingPollIceParams,
    StreamingPollIceResult, StreamingProvider, StreamingSessionProgressSnapshot,
    StreamingStartSessionParams, StreamingStartSessionResult, StreamingSubmitIceParams,
    StreamingSubmitIceResult, StreamingTurnServerConfig,
};

struct FakeConfigProvider {
    streaming: Mutex<StreamingConfigSnapshot>,
    tx: watch::Sender<ConfigSnapshot>,
}

impl FakeConfigProvider {
    fn new(streaming: StreamingConfigSnapshot) -> Self {
        let mut initial = Map::new();
        initial.insert(
            "prevent_resolution_drops".to_string(),
            Value::Bool(streaming.prevent_resolution_drops),
        );
        let (tx, _) = watch::channel(ConfigSnapshot {
            revision: 0,
            values: initial,
        });
        Self {
            streaming: Mutex::new(streaming),
            tx,
        }
    }

    fn default_test() -> Self {
        Self::new(StreamingConfigSnapshot {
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
        })
    }

    fn publish_prevent_drops(&self, enabled: bool) {
        self.streaming.lock().prevent_resolution_drops = enabled;
        let mut next = self.tx.borrow().clone();
        next.revision += 1;
        next.values
            .insert("prevent_resolution_drops".to_string(), Value::Bool(enabled));
        let _ = self.tx.send(next);
    }
}

impl ConfigProvider for FakeConfigProvider {
    fn get_force_region_ip(&self) -> String {
        String::new()
    }
    fn get_streaming_config(&self) -> StreamingConfigSnapshot {
        self.streaming.lock().clone()
    }
    fn get_by_keys(&self, _keys: &[String]) -> Result<Value, String> {
        Ok(Value::Object(self.tx.borrow().values.clone()))
    }
    fn set_by_patch(&self, _patch: &Map<String, Value>) -> Result<Value, String> {
        Ok(Value::Object(Map::new()))
    }
    fn get_groups(&self) -> Result<Value, String> {
        Ok(json!({}))
    }
    fn subscribe_changes(&self) -> Option<watch::Receiver<ConfigSnapshot>> {
        Some(self.tx.subscribe())
    }
}

struct FakeStreamingProvider {
    offered_sdps: Mutex<Vec<String>>,
    offered_restarts: Mutex<Vec<bool>>,
    fallback_turn: Mutex<Option<StreamingTurnServerConfig>>,
}

impl FakeStreamingProvider {
    fn new() -> Self {
        Self {
            offered_sdps: Mutex::new(Vec::new()),
            offered_restarts: Mutex::new(Vec::new()),
            fallback_turn: Mutex::new(None),
        }
    }
}

#[async_trait]
impl StreamingProvider for FakeStreamingProvider {
    async fn start_session(
        &self,
        _params: StreamingStartSessionParams,
    ) -> AppResult<StreamingStartSessionResult> {
        Err(AppError::Internal("unused in test".to_string()))
    }
    async fn cancel_startup(
        &self,
        _params: StreamingCancelStartupParams,
    ) -> AppResult<StreamingCancelStartupResult> {
        Err(AppError::Internal("unused in test".to_string()))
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
        params: StreamingExchangeOfferParams,
    ) -> AppResult<StreamingExchangeOfferResult> {
        self.offered_sdps.lock().push(params.sdp);
        self.offered_restarts.lock().push(params.restart);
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
    async fn poll_ice(&self, _params: StreamingPollIceParams) -> AppResult<StreamingPollIceResult> {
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
        Err(AppError::Internal("unused in test".to_string()))
    }
    async fn resolve_turn_server(&self, _target_type: &str) -> Option<StreamingTurnServerConfig> {
        self.fallback_turn.lock().clone()
    }
    async fn shutdown(&self) {}
}

struct RecordingVideoSink {
    frames: Mutex<Vec<(String, EncodedVideoFrame)>>,
}

impl RecordingVideoSink {
    fn new() -> Self {
        Self {
            frames: Mutex::new(Vec::new()),
        }
    }
}

impl EncodedVideoSink for RecordingVideoSink {
    fn on_encoded_video_frame(&self, session_id: &str, frame: EncodedVideoFrame) {
        self.frames.lock().push((session_id.to_string(), frame));
    }
}

struct RecordingInputSink {
    payloads: Mutex<Vec<(String, Vec<u8>)>>,
}

impl RecordingInputSink {
    fn new() -> Self {
        Self {
            payloads: Mutex::new(Vec::new()),
        }
    }
}

impl InputBinarySink for RecordingInputSink {
    fn on_input_binary(&self, session_id: &str, payload: &[u8]) {
        self.payloads
            .lock()
            .push((session_id.to_string(), payload.to_vec()));
    }
}

#[tokio::test]
async fn native_rtc_service_wires_signaling_video_sink_channels_and_controls() {
    let backend = Arc::new(MockRtcBackend::new());
    let streaming = Arc::new(FakeStreamingProvider::new());
    let config = Arc::new(FakeConfigProvider::default_test());
    let trace =
        Arc::new(RuntimeTraceRecorder::new_with_config("off", None).expect("init off trace"));
    let service = Arc::new(NativeRtcService::with_backend(
        backend.clone(),
        streaming.clone(),
        config.clone(),
        trace,
    ));
    let sink = Arc::new(RecordingVideoSink::new());
    service.set_video_sink(sink.clone());
    let input_sink = Arc::new(RecordingInputSink::new());
    service.set_input_binary_sink(input_sink.clone());

    let caps = service.capabilities();
    assert_eq!(caps.backend_name, "mock");
    assert!(caps.controls_default_conservative);

    let start = service
        .start_session(NativeRtcStartParams {
            session_id: "host-session-1".to_string(),
            channel: Some("xhome".to_string()),
            viewport_width: 1920,
            viewport_height: 1080,
            auto_signal: true,
            remote_answer_sdp: None,
            config: None,
        })
        .await
        .expect("start_session 应成功");
    assert!(start.remote_answer_applied);
    assert!(start.local_offer_sdp.contains("H264/90000"));
    assert_eq!(streaming.offered_sdps.lock().len(), 1);

    // 1. 模拟底层连接建立与 4 通道打开 + HandshakeAck，验证自动握手与 28B 反馈合批
    backend.emit_event_for_latest(RtcEvent::ConnectionStateChanged(
        RtcConnectionState::Connected,
    ));
    for ch in XboxDataChannelKind::ALL {
        backend.emit_event_for_latest(RtcEvent::DataChannelStateChanged {
            channel: ch,
            state: DataChannelState::Open,
        });
    }
    let opened = backend.latest_sent_messages();
    assert_eq!(opened.len(), 1);
    assert_eq!(opened[0].0, XboxDataChannelKind::Message);
    assert!(String::from_utf8_lossy(&opened[0].2).contains("Handshake"));
    let mut early_input = vec![0u8; 38];
    early_input[..2].copy_from_slice(&2u16.to_le_bytes());
    early_input[14] = 1;
    assert!(!service
        .send_input_packet(NativeRtcSendInputParams {
            payload: early_input
        })
        .unwrap());
    assert_eq!(backend.latest_sent_messages().len(), 1);
    backend.emit_event_for_latest(RtcEvent::DataChannelMessage(DataChannelMessage {
        channel: XboxDataChannelKind::Message,
        is_binary: false,
        data: br#"{"type":"HandshakeAck","version":"messageV1"}"#.to_vec(),
    }));
    backend.emit_event_for_latest(RtcEvent::DataChannelMessage(DataChannelMessage {
        channel: XboxDataChannelKind::Message,
        is_binary: false,
        data: br#"{"type":"Message","target":"/streaming/properties/titleinfo","content":"{\"titleid\":\"1b849b2f\"}"}"#.to_vec(),
    }));
    backend.emit_event_for_latest(RtcEvent::DataChannelMessage(DataChannelMessage {
        channel: XboxDataChannelKind::Input,
        is_binary: true,
        data: vec![0x80, 0x00, 0x01, 0x02],
    }));
    assert_eq!(input_sink.payloads.lock().len(), 1);
    assert_eq!(
        service.snapshot().current_title_id.as_deref(),
        Some("1b849b2f")
    );

    service
        .report_rendered_frame(NativeRtcReportRenderedFrameParams {
            metadata: NativeRtcRenderedFrameMetadata {
                server_data_key: 0x0001_5F90,
                arrival_time_ms: 1.0,
                submitted_time_ms: 2.0,
                decoded_time_ms: 3.0,
                rendered_time_ms: 4.0,
            },
        })
        .expect("report_rendered_frame 应成功");

    let mut base_gamepad = vec![0u8; 38];
    base_gamepad[..2].copy_from_slice(&2u16.to_le_bytes());
    base_gamepad[14] = 1;
    assert!(service
        .send_input_packet(NativeRtcSendInputParams {
            payload: base_gamepad,
        })
        .expect("send_input_packet 应成功"));

    let active = service.require_active().unwrap();
    assert_eq!(
        active
            .input_packets_attempted
            .load(std::sync::atomic::Ordering::Relaxed),
        2
    );
    assert_eq!(
        active
            .input_packets_refused
            .load(std::sync::atomic::Ordering::Relaxed),
        1
    );
    assert_eq!(
        active
            .input_packets_sent
            .load(std::sync::atomic::Ordering::Relaxed),
        1
    );
    assert_eq!(
        active
            .input_packets_failed
            .load(std::sync::atomic::Ordering::Relaxed),
        0
    );
    let sent = backend.latest_sent_messages();
    let registered: Vec<Value> = sent
        .iter()
        .filter(|(channel, _, _)| *channel == XboxDataChannelKind::Control)
        .filter_map(|(_, _, payload)| serde_json::from_slice::<Value>(payload).ok())
        .filter(|payload| payload["message"] == "gamepadChanged")
        .collect();
    assert_eq!(registered.len(), 1);
    assert_eq!(registered[0]["wasAdded"], false);
    // 2. 模拟底层透传一帧 H.264 关键帧，验证 EncodedVideoSink 零拷贝转发与诊断更新
    let keyframe = EncodedVideoFrame {
        local_frame_id: 1,
        rtp_timestamp: 90_000,
        ssrc: 42,
        is_keyframe: true,
        encoded_width: 1920,
        encoded_height: 1080,
        qp: 24,
        timing: VideoPacketTiming {
            packet_count: 3,
            first_packet_received_ms: 10.0,
            last_packet_received_ms: 11.5,
            decoder_ingress_ms: 12.0,
        },
        annex_b_payload: vec![0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84],
    };
    backend.emit_event_for_latest(RtcEvent::EncodedVideoFrame(keyframe));
    assert_eq!(sink.frames.lock().len(), 1);
    assert_eq!(sink.frames.lock()[0].0, "host-session-1");
    assert!(sink.frames.lock()[0].1.is_keyframe);

    // 3. 热更新切入点（#2 / #5）
    let updated = service
        .update_controls(NativeRtcUpdateControlsParams {
            video_jitter_min_delay_ms: Some(Some(12.0)),
            audio_jitter_min_delay_ms: Some(None),
            microphone_enabled: Some(true),
            audio_muted: Some(false),
            audio_volume: Some(0.8),
        })
        .expect("update_controls 应成功");
    let cfg = updated.active_config.expect("应返回活跃配置");
    assert_eq!(cfg.jitter_and_trials.video_jitter_min_delay_ms, Some(12.0));
    assert_eq!(cfg.jitter_and_trials.audio_jitter_min_delay_ms, None);
    assert!(cfg.audio.microphone_enabled);
    assert!((cfg.audio.volume - 0.8).abs() < 1e-6);
    assert_eq!(updated.video_frames_forwarded, 1);
    assert!(
        updated
            .health
            .expect("应返回健康快照")
            .recovery
            .clean_anchor_committed
    );

    // 4. 关键帧请求 + 视口更新 + gamepadChanged / text / transaction + 幂等关闭
    assert!(service
        .update_viewport(NativeRtcUpdateViewportParams {
            width: 2560,
            height: 1440,
        })
        .expect("update_viewport 应成功"));
    assert!(service
        .request_keyframe(NativeRtcRequestKeyframeParams {
            reason: Some("test".to_string()),
        })
        .expect("request_keyframe 应成功"));
    assert!(service
        .send_gamepad_changed(false)
        .expect("send_gamepad_changed 应成功"));
    assert!(service
        .send_text(NativeRtcSendTextParams {
            id: "tx-1".to_string(),
            text: "xbox".to_string(),
        })
        .expect("send_text 应成功"));
    assert!(service
        .send_transaction(NativeRtcSendTransactionParams {
            id: "tx-2".to_string(),
            data: json!({ "Ok": true }),
        })
        .expect("send_transaction 应成功"));

    let closed = service
        .close_session(NativeRtcCloseParams { session_id: None })
        .expect("close_session 应成功");
    assert!(closed.closed);
    let closed_again = service
        .close_session(NativeRtcCloseParams { session_id: None })
        .expect("二次关闭应幂等");
    assert!(!closed_again.closed);
}

#[tokio::test]
async fn native_rtc_maps_user_config_dynamic_turn_and_watches_prevent_drops() {
    let backend = Arc::new(MockRtcBackend::new());
    let streaming = Arc::new(FakeStreamingProvider::new());
    *streaming.fallback_turn.lock() = Some(StreamingTurnServerConfig {
        url: "turn:fallback.xbox.example:3478".to_string(),
        username: "u-turn".to_string(),
        credential: "p-turn".to_string(),
    });

    let config = Arc::new(FakeConfigProvider::default_test());
    {
        let mut sc = config.streaming.lock();
        sc.xhome_bitrate_mode = "Custom".to_string();
        sc.xhome_bitrate = 25;
        sc.codec = "video/H264-64".to_string();
        sc.xhome_turn_fallback = true;
        sc.prevent_resolution_drops = false;
    }

    let trace =
        Arc::new(RuntimeTraceRecorder::new_with_config("off", None).expect("init off trace"));
    let service = Arc::new(NativeRtcService::with_backend(
        backend,
        streaming,
        config.clone(),
        trace,
    ));
    service.spawn_config_watcher();

    service
        .start_session(NativeRtcStartParams {
            session_id: "cfg-session".to_string(),
            channel: Some("xhome".to_string()),
            viewport_width: 2560,
            viewport_height: 1440,
            auto_signal: false,
            remote_answer_sdp: None,
            config: None,
        })
        .await
        .expect("start_session");

    let active_cfg = service
        .snapshot()
        .active_config
        .expect("active config present");
    assert_eq!(
        active_cfg.sdp_and_feedback.max_video_bitrate_kbps,
        Some(25_000)
    );
    assert_eq!(
        active_cfg.sdp_and_feedback.preferred_h264_profiles,
        vec!["6400", "4d00", "42e0"]
    );
    assert!(!active_cfg.sdp_and_feedback.prevent_resolution_drops);
    assert!(active_cfg
        .ice_servers
        .iter()
        .any(|s| s.urls.iter().any(|u| u.contains("fallback.xbox.example"))));

    // 模拟设置页通过 ConfigBus 热切 prevent_resolution_drops
    config.publish_prevent_drops(true);
    tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    assert!(
        service
            .snapshot()
            .active_config
            .expect("active config")
            .sdp_and_feedback
            .prevent_resolution_drops
    );

    service.shutdown().await;
}

#[test]
fn native_rtc_host_event_serializes_struct_variant_fields_in_camel_case() {
    let conn = serde_json::to_value(NativeRtcHostEvent::ConnectionStateChanged {
        session_id: "sess-1".to_string(),
        state: RtcConnectionState::Connected,
    })
    .expect("serialize connectionStateChanged");
    assert_eq!(conn["kind"], "connectionStateChanged");
    assert_eq!(conn["sessionId"], "sess-1");
    assert!(conn.get("session_id").is_none());
    assert_eq!(conn["state"], "connected");

    let health = serde_json::to_value(NativeRtcHostEvent::HealthSnapshot {
        session_id: "sess-1".to_string(),
        health: xbox_native_rtc::NativeRtcHealthSnapshot::default(),
        channels: xbox_native_rtc::XboxChannelStateSnapshot::default(),
        video_frames_forwarded: 42,
        supervision: None,
    })
    .expect("serialize healthSnapshot");
    assert_eq!(health["kind"], "healthSnapshot");
    assert_eq!(health["sessionId"], "sess-1");
    assert_eq!(health["videoFramesForwarded"], 42);
    assert!(health.get("session_id").is_none());
    assert!(health.get("video_frames_forwarded").is_none());

    let title = serde_json::to_value(NativeRtcHostEvent::TitleInfoChanged {
        session_id: "sess-1".to_string(),
        title_id_hex: "7952987a".to_string(),
        title_id: Some(0x7952_987a),
    })
    .expect("serialize titleInfoChanged");
    assert_eq!(title["kind"], "titleInfoChanged");
    assert_eq!(title["sessionId"], "sess-1");
    assert_eq!(title["titleIdHex"], "7952987a");
    assert_eq!(title["titleId"], 0x7952_987a_u64);
    assert!(title.get("title_id_hex").is_none());
}

#[tokio::test]
async fn report_rendered_frame_advances_frames_presented_and_display_stable() {
    let backend = Arc::new(MockRtcBackend::new());
    let streaming = Arc::new(FakeStreamingProvider::new());
    let config = Arc::new(FakeConfigProvider::default_test());
    let trace =
        Arc::new(RuntimeTraceRecorder::new_with_config("off", None).expect("init off trace"));
    let service = NativeRtcService::with_backend(
        Arc::clone(&backend) as Arc<dyn xbox_native_rtc::NativeRtcBackend>,
        streaming,
        config,
        trace,
    );

    let mut cfg = xbox_native_rtc::RtcSessionConfig::default();
    cfg.diagnostics.display_stable_window_ms = 500;
    service
        .start_session(NativeRtcStartParams {
            session_id: "display-stable-session".to_string(),
            channel: Some("xhome".to_string()),
            viewport_width: 1920,
            viewport_height: 1080,
            auto_signal: false,
            remote_answer_sdp: None,
            config: Some(cfg),
        })
        .await
        .expect("start_session");

    // 先送入一帧关键帧建立 clean anchor（reference_state = Healthy）
    backend.emit_event_for_latest(RtcEvent::EncodedVideoFrame(EncodedVideoFrame {
        local_frame_id: 1,
        rtp_timestamp: 90_000,
        ssrc: 1,
        is_keyframe: true,
        encoded_width: 1920,
        encoded_height: 1080,
        qp: 20,
        timing: VideoPacketTiming {
            packet_count: 1,
            first_packet_received_ms: 10.0,
            last_packet_received_ms: 11.0,
            decoder_ingress_ms: 12.0,
        },
        annex_b_payload: vec![0, 0, 0, 1, 0x65],
    }));

    service
        .report_rendered_frame(NativeRtcReportRenderedFrameParams {
            metadata: NativeRtcRenderedFrameMetadata {
                server_data_key: 90_000,
                arrival_time_ms: 10.0,
                submitted_time_ms: 12.0,
                decoded_time_ms: 15.0,
                rendered_time_ms: 100.0,
            },
        })
        .expect("first rendered frame");
    let snap1 = service.snapshot().health.expect("health snapshot");
    assert_eq!(snap1.frames_presented, 1);
    assert!(snap1.recovery.clean_anchor_committed);
    assert!(!snap1.recovery.display_stable);

    service
        .report_rendered_frame(NativeRtcReportRenderedFrameParams {
            metadata: NativeRtcRenderedFrameMetadata {
                server_data_key: 93_000,
                arrival_time_ms: 600.0,
                submitted_time_ms: 602.0,
                decoded_time_ms: 605.0,
                rendered_time_ms: 650.0,
            },
        })
        .expect("second rendered frame across stable window");
    let snap2 = service.snapshot().health.expect("health snapshot");
    assert_eq!(snap2.frames_presented, 2);
    assert!(snap2.recovery.display_stable);

    service.shutdown().await;
}

#[test]
fn native_layered_trace_records_stay_within_4096_byte_budget() {
    use crate::mods::native_rtc::service::{
        build_native_dynamic_health_payload, build_native_static_meta_payload,
        NATIVE_TRACE_MAX_ROW_BYTES,
    };
    use crate::mods::runtime_trace::policy::{
        default_trace_metadata, should_record_trace_event, RuntimeTraceProfile, TraceDimensionSet,
    };
    use xbox_native_rtc::{
        AudioPlayoutTelemetry, NativeRtcHealthSnapshot, RecoveryLedgerSummary, RtcSessionConfig,
        RtcStatsSnapshot,
    };

    let config = RtcSessionConfig::default();
    let static_payload = build_native_static_meta_payload("libwebrtc", true, 2560, 1440, &config);

    let health = NativeRtcHealthSnapshot {
        connection_state: RtcConnectionState::Connected,
        frames_delivered_to_decoder: 108_000,
        frames_presented: 107_950,
        last_rtp_timestamp: Some(9_000_000),
        last_packet_count: 42,
        last_assembly_span_ms: Some(1.4),
        max_inter_frame_gap_ms: 18.2,
        stats: RtcStatsSnapshot {
            video_frames_received: 108_000,
            video_frames_decoded: 107_980,
            video_frames_dropped: 20,
            video_key_frames_decoded: 30,
            video_pli_count: 5,
            video_nack_count: 140,
            video_bytes_received: 2_500_000_000,
            audio_bytes_received: 120_000_000,
            video_packets_lost: 18,
            video_jitter_ms: 3.45,
            current_rtt_ms: Some(24.5),
            available_incoming_bitrate_bps: Some(15_000_000.0),
            audio_playout: AudioPlayoutTelemetry {
                playout_active: true,
                recording_initialized: true,
                recording_active: true,
                local_audio_track_bound: true,
                muted: false,
                volume: 0.85,
                playout_delay_ms: 18,
            },
            ..RtcStatsSnapshot::default()
        },
        recovery: RecoveryLedgerSummary {
            clean_anchor_committed: true,
            display_stable: true,
            total_key_frames_observed: 30,
            decoder_error_reports: 2,
            ..RecoveryLedgerSummary::default()
        },
    };
    let sup = NativeSupervisionSnapshot {
        recovery_owner_state: "degraded-serving".to_string(),
        recovery_rfc_fault_domain: "displaySupply".to_string(),
        primary_issue_chain: "display:supplyStarved".to_string(),
        video_health: "displaySupplyStarved".to_string(),
        presentation_health: "degraded".to_string(),
        network_pressure: "elevated".to_string(),
        stall_threshold_ms: 1200,
        decode_pressure_sustained_ms: 400,
        has_inbound_progress: true,
        display_recovery_active: true,
        connection_recovery_active: false,
        connection_recovery_exhausted: false,
        active_audio_jitter_min_ms: Some(40.0),
        active_video_jitter_min_ms: Some(60.0),
        last_action_level: Some(NativeRecoveryLevel::L2),
        last_action_kind: Some("rebuildDisplayPipeline".to_string()),
        last_action_reason: Some("present-tail-stalled".to_string()),
        total_recovery_actions: 2,
        inbound_fps_avg: Some(59.9),
        decode_fps_avg: Some(59.5),
        present_fps_avg: Some(58.8),
        loss_avg: Some(0.0042),
        rtt_ms_avg: Some(24.5),
        jitter_ms_avg: Some(3.45),
        video_pipeline: Some(NativeVideoDiagnosticsSummary {
            render_epoch: 3,
            surface_revision: 5,
            overlay_visible: true,
            sr_active_backend: "metalfx".to_string(),
            source_fps_estimate: Some(60.0),
            source_gap_count: 3,
            display_refresh_hz: 120,
            present_tail_p95_ms: 8.2,
            prepare_cost_p95_ms: 1.7,
            allocated_texture_bytes: 33_554_432,
            texture_budget_bytes: 134_217_728,
            fg_enabled: true,
            fg_mode: "balanced".to_string(),
            fg_work_height: 720,
            fg_degrade_level: 0,
            fg_generated_presented_count: 50_000,
            fg_original_presented_count: 100_000,
            fg_generated_failed_count: 0,
            fg_last_gpu_ms: 2.1,
        }),
    };
    let dynamic_payload = build_native_dynamic_health_payload(&health, &sup, 107_980, 450_000, 0);

    // 验证静/动态严格分层：静态配置字段不得混入 1Hz 动态快照
    assert_eq!(static_payload["layer"], "static");
    assert_eq!(dynamic_payload["layer"], "dynamic");
    assert!(dynamic_payload.get("decoderAckMode").is_none());
    assert!(dynamic_payload.get("iceServerCount").is_none());

    let dims = TraceDimensionSet::default_for_profile(RuntimeTraceProfile::Production);
    for (category, event, payload) in [
        ("event", "localOfferReady", static_payload),
        ("state", "healthSnapshot", dynamic_payload),
        (
            "decision",
            "supervisionAction",
            json!({
                "engine": "native",
                "layer": "dynamic",
                "level": "L2",
                "action": "rebuildDisplayPipeline",
                "renderEpoch": 3,
                "reason": "present-tail-stalled",
                "pliTriggered": true,
            }),
        ),
    ] {
        let meta = default_trace_metadata(category, "native-rtc", event, &payload);
        assert!(
            should_record_trace_event(
                RuntimeTraceProfile::Production,
                dims,
                meta,
                "native-rtc",
                event,
                10_000.0
            ),
            "production trace profile must retain native-rtc:{event}"
        );
        let row = json!({
            "schemaVersion": 3,
            "seq": 999_999,
            "traceRunId": "1794116093651-10000",
            "tsMs": 1794116093651_u64,
            "traceProfile": "production",
            "dimension": meta.dimension.as_str(),
            "importance": meta.importance.as_str(),
            "category": category,
            "domain": "native-rtc",
            "event": event,
            "sessionId": "12345678-1234-1234-1234-123456789012",
            "payload": payload,
        });
        let encoded = format!("{}\n", serde_json::to_string(&row).expect("serialize row"));
        assert!(
            encoded.len() <= NATIVE_TRACE_MAX_ROW_BYTES,
            "native-rtc:{event} row length {} exceeded {}B budget",
            encoded.len(),
            NATIVE_TRACE_MAX_ROW_BYTES
        );
    }
}

#[cfg(feature = "native-rtc-libwebrtc")]
#[test]
fn libwebrtc_feature_wires_real_libwebrtc_backend() {
    let streaming = Arc::new(FakeStreamingProvider::new());
    let config = Arc::new(FakeConfigProvider::default_test());
    let trace =
        Arc::new(RuntimeTraceRecorder::new_with_config("off", None).expect("init off trace"));
    let backend = Arc::new(xbox_native_rtc::LibWebRtcBackend::new());
    let service = NativeRtcService::with_backend(backend, streaming, config, trace);
    let caps = service.capabilities();
    assert_eq!(caps.backend_name, "libwebrtc");
    assert!(caps.libwebrtc_linked);
}

#[tokio::test]
async fn environment_restart_preserves_native_session_and_uses_restart_signaling() {
    let streaming = Arc::new(FakeStreamingProvider::new());
    let service = Arc::new(NativeRtcService::with_backend(
        Arc::new(MockRtcBackend::new()),
        streaming.clone(),
        Arc::new(FakeConfigProvider::default_test()),
        Arc::new(RuntimeTraceRecorder::new_with_config("off", None).unwrap()),
    ));
    service
        .start_session(NativeRtcStartParams {
            session_id: "environment-session".into(),
            channel: Some("xhome".into()),
            viewport_width: 1920,
            viewport_height: 1080,
            auto_signal: true,
            remote_answer_sdp: None,
            config: None,
        })
        .await
        .unwrap();
    service.request_environment_restart("network-roaming");
    service.request_environment_restart("system-wake");
    for _ in 0..10 {
        tokio::task::yield_now().await;
    }
    assert_eq!(*streaming.offered_restarts.lock(), vec![false, true]);
    assert_eq!(
        service.snapshot().active_session_id.as_deref(),
        Some("environment-session")
    );
    service
        .close_session(NativeRtcCloseParams { session_id: None })
        .unwrap();
}
