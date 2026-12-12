//! 稳定 `NativeRtcBackend` / `NativeRtcSession` Trait 与离线 `MockRtcBackend`。
//!
//! 通过该抽象层把 Xbox 协议、SDP 策略、诊断投影和宿主生命周期与底层 WebRTC 引擎解耦：
//! - 生产主线默认装配 `LibWebRtcBackend`（`--features libwebrtc`）；
//! - 离线单测与双端检查使用 `MockRtcBackend`；
//! - 未来如需实验对照 `str0m` 等纯 Rust 后端，只需实现本 Trait 即可零改动替换。

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use parking_lot::Mutex;

use crate::controls::RtcSessionConfig;
use crate::types::{
    AudioPlayoutTelemetry, DataChannelState, IceCandidateInit, NativeRtcError, NativeRtcResult,
    RtcConnectionState, RtcEvent, RtcStatsSnapshot, XboxDataChannelKind,
};

/// 上层事件回调（保持轻快、非阻塞）。
pub type RtcEventCallback = Arc<dyn Fn(RtcEvent) + Send + Sync>;

/// 原生 WebRTC 单会话控制契约。
pub trait NativeRtcSession: Send + Sync {
    /// 后端实现标识（如 `"libwebrtc"` / `"mock"`）。
    fn backend_name(&self) -> &'static str;

    /// 创建本地 SDP Offer（自动建立 recvonly video、sendrecv audio 及 4 条 Xbox DataChannel）。
    fn create_offer(&self, ice_restart: bool) -> NativeRtcResult<String>;

    /// 应用本地 SDP Offer（可经由 `SdpPolicy` 改写）。
    fn set_local_offer(&self, sdp: &str) -> NativeRtcResult<()>;

    /// 应用远端 SDP Answer。
    fn set_remote_answer(&self, sdp: &str) -> NativeRtcResult<()>;

    /// 注入远端 ICE 候选。
    fn add_remote_ice_candidate(&self, candidate: &IceCandidateInit) -> NativeRtcResult<()>;

    /// 向指定 Xbox DataChannel 发送文本或二进制报文。
    fn send_data_channel(
        &self,
        channel: XboxDataChannelKind,
        data: &[u8],
        is_binary: bool,
    ) -> NativeRtcResult<()>;

    /// 查询指定 DataChannel 待发缓冲字节数（切入点 4 背压观测）。
    fn data_channel_buffered_amount(&self, channel: XboxDataChannelKind) -> u64;

    /// 切入点 1 反压：通知透传解码器下游硬件解码异常，在冷却门限外触发底层标准 PLI 恢复。
    fn notify_video_decoder_error(&self) -> NativeRtcResult<bool>;

    /// 切入点 2 动态调节：更新视频/音频接收端最小抖动缓冲目标（`None` 恢复 libwebrtc 默认）。
    fn set_jitter_buffer_min_delay_ms(
        &self,
        video_ms: Option<f64>,
        audio_ms: Option<f64>,
    ) -> NativeRtcResult<()>;

    /// 切入点 5 动态控制：按需开关物理麦克风（关麦态绝不持有录音设备防蓝牙 HFP 降质）。
    fn set_microphone_enabled(&self, enabled: bool) -> NativeRtcResult<()>;

    /// 切入点 5 动态控制：设置音频静音与播放音量（0.0..=1.0）。
    fn set_audio_output(&self, muted: bool, volume: f32) -> NativeRtcResult<()>;

    /// 读取音频设备模块运行态与播放时延。
    fn audio_telemetry(&self) -> AudioPlayoutTelemetry;

    /// 切入点 6：拉取最新 WebRTC 统计快照。
    fn collect_stats(&self) -> NativeRtcResult<RtcStatsSnapshot>;

    /// 读取当前语义连接状态。
    fn connection_state(&self) -> RtcConnectionState;

    /// 幂等关闭会话并释放所有底层资源。
    fn close(&self);
}

/// 原生 WebRTC 后端工厂 Trait。
pub trait NativeRtcBackend: Send + Sync {
    fn backend_name(&self) -> &'static str;

    fn create_session(
        &self,
        config: RtcSessionConfig,
        on_event: RtcEventCallback,
    ) -> NativeRtcResult<Box<dyn NativeRtcSession>>;
}

/// 离线可测 Mock 后端，用于单元测试与 CI 无二进制验证。
#[derive(Default)]
pub struct MockRtcBackend {
    latest_callback: Mutex<Option<RtcEventCallback>>,
    latest_inner: Mutex<Option<Arc<Mutex<MockInner>>>>,
}

impl MockRtcBackend {
    pub fn new() -> Self {
        Self::default()
    }

    /// 供宿主集成测试向最近创建的 Mock 会话注入合成事件（如透传视频帧、DataChannel 报文）。
    pub fn emit_event_for_latest(&self, event: RtcEvent) {
        let cb = self.latest_callback.lock().clone();
        if let Some(callback) = cb {
            callback(event);
        }
    }

    /// 返回最近创建的 Mock 会话已记录的解码器错误反压次数。
    pub fn latest_decoder_error_count(&self) -> u64 {
        self.latest_inner
            .lock()
            .as_ref()
            .map(|inner| inner.lock().decoder_error_count)
            .unwrap_or(0)
    }

    /// 返回最近创建的 Mock 会话通过 DataChannel 发出的报文快照。
    pub fn latest_sent_messages(&self) -> Vec<(XboxDataChannelKind, bool, Vec<u8>)> {
        self.latest_inner
            .lock()
            .as_ref()
            .map(|inner| inner.lock().sent_messages.clone())
            .unwrap_or_default()
    }
}

impl NativeRtcBackend for MockRtcBackend {
    fn backend_name(&self) -> &'static str {
        "mock"
    }

    fn create_session(
        &self,
        config: RtcSessionConfig,
        on_event: RtcEventCallback,
    ) -> NativeRtcResult<Box<dyn NativeRtcSession>> {
        config.validate()?;
        *self.latest_callback.lock() = Some(Arc::clone(&on_event));
        let session = MockRtcSession::new(config, on_event);
        *self.latest_inner.lock() = Some(Arc::clone(&session.inner));
        Ok(Box::new(session))
    }
}

struct MockInner {
    state: RtcConnectionState,
    audio: AudioPlayoutTelemetry,
    video_jitter_ms: Option<f64>,
    audio_jitter_ms: Option<f64>,
    sent_messages: Vec<(XboxDataChannelKind, bool, Vec<u8>)>,
    decoder_error_count: u64,
}

pub struct MockRtcSession {
    config: RtcSessionConfig,
    on_event: RtcEventCallback,
    closed: AtomicBool,
    inner: Arc<Mutex<MockInner>>,
}

impl MockRtcSession {
    fn new(config: RtcSessionConfig, on_event: RtcEventCallback) -> Self {
        let audio = AudioPlayoutTelemetry {
            recording_initialized: config.audio.microphone_enabled,
            recording_active: config.audio.microphone_enabled,
            local_audio_track_bound: config.audio.microphone_enabled,
            playout_active: false,
            playout_delay_ms: 20,
            muted: config.audio.muted,
            volume: config.audio.volume,
        };
        Self {
            config,
            on_event,
            closed: AtomicBool::new(false),
            inner: Arc::new(Mutex::new(MockInner {
                state: RtcConnectionState::New,
                audio,
                video_jitter_ms: None,
                audio_jitter_ms: None,
                sent_messages: Vec::new(),
                decoder_error_count: 0,
            })),
        }
    }

    fn ensure_open(&self) -> NativeRtcResult<()> {
        if self.closed.load(Ordering::Acquire) {
            return Err(NativeRtcError::InvalidState("会话已关闭".to_string()));
        }
        Ok(())
    }
}

impl NativeRtcSession for MockRtcSession {
    fn backend_name(&self) -> &'static str {
        "mock"
    }

    fn create_offer(&self, _ice_restart: bool) -> NativeRtcResult<String> {
        self.ensure_open()?;
        Ok(format!(
            "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\ns={}\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\nm=video 9 UDP/TLS/RTP/SAVPF 102\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:102 H264/90000\r\na=fmtp:102 profile-level-id=4d001f;packetization-mode=1\r\n",
            self.config.session_id
        ))
    }

    fn set_local_offer(&self, sdp: &str) -> NativeRtcResult<()> {
        self.ensure_open()?;
        if sdp.trim().is_empty() {
            return Err(NativeRtcError::InvalidArgument("local SDP 不能为空".into()));
        }
        self.inner.lock().state = RtcConnectionState::Connecting;
        (self.on_event)(RtcEvent::ConnectionStateChanged(
            RtcConnectionState::Connecting,
        ));
        Ok(())
    }

    fn set_remote_answer(&self, sdp: &str) -> NativeRtcResult<()> {
        self.ensure_open()?;
        if sdp.trim().is_empty() {
            return Err(NativeRtcError::InvalidArgument(
                "remote SDP 不能为空".into(),
            ));
        }
        {
            let mut guard = self.inner.lock();
            guard.state = RtcConnectionState::Connected;
            guard.audio.playout_active = true;
        }
        (self.on_event)(RtcEvent::ConnectionStateChanged(
            RtcConnectionState::Connected,
        ));
        for ch in XboxDataChannelKind::ALL {
            (self.on_event)(RtcEvent::DataChannelStateChanged {
                channel: ch,
                state: DataChannelState::Open,
            });
        }
        Ok(())
    }

    fn add_remote_ice_candidate(&self, _candidate: &IceCandidateInit) -> NativeRtcResult<()> {
        self.ensure_open()
    }

    fn send_data_channel(
        &self,
        channel: XboxDataChannelKind,
        data: &[u8],
        is_binary: bool,
    ) -> NativeRtcResult<()> {
        self.ensure_open()?;
        self.inner
            .lock()
            .sent_messages
            .push((channel, is_binary, data.to_vec()));
        Ok(())
    }

    fn data_channel_buffered_amount(&self, _channel: XboxDataChannelKind) -> u64 {
        0
    }

    fn notify_video_decoder_error(&self) -> NativeRtcResult<bool> {
        self.ensure_open()?;
        self.inner.lock().decoder_error_count += 1;
        Ok(true)
    }

    fn set_jitter_buffer_min_delay_ms(
        &self,
        video_ms: Option<f64>,
        audio_ms: Option<f64>,
    ) -> NativeRtcResult<()> {
        self.ensure_open()?;
        let mut guard = self.inner.lock();
        guard.video_jitter_ms = video_ms;
        guard.audio_jitter_ms = audio_ms;
        Ok(())
    }

    fn set_microphone_enabled(&self, enabled: bool) -> NativeRtcResult<()> {
        self.ensure_open()?;
        let mut guard = self.inner.lock();
        guard.audio.recording_initialized = enabled;
        guard.audio.recording_active = enabled;
        guard.audio.local_audio_track_bound = enabled;
        Ok(())
    }

    fn set_audio_output(&self, muted: bool, volume: f32) -> NativeRtcResult<()> {
        self.ensure_open()?;
        let mut guard = self.inner.lock();
        guard.audio.muted = muted;
        guard.audio.volume = volume.clamp(0.0, 1.0);
        Ok(())
    }

    fn audio_telemetry(&self) -> AudioPlayoutTelemetry {
        self.inner.lock().audio
    }

    fn collect_stats(&self) -> NativeRtcResult<RtcStatsSnapshot> {
        self.ensure_open()?;
        let guard = self.inner.lock();
        Ok(RtcStatsSnapshot {
            connection_state: guard.state,
            audio_playout: guard.audio,
            ..Default::default()
        })
    }

    fn connection_state(&self) -> RtcConnectionState {
        self.inner.lock().state
    }

    fn close(&self) {
        if !self.closed.swap(true, Ordering::AcqRel) {
            let mut guard = self.inner.lock();
            guard.state = RtcConnectionState::Closed;
            guard.audio.playout_active = false;
            guard.audio.recording_active = false;
            drop(guard);
            (self.on_event)(RtcEvent::ConnectionStateChanged(RtcConnectionState::Closed));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mock_session_executes_full_lifecycle_and_is_idempotent_on_close() {
        let events = Arc::new(Mutex::new(Vec::new()));
        let events_cb = Arc::clone(&events);
        let backend = MockRtcBackend::new();
        let session = backend
            .create_session(
                RtcSessionConfig::default(),
                Arc::new(move |evt| events_cb.lock().push(format!("{evt:?}"))),
            )
            .unwrap();

        assert!(!session.audio_telemetry().recording_initialized);
        let offer = session.create_offer(false).unwrap();
        session.set_local_offer(&offer).unwrap();
        session.set_remote_answer("v=0\r\n").unwrap();
        assert_eq!(session.connection_state(), RtcConnectionState::Connected);
        session.set_microphone_enabled(true).unwrap();
        assert!(session.audio_telemetry().recording_initialized);
        session.close();
        session.close();
        assert_eq!(session.connection_state(), RtcConnectionState::Closed);
        assert!(!events.lock().is_empty());
    }
}
