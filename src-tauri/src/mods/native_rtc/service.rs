use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Weak};
use std::time::Duration;

use parking_lot::Mutex;
use serde_json::json;
use tauri::{AppHandle, Manager};
use tokio::sync::Notify;
use xbox_native_rtc::{
    apply_offer_sdp_policy, IceCandidateInit, IceServerConfig, InboundChannelEvent,
    NativeRtcBackend, NativeRtcError, OutboundChannelPacket, RtcConnectionState,
    RtcDiagnosticsTracker, RtcEvent, RtcSessionConfig, XboxChannelCoordinator, XboxDataChannelKind,
};

use crate::error::{AppError, AppResult};
use crate::mods::config::ConfigProviderRef;
use crate::mods::native_rtc::coordinator::{
    CoordinatorTickInput, NativeStreamCoordinator, NATIVE_MONITOR_INTERVAL_MS,
};
use crate::mods::native_rtc::events;
use crate::mods::native_rtc::runtime_state::{ActiveNativeRtcSession, NativeRtcRuntimeState};
use crate::mods::native_rtc::types::*;
use crate::mods::runtime_trace::RuntimeTraceRecorderRef;
use crate::mods::streaming::{
    clock, StreamingConfigSnapshot, StreamingExchangeOfferParams, StreamingIceCandidate,
    StreamingPollIceParams, StreamingServiceRef, StreamingSubmitIceParams,
};

pub type NativeRtcServiceRef = Arc<NativeRtcService>;

fn send_protocol_packets(
    active: &ActiveNativeRtcSession,
    trace: &RuntimeTraceRecorderRef,
    packets: Vec<OutboundChannelPacket>,
) {
    for packet in packets {
        let result =
            active
                .session
                .send_data_channel(packet.channel, &packet.payload, packet.is_binary);
        active.channels.lock().record_startup_send_result(
            &packet,
            result.is_ok(),
            active.elapsed_ms(),
        );
        let payload = serde_json::from_slice::<serde_json::Value>(&packet.payload).ok();
        trace.record_event(
            "native-rtc",
            "channelProtocolSend",
            Some(&active.session_id),
            json!({
                "channel": packet.channel.label(),
                "bytes": packet.payload.len(),
                "binary": packet.is_binary,
                "kind": payload.as_ref().and_then(|p| p.get("type").or_else(|| p.get("message"))),
                "wasAdded": payload.as_ref().and_then(|p| p.get("wasAdded")),
                "sent": result.is_ok(),
                "error": result.err().map(|err| err.to_string()),
            }),
        );
    }
}

/// 静态元数据沿用既有配置摘要，ICE 仅记录数量（仅在会话启动写一次，避免随 1Hz 动态指标重复）。
pub(crate) fn build_native_static_meta_payload(
    backend: &str,
    auto_signal: bool,
    viewport_width: u32,
    viewport_height: u32,
    config: &RtcSessionConfig,
) -> serde_json::Value {
    json!({
        "engine": "native",
        "layer": "static",
        "backend": backend,
        "autoSignal": auto_signal,
        "viewportWidth": viewport_width,
        "viewportHeight": viewport_height,
        "decoderAckMode": config.encoded_bridge.ack_mode,
        "microphoneEnabled": config.audio.microphone_enabled,
        "videoJitterMinDelayMs": config.jitter_and_trials.video_jitter_min_delay_ms,
        "audioJitterMinDelayMs": config.jitter_and_trials.audio_jitter_min_delay_ms,
        "hasFieldTrials": !config.jitter_and_trials.field_trials.is_empty(),
        "iceServerCount": config.ice_servers.len(),
        "preventResolutionDrops": config.sdp_and_feedback.prevent_resolution_drops,
        "maxVideoBitrateKbps": config.sdp_and_feedback.max_video_bitrate_kbps,
    })
}

/// 构造默认后端：启用 `native-rtc-libwebrtc` 时走真实预编译 `libwebrtc`，否则使用 `MockRtcBackend`。
fn build_default_backend() -> Arc<dyn NativeRtcBackend> {
    #[cfg(feature = "native-rtc-libwebrtc")]
    {
        Arc::new(xbox_native_rtc::LibWebRtcBackend::new())
    }
    #[cfg(not(feature = "native-rtc-libwebrtc"))]
    {
        Arc::new(xbox_native_rtc::MockRtcBackend::new())
    }
}

fn map_rtc_error(err: NativeRtcError) -> AppError {
    match err {
        NativeRtcError::InvalidArgument(msg) => AppError::InvalidParams(msg),
        other => AppError::Streaming(format!("native-rtc: {other}")),
    }
}

fn map_h264_profiles_from_codec(codec: &str) -> Vec<String> {
    match codec.trim() {
        "video/H264-64" => vec!["6400".to_string(), "4d00".to_string(), "42e0".to_string()],
        "video/H264-4d" => vec!["4d00".to_string(), "42e0".to_string()],
        "video/H264-42e" => vec!["42e0".to_string()],
        "video/H264-420" => vec!["4200".to_string(), "42e0".to_string()],
        _ => vec!["4d00".to_string(), "42e0".to_string()],
    }
}

fn map_custom_bitrate_kbps(mode: &str, bitrate_mbps: i64) -> Option<u32> {
    if mode.eq_ignore_ascii_case("Custom") && bitrate_mbps > 0 {
        let kbps = bitrate_mbps.saturating_mul(1000);
        Some(kbps.clamp(1, u32::MAX as i64) as u32)
    } else {
        None
    }
}

fn normalize_non_empty(value: &str) -> Option<String> {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.to_string())
    }
}

fn is_home_channel(channel: Option<&str>) -> bool {
    channel
        .map(|value| value.eq_ignore_ascii_case("xhome") || value.eq_ignore_ascii_case("home"))
        .unwrap_or(true)
}

fn apply_streaming_config_defaults(
    config: &mut RtcSessionConfig,
    sc: &StreamingConfigSnapshot,
    params: &NativeRtcStartParams,
) {
    config.viewport_width = params.viewport_width.max(1);
    config.viewport_height = params.viewport_height.max(1);
    config.sdp_and_feedback.prevent_resolution_drops = sc.prevent_resolution_drops;
    config.sdp_and_feedback.preferred_h264_profiles = map_h264_profiles_from_codec(&sc.codec);

    let is_home = is_home_channel(params.channel.as_deref());
    let (bitrate_mode, bitrate_mbps) = if is_home {
        (&sc.xhome_bitrate_mode, sc.xhome_bitrate)
    } else {
        (&sc.xcloud_bitrate_mode, sc.xcloud_bitrate)
    };
    config.sdp_and_feedback.max_video_bitrate_kbps =
        map_custom_bitrate_kbps(bitrate_mode, bitrate_mbps);

    if let (Some(url), Some(username), Some(credential)) = (
        normalize_non_empty(&sc.server_url),
        normalize_non_empty(&sc.server_username),
        normalize_non_empty(&sc.server_credential),
    ) {
        config.ice_servers.push(IceServerConfig {
            urls: vec![url],
            username: Some(username),
            credential: Some(credential),
        });
    }
}

/// PC 原生 WebRTC 宿主服务。
#[derive(Clone)]
pub struct NativeRtcService {
    app_handle: Option<AppHandle>,
    streaming: StreamingServiceRef,
    config: ConfigProviderRef,
    runtime_trace: RuntimeTraceRecorderRef,
    state: Arc<NativeRtcRuntimeState>,
}

impl NativeRtcService {
    pub fn new(
        app_handle: AppHandle,
        streaming: StreamingServiceRef,
        config: ConfigProviderRef,
        runtime_trace: RuntimeTraceRecorderRef,
    ) -> Self {
        Self {
            app_handle: Some(app_handle),
            streaming,
            config,
            runtime_trace,
            state: Arc::new(NativeRtcRuntimeState::new(build_default_backend())),
        }
    }

    /// 测试或自定义后端装配入口（无 Tauri `AppHandle` 依赖）。
    pub fn with_backend(
        backend: Arc<dyn NativeRtcBackend>,
        streaming: StreamingServiceRef,
        config: ConfigProviderRef,
        runtime_trace: RuntimeTraceRecorderRef,
    ) -> Self {
        Self {
            app_handle: None,
            streaming,
            config,
            runtime_trace,
            state: Arc::new(NativeRtcRuntimeState::new(backend)),
        }
    }

    /// 挂载下游原生视频编码帧接收器（例如 `native_video` 的 VideoToolbox / D3D11 解码器）。
    pub fn set_video_sink(&self, sink: Arc<dyn EncodedVideoSink>) {
        *self.state.video_sink.lock() = sink;
    }

    /// 挂载 `input` 通道二进制下行接收器（供 `input_bridge` 消费四路震动指令）。
    pub fn set_input_binary_sink(&self, sink: Arc<dyn InputBinarySink>) {
        *self.state.input_binary_sink.lock() = sink;
    }

    /// 装配 `native_video` 管线诊断数据源（供 `NativeStreamCoordinator` 进程内直读）。
    pub fn set_video_diagnostics_source(&self, source: Arc<dyn NativeVideoDiagnosticsSource>) {
        *self.state.video_diagnostics_source.lock() = Some(source);
    }

    /// 订阅配置总线变更，运行期热更新 `prevent_resolution_drops` 等可热切策略。
    pub fn spawn_config_watcher(self: &Arc<Self>) {
        let Some(mut rx) = self.config.subscribe_changes() else {
            return;
        };
        let weak = Arc::downgrade(self);
        tokio::spawn(async move {
            while rx.changed().await.is_ok() {
                let Some(service) = weak.upgrade() else {
                    break;
                };
                let prevent_drops = rx
                    .borrow()
                    .values
                    .get("prevent_resolution_drops")
                    .and_then(serde_json::Value::as_bool);
                if let Some(enabled) = prevent_drops {
                    service.apply_live_prevent_resolution_drops(enabled);
                }
            }
        });
    }

    fn apply_live_prevent_resolution_drops(&self, enabled: bool) {
        let Some(active) = self.state.active_session.lock().clone() else {
            return;
        };
        let changed = {
            let mut cfg = active.config.lock();
            if cfg.sdp_and_feedback.prevent_resolution_drops == enabled {
                false
            } else {
                cfg.sdp_and_feedback.prevent_resolution_drops = enabled;
                true
            }
        };
        if changed {
            active.channels.lock().set_prevent_resolution_drops(enabled);
            self.runtime_trace.record_decision(
                "native-rtc",
                "preventResolutionDropsUpdated",
                Some(&active.session_id),
                json!({ "enabled": enabled }),
            );
        }
    }

    /// 查询当前构建的原生 WebRTC 能力。
    pub fn capabilities(&self) -> NativeRtcCapabilitiesResult {
        NativeRtcCapabilitiesResult {
            backend_name: self.state.backend.backend_name().to_string(),
            libwebrtc_linked: cfg!(feature = "native-rtc-libwebrtc"),
            controls_default_conservative: true,
            supported_targets: vec![
                "aarch64-apple-darwin".to_string(),
                "x86_64-pc-windows-msvc".to_string(),
            ],
        }
    }

    async fn resolve_session_config(&self, params: &NativeRtcStartParams) -> RtcSessionConfig {
        if let Some(mut explicit) = params.config.clone() {
            explicit.session_id = params.session_id.clone();
            return explicit;
        }

        let mut config = RtcSessionConfig::default();
        config.session_id = params.session_id.clone();
        let sc = self.config.get_streaming_config();
        apply_streaming_config_defaults(&mut config, &sc, params);

        let has_custom_turn = normalize_non_empty(&sc.server_url).is_some()
            && normalize_non_empty(&sc.server_username).is_some()
            && normalize_non_empty(&sc.server_credential).is_some();
        let is_home = is_home_channel(params.channel.as_deref());
        if !has_custom_turn && is_home && sc.xhome_turn_fallback {
            if let Some(turn) = self.streaming.resolve_turn_server("home").await {
                if let Some(url) = normalize_non_empty(&turn.url) {
                    config.ice_servers.push(IceServerConfig {
                        urls: vec![url],
                        username: normalize_non_empty(&turn.username),
                        credential: normalize_non_empty(&turn.credential),
                    });
                }
            }
        }

        config
    }

    /// 创建并启动原生 WebRTC 会话。
    pub async fn start_session(
        &self,
        params: NativeRtcStartParams,
    ) -> AppResult<NativeRtcStartResult> {
        if params.session_id.trim().is_empty() {
            return Err(AppError::InvalidParams(
                "native-rtc sessionId 不能为空".to_string(),
            ));
        }

        let config = self.resolve_session_config(&params).await;
        config.validate().map_err(map_rtc_error)?;

        // 先安全关闭已有会话，避免旧会话的后台任务与新会话互相干扰。
        self.close_session(NativeRtcCloseParams { session_id: None })?;

        let session_id = params.session_id.clone();
        let state_ref = Arc::clone(&self.state);
        let runtime_trace = Arc::clone(&self.runtime_trace);
        let app_handle = self.app_handle.clone();

        // 延迟绑定 ActiveNativeRtcSession 弱引用，确保底层 libwebrtc 线程回调不持有强引用循环。
        let active_slot: Arc<Mutex<Weak<ActiveNativeRtcSession>>> =
            Arc::new(Mutex::new(Weak::new()));
        let active_slot_cb = Arc::clone(&active_slot);
        let cb_session_id = session_id.clone();

        let event_callback = Arc::new(move |evt: RtcEvent| {
            let active = active_slot_cb.lock().upgrade();
            match evt {
                RtcEvent::EncodedVideoFrame(frame) => {
                    if let Some(ref ctx) = active {
                        ctx.diagnostics.lock().record_encoded_frame(&frame);
                        ctx.video_frames_forwarded.fetch_add(1, Ordering::Relaxed);
                    }
                    let sink = Arc::clone(&state_ref.video_sink.lock());
                    sink.on_encoded_video_frame(&cb_session_id, frame);
                }
                RtcEvent::IceCandidate(candidate) => {
                    if let Some(ref ctx) = active {
                        ctx.pending_local_ice.lock().push(candidate);
                    }
                }
                RtcEvent::ConnectionStateChanged(conn_state) => {
                    runtime_trace.record_state(
                        "native-rtc",
                        "connectionStateChanged",
                        Some(&cb_session_id),
                        json!({ "state": conn_state }),
                    );
                    if let Some(ref handle) = app_handle {
                        let _ = events::emit_native_rtc_event(
                            handle,
                            &NativeRtcHostEvent::ConnectionStateChanged {
                                session_id: cb_session_id.clone(),
                                state: conn_state,
                            },
                        );
                    }
                }
                RtcEvent::DataChannelStateChanged { channel, state } => {
                    runtime_trace.record_event(
                        "native-rtc",
                        "dataChannelStateChanged",
                        Some(&cb_session_id),
                        json!({
                            "channel": channel.label(),
                            "state": state,
                        }),
                    );
                    if let Some(ref ctx) = active {
                        let now_ms = ctx.elapsed_ms();
                        let outbound = ctx.channels.lock().on_channel_state(channel, state, now_ms);
                        send_protocol_packets(ctx, &runtime_trace, outbound);
                    }
                    if let Some(ref handle) = app_handle {
                        let _ = events::emit_native_rtc_event(
                            handle,
                            &NativeRtcHostEvent::DataChannelStateChanged {
                                session_id: cb_session_id.clone(),
                                channel,
                                state,
                            },
                        );
                    }
                }
                RtcEvent::DataChannelMessage(msg) => {
                    if let Some(ref ctx) = active {
                        let (outbound, inbound_event) =
                            ctx.channels.lock().process_channel_message(&msg);
                        send_protocol_packets(ctx, &runtime_trace, outbound);
                        let startup = ctx.channels.lock().poll_startup(ctx.elapsed_ms());
                        send_protocol_packets(ctx, &runtime_trace, startup);
                        if let Some(event) = inbound_event {
                            match event {
                                InboundChannelEvent::InputBinary(payload) => {
                                    let sink = Arc::clone(&state_ref.input_binary_sink.lock());
                                    sink.on_input_binary(&cb_session_id, &payload);
                                }
                                InboundChannelEvent::TitleInfo {
                                    title_id_hex,
                                    title_id,
                                } => {
                                    *ctx.current_title_id.lock() = Some(title_id_hex.clone());
                                    runtime_trace.record_state(
                                        "native-rtc",
                                        "titleInfoChanged",
                                        Some(&cb_session_id),
                                        json!({
                                            "titleIdHex": title_id_hex,
                                            "titleId": title_id,
                                        }),
                                    );
                                    if let Some(ref handle) = app_handle {
                                        let _ = events::emit_native_rtc_event(
                                            handle,
                                            &NativeRtcHostEvent::TitleInfoChanged {
                                                session_id: cb_session_id.clone(),
                                                title_id_hex,
                                                title_id,
                                            },
                                        );
                                    }
                                }
                                InboundChannelEvent::TransactionStart {
                                    id,
                                    target,
                                    content,
                                } => {
                                    runtime_trace.record_event(
                                        "native-rtc",
                                        "systemUiTransaction",
                                        Some(&cb_session_id),
                                        json!({
                                            "id": id,
                                            "target": target,
                                        }),
                                    );
                                    if let Some(ref handle) = app_handle {
                                        let _ = events::emit_native_rtc_event(
                                            handle,
                                            &NativeRtcHostEvent::SystemUiTransaction {
                                                session_id: cb_session_id.clone(),
                                                id,
                                                target,
                                                content,
                                            },
                                        );
                                    }
                                }
                            }
                        }
                    }
                }
                RtcEvent::Warning { code, message } => {
                    runtime_trace.record_event(
                        "native-rtc",
                        "warning",
                        Some(&cb_session_id),
                        json!({
                            "code": code,
                            "message": message,
                        }),
                    );
                    if let Some(ref handle) = app_handle {
                        let _ = events::emit_native_rtc_event(
                            handle,
                            &NativeRtcHostEvent::Warning {
                                session_id: cb_session_id.clone(),
                                code,
                                message,
                            },
                        );
                    }
                }
            }
        });

        let raw_session = self
            .state
            .backend
            .create_session(config.clone(), event_callback)
            .map_err(map_rtc_error)?;
        let session: Arc<dyn xbox_native_rtc::NativeRtcSession> = Arc::from(raw_session);

        let coordinator = XboxChannelCoordinator::new(
            params.viewport_width,
            params.viewport_height,
            config.data_channel.feedback_max_age_ms,
            config.sdp_and_feedback.prevent_resolution_drops,
        );
        let diagnostics = RtcDiagnosticsTracker::new(config.diagnostics.display_stable_window_ms);

        let active = Arc::new(ActiveNativeRtcSession {
            session_id: session_id.clone(),
            closed: AtomicBool::new(false),
            config: Mutex::new(config.clone()),
            session: Arc::clone(&session),
            channels: Mutex::new(coordinator),
            diagnostics: Mutex::new(diagnostics),
            coordinator: Mutex::new(NativeStreamCoordinator::new()),
            last_supervision: Mutex::new(None),
            pending_decoder_error: AtomicBool::new(false),
            pending_local_ice: Mutex::new(Vec::new()),
            video_frames_forwarded: AtomicU64::new(0),
            input_sequence: std::sync::atomic::AtomicU32::new(0),
            restart_pending: AtomicBool::new(false),
            signal_channel: params.channel.clone(),
            auto_signal: params.auto_signal,
            input_packets_attempted: AtomicU64::new(0),
            input_packets_sent: AtomicU64::new(0),
            input_packets_refused: AtomicU64::new(0),
            input_packets_failed: AtomicU64::new(0),
            started_at_ms: clock::monotonic_now_ms(),
            current_title_id: Mutex::new(None),
            stop_notify: Arc::new(Notify::new()),
            bg_tasks: Mutex::new(Vec::new()),
        });

        *active_slot.lock() = Arc::downgrade(&active);
        *self.state.active_session.lock() = Some(Arc::clone(&active));

        // 1. 生成 Offer 并应用切入点 #3 的纯 Rust SDP Policy（默认保守）
        let raw_offer = session.create_offer(false).map_err(|err| {
            self.cleanup_failed_start(&active);
            map_rtc_error(err)
        })?;
        let local_offer_sdp = apply_offer_sdp_policy(&raw_offer, &config.sdp_and_feedback);
        session.set_local_offer(&local_offer_sdp).map_err(|err| {
            self.cleanup_failed_start(&active);
            map_rtc_error(err)
        })?;

        self.runtime_trace.record_event(
            "native-rtc",
            "localOfferReady",
            Some(&session_id),
            build_native_static_meta_payload(
                session.backend_name(),
                params.auto_signal,
                params.viewport_width,
                params.viewport_height,
                &config,
            ),
        );

        // 2. 应用远端 Answer（自动走 StreamingService 信令，或接受调用方显式 Answer）
        let mut remote_answer_applied = false;
        if let Some(answer_sdp) = params.remote_answer_sdp.as_deref() {
            session.set_remote_answer(answer_sdp).map_err(|err| {
                self.cleanup_failed_start(&active);
                map_rtc_error(err)
            })?;
            remote_answer_applied = true;
        } else if params.auto_signal {
            let answer_res = self
                .streaming
                .exchange_offer(StreamingExchangeOfferParams {
                    session_id: session_id.clone(),
                    sdp: local_offer_sdp.clone(),
                    channel: params.channel.clone(),
                    restart: false,
                })
                .await
                .map_err(|err| {
                    self.cleanup_failed_start(&active);
                    err
                })?;

            session
                .set_remote_answer(&answer_res.answer.sdp)
                .map_err(|err| {
                    self.cleanup_failed_start(&active);
                    map_rtc_error(err)
                })?;
            remote_answer_applied = true;

            // 启动后台 Trickle ICE 上报与轮询任务（随会话关闭自动中止）
            self.spawn_ice_signaling_tasks(&active);
        }

        // 3. 启动周期性统计与诊断观测任务（切入点 #6，只读不干预）
        self.spawn_diagnostics_task(&active, u64::from(config.diagnostics.stats_interval_ms));

        #[cfg(feature = "pure-native")]
        if let Some(app) = &self.app_handle {
            if let Some(host) =
                app.try_state::<crate::shell::streaming_desktop::DesktopStreamHost>()
            {
                host.start_session(
                    &session_id,
                    self.streaming.session_supports_mkb(&session_id),
                );
            }
        }
        Ok(NativeRtcStartResult {
            session_id,
            backend_name: session.backend_name().to_string(),
            local_offer_sdp,
            remote_answer_applied,
            connection_state: session.connection_state(),
        })
    }

    fn cleanup_failed_start(&self, active: &Arc<ActiveNativeRtcSession>) {
        active.stop_and_close();
        let mut guard = self.state.active_session.lock();
        if guard
            .as_ref()
            .is_some_and(|current| Arc::ptr_eq(current, active))
        {
            *guard = None;
        }
    }

    fn spawn_ice_signaling_tasks(&self, active: &Arc<ActiveNativeRtcSession>) {
        let submit_ctx = Arc::clone(active);
        let submit_streaming = Arc::clone(&self.streaming);
        let submit_handle = tokio::spawn(async move {
            let mut ticker = tokio::time::interval(Duration::from_millis(120));
            loop {
                tokio::select! {
                    _ = submit_ctx.stop_notify.notified() => break,
                    _ = ticker.tick() => {
                        let batch: Vec<IceCandidateInit> =
                            submit_ctx.pending_local_ice.lock().drain(..).collect();
                        if batch.is_empty() {
                            continue;
                        }
                        let mapped: Vec<StreamingIceCandidate> = batch
                            .into_iter()
                            .map(|c| StreamingIceCandidate {
                                candidate: c.candidate,
                                sdp_m_line_index: c.sdp_mline_index.map(|v| v.max(0) as u32),
                                sdp_mid: c.sdp_mid,
                                username_fragment: None,
                                message_type: Some("iceCandidate".to_string()),
                                source: Some("native-rtc".to_string()),
                            })
                            .collect();
                        if let Err(err) = submit_streaming
                            .submit_ice(StreamingSubmitIceParams {
                                session_id: submit_ctx.session_id.clone(),
                                candidate: mapped,
                                restart: false,
                            })
                            .await
                        {
                            log::warn!("[native-rtc] 上报本地 ICE 候选失败: {}", err);
                        }
                    }
                }
            }
        });

        let poll_ctx = Arc::clone(active);
        let poll_streaming = Arc::clone(&self.streaming);
        let poll_handle = tokio::spawn(async move {
            let mut ticker = tokio::time::interval(Duration::from_millis(250));
            for _ in 0..120 {
                tokio::select! {
                    _ = poll_ctx.stop_notify.notified() => break,
                    _ = ticker.tick() => {
                        match poll_streaming
                            .poll_ice(StreamingPollIceParams {
                                session_id: poll_ctx.session_id.clone(),
                                restart: false,
                            })
                            .await
                        {
                            Ok(res) => {
                                for c in res.candidates {
                                    let init = IceCandidateInit {
                                        candidate: c.candidate,
                                        sdp_mid: c.sdp_mid,
                                        sdp_mline_index: c.sdp_m_line_index.map(|v| v as i32),
                                    };
                                    if let Err(err) = poll_ctx.session.add_remote_ice_candidate(&init) {
                                        log::warn!("[native-rtc] 注入远端 ICE 候选失败: {}", err);
                                    }
                                }
                                if !res.configuration_pending
                                    && poll_ctx.session.connection_state()
                                        == RtcConnectionState::Connected
                                {
                                    break;
                                }
                            }
                            Err(err) => {
                                log::warn!("[native-rtc] 轮询远端 ICE 候选失败: {}", err);
                            }
                        }
                    }
                }
            }
        });

        let mut tasks = active.bg_tasks.lock();
        tasks.push(submit_handle);
        tasks.push(poll_handle);
    }

    fn spawn_diagnostics_task(&self, active: &Arc<ActiveNativeRtcSession>, interval_ms: u64) {
        let diag_ctx = Arc::clone(active);
        let runtime_trace = Arc::clone(&self.runtime_trace);
        let app_handle = self.app_handle.clone();
        let state_ref = Arc::clone(&self.state);
        // 内部监控保持 250ms 高敏采样；当测试显式传入更短周期时兼容缩短。
        let monitor_period =
            Duration::from_millis(interval_ms.clamp(100, NATIVE_MONITOR_INTERVAL_MS));

        let handle = tokio::spawn(async move {
            let mut monitor_ticker = tokio::time::interval(monitor_period);
            monitor_ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
            // 启动协议独立按 100ms 调度，500ms 手柄注册保持在诊断采样配置之外。
            let mut startup_ticker = tokio::time::interval(Duration::from_millis(100));
            startup_ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
            loop {
                tokio::select! {
                    _ = diag_ctx.stop_notify.notified() => break,
                    _ = startup_ticker.tick() => {
                        let startup = diag_ctx.channels.lock().poll_startup(diag_ctx.elapsed_ms());
                        send_protocol_packets(&diag_ctx, &runtime_trace, startup);
                    }
                    _ = monitor_ticker.tick() => {
                        if let Ok(stats) = diag_ctx.session.collect_stats() {
                            let health = {
                                let mut diag = diag_ctx.diagnostics.lock();
                                diag.update_stats(stats);
                                diag.snapshot(diag_ctx.session.connection_state())
                            };
                            let channels = diag_ctx.channels.lock().snapshot();
                            let forwarded = diag_ctx.video_frames_forwarded.load(Ordering::Relaxed);
                            let video_pipeline = state_ref
                                .video_diagnostics_source
                                .lock()
                                .as_ref()
                                .and_then(|src| src.current_diagnostics());
                            let pending_decoder_error = diag_ctx
                                .pending_decoder_error
                                .swap(false, Ordering::AcqRel);
                            let now_ms = diag_ctx.elapsed_ms().max(0.0) as u64;

                            let tick = diag_ctx.coordinator.lock().evaluate(&CoordinatorTickInput {
                                now_ms,
                                visible: true,
                                is_closing: false,
                                health: health.clone(),
                                channels: channels.clone(),
                                video_pipeline,
                                pending_decoder_error,
                            });
                            *diag_ctx.last_supervision.lock() = Some(tick.snapshot.clone());

                            // 闭环执行 L1–L3 权威监督动作
                            for action in &tick.actions {
                                execute_coordinator_action(
                                    &diag_ctx,
                                    &runtime_trace,
                                    app_handle.as_ref(),
                                    action,
                                );
                            }

                            // 1Hz 分层动态增量 Trace 与前端健康快照推送（严格控制在 4096B 预算内）
                            if tick.evaluated_supervision {
                                runtime_trace.record_state(
                                    "native-rtc",
                                    "healthSnapshot",
                                    Some(&diag_ctx.session_id),
                                    build_native_dynamic_health_payload(
                                        &health,
                                        &tick.snapshot,
                                        forwarded,
                                        diag_ctx.input_packets_sent.load(Ordering::Relaxed),
                                        diag_ctx.input_packets_refused.load(Ordering::Relaxed),
                                    ),
                                );
                                if let Some(ref app) = app_handle {
                                    let _ = events::emit_native_rtc_event(
                                        app,
                                        &NativeRtcHostEvent::HealthSnapshot {
                                            session_id: diag_ctx.session_id.clone(),
                                            health,
                                            channels,
                                            video_frames_forwarded: forwarded,
                                            supervision: Some(tick.snapshot),
                                        },
                                    );
                                }
                            }
                        }
                    }
                }
            }
        });

        active.bg_tasks.lock().push(handle);
    }

    /// 幂等关闭当前活跃原生 WebRTC 会话。
    pub fn close_session(&self, params: NativeRtcCloseParams) -> AppResult<NativeRtcCloseResult> {
        let taken = {
            let mut guard = self.state.active_session.lock();
            match (&*guard, params.session_id.as_deref()) {
                (Some(current), Some(target)) if current.session_id != target => None,
                (Some(_), _) => guard.take(),
                (None, _) => None,
            }
        };

        let Some(active) = taken else {
            return Ok(NativeRtcCloseResult {
                closed: false,
                session_id: params.session_id,
            });
        };

        let closed_id = active.session_id.clone();
        #[cfg(feature = "pure-native")]
        if let Some(app) = &self.app_handle {
            if let Some(host) =
                app.try_state::<crate::shell::streaming_desktop::DesktopStreamHost>()
            {
                host.close_session(&closed_id);
            }
        }
        active.stop_and_close();

        self.runtime_trace.record_event(
            "native-rtc",
            "sessionClosed",
            Some(&closed_id),
            json!({
                "engine": "native",
                "layer": "lifecycle",
                "videoFramesForwarded": active.video_frames_forwarded.load(Ordering::Relaxed),
            }),
        );
        if let Some(ref handle) = self.app_handle {
            let _ = events::emit_native_rtc_event(
                handle,
                &NativeRtcHostEvent::SessionClosed {
                    session_id: closed_id.clone(),
                },
            );
        }

        Ok(NativeRtcCloseResult {
            closed: true,
            session_id: Some(closed_id),
        })
    }

    /// 应用退出钩子，确保所有底层 C++ 线程与后台异步任务安全释放。
    pub async fn shutdown(&self) {
        let _ = self.close_session(NativeRtcCloseParams { session_id: None });
    }

    fn require_active(&self) -> AppResult<Arc<ActiveNativeRtcSession>> {
        self.state
            .active_session
            .lock()
            .clone()
            .ok_or_else(|| AppError::Streaming("当前没有活跃的 native-rtc 会话".to_string()))
    }

    /// 运行期热更新可控切入点（#2 / #5）。
    pub fn update_controls(
        &self,
        params: NativeRtcUpdateControlsParams,
    ) -> AppResult<NativeRtcSnapshotResult> {
        let active = self.require_active()?;

        if params.video_jitter_min_delay_ms.is_some() || params.audio_jitter_min_delay_ms.is_some()
        {
            let (next_video, next_audio) = {
                let mut cfg = active.config.lock();
                if let Some(video_delay_ms) = params.video_jitter_min_delay_ms {
                    cfg.jitter_and_trials.video_jitter_min_delay_ms = video_delay_ms;
                }
                if let Some(audio_delay_ms) = params.audio_jitter_min_delay_ms {
                    cfg.jitter_and_trials.audio_jitter_min_delay_ms = audio_delay_ms;
                }
                (
                    cfg.jitter_and_trials.video_jitter_min_delay_ms,
                    cfg.jitter_and_trials.audio_jitter_min_delay_ms,
                )
            };
            active
                .session
                .set_jitter_buffer_min_delay_ms(next_video, next_audio)
                .map_err(map_rtc_error)?;
        }
        if let Some(mic_enabled) = params.microphone_enabled {
            active
                .session
                .set_microphone_enabled(mic_enabled)
                .map_err(map_rtc_error)?;
            active.config.lock().audio.microphone_enabled = mic_enabled;
        }
        if params.audio_muted.is_some() || params.audio_volume.is_some() {
            let (muted, volume) = {
                let mut cfg = active.config.lock();
                if let Some(m) = params.audio_muted {
                    cfg.audio.muted = m;
                }
                if let Some(v) = params.audio_volume {
                    cfg.audio.volume = v.clamp(0.0, 1.0);
                }
                (cfg.audio.muted, cfg.audio.volume)
            };
            active
                .session
                .set_audio_output(muted, volume)
                .map_err(map_rtc_error)?;
        }

        self.runtime_trace.record_decision(
            "native-rtc",
            "controlsUpdated",
            Some(&active.session_id),
            json!({
                "videoJitterMinDelayMs": params.video_jitter_min_delay_ms,
                "audioJitterMinDelayMs": params.audio_jitter_min_delay_ms,
                "microphoneEnabled": params.microphone_enabled,
                "audioMuted": params.audio_muted,
                "audioVolume": params.audio_volume,
            }),
        );

        Ok(self.snapshot())
    }

    /// 切入点 #5：单独切换麦克风放行状态（默认闭麦，防蓝牙 HFP 降质）。
    pub fn set_microphone_enabled(&self, enabled: bool) -> AppResult<NativeRtcSnapshotResult> {
        self.update_controls(NativeRtcUpdateControlsParams {
            microphone_enabled: Some(enabled),
            ..Default::default()
        })
    }

    /// 返回当前活跃原生 WebRTC 会话的相对单调时钟（毫秒），供外部桥接对齐时间域。
    pub fn current_session_elapsed_ms(&self) -> Option<f64> {
        self.state
            .active_session
            .lock()
            .as_ref()
            .map(|ctx| ctx.elapsed_ms())
    }

    /// 切入点 #1：下游 `native_video` 硬解失败时上报解码异常，由冷却门控触发标准 RTCP PLI。
    pub fn report_video_decode_error(&self, reason: &str) -> AppResult<bool> {
        let active = self.require_active()?;
        active
            .diagnostics
            .lock()
            .record_decoder_error(active.elapsed_ms());
        active.pending_decoder_error.store(true, Ordering::Release);
        let pli_triggered = active
            .session
            .notify_video_decoder_error()
            .map_err(map_rtc_error)?;
        self.runtime_trace.record_decision(
            "native-rtc",
            "videoDecodeErrorFeedback",
            Some(&active.session_id),
            json!({
                "reason": reason,
                "pliTriggered": pli_triggered,
            }),
        );
        Ok(pli_triggered)
    }

    /// 切入点 #4：上报单张已渲染原帧回执，等待随下个手柄输入包附带发送（28B/帧）。
    pub fn report_rendered_frame(
        &self,
        params: NativeRtcReportRenderedFrameParams,
    ) -> AppResult<()> {
        let active = self.require_active()?;
        let rendered_ms = if params.metadata.rendered_time_ms.is_finite()
            && params.metadata.rendered_time_ms >= 0.0
        {
            params.metadata.rendered_time_ms
        } else {
            active.elapsed_ms()
        };
        active
            .diagnostics
            .lock()
            .record_original_frame_presented(rendered_ms);
        active
            .channels
            .lock()
            .enqueue_frame_feedback(params.metadata.into());
        Ok(())
    }

    /// 切入点 #4：发送手柄二进制报文，自动合批附带未过期的 28B 原帧反馈，并遵守发送水位线。
    pub fn send_input_packet(&self, mut params: NativeRtcSendInputParams) -> AppResult<bool> {
        let active = self.require_active()?;
        active
            .input_packets_attempted
            .fetch_add(1, Ordering::Relaxed);
        if !active.channels.lock().input_ready_for_gamepad_packets() {
            active.input_packets_refused.fetch_add(1, Ordering::Relaxed);
            return Ok(false);
        }
        let high_watermark = active.config.lock().data_channel.input_high_watermark_bytes;
        let buffered = active
            .session
            .data_channel_buffered_amount(XboxDataChannelKind::Input);
        if buffered >= high_watermark {
            active.input_packets_refused.fetch_add(1, Ordering::Relaxed);
            return Ok(false);
        }

        if params.payload.len() >= 14 {
            let sequence = active
                .input_sequence
                .fetch_add(1, Ordering::Relaxed)
                .wrapping_add(1);
            params.payload[2..6].copy_from_slice(&sequence.to_le_bytes());
        }
        let now_ms = active.elapsed_ms();
        let merged = active
            .channels
            .lock()
            .attach_pending_feedback_to_gamepad_packet(&params.payload, now_ms);
        match active
            .session
            .send_data_channel(XboxDataChannelKind::Input, &merged, true)
        {
            Ok(()) => {
                active.input_packets_sent.fetch_add(1, Ordering::Relaxed);
                Ok(true)
            }
            Err(error) => {
                active.input_packets_failed.fetch_add(1, Ordering::Relaxed);
                Err(map_rtc_error(error))
            }
        }
    }

    /// 系统唤醒/网络漫游复用现有会话与信令，失败交给既有重连闭环。
    pub fn request_environment_restart(self: &Arc<Self>, reason: &str) {
        let Ok(active) = self.require_active() else {
            return;
        };
        if !active.auto_signal || active.restart_pending.swap(true, Ordering::Relaxed) {
            return;
        }
        let service = Arc::downgrade(self);
        let context = active.clone();
        let reason = reason.to_owned();
        let task = tokio::spawn(async move {
            let Some(service) = service.upgrade() else {
                return;
            };
            if context.closed.load(Ordering::Relaxed) {
                return;
            }
            let result: AppResult<()> = async {
                let raw = context.session.create_offer(true).map_err(map_rtc_error)?;
                let offer = apply_offer_sdp_policy(&raw, &context.config.lock().sdp_and_feedback);
                context
                    .session
                    .set_local_offer(&offer)
                    .map_err(map_rtc_error)?;
                let answer = service
                    .streaming
                    .exchange_offer(StreamingExchangeOfferParams {
                        session_id: context.session_id.clone(),
                        sdp: offer,
                        channel: context.signal_channel.clone(),
                        restart: true,
                    })
                    .await?;
                if service
                    .state
                    .active_session
                    .lock()
                    .as_ref()
                    .is_some_and(|current| Arc::ptr_eq(current, &context))
                {
                    context
                        .session
                        .set_remote_answer(&answer.answer.sdp)
                        .map_err(map_rtc_error)?;
                }
                Ok(())
            }
            .await;
            context.restart_pending.store(false, Ordering::Relaxed);
            if context.closed.load(Ordering::Relaxed) {
                return;
            }
            service.runtime_trace.record_event("native-rtc", "environmentIceRestart", Some(&context.session_id), json!({ "engine": "native", "layer": "dynamic", "reason": reason, "applied": result.is_ok() }));
            if result.is_err() {
                execute_coordinator_action(
                    &context,
                    &service.runtime_trace,
                    service.app_handle.as_ref(),
                    &NativeRecoveryAction::TriggerReconnect { reason },
                );
            }
        });
        let mut tasks = active.bg_tasks.lock();
        tasks.retain(|task| !task.is_finished());
        tasks.push(task);
    }

    /// 通过 `control` 通道上报手柄连接/断开热插拔事件（`gamepadChanged`）。
    pub fn send_gamepad_changed(&self, added: bool) -> AppResult<bool> {
        let active = self.require_active()?;
        if let Some(pkt) = active.channels.lock().build_gamepad_changed(added) {
            active
                .session
                .send_data_channel(pkt.channel, &pkt.payload, pkt.is_binary)
                .map_err(map_rtc_error)?;
            return Ok(true);
        }
        Ok(false)
    }

    /// 通过 `message` 通道回传 `TransactionComplete` 事务结果。
    pub fn send_transaction(&self, params: NativeRtcSendTransactionParams) -> AppResult<bool> {
        let active = self.require_active()?;
        if let Some(pkt) = active
            .channels
            .lock()
            .build_transaction_complete(&params.id, &params.data)
        {
            active
                .session
                .send_data_channel(pkt.channel, &pkt.payload, pkt.is_binary)
                .map_err(map_rtc_error)?;
            return Ok(true);
        }
        Ok(false)
    }

    /// 通过 `message` 通道回传虚拟键盘文本输入事务结果。
    pub fn send_text(&self, params: NativeRtcSendTextParams) -> AppResult<bool> {
        let active = self.require_active()?;
        if let Some(pkt) = active
            .channels
            .lock()
            .build_text_input_transaction(&params.id, &params.text)
        {
            active
                .session
                .send_data_channel(pkt.channel, &pkt.payload, pkt.is_binary)
                .map_err(map_rtc_error)?;
            return Ok(true);
        }
        Ok(false)
    }

    /// 更新视口尺寸并通过 `message` 通道发送 `dimensionschanged`。
    pub fn update_viewport(&self, params: NativeRtcUpdateViewportParams) -> AppResult<bool> {
        let active = self.require_active()?;
        let maybe_pkt = active
            .channels
            .lock()
            .update_viewport(params.width, params.height);
        if let Some(pkt) = maybe_pkt {
            active
                .session
                .send_data_channel(pkt.channel, &pkt.payload, pkt.is_binary)
                .map_err(map_rtc_error)?;
            return Ok(true);
        }
        Ok(false)
    }

    /// 显式请求关键帧：同时走 `control` 通道应用层请求与切入点 #1 的解码异常 PLI 触发。
    pub fn request_keyframe(&self, params: NativeRtcRequestKeyframeParams) -> AppResult<bool> {
        let active = self.require_active()?;
        let mut sent_control = false;
        if let Some(pkt) = active.channels.lock().build_control_keyframe_request() {
            active
                .session
                .send_data_channel(pkt.channel, &pkt.payload, pkt.is_binary)
                .map_err(map_rtc_error)?;
            sent_control = true;
        }
        let pli_triggered = active
            .session
            .notify_video_decoder_error()
            .map_err(map_rtc_error)?;
        self.runtime_trace.record_decision(
            "native-rtc",
            "keyframeRequested",
            Some(&active.session_id),
            json!({
                "reason": params.reason,
                "sentControlMessage": sent_control,
                "pliTriggered": pli_triggered,
            }),
        );
        Ok(sent_control || pli_triggered)
    }

    /// 获取当前原生 WebRTC 宿主只读观测快照。
    pub fn snapshot(&self) -> NativeRtcSnapshotResult {
        let active = self.state.active_session.lock().clone();
        match active {
            Some(ctx) => {
                if let Ok(stats) = ctx.session.collect_stats() {
                    ctx.diagnostics.lock().update_stats(stats);
                }
                let health = ctx
                    .diagnostics
                    .lock()
                    .snapshot(ctx.session.connection_state());
                let (channels, dropped_expired) = {
                    let guard = ctx.channels.lock();
                    (guard.snapshot(), guard.dropped_expired_feedback())
                };
                let current_title_id = ctx.current_title_id.lock().clone();
                let supervision = ctx.last_supervision.lock().clone();
                NativeRtcSnapshotResult {
                    active_session_id: Some(ctx.session_id.clone()),
                    backend_name: ctx.session.backend_name().to_string(),
                    health: Some(health),
                    channels: Some(channels),
                    active_config: Some(ctx.config.lock().clone()),
                    video_frames_forwarded: ctx.video_frames_forwarded.load(Ordering::Relaxed),
                    dropped_expired_feedback: dropped_expired,
                    current_title_id,
                    supervision,
                }
            }
            None => NativeRtcSnapshotResult {
                active_session_id: None,
                backend_name: self.state.backend.backend_name().to_string(),
                health: None,
                channels: None,
                active_config: None,
                video_frames_forwarded: 0,
                dropped_expired_feedback: 0,
                current_title_id: None,
                supervision: None,
            },
        }
    }
}

/// 执行 `NativeStreamCoordinator` 产出的 L1–L3 闭环恢复动作并写入决策 Trace。
/// 原生分层 Trace 单条 JSONL 记录字节硬上限（与 RFC G9 4096B 预算对齐）。
#[allow(dead_code)]
pub(crate) const NATIVE_TRACE_MAX_ROW_BYTES: usize = 4096;

/// 分层动态层：1Hz 六维健康快照增量字段（严格控制在 4096B 单条预算内）。
pub(crate) fn build_native_dynamic_health_payload(
    health: &xbox_native_rtc::NativeRtcHealthSnapshot,
    sup: &NativeSupervisionSnapshot,
    frames_forwarded: u64,
    input_sent: u64,
    input_refused: u64,
) -> serde_json::Value {
    let vp = sup.video_pipeline.as_ref();
    let payload = json!({
        "engine": "native",
        "layer": "dynamic",
        "connectionState": health.connection_state,
        "ownerState": sup.recovery_owner_state,
        "faultDomain": sup.recovery_rfc_fault_domain,
        "issueChain": sup.primary_issue_chain,
        "videoHealth": sup.video_health,
        "presentationHealth": sup.presentation_health,
        "networkPressure": sup.network_pressure,
        "displayStable": health.recovery.display_stable,
        "cleanAnchorCommitted": health.recovery.clean_anchor_committed,
        "inboundFpsAvg": sup.inbound_fps_avg,
        "decodeFpsAvg": sup.decode_fps_avg,
        "presentFpsAvg": sup.present_fps_avg,
        "lossAvg": sup.loss_avg,
        "framesReceived": health.stats.video_frames_received,
        "framesDecoded": health.stats.video_frames_decoded,
        "framesForwarded": frames_forwarded,
        "framesPresented": health.frames_presented,
        "packetsLost": health.stats.video_packets_lost,
        "videoPliCount": health.stats.video_pli_count,
        "videoNackCount": health.stats.video_nack_count,
        "rttMs": health.stats.current_rtt_ms,
        "jitterMs": health.stats.video_jitter_ms,
        "presentTailP95Ms": vp.map(|v| v.present_tail_p95_ms),
        "prepareCostP95Ms": vp.map(|v| v.prepare_cost_p95_ms),
        "srBackend": vp.map(|v| v.sr_active_backend.as_str()),
        "fgEnabled": vp.map(|v| v.fg_enabled),
        "fgMode": vp.map(|v| v.fg_mode.as_str()),
        "displayRefreshHz": vp.map(|v| v.display_refresh_hz),
        "sourceFpsEstimate": vp.and_then(|v| v.source_fps_estimate),
        "fgWorkHeight": vp.map(|v| v.fg_work_height),
        "fgDegradeLevel": vp.map(|v| v.fg_degrade_level),
        "fgOriginalPresentedCount": vp.map(|v| v.fg_original_presented_count),
        "fgGeneratedPresentedCount": vp.map(|v| v.fg_generated_presented_count),
        "fgGeneratedFailedCount": vp.map(|v| v.fg_generated_failed_count),
        "fgGpuMs": vp.map(|v| v.fg_last_gpu_ms),
        "recordingActive": health.stats.audio_playout.recording_active,
        "localAudioTrackBound": health.stats.audio_playout.local_audio_track_bound,
        "recoveryActions": sup.total_recovery_actions,
        "inputSent": input_sent,
        "inputRefused": input_refused,
    });
    debug_assert!(payload.to_string().len() < NATIVE_TRACE_MAX_ROW_BYTES);
    payload
}

fn execute_coordinator_action(
    active: &Arc<ActiveNativeRtcSession>,
    runtime_trace: &RuntimeTraceRecorderRef,
    app_handle: Option<&AppHandle>,
    action: &NativeRecoveryAction,
) {
    match action {
        NativeRecoveryAction::RequestKeyframe { reason } => {
            if let Some(pkt) = active.channels.lock().build_control_keyframe_request() {
                let _ = active
                    .session
                    .send_data_channel(pkt.channel, &pkt.payload, pkt.is_binary);
            }
            let pli = active.session.notify_video_decoder_error().unwrap_or(false);
            runtime_trace.record_decision(
                "native-rtc",
                "supervisionAction",
                Some(&active.session_id),
                json!({
                    "engine": "native",
                    "layer": "dynamic",
                    "level": "L1",
                    "action": "requestKeyframe",
                    "reason": reason,
                    "pliTriggered": pli,
                }),
            );
        }
        NativeRecoveryAction::SetAudioJitterMinDelayMs { target_ms } => {
            let (video_ms, audio_ms) = {
                let mut cfg = active.config.lock();
                cfg.jitter_and_trials.audio_jitter_min_delay_ms = *target_ms;
                (
                    cfg.jitter_and_trials.video_jitter_min_delay_ms,
                    cfg.jitter_and_trials.audio_jitter_min_delay_ms,
                )
            };
            let applied = active
                .session
                .set_jitter_buffer_min_delay_ms(video_ms, audio_ms)
                .is_ok();
            runtime_trace.record_decision(
                "native-rtc",
                "supervisionAction",
                Some(&active.session_id),
                json!({
                    "engine": "native",
                    "layer": "dynamic",
                    "level": "L1",
                    "action": "setAudioJitterMinDelayMs",
                    "targetMs": target_ms,
                    "applied": applied,
                }),
            );
        }
        NativeRecoveryAction::SetVideoJitterMinDelayMs { target_ms } => {
            let (video_ms, audio_ms) = {
                let mut cfg = active.config.lock();
                cfg.jitter_and_trials.video_jitter_min_delay_ms = *target_ms;
                (
                    cfg.jitter_and_trials.video_jitter_min_delay_ms,
                    cfg.jitter_and_trials.audio_jitter_min_delay_ms,
                )
            };
            let applied = active
                .session
                .set_jitter_buffer_min_delay_ms(video_ms, audio_ms)
                .is_ok();
            runtime_trace.record_decision(
                "native-rtc",
                "supervisionAction",
                Some(&active.session_id),
                json!({
                    "engine": "native",
                    "layer": "dynamic",
                    "level": "L1",
                    "action": "setVideoJitterMinDelayMs",
                    "targetMs": target_ms,
                    "applied": applied,
                }),
            );
        }
        NativeRecoveryAction::RebuildDisplayPipeline {
            render_epoch,
            reason,
        } => {
            if let Some(pkt) = active.channels.lock().build_control_keyframe_request() {
                let _ = active
                    .session
                    .send_data_channel(pkt.channel, &pkt.payload, pkt.is_binary);
            }
            let pli = active.session.notify_video_decoder_error().unwrap_or(false);
            runtime_trace.record_decision(
                "native-rtc",
                "supervisionAction",
                Some(&active.session_id),
                json!({
                    "engine": "native",
                    "layer": "dynamic",
                    "level": "L2",
                    "action": "rebuildDisplayPipeline",
                    "renderEpoch": render_epoch,
                    "reason": reason,
                    "pliTriggered": pli,
                }),
            );
        }
        NativeRecoveryAction::TriggerReconnect { reason } => {
            runtime_trace.record_decision(
                "native-rtc",
                "supervisionAction",
                Some(&active.session_id),
                json!({
                    "engine": "native",
                    "layer": "dynamic",
                    "level": "L3",
                    "action": "triggerReconnect",
                    "reason": reason,
                }),
            );
            if let Some(app) = app_handle {
                let _ = events::emit_native_rtc_event(
                    app,
                    &NativeRtcHostEvent::ReconnectRequested {
                        session_id: active.session_id.clone(),
                        reason: reason.clone(),
                    },
                );
            }
        }
    }
}

#[cfg(test)]
#[path = "service.test.rs"]
mod tests;
