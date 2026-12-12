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
    fallback_turn: Mutex<Option<StreamingTurnServerConfig>>,
}

impl FakeStreamingProvider {
    fn new() -> Self {
        Self {
            offered_sdps: Mutex::new(Vec::new()),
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
