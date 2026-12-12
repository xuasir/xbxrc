//! 跨后端原生 WebRTC 稳定数据类型（与 `native_video` 及 `xbox-streaming-protocol` 对齐）。

use serde::{Deserialize, Serialize};
use thiserror::Error;
use xbox_streaming_protocol::{
    XBOX_STREAM_CHAT_CHANNEL_LABEL, XBOX_STREAM_CONTROL_CHANNEL_LABEL,
    XBOX_STREAM_INPUT_CHANNEL_LABEL, XBOX_STREAM_MESSAGE_CHANNEL_LABEL,
};

/// 原生 WebRTC 统一错误类型。
#[derive(Debug, Error)]
pub enum NativeRtcError {
    #[error("无效参数: {0}")]
    InvalidArgument(String),
    #[error("无效会话状态: {0}")]
    InvalidState(String),
    #[error("后端尚未就绪或未启用: {0}")]
    BackendUnavailable(String),
    #[error("SDP 协商失败: {0}")]
    NegotiationFailed(String),
    #[error("DataChannel 操作失败 ({channel}): {reason}")]
    DataChannelFailed { channel: String, reason: String },
    #[error("底层 FFI 调用失败 (code={code}): {message}")]
    FfiError { code: i32, message: String },
}

pub type NativeRtcResult<T> = Result<T, NativeRtcError>;

/// 跨运行时语义化连接状态（与浏览器 DOM `RTCPeerConnectionState` 解耦）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum RtcConnectionState {
    #[default]
    New,
    Connecting,
    Connected,
    Disconnected,
    Failed,
    Closed,
}

impl RtcConnectionState {
    pub fn from_code(code: i32) -> Self {
        match code {
            0 => Self::New,
            1 => Self::Connecting,
            2 => Self::Connected,
            3 => Self::Disconnected,
            4 => Self::Failed,
            5 => Self::Closed,
            _ => Self::New,
        }
    }
}

/// Xbox 串流 4 条标准 DataChannel 标识。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum XboxDataChannelKind {
    Input,
    Control,
    Chat,
    Message,
}

impl XboxDataChannelKind {
    pub const ALL: [Self; 4] = [Self::Input, Self::Control, Self::Chat, Self::Message];

    pub fn label(self) -> &'static str {
        match self {
            Self::Input => XBOX_STREAM_INPUT_CHANNEL_LABEL,
            Self::Control => XBOX_STREAM_CONTROL_CHANNEL_LABEL,
            Self::Chat => XBOX_STREAM_CHAT_CHANNEL_LABEL,
            Self::Message => XBOX_STREAM_MESSAGE_CHANNEL_LABEL,
        }
    }

    pub fn from_label(label: &str) -> Option<Self> {
        match label {
            XBOX_STREAM_INPUT_CHANNEL_LABEL => Some(Self::Input),
            XBOX_STREAM_CONTROL_CHANNEL_LABEL => Some(Self::Control),
            XBOX_STREAM_CHAT_CHANNEL_LABEL => Some(Self::Chat),
            XBOX_STREAM_MESSAGE_CHANNEL_LABEL => Some(Self::Message),
            _ => None,
        }
    }

    pub fn as_id(self) -> u32 {
        match self {
            Self::Input => 0,
            Self::Control => 1,
            Self::Chat => 2,
            Self::Message => 3,
        }
    }

    pub fn from_id(id: u32) -> Option<Self> {
        match id {
            0 => Some(Self::Input),
            1 => Some(Self::Control),
            2 => Some(Self::Chat),
            3 => Some(Self::Message),
            _ => None,
        }
    }
}

/// DataChannel 状态。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DataChannelState {
    #[default]
    Connecting,
    Open,
    Closing,
    Closed,
}

impl DataChannelState {
    pub fn from_code(code: i32) -> Self {
        match code {
            0 => Self::Connecting,
            1 => Self::Open,
            2 => Self::Closing,
            3 => Self::Closed,
            _ => Self::Closed,
        }
    }
}

/// STUN/TURN ICE 服务器配置。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IceServerConfig {
    pub urls: Vec<String>,
    pub username: Option<String>,
    pub credential: Option<String>,
}

impl IceServerConfig {
    /// 与主线 `WebRtcTransport.ts` 对齐的默认 STUN 列表。
    pub fn default_xbox_stun_servers() -> Vec<Self> {
        [
            "stun:worldaz.relay.teams.microsoft.com:3478",
            "stun:stun.l.google.com:19302",
            "stun:stun1.l.google.com:19302",
            "stun:relay1.expressturn.com",
            "stun:relay2.expressturn.com",
            "stun:stun.kinesisvideo.us-east-1.amazonaws.com:443",
            "stun:stun.douyucdn.cn:18000",
        ]
        .into_iter()
        .map(|url| Self {
            urls: vec![url.to_string()],
            username: None,
            credential: None,
        })
        .collect()
    }
}

/// ICE 候选描述。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IceCandidateInit {
    pub candidate: String,
    pub sdp_mid: Option<String>,
    pub sdp_mline_index: Option<i32>,
}

/// H.264 帧级包到达时序事实（来自 libwebrtc `EncodedImage::PacketInfos()`，浏览器黑盒不可见）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoPacketTiming {
    /// 组成该帧的 RTP 包数量（0 表示底层未提供 PacketInfos）。
    pub packet_count: u32,
    /// 首包到达单调时间（ms，相对于会话或进程单调时钟；-1 表示未知）。
    pub first_packet_received_ms: f64,
    /// 尾包到达单调时间（ms；-1 表示未知）。
    pub last_packet_received_ms: f64,
    /// 进入透传解码器回调的单调时间（ms）。
    pub decoder_ingress_ms: f64,
}

impl VideoPacketTiming {
    /// 首包到尾包的组帧跨度（ms）。
    pub fn assembly_span_ms(&self) -> Option<f64> {
        if self.packet_count > 0
            && self.first_packet_received_ms >= 0.0
            && self.last_packet_received_ms >= self.first_packet_received_ms
        {
            Some(self.last_packet_received_ms - self.first_packet_received_ms)
        } else {
            None
        }
    }
}

/// 透传型 `EncodedBridgeVideoDecoder` 输出的完整 H.264 编码帧。
/// 字段语义与 `native_video` 的 `EncodedAccessUnit` / `PresentReceipt` 直接对齐。
#[derive(Clone, Debug, PartialEq)]
pub struct EncodedVideoFrame {
    /// 本会话单调递增帧序号（避免受 RTP 回绕影响）。
    pub local_frame_id: u64,
    /// 原始 32-bit 90kHz RTP timestamp（Xbox `serverDataKey` 原值，0 亦合法）。
    pub rtp_timestamp: u32,
    /// 媒体流 SSRC。
    pub ssrc: u32,
    /// 是否关键帧（IDR）。
    pub is_keyframe: bool,
    /// 帧编码尺寸（来自 EncodedImage，0 表示需从 SPS 解析）。
    pub encoded_width: u32,
    pub encoded_height: u32,
    /// 量化参数（<0 表示未知）。
    pub qp: i32,
    /// 精确包级到达与入站时间。
    pub timing: VideoPacketTiming,
    /// Annex-B 起始码格式（`00 00 00 01`）的完整 H.264 访问单元字节。
    pub annex_b_payload: Vec<u8>,
}

impl EncodedVideoFrame {
    /// 转换为 4 字节大端长度前缀（AVCC/HVCC 风格）的 NAL 访问单元，直接匹配
    /// `native_video::NativeVideoBackend::decode_frame` 所需格式。
    pub fn to_length_prefixed_nalus(&self) -> Vec<u8> {
        annex_b_to_length_prefixed(&self.annex_b_payload)
    }
}

/// 将 Annex-B (`00 00 01` / `00 00 00 01`) 字节流转换为 4 字节大端长度前缀格式。
pub fn annex_b_to_length_prefixed(input: &[u8]) -> Vec<u8> {
    let mut nal_ranges: Vec<(usize, usize)> = Vec::new();
    let len = input.len();
    let mut i = 0usize;
    let mut current_start: Option<usize> = None;

    while i < len {
        let start_code_len = if i + 3 < len
            && input[i] == 0
            && input[i + 1] == 0
            && input[i + 2] == 0
            && input[i + 3] == 1
        {
            4
        } else if i + 2 < len && input[i] == 0 && input[i + 1] == 0 && input[i + 2] == 1 {
            3
        } else {
            0
        };

        if start_code_len > 0 {
            if let Some(start) = current_start {
                if i > start {
                    nal_ranges.push((start, i));
                }
            }
            i += start_code_len;
            current_start = Some(i);
        } else {
            i += 1;
        }
    }

    if let Some(start) = current_start {
        if len > start {
            nal_ranges.push((start, len));
        }
    } else if !input.is_empty() {
        // 输入不含 Annex-B 起始码时，按单个原始 NAL 封装。
        nal_ranges.push((0, len));
    }

    let total_size: usize = nal_ranges.iter().map(|(s, e)| 4 + (e - s)).sum();
    let mut out = Vec::with_capacity(total_size);
    for (start, end) in nal_ranges {
        let nal = &input[start..end];
        out.extend_from_slice(&(nal.len() as u32).to_be_bytes());
        out.extend_from_slice(nal);
    }
    out
}

/// DataChannel 收到的消息。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DataChannelMessage {
    pub channel: XboxDataChannelKind,
    pub is_binary: bool,
    pub data: Vec<u8>,
}

/// 音频模块与播放时延观测。
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AudioPlayoutTelemetry {
    /// 当前是否已初始化物理录音设备（默认关麦必须保持 `false` 防蓝牙 HFP 降质）。
    pub recording_initialized: bool,
    /// 当前是否处于录音采集态。
    pub recording_active: bool,
    /// 当前是否已按需创建并绑定本地上行麦克风 AudioTrack。
    #[serde(default)]
    pub local_audio_track_bound: bool,
    /// 当前播放管线是否激活。
    pub playout_active: bool,
    /// 音频设备模块上报的播放延迟（ms）。
    pub playout_delay_ms: u32,
    /// 静音状态。
    pub muted: bool,
    /// 播放音量（0.0..=1.0）。
    pub volume: f32,
}

/// WebRTC 标准统计快照（来自 `RTCStatsCollector` + 透传桥本地计数）。
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RtcStatsSnapshot {
    pub captured_at_ms: f64,
    pub connection_state: RtcConnectionState,
    pub video_packets_received: u64,
    pub video_packets_lost: i64,
    pub video_bytes_received: u64,
    pub video_frames_received: u64,
    pub video_frames_decoded: u64,
    pub video_frames_dropped: u64,
    pub video_key_frames_decoded: u64,
    pub video_pli_count: u64,
    pub video_nack_count: u64,
    pub video_jitter_ms: f64,
    pub video_jitter_buffer_delay_ms: f64,
    pub video_jitter_buffer_emitted_count: u64,
    pub audio_packets_received: u64,
    pub audio_packets_lost: i64,
    pub audio_bytes_received: u64,
    pub audio_jitter_ms: f64,
    pub audio_concealed_samples: u64,
    pub audio_total_samples_received: u64,
    pub current_rtt_ms: Option<f64>,
    pub available_incoming_bitrate_bps: Option<f64>,
    pub selected_candidate_pair_id: Option<String>,
    pub audio_playout: AudioPlayoutTelemetry,
    pub input_channel_buffered_bytes: u64,
}

/// 原生 WebRTC 推送给上层的异步事件。
#[derive(Clone, Debug)]
pub enum RtcEvent {
    ConnectionStateChanged(RtcConnectionState),
    IceCandidate(IceCandidateInit),
    DataChannelStateChanged {
        channel: XboxDataChannelKind,
        state: DataChannelState,
    },
    DataChannelMessage(DataChannelMessage),
    EncodedVideoFrame(EncodedVideoFrame),
    Warning {
        code: String,
        message: String,
    },
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn converts_annex_b_with_3_and_4_byte_start_codes() {
        let annex_b = vec![
            0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1f, // SPS (4B)
            0x00, 0x00, 0x01, 0x68, 0xce, 0x3c, 0x80, // PPS (4B)
            0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, // IDR (3B)
        ];
        let avcc = annex_b_to_length_prefixed(&annex_b);
        assert_eq!(
            avcc,
            vec![
                0, 0, 0, 4, 0x67, 0x42, 0x00, 0x1f, //
                0, 0, 0, 4, 0x68, 0xce, 0x3c, 0x80, //
                0, 0, 0, 3, 0x65, 0x88, 0x84,
            ]
        );
    }

    #[test]
    fn packet_timing_calculates_assembly_span() {
        let timing = VideoPacketTiming {
            packet_count: 12,
            first_packet_received_ms: 100.5,
            last_packet_received_ms: 103.25,
            decoder_ingress_ms: 103.5,
        };
        assert_eq!(timing.assembly_span_ms(), Some(2.75));
    }
}
