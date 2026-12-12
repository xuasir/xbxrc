use serde::{Deserialize, Serialize};
use xbox_native_rtc::{
    EncodedVideoFrame, NativeRtcHealthSnapshot, RtcConnectionState, RtcSessionConfig,
    XboxChannelStateSnapshot, XboxDataChannelKind, XboxStreamFrameMetadata,
};

/// 下游原生视频解码管线（`native_video`）的编码帧接收抽象。
///
/// 该 trait 与 `codex/macos-hybrid-present` 的 `NativeVideoBackend::decode_frame` 合同对齐：
/// - `frame.annex_b_payload`：供 Windows D3D11/MediaFoundation 或通用解码器直接消费；
/// - `frame.to_length_prefixed_nalus()`：供 macOS VideoToolbox（`CMVideoFormatDescription` + AVCC）消费；
/// - `frame.timing`：携带 RTP 首个/末个包接收时间与重组跨度，供呈现回执与端到端延迟归因。
pub trait EncodedVideoSink: Send + Sync {
    fn on_encoded_video_frame(&self, session_id: &str, frame: EncodedVideoFrame);
}

/// 未装配原生视频管线时的默认空接收器（避免热路径判空分支）。
#[derive(Debug, Default)]
pub struct NoopEncodedVideoSink;

impl EncodedVideoSink for NoopEncodedVideoSink {
    fn on_encoded_video_frame(&self, _session_id: &str, _frame: EncodedVideoFrame) {}
}

/// `input` 通道二进制下行接收器（供 `input_bridge` 零 IPC 消费主机四路震动指令）。
pub trait InputBinarySink: Send + Sync {
    fn on_input_binary(&self, session_id: &str, payload: &[u8]);
}

/// 未装配原生输入桥接时的默认空接收器。
#[derive(Debug, Default)]
pub struct NoopInputBinarySink;

impl InputBinarySink for NoopInputBinarySink {
    fn on_input_binary(&self, _session_id: &str, _payload: &[u8]) {}
}

/// 来自 `native_video` 管线的进程内摘要诊断（用于六维监督与 UI 面板投影）。
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeVideoDiagnosticsSummary {
    pub render_epoch: u32,
    pub surface_revision: u32,
    pub overlay_visible: bool,
    pub sr_active_backend: String,
    pub source_fps_estimate: Option<f64>,
    pub source_gap_count: u64,
    pub display_refresh_hz: u32,
    pub present_tail_p95_ms: f64,
    pub prepare_cost_p95_ms: f64,
    pub allocated_texture_bytes: u64,
    pub texture_budget_bytes: u64,
    pub fg_enabled: bool,
    pub fg_mode: String,
    pub fg_work_height: u32,
    pub fg_degrade_level: u8,
    pub fg_generated_presented_count: u64,
    pub fg_original_presented_count: u64,
    pub fg_generated_failed_count: u64,
    pub fg_last_gpu_ms: f64,
}

/// 进程内视频管线诊断数据源抽象（避免 `native_rtc` 强依赖 `native-video` feature）。
pub trait NativeVideoDiagnosticsSource: Send + Sync {
    fn current_diagnostics(&self) -> Option<NativeVideoDiagnosticsSummary>;
}

/// 统一恢复动作分级（与 RFC L0–L3 对齐）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "UPPERCASE")]
pub enum NativeRecoveryLevel {
    L0,
    L1,
    L2,
    L3,
}

/// `NativeStreamCoordinator` 输出的可执行恢复动作。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
pub enum NativeRecoveryAction {
    /// L1：冷却门控 RTCP PLI + 控制通道关键帧请求。
    RequestKeyframe { reason: String },
    /// L1：音频抖动缓冲动态调整（`None` 表示恢复默认自适应）。
    SetAudioJitterMinDelayMs { target_ms: Option<f64> },
    /// L1：视频抖动缓冲动态调整（`None` 表示恢复默认自适应）。
    SetVideoJitterMinDelayMs { target_ms: Option<f64> },
    /// L2：显示/解码管线软重建（强制锚点刷新与表面重置）。
    RebuildDisplayPipeline { render_epoch: u32, reason: String },
    /// L3：传输断链或供给彻底停滞，请求 ICE Restart / 会话重连。
    TriggerReconnect { reason: String },
}

/// 纯原生六维权威监督快照（由 `xbox_streaming::RuntimeSupervisionState` 唯一裁决）。
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeSupervisionSnapshot {
    pub recovery_owner_state: String,
    pub recovery_rfc_fault_domain: String,
    pub primary_issue_chain: String,
    pub video_health: String,
    pub presentation_health: String,
    pub network_pressure: String,
    pub stall_threshold_ms: u64,
    pub decode_pressure_sustained_ms: u64,
    pub has_inbound_progress: bool,
    pub display_recovery_active: bool,
    pub connection_recovery_active: bool,
    pub connection_recovery_exhausted: bool,
    pub active_audio_jitter_min_ms: Option<f64>,
    pub active_video_jitter_min_ms: Option<f64>,
    pub last_action_level: Option<NativeRecoveryLevel>,
    pub last_action_kind: Option<String>,
    pub last_action_reason: Option<String>,
    pub total_recovery_actions: u64,
    pub inbound_fps_avg: Option<f64>,
    pub decode_fps_avg: Option<f64>,
    pub present_fps_avg: Option<f64>,
    pub loss_avg: Option<f64>,
    pub rtt_ms_avg: Option<f64>,
    pub jitter_ms_avg: Option<f64>,
    pub video_pipeline: Option<NativeVideoDiagnosticsSummary>,
}

/// 查询原生 WebRTC 宿主能力快照。
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcCapabilitiesResult {
    pub backend_name: String,
    pub libwebrtc_linked: bool,
    pub controls_default_conservative: bool,
    pub supported_targets: Vec<String>,
}

/// 启动原生 WebRTC 会话的请求参数。
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcStartParams {
    /// 对应 `StreamingService::start_session` 产出的会话 ID。
    pub session_id: String,
    /// 可选通道名（如 `xhome` / `xcloud`），默认按 `StreamingService` 规则透传。
    #[serde(default)]
    pub channel: Option<String>,
    /// 视口宽度（用于 `message` 通道首包握手及 `dimensionschanged`）。
    #[serde(default = "default_viewport_width")]
    pub viewport_width: u32,
    /// 视口高度。
    #[serde(default = "default_viewport_height")]
    pub viewport_height: u32,
    /// 是否自动通过 `StreamingService` 执行 `exchange_offer` + Trickle ICE 轮询（默认 `true`）。
    #[serde(default = "default_true")]
    pub auto_signal: bool,
    /// 可选显式远端 Answer SDP（当 `auto_signal = false` 时用于外部信令或离线测试）。
    #[serde(default)]
    pub remote_answer_sdp: Option<String>,
    /// 可选会话配置覆盖；不传时按 `ConfigProvider` 用户偏好 + 6 项切入点保守默认装配。
    #[serde(default)]
    pub config: Option<RtcSessionConfig>,
}

fn default_viewport_width() -> u32 {
    1920
}

fn default_viewport_height() -> u32 {
    1080
}

fn default_true() -> bool {
    true
}

/// 启动原生 WebRTC 会话的结果。
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcStartResult {
    pub session_id: String,
    pub backend_name: String,
    pub local_offer_sdp: String,
    pub remote_answer_applied: bool,
    pub connection_state: RtcConnectionState,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcCloseParams {
    #[serde(default)]
    pub session_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcCloseResult {
    pub closed: bool,
    pub session_id: Option<String>,
}

/// 运行期热更新可控切入点参数（仅修改传入的非 `None` 字段）。
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcUpdateControlsParams {
    /// 切入点 #2：视频 JitterBuffer 最小延迟（毫秒）；`Some(None)` 表示恢复 libwebrtc 默认自适应。
    #[serde(default)]
    pub video_jitter_min_delay_ms: Option<Option<f64>>,
    /// 切入点 #2：音频 JitterBuffer 最小延迟（毫秒）；`Some(None)` 表示恢复 libwebrtc 默认自适应。
    #[serde(default)]
    pub audio_jitter_min_delay_ms: Option<Option<f64>>,
    /// 切入点 #5：麦克风开关（开启/关闭 Guarded ADM 录音放行）。
    #[serde(default)]
    pub microphone_enabled: Option<bool>,
    /// 切入点 #5：音频输出静音开关。
    #[serde(default)]
    pub audio_muted: Option<bool>,
    /// 切入点 #5：音频输出音量（0.0..=1.0）。
    #[serde(default)]
    pub audio_volume: Option<f32>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcSetMicParams {
    pub enabled: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcSendInputParams {
    /// 38 字节 Xbox 手柄二进制报文（将按切入点 #4 自动合批附带 28B 原帧反馈）。
    pub payload: Vec<u8>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcGamepadChangedParams {
    pub added: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcSendTransactionParams {
    pub id: String,
    pub data: serde_json::Value,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcSendTextParams {
    pub id: String,
    pub text: String,
}

/// 原帧渲染回执 DTO（映射到 `xbox_streaming_protocol::XboxStreamFrameMetadata`）。
#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcRenderedFrameMetadata {
    pub server_data_key: u32,
    pub arrival_time_ms: f64,
    pub submitted_time_ms: f64,
    pub decoded_time_ms: f64,
    pub rendered_time_ms: f64,
}

impl From<NativeRtcRenderedFrameMetadata> for XboxStreamFrameMetadata {
    fn from(value: NativeRtcRenderedFrameMetadata) -> Self {
        Self {
            server_data_key: value.server_data_key,
            arrival_time_ms: value.arrival_time_ms,
            submitted_time_ms: value.submitted_time_ms,
            decoded_time_ms: value.decoded_time_ms,
            rendered_time_ms: value.rendered_time_ms,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcReportRenderedFrameParams {
    pub metadata: NativeRtcRenderedFrameMetadata,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcUpdateViewportParams {
    pub width: u32,
    pub height: u32,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcRequestKeyframeParams {
    #[serde(default)]
    pub reason: Option<String>,
}

/// 原生 WebRTC 宿主只读观测快照。
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRtcSnapshotResult {
    pub active_session_id: Option<String>,
    pub backend_name: String,
    pub health: Option<NativeRtcHealthSnapshot>,
    pub channels: Option<XboxChannelStateSnapshot>,
    pub active_config: Option<RtcSessionConfig>,
    pub video_frames_forwarded: u64,
    pub dropped_expired_feedback: u64,
    pub current_title_id: Option<String>,
    pub supervision: Option<NativeSupervisionSnapshot>,
}

/// 供 `events.rs` 发射的结构化事件。
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
pub enum NativeRtcHostEvent {
    ConnectionStateChanged {
        session_id: String,
        state: RtcConnectionState,
    },
    DataChannelStateChanged {
        session_id: String,
        channel: XboxDataChannelKind,
        state: xbox_native_rtc::DataChannelState,
    },
    HealthSnapshot {
        session_id: String,
        health: NativeRtcHealthSnapshot,
        channels: XboxChannelStateSnapshot,
        video_frames_forwarded: u64,
        supervision: Option<NativeSupervisionSnapshot>,
    },
    ReconnectRequested {
        session_id: String,
        reason: String,
    },
    TitleInfoChanged {
        session_id: String,
        title_id_hex: String,
        title_id: Option<u32>,
    },
    SystemUiTransaction {
        session_id: String,
        id: String,
        target: String,
        content: String,
    },
    Warning {
        session_id: String,
        code: String,
        message: String,
    },
    MenuWakeRequested {
        session_id: String,
        target: String,
    },
    SessionClosed {
        session_id: String,
    },
}
