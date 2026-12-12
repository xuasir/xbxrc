//! PC 原生 WebRTC 接收与传输核心 crate。
//!
//! 架构定位：
//! - 以预编译 `libwebrtc` 为成熟接收/传输保底引擎（`--features libwebrtc`）；
//! - 经由极薄 C ABI `EncodedBridgeVideoDecoder` 将完整 H.264 帧与 `PacketInfos`
//!   直喂 `native_video` 硬解与上屏管线；
//! - 完整预置 6 个可控切入点，首版默认保持标准保守行为，后续基于实机 trace 逐项细调。

pub mod backend;
pub mod channels;
pub mod controls;
pub mod diagnostics;
pub mod sdp;
pub mod types;

#[cfg(feature = "libwebrtc")]
pub mod libwebrtc_backend;

pub use backend::{MockRtcBackend, NativeRtcBackend, NativeRtcSession, RtcEventCallback};
pub use channels::{
    InboundChannelEvent, OutboundChannelPacket, XboxChannelCoordinator, XboxChannelStateSnapshot,
};
pub use controls::{
    AudioControl, AudioDeviceMode, DataChannelControl, DecoderAckMode, DiagnosticsControl,
    EncodedBridgeControl, JitterAndTrialsControl, RtcSessionConfig, SdpAndFeedbackControl,
};
pub use diagnostics::{
    NativeRtcHealthSnapshot, RecoveryLedgerSummary, ReferenceChainObservation,
    RtcDiagnosticsTracker,
};
pub use sdp::{apply_offer_sdp_policy, normalize_remote_ice_candidate, NormalizedIceCandidate};
pub use types::{
    annex_b_to_length_prefixed, AudioPlayoutTelemetry, DataChannelMessage, DataChannelState,
    EncodedVideoFrame, IceCandidateInit, IceServerConfig, NativeRtcError, NativeRtcResult,
    RtcConnectionState, RtcEvent, RtcStatsSnapshot, VideoPacketTiming, XboxDataChannelKind,
};
pub use xbox_streaming_protocol::{
    decode_xbox_rumble_packet, encode_xbox_gamepad_input_packet, encode_xbox_mkb_input_packet,
    XboxGamepadInputFrame, XboxKeyboardInputFrame, XboxMouseInputFrame, XboxRumblePacketEffect,
    XboxStreamFrameMetadata,
};

#[cfg(feature = "libwebrtc")]
pub use libwebrtc_backend::LibWebRtcBackend;

/// 返回当前构建默认可用的原生 WebRTC 后端。
pub fn default_native_backend() -> Box<dyn NativeRtcBackend> {
    #[cfg(feature = "libwebrtc")]
    {
        Box::new(LibWebRtcBackend::new())
    }
    #[cfg(not(feature = "libwebrtc"))]
    {
        Box::new(MockRtcBackend::new())
    }
}

/// 指示当前编译是否已静态链接真实预编译 `libwebrtc`。
pub const fn is_libwebrtc_linked() -> bool {
    cfg!(feature = "libwebrtc")
}
