//! PC 原生 WebRTC 宿主接入模块（`--features native-rtc` / `--features native-rtc-libwebrtc`）。
//!
//! 职责边界：
//! - 复用 `mods::streaming::StreamingService` 完成 Xbox Offer/Answer 与 Trickle ICE 信令交互；
//! - 将 `crates/xbox-native-rtc` 产出的 H.264 编码帧通过 `EncodedVideoSink` 零拷贝转发到下游 `native_video`；
//! - 通过 `input_bridge` 将 `ohmygamepad` 与 `native_rtc` 进程内双向直连（手柄输入 + 四路震动 + 热插拔）；
//! - 驱动 4 条 Xbox DataChannel 协议握手、`/titleinfo`、`TransactionStart` 与 28B 原帧反馈，
//!   并将可诊断健康快照写入 `runtime_trace`；
//! - 保持全部 6 项可控切入点的保守默认策略，并提供运行期热更新与安全退出清理。

pub mod coordinator;
pub mod events;
#[cfg(feature = "native-gamepad")]
pub mod input_bridge;
pub mod rpc;
pub mod runtime_state;
pub mod service;
pub mod types;
#[cfg(feature = "native-hybrid")]
pub mod video_bridge;

pub use coordinator::NativeStreamCoordinator;
#[cfg(feature = "native-gamepad")]
pub use input_bridge::attach_native_gamepad_pipeline;
pub use service::{NativeRtcService, NativeRtcServiceRef};
pub use types::{
    EncodedVideoSink, InputBinarySink, NativeRecoveryAction, NativeRecoveryLevel,
    NativeRtcCapabilitiesResult, NativeRtcCloseParams, NativeRtcCloseResult,
    NativeRtcGamepadChangedParams, NativeRtcRenderedFrameMetadata,
    NativeRtcReportRenderedFrameParams, NativeRtcRequestKeyframeParams, NativeRtcSendInputParams,
    NativeRtcSendTextParams, NativeRtcSendTransactionParams, NativeRtcSetMicParams,
    NativeRtcSnapshotResult, NativeRtcStartParams, NativeRtcStartResult,
    NativeRtcUpdateControlsParams, NativeRtcUpdateViewportParams, NativeSupervisionSnapshot,
    NativeVideoDiagnosticsSource, NativeVideoDiagnosticsSummary, NoopEncodedVideoSink,
    NoopInputBinarySink,
};
#[cfg(feature = "native-hybrid")]
pub use video_bridge::attach_native_video_pipeline;
