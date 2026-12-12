//! 6 个可控切入点的配置与保守默认契约。
//!
//! 设计原则（遵循用户决策）：
//! - 所有 6 个可控切入点完整建立配置接口、运行时钩子与诊断观测；
//! - `Default` 参数严格保持 `libwebrtc` 标准保守保底行为（零激进魔改），
//!   待真流采集六维 trace 后再逐项按证据细调。

use serde::{Deserialize, Serialize};

use crate::types::{IceServerConfig, NativeRtcError, NativeRtcResult};

/// 切入点 1：透传型 `EncodedBridgeVideoDecoder` 的解码回执模式。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DecoderAckMode {
    /// 默认保守模式：在将完整编码帧透传给 `native_video` 后，立即向 libwebrtc 回调
    /// 极轻 `1x1` I420 占位帧，确保 libwebrtc 内部 `frames_decoded`/timing/stats 正常推进。
    #[default]
    LightweightPlaceholder,
    /// 异步真实硬解回执模式（后续细调项）：等待 `native_video` 硬件解码完成后再反馈。
    ExternalAsyncAck,
    /// 静默模式（仅诊断/实验用）：不回调 `DecodedImageCallback`。
    None,
}

/// 切入点 1 配置：编码帧出口边界与解码错误反压。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EncodedBridgeControl {
    pub ack_mode: DecoderAckMode,
    /// 当 `native_video` 上报硬解错误时，向 libwebrtc 返回 `WEBRTC_VIDEO_CODEC_ERROR`
    /// 触发标准 PLI 恢复的最小冷却间隔（ms）。默认 500 ms，避免关键帧请求风暴。
    pub decoder_error_pli_cooldown_ms: u32,
}

impl Default for EncodedBridgeControl {
    fn default() -> Self {
        Self {
            ack_mode: DecoderAckMode::LightweightPlaceholder,
            decoder_error_pli_cooldown_ms: 500,
        }
    }
}

/// 切入点 2 配置：Jitter Buffer 延迟目标与 FieldTrials。
/// 默认全为 `None` / 空串，100% 沿用 libwebrtc 标准保底策略，后续按实测细调。
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JitterAndTrialsControl {
    /// 视频接收端最小抖动缓冲目标（ms），`None` 表示遵循 libwebrtc 默认。
    pub video_jitter_min_delay_ms: Option<f64>,
    /// 音频接收端最小抖动缓冲目标（ms），`None` 表示遵循 libwebrtc 默认。
    pub audio_jitter_min_delay_ms: Option<f64>,
    /// 官方 FieldTrials 字符串（例如 `"WebRTC-ZeroPlayoutDelay/min_pacing:0ms/"`）。
    /// 默认空字符串（不注入任何实验开关）。
    pub field_trials: String,
}

/// 切入点 3 配置：SDP 协商控制与 Xbox 逐帧反馈策略。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SdpAndFeedbackControl {
    /// 优先排序的 H.264 profile（空则保持默认 High > Main > Baseline 排序）。
    pub preferred_h264_profiles: Vec<String>,
    /// 可选视频码率上限（kbps），`None` 不改写 `b=AS`。
    pub max_video_bitrate_kbps: Option<u32>,
    /// 可选 H.264 `max-fs`（宏块数），`None` 不注入。
    pub max_frame_size_macroblocks: Option<u32>,
    /// 可选 H.264 `max-fps`，`None` 不注入。
    pub max_frame_rate: Option<u32>,
    /// 音频通道偏好（2 = Stereo，1 = Mono）。
    pub audio_channels: u8,
    /// 是否启用 Xbox 28B 帧反馈防分辨率降档调整（默认 `false` 保持原始观测）。
    pub prevent_resolution_drops: bool,
}

impl Default for SdpAndFeedbackControl {
    fn default() -> Self {
        Self {
            preferred_h264_profiles: vec!["4d00".to_string(), "42e0".to_string()],
            max_video_bitrate_kbps: None,
            max_frame_size_macroblocks: None,
            max_frame_rate: None,
            audio_channels: 2,
            prevent_resolution_drops: false,
        }
    }
}

/// 切入点 4 配置：DataChannel 优先级与背压阈值。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DataChannelControl {
    /// 输入通道发送缓冲高水位告警阈值（字节）。
    pub input_high_watermark_bytes: u64,
    /// Metadata 反馈包超过该年龄后丢弃（ms，与主线 100 ms 契约一致）。
    pub feedback_max_age_ms: u32,
}

impl Default for DataChannelControl {
    fn default() -> Self {
        Self {
            input_high_watermark_bytes: 64 * 1024,
            feedback_max_age_ms: 100,
        }
    }
}

/// 音频模块模式。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AudioDeviceMode {
    /// 系统原生音频设备（macOS CoreAudio / Windows WASAPI）+ 关麦录音守卫。
    #[default]
    SystemGuarded,
    /// 哑音频设备（无声卡 CI 与自动化回环测试使用，零音频硬件依赖）。
    Dummy,
}

/// 切入点 5 配置：可控音频模块（防蓝牙 HFP 降质）。
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AudioControl {
    pub device_mode: AudioDeviceMode,
    /// 是否启用麦克风采集。默认 `false`：关麦态绝不初始化物理录音设备，根治蓝牙 HFP 降质。
    pub microphone_enabled: bool,
    /// 是否关闭下行语音前处理（AEC/NS/AGC），避免破坏游戏音质。
    pub disable_audio_processing: bool,
    /// 初始静音。
    pub muted: bool,
    /// 初始播放音量（0.0..=1.0）。
    pub volume: f32,
}

impl Default for AudioControl {
    fn default() -> Self {
        Self {
            device_mode: AudioDeviceMode::SystemGuarded,
            microphone_enabled: false,
            disable_audio_processing: true,
            muted: false,
            volume: 1.0,
        }
    }
}

/// 切入点 6 配置：只读观测与六维诊断采样。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiagnosticsControl {
    /// RTCStats 采样周期（ms）。
    pub stats_interval_ms: u32,
    /// 判定 DisplayStable 所需的连续原帧时长（ms）。
    pub display_stable_window_ms: u32,
}

impl Default for DiagnosticsControl {
    fn default() -> Self {
        Self {
            stats_interval_ms: 250,
            display_stable_window_ms: 2000,
        }
    }
}

/// 原生 WebRTC 会话完整配置（整合 ICE + 6 个可控切入点）。
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RtcSessionConfig {
    pub session_id: String,
    pub ice_servers: Vec<IceServerConfig>,
    pub viewport_width: u32,
    pub viewport_height: u32,
    pub encoded_bridge: EncodedBridgeControl,
    pub jitter_and_trials: JitterAndTrialsControl,
    pub sdp_and_feedback: SdpAndFeedbackControl,
    pub data_channel: DataChannelControl,
    pub audio: AudioControl,
    pub diagnostics: DiagnosticsControl,
}

impl Default for RtcSessionConfig {
    fn default() -> Self {
        Self {
            session_id: "default-session".to_string(),
            ice_servers: IceServerConfig::default_xbox_stun_servers(),
            viewport_width: 1920,
            viewport_height: 1080,
            encoded_bridge: EncodedBridgeControl::default(),
            jitter_and_trials: JitterAndTrialsControl::default(),
            sdp_and_feedback: SdpAndFeedbackControl::default(),
            data_channel: DataChannelControl::default(),
            audio: AudioControl::default(),
            diagnostics: DiagnosticsControl::default(),
        }
    }
}

impl RtcSessionConfig {
    /// 校验 6 个切入点配置合法性，阻断非法 FieldTrials 或越界数值传入底层 C++。
    pub fn validate(&self) -> NativeRtcResult<()> {
        if self.session_id.trim().is_empty() {
            return Err(NativeRtcError::InvalidArgument(
                "session_id 不能为空".to_string(),
            ));
        }
        if let Some(delay) = self.jitter_and_trials.video_jitter_min_delay_ms {
            if !delay.is_finite() || !(0.0..=10_000.0).contains(&delay) {
                return Err(NativeRtcError::InvalidArgument(format!(
                    "video_jitter_min_delay_ms 越界: {delay}"
                )));
            }
        }
        if let Some(delay) = self.jitter_and_trials.audio_jitter_min_delay_ms {
            if !delay.is_finite() || !(0.0..=10_000.0).contains(&delay) {
                return Err(NativeRtcError::InvalidArgument(format!(
                    "audio_jitter_min_delay_ms 越界: {delay}"
                )));
            }
        }
        let trials = self.jitter_and_trials.field_trials.trim();
        if !trials.is_empty() && !is_valid_field_trials_syntax(trials) {
            return Err(NativeRtcError::InvalidArgument(format!(
                "field_trials 语法非法（必须成对 Key/Value/ 并以 `/` 结尾）: {trials}"
            )));
        }
        if !self.audio.volume.is_finite() || !(0.0..=1.0).contains(&self.audio.volume) {
            return Err(NativeRtcError::InvalidArgument(format!(
                "audio.volume 越界: {}",
                self.audio.volume
            )));
        }
        if !(1..=2).contains(&self.sdp_and_feedback.audio_channels) {
            return Err(NativeRtcError::InvalidArgument(format!(
                "audio_channels 仅支持 1 或 2: {}",
                self.sdp_and_feedback.audio_channels
            )));
        }
        Ok(())
    }
}

/// 校验 libwebrtc FieldTrials 字符串格式：`TrialA/GroupA/TrialB/GroupB/`。
pub fn is_valid_field_trials_syntax(trials: &str) -> bool {
    if trials.is_empty() {
        return true;
    }
    if !trials.ends_with('/') {
        return false;
    }
    let parts: Vec<&str> = trials[..trials.len() - 1].split('/').collect();
    if parts.len() % 2 != 0 {
        return false;
    }
    parts.iter().all(|part| !part.is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_keep_libwebrtc_standard_behavior_and_bluetooth_guard() {
        let cfg = RtcSessionConfig::default();
        assert!(cfg.validate().is_ok());
        // 切入点 2 默认不覆盖 jitter 与 field_trials，交由 libwebrtc 标准保底。
        assert_eq!(cfg.jitter_and_trials.video_jitter_min_delay_ms, None);
        assert_eq!(cfg.jitter_and_trials.audio_jitter_min_delay_ms, None);
        assert!(cfg.jitter_and_trials.field_trials.is_empty());
        // 切入点 3 默认不强制降档策略。
        assert!(!cfg.sdp_and_feedback.prevent_resolution_drops);
        // 切入点 5 默认关麦不启录音防蓝牙 HFP。
        assert!(!cfg.audio.microphone_enabled);
        assert!(cfg.audio.disable_audio_processing);
    }

    #[test]
    fn validates_field_trials_syntax() {
        assert!(is_valid_field_trials_syntax(""));
        assert!(is_valid_field_trials_syntax(
            "WebRTC-ZeroPlayoutDelay/min_pacing:0ms/"
        ));
        assert!(!is_valid_field_trials_syntax(
            "WebRTC-ZeroPlayoutDelay/Enabled"
        ));
        assert!(!is_valid_field_trials_syntax("OnlyKey/"));
    }
}
