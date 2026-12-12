use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64};
use std::sync::Arc;

use parking_lot::Mutex;
use tokio::sync::Notify;
use tokio::task::JoinHandle;
use xbox_native_rtc::{
    IceCandidateInit, NativeRtcBackend, NativeRtcSession, RtcDiagnosticsTracker, RtcSessionConfig,
    XboxChannelCoordinator,
};

use crate::mods::native_rtc::coordinator::NativeStreamCoordinator;
use crate::mods::native_rtc::types::{
    EncodedVideoSink, InputBinarySink, NativeSupervisionSnapshot, NativeVideoDiagnosticsSource,
    NoopEncodedVideoSink, NoopInputBinarySink,
};
use crate::mods::streaming::clock;

/// 单次活跃原生 WebRTC 会话的运行时上下文。
pub struct ActiveNativeRtcSession {
    pub session_id: String,
    pub closed: AtomicBool,
    pub config: Mutex<RtcSessionConfig>,
    pub session: Arc<dyn NativeRtcSession>,
    pub channels: Mutex<XboxChannelCoordinator>,
    pub diagnostics: Mutex<RtcDiagnosticsTracker>,
    pub coordinator: Mutex<NativeStreamCoordinator>,
    pub last_supervision: Mutex<Option<NativeSupervisionSnapshot>>,
    pub pending_decoder_error: AtomicBool,
    pub pending_local_ice: Mutex<Vec<IceCandidateInit>>,
    pub video_frames_forwarded: AtomicU64,
    pub input_sequence: AtomicU32,
    pub restart_pending: AtomicBool,
    pub signal_channel: Option<String>,
    pub auto_signal: bool,
    pub input_packets_attempted: AtomicU64,
    pub input_packets_sent: AtomicU64,
    pub input_packets_refused: AtomicU64,
    pub input_packets_failed: AtomicU64,
    /// 会话启动时刻（锚定进程统一 `streaming::clock::monotonic_now_ms()` 基准）。
    pub started_at_ms: f64,
    /// 最近一次 `/titleinfo` 推送的游戏 TitleId（十六进制字符串）。
    pub current_title_id: Mutex<Option<String>>,
    pub stop_notify: Arc<Notify>,
    pub bg_tasks: Mutex<Vec<JoinHandle<()>>>,
}

impl ActiveNativeRtcSession {
    pub fn elapsed_ms(&self) -> f64 {
        (clock::monotonic_now_ms() - self.started_at_ms).max(0.0)
    }

    pub fn stop_and_close(&self) {
        if self.closed.swap(true, std::sync::atomic::Ordering::Relaxed) {
            return;
        }
        self.stop_notify.notify_waiters();
        let tasks: Vec<JoinHandle<()>> = self.bg_tasks.lock().drain(..).collect();
        for task in tasks {
            task.abort();
        }
        self.session.close();
    }
}

/// 宿主级原生 WebRTC 服务共享状态。
pub struct NativeRtcRuntimeState {
    pub backend: Arc<dyn NativeRtcBackend>,
    pub video_sink: Mutex<Arc<dyn EncodedVideoSink>>,
    pub input_binary_sink: Mutex<Arc<dyn InputBinarySink>>,
    pub video_diagnostics_source: Mutex<Option<Arc<dyn NativeVideoDiagnosticsSource>>>,
    pub active_session: Mutex<Option<Arc<ActiveNativeRtcSession>>>,
}

impl NativeRtcRuntimeState {
    pub fn new(backend: Arc<dyn NativeRtcBackend>) -> Self {
        Self {
            backend,
            video_sink: Mutex::new(Arc::new(NoopEncodedVideoSink)),
            input_binary_sink: Mutex::new(Arc::new(NoopInputBinarySink)),
            video_diagnostics_source: Mutex::new(None),
            active_session: Mutex::new(None),
        }
    }
}
