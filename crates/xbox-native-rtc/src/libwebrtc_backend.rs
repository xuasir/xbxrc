//! 预编译 `libwebrtc` 真实后端（通过薄 C ABI 桥 `ffi/xbx_rtc_bridge.{h,cpp}` 链接）。

use std::ffi::{c_char, c_void, CStr, CString};
use std::ptr;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Instant;

use parking_lot::{Mutex, RwLock};

use crate::backend::{NativeRtcBackend, NativeRtcSession, RtcEventCallback};
use crate::controls::{AudioDeviceMode, DecoderAckMode, RtcSessionConfig};
use crate::sdp::{normalize_remote_ice_candidate, NormalizedIceCandidate};
use crate::types::{
    AudioPlayoutTelemetry, DataChannelMessage, DataChannelState, EncodedVideoFrame,
    IceCandidateInit, NativeRtcError, NativeRtcResult, RtcConnectionState, RtcEvent,
    RtcStatsSnapshot, VideoPacketTiming, XboxDataChannelKind,
};

const ERR_BUF_LEN: usize = 512;

#[repr(C)]
struct XbxRtcSessionOpaque {
    _private: [u8; 0],
}

#[repr(C)]
struct XbxIceServer {
    urls: *const *const c_char,
    url_count: usize,
    username: *const c_char,
    credential: *const c_char,
}

#[repr(C)]
struct XbxRtcSessionConfig {
    field_trials: *const c_char,
    decoder_ack_mode: i32,
    decoder_error_pli_cooldown_ms: u64,
    audio_device_mode: i32,
    microphone_enabled: bool,
    disable_audio_processing: bool,
    video_jitter_min_delay_ms: f64,
    audio_jitter_min_delay_ms: f64,
    enable_loopback_h264_sender: bool,
    ice_servers: *const XbxIceServer,
    ice_server_count: usize,
}

#[repr(C)]
struct XbxEncodedVideoFrame {
    data: *const u8,
    len: usize,
    rtp_timestamp: u32,
    width: u32,
    height: u32,
    is_keyframe: bool,
    ssrc: u32,
    qp: i32,
    capture_time_ms: i64,
    receive_time_us: i64,
    first_packet_time_us: i64,
    last_packet_time_us: i64,
    packet_count: u32,
}

#[repr(C)]
#[derive(Default)]
struct XbxAudioGuardState {
    microphone_enabled: bool,
    recording_initialized: bool,
    recording_active: bool,
    playout_initialized: bool,
    playout_active: bool,
    local_audio_track_bound: bool,
    blocked_recording_calls: u64,
}

#[repr(C)]
#[derive(Default)]
struct XbxRtcStatsSnapshot {
    video_frames_received: u64,
    video_frames_decoded: u64,
    video_frames_dropped: u64,
    video_key_frames_decoded: u64,
    video_packets_received: u64,
    video_packets_lost: i64,
    video_nack_count: u64,
    video_pli_count: u64,
    video_fir_count: u64,
    video_bytes_received: u64,
    video_fps: f64,
    video_jitter_ms: f64,
    video_jitter_buffer_delay_ms: f64,
    video_jitter_buffer_target_delay_ms: f64,
    video_jitter_buffer_min_delay_ms: f64,
    video_freeze_count: u64,
    video_total_freezes_duration_ms: f64,
    audio_packets_received: u64,
    audio_packets_lost: i64,
    audio_jitter_ms: f64,
    audio_jitter_buffer_delay_ms: f64,
    current_rtt_ms: f64,
    available_incoming_bitrate_bps: f64,
    has_selected_candidate_pair: bool,
}

#[repr(C)]
struct XbxRtcCallbacks {
    user_data: *mut c_void,
    on_connection_state: Option<extern "C" fn(*mut c_void, i32)>,
    on_ice_connection_state: Option<extern "C" fn(*mut c_void, i32)>,
    on_ice_gathering_state: Option<extern "C" fn(*mut c_void, i32)>,
    on_ice_candidate: Option<extern "C" fn(*mut c_void, *const c_char, *const c_char, i32)>,
    on_video_frame: Option<extern "C" fn(*mut c_void, *const XbxEncodedVideoFrame)>,
    on_data_channel_state: Option<extern "C" fn(*mut c_void, *const c_char, i32)>,
    on_data_channel_message:
        Option<extern "C" fn(*mut c_void, *const c_char, *const u8, usize, bool)>,
    on_log: Option<extern "C" fn(*mut c_void, i32, *const c_char)>,
}

extern "C" {
    fn xbx_rtc_session_create(
        cfg: *const XbxRtcSessionConfig,
        callbacks: *const XbxRtcCallbacks,
        err_buf: *mut c_char,
        err_cap: usize,
    ) -> *mut XbxRtcSessionOpaque;

    fn xbx_rtc_session_destroy(session: *mut XbxRtcSessionOpaque);

    fn xbx_rtc_session_add_recv_transceivers(
        session: *mut XbxRtcSessionOpaque,
        video_recvonly: bool,
        audio_sendrecv: bool,
        err_buf: *mut c_char,
        err_cap: usize,
    ) -> i32;

    fn xbx_rtc_session_create_data_channel(
        session: *mut XbxRtcSessionOpaque,
        label: *const c_char,
        protocol: *const c_char,
        ordered: bool,
        max_retransmits: i32,
        err_buf: *mut c_char,
        err_cap: usize,
    ) -> i32;

    fn xbx_rtc_session_create_offer(
        session: *mut XbxRtcSessionOpaque,
        ice_restart: bool,
        out_sdp: *mut *mut c_char,
        err_buf: *mut c_char,
        err_cap: usize,
    ) -> i32;

    #[cfg(test)]
    fn xbx_rtc_session_create_answer(
        session: *mut XbxRtcSessionOpaque,
        out_sdp: *mut *mut c_char,
        err_buf: *mut c_char,
        err_cap: usize,
    ) -> i32;

    fn xbx_rtc_session_set_local_description(
        session: *mut XbxRtcSessionOpaque,
        sdp_type: *const c_char,
        sdp: *const c_char,
        err_buf: *mut c_char,
        err_cap: usize,
    ) -> i32;

    fn xbx_rtc_session_set_remote_description(
        session: *mut XbxRtcSessionOpaque,
        sdp_type: *const c_char,
        sdp: *const c_char,
        err_buf: *mut c_char,
        err_cap: usize,
    ) -> i32;

    fn xbx_rtc_session_add_ice_candidate(
        session: *mut XbxRtcSessionOpaque,
        candidate: *const c_char,
        sdp_mid: *const c_char,
        sdp_mline_index: i32,
        err_buf: *mut c_char,
        err_cap: usize,
    ) -> i32;

    fn xbx_rtc_session_send_data(
        session: *mut XbxRtcSessionOpaque,
        label: *const c_char,
        data: *const u8,
        len: usize,
        is_binary: bool,
        err_buf: *mut c_char,
        err_cap: usize,
    ) -> i32;

    fn xbx_rtc_session_data_channel_buffered_amount(
        session: *mut XbxRtcSessionOpaque,
        label: *const c_char,
    ) -> u64;

    fn xbx_rtc_session_set_video_jitter_min_delay_ms(
        session: *mut XbxRtcSessionOpaque,
        delay_ms: f64,
    ) -> i32;

    fn xbx_rtc_session_set_audio_jitter_min_delay_ms(
        session: *mut XbxRtcSessionOpaque,
        delay_ms: f64,
    ) -> i32;

    fn xbx_rtc_session_request_keyframe(session: *mut XbxRtcSessionOpaque) -> i32;

    fn xbx_rtc_session_set_microphone_enabled(
        session: *mut XbxRtcSessionOpaque,
        enabled: bool,
    ) -> i32;

    fn xbx_rtc_session_set_audio_output(
        session: *mut XbxRtcSessionOpaque,
        muted: bool,
        volume: f64,
    ) -> i32;

    fn xbx_rtc_session_get_audio_guard_state(
        session: *mut XbxRtcSessionOpaque,
        out_state: *mut XbxAudioGuardState,
    ) -> i32;

    fn xbx_rtc_session_get_stats(
        session: *mut XbxRtcSessionOpaque,
        out_stats: *mut XbxRtcStatsSnapshot,
        err_buf: *mut c_char,
        err_cap: usize,
    ) -> i32;

    #[cfg(test)]
    fn xbx_rtc_session_push_loopback_h264_frame(
        session: *mut XbxRtcSessionOpaque,
        annexb_data: *const u8,
        len: usize,
        width: u32,
        height: u32,
        is_keyframe: bool,
        rtp_timestamp: u32,
        err_buf: *mut c_char,
        err_cap: usize,
    ) -> i32;

    fn xbx_rtc_free_string(ptr: *mut c_char);
}

fn read_err_buf(buf: &[c_char]) -> String {
    unsafe { CStr::from_ptr(buf.as_ptr()) }
        .to_string_lossy()
        .into_owned()
}

fn to_c_string(s: &str) -> NativeRtcResult<CString> {
    CString::new(s).map_err(|_| NativeRtcError::InvalidArgument(format!("字符串包含空字节: {s}")))
}

/// 回调共享上下文：由 `LibWebRtcSession` 持有原始指针，仅在 `xbx_rtc_session_destroy`
/// 返回（C++ 线程全停、回调彻底不再触发）后释放。
struct CallbackContext {
    on_event: RtcEventCallback,
    state: Mutex<RtcConnectionState>,
    frame_seq: AtomicU64,
    started_at: Instant,
}

impl CallbackContext {
    fn elapsed_ms(&self) -> f64 {
        self.started_at.elapsed().as_secs_f64() * 1000.0
    }
}

extern "C" fn cb_connection_state(user_data: *mut c_void, code: i32) {
    if user_data.is_null() {
        return;
    }
    let ctx = unsafe { &*(user_data as *const CallbackContext) };
    let state = RtcConnectionState::from_code(code);
    *ctx.state.lock() = state;
    (ctx.on_event)(RtcEvent::ConnectionStateChanged(state));
}

extern "C" fn cb_ice_connection_state(_user_data: *mut c_void, _code: i32) {}

extern "C" fn cb_ice_gathering_state(_user_data: *mut c_void, _code: i32) {}

extern "C" fn cb_ice_candidate(
    user_data: *mut c_void,
    candidate: *const c_char,
    sdp_mid: *const c_char,
    sdp_mline_index: i32,
) {
    if user_data.is_null() || candidate.is_null() {
        return;
    }
    let ctx = unsafe { &*(user_data as *const CallbackContext) };
    let cand_str = unsafe { CStr::from_ptr(candidate) }
        .to_string_lossy()
        .into_owned();
    let mid_opt = if sdp_mid.is_null() {
        None
    } else {
        let s = unsafe { CStr::from_ptr(sdp_mid) }
            .to_string_lossy()
            .into_owned();
        if s.is_empty() {
            None
        } else {
            Some(s)
        }
    };
    (ctx.on_event)(RtcEvent::IceCandidate(IceCandidateInit {
        candidate: cand_str,
        sdp_mid: mid_opt,
        sdp_mline_index: Some(sdp_mline_index),
    }));
}

extern "C" fn cb_video_frame(user_data: *mut c_void, raw: *const XbxEncodedVideoFrame) {
    if user_data.is_null() || raw.is_null() {
        return;
    }
    let ctx = unsafe { &*(user_data as *const CallbackContext) };
    let raw = unsafe { &*raw };
    if raw.data.is_null() || raw.len == 0 {
        return;
    }

    let payload = unsafe { std::slice::from_raw_parts(raw.data, raw.len) }.to_vec();
    let local_frame_id = ctx.frame_seq.fetch_add(1, Ordering::Relaxed) + 1;
    let first_ms = if raw.packet_count > 0 && raw.first_packet_time_us > 0 {
        raw.first_packet_time_us as f64 / 1000.0
    } else {
        -1.0
    };
    let last_ms = if raw.packet_count > 0 && raw.last_packet_time_us > 0 {
        raw.last_packet_time_us as f64 / 1000.0
    } else {
        -1.0
    };
    // 统一使用会话单调时钟域，避免与 `record_decoder_error`/`record_original_frame_presented` 时钟漂移。
    let ingress_ms = ctx.elapsed_ms();

    let frame = EncodedVideoFrame {
        local_frame_id,
        rtp_timestamp: raw.rtp_timestamp,
        ssrc: raw.ssrc,
        is_keyframe: raw.is_keyframe,
        encoded_width: raw.width,
        encoded_height: raw.height,
        qp: raw.qp,
        timing: VideoPacketTiming {
            packet_count: raw.packet_count,
            first_packet_received_ms: first_ms,
            last_packet_received_ms: last_ms,
            decoder_ingress_ms: ingress_ms,
        },
        annex_b_payload: payload,
    };
    (ctx.on_event)(RtcEvent::EncodedVideoFrame(frame));
}

extern "C" fn cb_data_channel_state(user_data: *mut c_void, label: *const c_char, state_code: i32) {
    if user_data.is_null() || label.is_null() {
        return;
    }
    let ctx = unsafe { &*(user_data as *const CallbackContext) };
    let label_str = unsafe { CStr::from_ptr(label) }.to_string_lossy();
    let Some(channel) = XboxDataChannelKind::from_label(&label_str) else {
        return;
    };
    (ctx.on_event)(RtcEvent::DataChannelStateChanged {
        channel,
        state: DataChannelState::from_code(state_code),
    });
}

extern "C" fn cb_data_channel_message(
    user_data: *mut c_void,
    label: *const c_char,
    data: *const u8,
    len: usize,
    is_binary: bool,
) {
    if user_data.is_null() || label.is_null() {
        return;
    }
    let ctx = unsafe { &*(user_data as *const CallbackContext) };
    let label_str = unsafe { CStr::from_ptr(label) }.to_string_lossy();
    let Some(channel) = XboxDataChannelKind::from_label(&label_str) else {
        return;
    };
    let bytes = if data.is_null() || len == 0 {
        Vec::new()
    } else {
        unsafe { std::slice::from_raw_parts(data, len) }.to_vec()
    };
    (ctx.on_event)(RtcEvent::DataChannelMessage(DataChannelMessage {
        channel,
        is_binary,
        data: bytes,
    }));
}

extern "C" fn cb_log(_user_data: *mut c_void, _level: i32, _msg: *const c_char) {}

/// 预编译 `libwebrtc` 后端工厂。
#[derive(Default)]
pub struct LibWebRtcBackend;

impl LibWebRtcBackend {
    pub fn new() -> Self {
        Self
    }
}

impl NativeRtcBackend for LibWebRtcBackend {
    fn backend_name(&self) -> &'static str {
        "libwebrtc"
    }

    fn create_session(
        &self,
        config: RtcSessionConfig,
        on_event: RtcEventCallback,
    ) -> NativeRtcResult<Box<dyn NativeRtcSession>> {
        let session = LibWebRtcSession::create_internal(config, on_event, false)?;
        Ok(Box::new(session))
    }
}

struct HandleGuard {
    raw: *mut XbxRtcSessionOpaque,
    cb_ctx: *mut CallbackContext,
}

// 底层 C++ 对象内部线程安全，读写锁保证常规 FFI 可并发重入且与 close() 互斥避免 UAF。
unsafe impl Send for HandleGuard {}
unsafe impl Sync for HandleGuard {}

pub struct LibWebRtcSession {
    closed: AtomicBool,
    started_at: Instant,
    cb_ref: Arc<CallbackContext>,
    inner: RwLock<HandleGuard>,
    transceivers_ready: Mutex<bool>,
    audio_output: Mutex<(bool, f32)>,
}

impl LibWebRtcSession {
    fn create_internal(
        config: RtcSessionConfig,
        on_event: RtcEventCallback,
        enable_loopback_h264_sender: bool,
    ) -> NativeRtcResult<Self> {
        config.validate()?;

        let field_trials_c = to_c_string(config.jitter_and_trials.field_trials.trim())?;

        // 构造 ICE 服务器数组（保持 CString 生命周期覆盖 create 调用）
        let mut url_cstrings_per_server: Vec<Vec<CString>> =
            Vec::with_capacity(config.ice_servers.len());
        let mut url_ptrs_per_server: Vec<Vec<*const c_char>> =
            Vec::with_capacity(config.ice_servers.len());
        let mut user_cstrings: Vec<Option<CString>> = Vec::with_capacity(config.ice_servers.len());
        let mut cred_cstrings: Vec<Option<CString>> = Vec::with_capacity(config.ice_servers.len());

        for srv in &config.ice_servers {
            let mut urls = Vec::with_capacity(srv.urls.len());
            for u in &srv.urls {
                urls.push(to_c_string(u)?);
            }
            let ptrs: Vec<*const c_char> = urls.iter().map(|c| c.as_ptr()).collect();
            url_cstrings_per_server.push(urls);
            url_ptrs_per_server.push(ptrs);
            user_cstrings.push(match &srv.username {
                Some(s) => Some(to_c_string(s)?),
                None => None,
            });
            cred_cstrings.push(match &srv.credential {
                Some(s) => Some(to_c_string(s)?),
                None => None,
            });
        }

        let mut c_ice_servers: Vec<XbxIceServer> = Vec::with_capacity(config.ice_servers.len());
        for i in 0..config.ice_servers.len() {
            c_ice_servers.push(XbxIceServer {
                urls: if url_ptrs_per_server[i].is_empty() {
                    ptr::null()
                } else {
                    url_ptrs_per_server[i].as_ptr()
                },
                url_count: url_ptrs_per_server[i].len(),
                username: user_cstrings[i]
                    .as_ref()
                    .map_or(ptr::null(), |c| c.as_ptr()),
                credential: cred_cstrings[i]
                    .as_ref()
                    .map_or(ptr::null(), |c| c.as_ptr()),
            });
        }

        let decoder_ack_mode = match config.encoded_bridge.ack_mode {
            DecoderAckMode::LightweightPlaceholder => 0,
            DecoderAckMode::ExternalAsyncAck | DecoderAckMode::None => 1,
        };
        let audio_device_mode = match config.audio.device_mode {
            AudioDeviceMode::SystemGuarded => 0,
            AudioDeviceMode::Dummy => 1,
        };

        let c_cfg = XbxRtcSessionConfig {
            field_trials: field_trials_c.as_ptr(),
            decoder_ack_mode,
            decoder_error_pli_cooldown_ms: u64::from(
                config.encoded_bridge.decoder_error_pli_cooldown_ms,
            ),
            audio_device_mode,
            microphone_enabled: config.audio.microphone_enabled,
            disable_audio_processing: config.audio.disable_audio_processing,
            video_jitter_min_delay_ms: config
                .jitter_and_trials
                .video_jitter_min_delay_ms
                .unwrap_or(-1.0),
            audio_jitter_min_delay_ms: config
                .jitter_and_trials
                .audio_jitter_min_delay_ms
                .unwrap_or(-1.0),
            enable_loopback_h264_sender,
            ice_servers: if c_ice_servers.is_empty() {
                ptr::null()
            } else {
                c_ice_servers.as_ptr()
            },
            ice_server_count: c_ice_servers.len(),
        };

        let started_at = Instant::now();
        let cb_arc = Arc::new(CallbackContext {
            on_event,
            state: Mutex::new(RtcConnectionState::New),
            frame_seq: AtomicU64::new(0),
            started_at,
        });
        // 为 C++ 回调保留一份 Arc 强引用，在 destroy 返回后收回释放
        let cb_raw = Arc::into_raw(Arc::clone(&cb_arc)) as *mut CallbackContext;

        let callbacks = XbxRtcCallbacks {
            user_data: cb_raw as *mut c_void,
            on_connection_state: Some(cb_connection_state),
            on_ice_connection_state: Some(cb_ice_connection_state),
            on_ice_gathering_state: Some(cb_ice_gathering_state),
            on_ice_candidate: Some(cb_ice_candidate),
            on_video_frame: Some(cb_video_frame),
            on_data_channel_state: Some(cb_data_channel_state),
            on_data_channel_message: Some(cb_data_channel_message),
            on_log: Some(cb_log),
        };

        let mut err_buf = [0 as c_char; ERR_BUF_LEN];
        let raw = unsafe {
            xbx_rtc_session_create(&c_cfg, &callbacks, err_buf.as_mut_ptr(), ERR_BUF_LEN)
        };
        if raw.is_null() {
            // 创建失败立即回收回调上下文引用计数
            unsafe {
                drop(Arc::from_raw(cb_raw));
            }
            return Err(NativeRtcError::FfiError {
                code: -1,
                message: read_err_buf(&err_buf),
            });
        }

        // 防止编译器过早释放 CString 缓冲区
        drop(url_ptrs_per_server);
        drop(url_cstrings_per_server);
        drop(user_cstrings);
        drop(cred_cstrings);
        drop(field_trials_c);

        let initial_volume = if config.audio.volume.is_finite() {
            config.audio.volume.clamp(0.0, 1.0)
        } else {
            1.0
        };
        if config.audio.muted || (initial_volume - 1.0).abs() > 1e-4 {
            unsafe {
                xbx_rtc_session_set_audio_output(
                    raw,
                    config.audio.muted,
                    f64::from(initial_volume),
                );
            }
        }

        Ok(Self {
            closed: AtomicBool::new(false),
            started_at,
            cb_ref: cb_arc,
            inner: RwLock::new(HandleGuard {
                raw,
                cb_ctx: cb_raw,
            }),
            transceivers_ready: Mutex::new(false),
            audio_output: Mutex::new((config.audio.muted, initial_volume)),
        })
    }

    fn ensure_open_raw(guard: &HandleGuard) -> NativeRtcResult<*mut XbxRtcSessionOpaque> {
        if guard.raw.is_null() {
            return Err(NativeRtcError::InvalidState("会话已关闭".to_string()));
        }
        Ok(guard.raw)
    }

    /// 供对端应答（例如回环测试）使用：应用远端 Offer 并创建本地 Answer。
    #[cfg(test)]
    pub(crate) fn set_remote_offer_and_create_answer(
        &self,
        offer_sdp: &str,
    ) -> NativeRtcResult<String> {
        let guard = self.inner.read();
        let raw = Self::ensure_open_raw(&guard)?;
        let sdp_type = to_c_string("offer")?;
        let sdp_c = to_c_string(offer_sdp)?;
        let mut err_buf = [0 as c_char; ERR_BUF_LEN];
        let rc = unsafe {
            xbx_rtc_session_set_remote_description(
                raw,
                sdp_type.as_ptr(),
                sdp_c.as_ptr(),
                err_buf.as_mut_ptr(),
                ERR_BUF_LEN,
            )
        };
        if rc != 0 {
            return Err(NativeRtcError::NegotiationFailed(read_err_buf(&err_buf)));
        }

        let mut out_sdp: *mut c_char = ptr::null_mut();
        let rc = unsafe {
            xbx_rtc_session_create_answer(raw, &mut out_sdp, err_buf.as_mut_ptr(), ERR_BUF_LEN)
        };
        if rc != 0 || out_sdp.is_null() {
            return Err(NativeRtcError::NegotiationFailed(read_err_buf(&err_buf)));
        }
        let answer_sdp = unsafe { CStr::from_ptr(out_sdp) }
            .to_string_lossy()
            .into_owned();
        unsafe { xbx_rtc_free_string(out_sdp) };

        let ans_type = to_c_string("answer")?;
        let ans_c = to_c_string(&answer_sdp)?;
        let rc = unsafe {
            xbx_rtc_session_set_local_description(
                raw,
                ans_type.as_ptr(),
                ans_c.as_ptr(),
                err_buf.as_mut_ptr(),
                ERR_BUF_LEN,
            )
        };
        if rc != 0 {
            return Err(NativeRtcError::NegotiationFailed(read_err_buf(&err_buf)));
        }
        Ok(answer_sdp)
    }

    #[cfg(test)]
    pub(crate) fn push_loopback_h264_frame(
        &self,
        annexb: &[u8],
        width: u32,
        height: u32,
        is_keyframe: bool,
        rtp_timestamp: u32,
    ) -> NativeRtcResult<()> {
        let guard = self.inner.read();
        let raw = Self::ensure_open_raw(&guard)?;
        let mut err_buf = [0 as c_char; ERR_BUF_LEN];
        let rc = unsafe {
            xbx_rtc_session_push_loopback_h264_frame(
                raw,
                annexb.as_ptr(),
                annexb.len(),
                width,
                height,
                is_keyframe,
                rtp_timestamp,
                err_buf.as_mut_ptr(),
                ERR_BUF_LEN,
            )
        };
        if rc != 0 {
            return Err(NativeRtcError::FfiError {
                code: rc,
                message: read_err_buf(&err_buf),
            });
        }
        Ok(())
    }
}

impl Drop for LibWebRtcSession {
    fn drop(&mut self) {
        self.close();
    }
}

impl NativeRtcSession for LibWebRtcSession {
    fn backend_name(&self) -> &'static str {
        "libwebrtc"
    }

    fn create_offer(&self, ice_restart: bool) -> NativeRtcResult<String> {
        let guard = self.inner.read();
        let raw = Self::ensure_open_raw(&guard)?;
        let mut err_buf = [0 as c_char; ERR_BUF_LEN];

        {
            let mut ready = self.transceivers_ready.lock();
            if !*ready {
                // 对齐 Xbox WebRTC 主线：video recvonly + audio sendrecv + 4 条标准 DataChannel
                let rc = unsafe {
                    xbx_rtc_session_add_recv_transceivers(
                        raw,
                        true,
                        true,
                        err_buf.as_mut_ptr(),
                        ERR_BUF_LEN,
                    )
                };
                if rc != 0 {
                    return Err(NativeRtcError::NegotiationFailed(read_err_buf(&err_buf)));
                }

                let channel_specs: [(&str, &str, bool); 4] = [
                    ("input", "1.0", true),
                    ("control", "controlV1", true),
                    ("chat", "chatV1", true),
                    ("message", "messageV1", true),
                ];
                for (label, proto, ordered) in channel_specs {
                    let label_c = to_c_string(label)?;
                    let proto_c = to_c_string(proto)?;
                    let rc = unsafe {
                        xbx_rtc_session_create_data_channel(
                            raw,
                            label_c.as_ptr(),
                            proto_c.as_ptr(),
                            ordered,
                            -1,
                            err_buf.as_mut_ptr(),
                            ERR_BUF_LEN,
                        )
                    };
                    if rc != 0 {
                        return Err(NativeRtcError::DataChannelFailed {
                            channel: label.to_string(),
                            reason: read_err_buf(&err_buf),
                        });
                    }
                }
                *ready = true;
            }
        }

        let mut out_sdp: *mut c_char = ptr::null_mut();
        let rc = unsafe {
            xbx_rtc_session_create_offer(
                raw,
                ice_restart,
                &mut out_sdp,
                err_buf.as_mut_ptr(),
                ERR_BUF_LEN,
            )
        };
        if rc != 0 || out_sdp.is_null() {
            return Err(NativeRtcError::NegotiationFailed(read_err_buf(&err_buf)));
        }
        let sdp = unsafe { CStr::from_ptr(out_sdp) }
            .to_string_lossy()
            .into_owned();
        unsafe { xbx_rtc_free_string(out_sdp) };
        Ok(sdp)
    }

    fn set_local_offer(&self, sdp: &str) -> NativeRtcResult<()> {
        let guard = self.inner.read();
        let raw = Self::ensure_open_raw(&guard)?;
        let sdp_type = to_c_string("offer")?;
        let sdp_c = to_c_string(sdp)?;
        let mut err_buf = [0 as c_char; ERR_BUF_LEN];
        let rc = unsafe {
            xbx_rtc_session_set_local_description(
                raw,
                sdp_type.as_ptr(),
                sdp_c.as_ptr(),
                err_buf.as_mut_ptr(),
                ERR_BUF_LEN,
            )
        };
        if rc != 0 {
            return Err(NativeRtcError::NegotiationFailed(read_err_buf(&err_buf)));
        }
        Ok(())
    }

    fn set_remote_answer(&self, sdp: &str) -> NativeRtcResult<()> {
        let guard = self.inner.read();
        let raw = Self::ensure_open_raw(&guard)?;
        let sdp_type = to_c_string("answer")?;
        let sdp_c = to_c_string(sdp)?;
        let mut err_buf = [0 as c_char; ERR_BUF_LEN];
        let rc = unsafe {
            xbx_rtc_session_set_remote_description(
                raw,
                sdp_type.as_ptr(),
                sdp_c.as_ptr(),
                err_buf.as_mut_ptr(),
                ERR_BUF_LEN,
            )
        };
        if rc != 0 {
            return Err(NativeRtcError::NegotiationFailed(read_err_buf(&err_buf)));
        }
        Ok(())
    }

    fn add_remote_ice_candidate(&self, candidate: &IceCandidateInit) -> NativeRtcResult<()> {
        let normalized = match normalize_remote_ice_candidate(candidate) {
            NormalizedIceCandidate::Apply(c) => c,
            NormalizedIceCandidate::EndOfCandidates { .. } | NormalizedIceCandidate::Ignored(_) => {
                return Ok(());
            }
        };
        let guard = self.inner.read();
        let raw = Self::ensure_open_raw(&guard)?;
        let cand_c = to_c_string(&normalized.candidate)?;
        let mid_c = to_c_string(normalized.sdp_mid.as_deref().unwrap_or("0"))?;
        let mline_index = normalized.sdp_mline_index.unwrap_or(0);
        let mut err_buf = [0 as c_char; ERR_BUF_LEN];
        let rc = unsafe {
            xbx_rtc_session_add_ice_candidate(
                raw,
                cand_c.as_ptr(),
                mid_c.as_ptr(),
                mline_index,
                err_buf.as_mut_ptr(),
                ERR_BUF_LEN,
            )
        };
        if rc != 0 {
            return Err(NativeRtcError::FfiError {
                code: rc,
                message: read_err_buf(&err_buf),
            });
        }
        Ok(())
    }

    fn send_data_channel(
        &self,
        channel: XboxDataChannelKind,
        data: &[u8],
        is_binary: bool,
    ) -> NativeRtcResult<()> {
        let guard = self.inner.read();
        let raw = Self::ensure_open_raw(&guard)?;
        let label_c = to_c_string(channel.label())?;
        let mut err_buf = [0 as c_char; ERR_BUF_LEN];
        let rc = unsafe {
            xbx_rtc_session_send_data(
                raw,
                label_c.as_ptr(),
                data.as_ptr(),
                data.len(),
                is_binary,
                err_buf.as_mut_ptr(),
                ERR_BUF_LEN,
            )
        };
        if rc != 0 {
            return Err(NativeRtcError::DataChannelFailed {
                channel: channel.label().to_string(),
                reason: read_err_buf(&err_buf),
            });
        }
        Ok(())
    }

    fn data_channel_buffered_amount(&self, channel: XboxDataChannelKind) -> u64 {
        let guard = self.inner.read();
        if guard.raw.is_null() {
            return 0;
        }
        let Ok(label_c) = to_c_string(channel.label()) else {
            return 0;
        };
        unsafe { xbx_rtc_session_data_channel_buffered_amount(guard.raw, label_c.as_ptr()) }
    }

    fn notify_video_decoder_error(&self) -> NativeRtcResult<bool> {
        let guard = self.inner.read();
        let raw = Self::ensure_open_raw(&guard)?;
        let rc = unsafe { xbx_rtc_session_request_keyframe(raw) };
        if rc != 0 {
            return Err(NativeRtcError::FfiError {
                code: rc,
                message: "请求关键帧失败".to_string(),
            });
        }
        Ok(true)
    }

    fn set_jitter_buffer_min_delay_ms(
        &self,
        video_ms: Option<f64>,
        audio_ms: Option<f64>,
    ) -> NativeRtcResult<()> {
        let guard = self.inner.read();
        let raw = Self::ensure_open_raw(&guard)?;
        let v_val = video_ms.unwrap_or(-1.0);
        let a_val = audio_ms.unwrap_or(-1.0);
        let rc_v = unsafe { xbx_rtc_session_set_video_jitter_min_delay_ms(raw, v_val) };
        let rc_a = unsafe { xbx_rtc_session_set_audio_jitter_min_delay_ms(raw, a_val) };
        if rc_v != 0 || rc_a != 0 {
            return Err(NativeRtcError::FfiError {
                code: if rc_v != 0 { rc_v } else { rc_a },
                message: "更新最小抖动缓冲失败".to_string(),
            });
        }
        Ok(())
    }

    fn set_microphone_enabled(&self, enabled: bool) -> NativeRtcResult<()> {
        let guard = self.inner.read();
        let raw = Self::ensure_open_raw(&guard)?;
        let rc = unsafe { xbx_rtc_session_set_microphone_enabled(raw, enabled) };
        if rc != 0 {
            return Err(NativeRtcError::FfiError {
                code: rc,
                message: "设置麦克风开关失败".to_string(),
            });
        }
        Ok(())
    }

    fn set_audio_output(&self, muted: bool, volume: f32) -> NativeRtcResult<()> {
        let guard = self.inner.read();
        let raw = Self::ensure_open_raw(&guard)?;
        let clamped = if volume.is_finite() {
            volume.clamp(0.0, 1.0)
        } else {
            1.0
        };
        let rc = unsafe { xbx_rtc_session_set_audio_output(raw, muted, f64::from(clamped)) };
        if rc != 0 {
            return Err(NativeRtcError::FfiError {
                code: rc,
                message: "更新远端音频播放音量或静音状态失败".to_string(),
            });
        }
        *self.audio_output.lock() = (muted, clamped);
        Ok(())
    }

    fn audio_telemetry(&self) -> AudioPlayoutTelemetry {
        let guard = self.inner.read();
        let mut c_state = XbxAudioGuardState::default();
        if !guard.raw.is_null() {
            unsafe {
                xbx_rtc_session_get_audio_guard_state(guard.raw, &mut c_state);
            }
        }
        let (muted, volume) = *self.audio_output.lock();
        AudioPlayoutTelemetry {
            recording_initialized: c_state.recording_initialized,
            recording_active: c_state.recording_active,
            local_audio_track_bound: c_state.local_audio_track_bound,
            playout_active: c_state.playout_active,
            playout_delay_ms: 0,
            muted,
            volume,
        }
    }

    fn collect_stats(&self) -> NativeRtcResult<RtcStatsSnapshot> {
        let guard = self.inner.read();
        let raw = Self::ensure_open_raw(&guard)?;
        let mut c_stats = XbxRtcStatsSnapshot::default();
        let mut err_buf = [0 as c_char; ERR_BUF_LEN];
        let rc = unsafe {
            xbx_rtc_session_get_stats(raw, &mut c_stats, err_buf.as_mut_ptr(), ERR_BUF_LEN)
        };
        if rc != 0 {
            return Err(NativeRtcError::FfiError {
                code: rc,
                message: read_err_buf(&err_buf),
            });
        }
        let mut audio_state = XbxAudioGuardState::default();
        unsafe {
            xbx_rtc_session_get_audio_guard_state(raw, &mut audio_state);
        }
        let label_c = to_c_string(XboxDataChannelKind::Input.label())?;
        let input_buffered =
            unsafe { xbx_rtc_session_data_channel_buffered_amount(raw, label_c.as_ptr()) };
        let (muted, volume) = *self.audio_output.lock();

        Ok(RtcStatsSnapshot {
            captured_at_ms: self.started_at.elapsed().as_secs_f64() * 1000.0,
            connection_state: *self.cb_ref.state.lock(),
            video_packets_received: c_stats.video_packets_received,
            video_packets_lost: c_stats.video_packets_lost,
            video_bytes_received: c_stats.video_bytes_received,
            video_frames_received: c_stats.video_frames_received,
            video_frames_decoded: c_stats.video_frames_decoded,
            video_frames_dropped: c_stats.video_frames_dropped,
            video_key_frames_decoded: c_stats.video_key_frames_decoded,
            video_pli_count: c_stats.video_pli_count,
            video_nack_count: c_stats.video_nack_count,
            video_jitter_ms: c_stats.video_jitter_ms,
            video_jitter_buffer_delay_ms: c_stats.video_jitter_buffer_delay_ms,
            video_jitter_buffer_emitted_count: c_stats.video_frames_decoded,
            audio_packets_received: c_stats.audio_packets_received,
            audio_packets_lost: c_stats.audio_packets_lost,
            audio_bytes_received: 0,
            audio_jitter_ms: c_stats.audio_jitter_ms,
            audio_concealed_samples: 0,
            audio_total_samples_received: 0,
            current_rtt_ms: if c_stats.has_selected_candidate_pair {
                Some(c_stats.current_rtt_ms)
            } else {
                None
            },
            available_incoming_bitrate_bps: if c_stats.available_incoming_bitrate_bps > 0.0 {
                Some(c_stats.available_incoming_bitrate_bps)
            } else {
                None
            },
            selected_candidate_pair_id: if c_stats.has_selected_candidate_pair {
                Some("selected".to_string())
            } else {
                None
            },
            audio_playout: AudioPlayoutTelemetry {
                recording_initialized: audio_state.recording_initialized,
                recording_active: audio_state.recording_active,
                local_audio_track_bound: audio_state.local_audio_track_bound,
                playout_active: audio_state.playout_active,
                playout_delay_ms: 0,
                muted,
                volume,
            },
            input_channel_buffered_bytes: input_buffered,
        })
    }

    fn connection_state(&self) -> RtcConnectionState {
        *self.cb_ref.state.lock()
    }

    fn close(&self) {
        if self.closed.swap(true, Ordering::AcqRel) {
            return;
        }
        let (raw, cb_ctx) = {
            let mut guard = self.inner.write();
            let raw = guard.raw;
            let cb_ctx = guard.cb_ctx;
            guard.raw = ptr::null_mut();
            guard.cb_ctx = ptr::null_mut();
            (raw, cb_ctx)
        };
        if !raw.is_null() {
            unsafe {
                xbx_rtc_session_destroy(raw);
            }
        }
        if !cb_ctx.is_null() {
            unsafe {
                drop(Arc::from_raw(cb_ctx));
            }
        }
        *self.cb_ref.state.lock() = RtcConnectionState::Closed;
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;
    use std::time::{Duration, Instant};

    use super::*;
    use crate::channels::XboxChannelCoordinator;
    use crate::diagnostics::RtcDiagnosticsTracker;
    use crate::sdp::apply_offer_sdp_policy;
    use xbox_streaming_protocol::XboxStreamFrameMetadata;

    fn wait_until(timeout: Duration, mut pred: impl FnMut() -> bool) -> bool {
        let start = Instant::now();
        while start.elapsed() < timeout {
            if pred() {
                return true;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        pred()
    }

    #[test]
    fn bridge_validation_error_preserves_utf8() {
        let mut err_buf = [0 as c_char; 256];
        let session = unsafe {
            xbx_rtc_session_create(
                std::ptr::null(),
                std::ptr::null(),
                err_buf.as_mut_ptr(),
                err_buf.len(),
            )
        };
        assert!(session.is_null());
        let message = unsafe { CStr::from_ptr(err_buf.as_ptr()) }
            .to_str()
            .expect("C++ 桥接错误消息必须是有效 UTF-8");
        assert_eq!(message, "cfg 或 callbacks 为空");
    }

    fn loopback_config(session_id: &str) -> RtcSessionConfig {
        let mut cfg = RtcSessionConfig::default();
        cfg.session_id = session_id.to_string();
        cfg.ice_servers.clear(); // 纯本机回环，不访问外网 STUN
        cfg.audio.device_mode = AudioDeviceMode::Dummy;
        cfg
    }

    #[test]
    fn real_libwebrtc_dual_peer_loopback_passes_h264_packet_infos_and_four_channels() {
        let rx_candidates = Arc::new(Mutex::new(Vec::<IceCandidateInit>::new()));
        let rx_frames = Arc::new(Mutex::new(Vec::<EncodedVideoFrame>::new()));
        let rx_open_channels = Arc::new(Mutex::new(HashSet::<XboxDataChannelKind>::new()));
        let rx_messages = Arc::new(Mutex::new(Vec::<DataChannelMessage>::new()));

        let tx_candidates = Arc::new(Mutex::new(Vec::<IceCandidateInit>::new()));
        let tx_messages = Arc::new(Mutex::new(Vec::<DataChannelMessage>::new()));
        let tx_open_channels = Arc::new(Mutex::new(HashSet::<XboxDataChannelKind>::new()));

        let rx_cand_cb = Arc::clone(&rx_candidates);
        let rx_frames_cb = Arc::clone(&rx_frames);
        let rx_open_cb = Arc::clone(&rx_open_channels);
        let rx_msg_cb = Arc::clone(&rx_messages);
        let rx_cfg = loopback_config("loopback-rx");
        let rx = LibWebRtcSession::create_internal(
            rx_cfg.clone(),
            Arc::new(move |evt| match evt {
                RtcEvent::IceCandidate(c) => rx_cand_cb.lock().push(c),
                RtcEvent::EncodedVideoFrame(f) => rx_frames_cb.lock().push(f),
                RtcEvent::DataChannelStateChanged { channel, state } => {
                    if state == DataChannelState::Open {
                        rx_open_cb.lock().insert(channel);
                    }
                }
                RtcEvent::DataChannelMessage(m) => rx_msg_cb.lock().push(m),
                _ => {}
            }),
            false,
        )
        .expect("创建接收端 LibWebRtcSession 失败");

        let tx_cand_cb = Arc::clone(&tx_candidates);
        let tx_msg_cb = Arc::clone(&tx_messages);
        let tx_open_cb = Arc::clone(&tx_open_channels);

        let tx = LibWebRtcSession::create_internal(
            loopback_config("loopback-tx"),
            Arc::new(move |evt| match evt {
                RtcEvent::IceCandidate(c) => tx_cand_cb.lock().push(c),
                RtcEvent::DataChannelStateChanged { channel, state } => {
                    if state == DataChannelState::Open {
                        tx_open_cb.lock().insert(channel);
                    }
                }
                RtcEvent::DataChannelMessage(m) => tx_msg_cb.lock().push(m),
                _ => {}
            }),
            true,
        )
        .expect("创建发送端 LibWebRtcSession 失败");

        // 1. Offer/Answer 协商（经由切入点 #3 的 SDP Policy 改写）
        let raw_offer = rx.create_offer(false).expect("create_offer 失败");
        let munged_offer = apply_offer_sdp_policy(&raw_offer, &rx_cfg.sdp_and_feedback);
        assert!(munged_offer.contains("H264/90000"));
        assert!(munged_offer.contains("stereo=1"));
        rx.set_local_offer(&munged_offer)
            .expect("set_local_offer 失败");

        let answer = tx
            .set_remote_offer_and_create_answer(&munged_offer)
            .expect("tx answer 失败");
        rx.set_remote_answer(&answer)
            .expect("set_remote_answer 失败");

        // 2. 双向转发 Trickle ICE 候选（本机回环优先 IPv4 UDP 候选，避免 macOS IPv6 接口探测抖动）
        let is_ipv4_udp = |c: &IceCandidateInit| {
            c.candidate.contains(" udp ") && c.candidate.matches(':').count() == 1
        };
        let mut rx_cand_total = 0usize;
        let mut tx_cand_total = 0usize;
        let mut cand_errors = Vec::<String>::new();
        let connected = wait_until(Duration::from_secs(10), || {
            let rx_batch: Vec<_> = rx_candidates.lock().drain(..).collect();
            for c in rx_batch {
                if !is_ipv4_udp(&c) {
                    continue;
                }
                rx_cand_total += 1;
                if let Err(err) = tx.add_remote_ice_candidate(&c) {
                    cand_errors.push(format!("tx<-rx({}): {err}", c.candidate));
                }
            }
            let tx_batch: Vec<_> = tx_candidates.lock().drain(..).collect();
            for c in tx_batch {
                if !is_ipv4_udp(&c) {
                    continue;
                }
                tx_cand_total += 1;
                if let Err(err) = rx.add_remote_ice_candidate(&c) {
                    cand_errors.push(format!("rx<-tx({}): {err}", c.candidate));
                }
            }
            rx.connection_state() == RtcConnectionState::Connected
                && tx.connection_state() == RtcConnectionState::Connected
                && rx_open_channels.lock().len() == 4
                && tx_open_channels.lock().len() == 4
        });
        assert!(
            connected,
            "双端 libwebrtc 未在超时内建链成功: rx={:?}, tx={:?}, rx_dc={:?}, tx_dc={:?}, cand=({},{}), errs={:?}, rx_stats={:?}",
            rx.connection_state(),
            tx.connection_state(),
            *rx_open_channels.lock(),
            *tx_open_channels.lock(),
            rx_cand_total,
            tx_cand_total,
            cand_errors,
            rx.collect_stats().ok()
        );

        // 3. 验证 4 条 Xbox DataChannel 协议握手与 28B Metadata 双向传输
        let mut coord = XboxChannelCoordinator::new(1920, 1080, 100, false);
        for ch in XboxDataChannelKind::ALL {
            for pkt in coord.on_channel_state(ch, DataChannelState::Open, 10.0) {
                rx.send_data_channel(pkt.channel, &pkt.payload, pkt.is_binary)
                    .expect("发送握手报文失败");
                coord.record_startup_send_result(&pkt, true, 10.0);
            }
        }
        let received_handshake =
            wait_until(Duration::from_secs(5), || tx_messages.lock().len() >= 1);
        assert!(
            received_handshake,
            "对端未收到完整 Xbox 握手包: count={}",
            tx_messages.lock().len()
        );

        // 模拟服务端回传 message 握手 ACK，再通过 input 发送携带 28B metadata 的真实报文
        let ack_json = br#"{"type":"HandshakeAck","version":"messageV1","id":"ack-1"}"#;
        tx.send_data_channel(XboxDataChannelKind::Message, ack_json, false)
            .expect("tx 发送 HandshakeAck 失败");
        assert!(wait_until(Duration::from_secs(3), || {
            !rx_messages.lock().is_empty()
        }));
        for msg in rx_messages.lock().drain(..) {
            for pkt in coord.on_channel_message(&msg) {
                rx.send_data_channel(pkt.channel, &pkt.payload, pkt.is_binary)
                    .expect("发送 post-handshake 失败");
                coord.record_startup_send_result(&pkt, true, 20.0);
            }
        }
        assert!(coord.snapshot().message_handshake_acked);
        for pkt in coord.poll_startup(20.0) {
            rx.send_data_channel(pkt.channel, &pkt.payload, pkt.is_binary)
                .expect("发送 control/input bootstrap 失败");
            coord.record_startup_send_result(&pkt, true, 20.0);
        }
        assert!(coord.input_ready_for_gamepad_packets());
        for pkt in coord.poll_startup(520.0) {
            rx.send_data_channel(pkt.channel, &pkt.payload, pkt.is_binary)
                .expect("发送延迟手柄注册失败");
            coord.record_startup_send_result(&pkt, true, 520.0);
        }
        assert!(wait_until(Duration::from_secs(3), || {
            tx_messages.lock().iter().any(|msg| {
                msg.channel == XboxDataChannelKind::Control
                    && serde_json::from_slice::<serde_json::Value>(&msg.data)
                        .is_ok_and(|p| p["message"] == "gamepadChanged" && p["wasAdded"] == true)
            })
        }));

        coord.enqueue_frame_feedback(XboxStreamFrameMetadata {
            server_data_key: 0x0001_5F90,
            arrival_time_ms: 10.0,
            submitted_time_ms: 11.0,
            decoded_time_ms: 12.0,
            rendered_time_ms: 13.0,
        });
        let mut base_gamepad = vec![0u8; 38];
        base_gamepad[..2].copy_from_slice(&2u16.to_le_bytes());
        base_gamepad[14] = 1;
        let meta_packet = coord.attach_pending_feedback_to_gamepad_packet(&base_gamepad, 16.0);
        assert_eq!(meta_packet.len(), 38 + 1 + 28);
        rx.send_data_channel(XboxDataChannelKind::Input, &meta_packet, true)
            .expect("发送 28B metadata 失败");
        assert!(wait_until(Duration::from_secs(3), || {
            tx_messages
                .lock()
                .iter()
                .any(|m| m.channel == XboxDataChannelKind::Input && m.data == meta_packet)
        }));

        // 4. 发送真实 H.264 Annex-B 关键帧 + P 帧，验证 libwebrtc RTP 打包/SRTP/重组/PacketInfos/透传解码
        let keyframe_annexb: Vec<u8> = vec![
            0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0xe0, 0x1f, 0xda, 0x01, 0x40, 0x16, 0xec, 0x04,
            0x40, 0x00, 0x00, 0x03, 0x00, 0x40, 0x00, 0x00, 0x0f, 0x03, 0xc6, 0x0c, 0x65, 0x80,
            0x00, 0x00, 0x00, 0x01, 0x68, 0xce, 0x3c, 0x80, // PPS
            0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x00, 0x10, 0xff, 0xee, 0xdd, 0xcc,
        ];
        let delta_annexb: Vec<u8> = vec![
            0x00, 0x00, 0x00, 0x01, 0x41, 0x9a, 0x22, 0x11, 0x44, 0x55, 0x66, 0x77, 0x88,
        ];

        // 等待发送端 BWE 初始化就绪并收到首帧关键帧，再推送 P 帧避免 EncoderQueue 覆盖
        let mut got_keyframe = false;
        for attempt in 0..20 {
            tx.push_loopback_h264_frame(&keyframe_annexb, 640, 360, true, 90_000 + attempt * 3_000)
                .expect("推送关键帧失败");
            if wait_until(Duration::from_millis(200), || !rx_frames.lock().is_empty()) {
                got_keyframe = true;
                break;
            }
        }
        assert!(got_keyframe, "接收端未在超时内收到关键帧 H.264");

        let key_count = rx_frames.lock().len();
        tx.push_loopback_h264_frame(&delta_annexb, 640, 360, false, 180_000)
            .expect("推送 P 帧失败");

        let got_frames = wait_until(Duration::from_secs(5), || {
            rx_frames.lock().len() > key_count
        });
        assert!(
            got_frames,
            "接收端未在超时内收到 P 帧 H.264: actual={}",
            rx_frames.lock().len()
        );

        let frames = rx_frames.lock().clone();
        assert!(frames[0].is_keyframe, "首帧应为关键帧");
        assert!(
            !frames[0].annex_b_payload.is_empty(),
            "首帧 H.264 负载不应为空"
        );
        assert!(
            frames[0].timing.packet_count >= 1,
            "PacketInfos 应提供有效 packet_count"
        );
        assert!(
            frames[0].timing.assembly_span_ms().is_some(),
            "应提取到有效的首包/尾包到达时间"
        );
        // 验证可直接转换为 native_video 所需的 4 字节大端长度前缀格式
        let avcc = frames[0].to_length_prefixed_nalus();
        assert!(avcc.len() >= 12);

        // 5. 验证切入点 #2 动态 Jitter Buffer 目标与切入点 #6 GetStats + DiagnosticsTracker
        rx.set_jitter_buffer_min_delay_ms(Some(15.0), Some(20.0))
            .expect("设置最小抖动缓冲失败");
        rx.set_jitter_buffer_min_delay_ms(None, None)
            .expect("恢复默认抖动缓冲失败");

        let stats = rx.collect_stats().expect("collect_stats 失败");
        assert!(
            stats.video_packets_received >= 1 && stats.video_frames_received >= 1,
            "RTCStats 应观测到真实视频包与帧: {stats:?}"
        );

        let mut tracker = RtcDiagnosticsTracker::new(500);
        for f in &frames {
            tracker.record_encoded_frame(f);
        }
        tracker.update_stats(stats);
        let health = tracker.snapshot(rx.connection_state());
        assert!(health.recovery.clean_anchor_committed);
        // 6. 幂等关闭验证
        rx.close();
        rx.close();
        tx.close();
        tx.close();
    }

    #[test]
    fn guarded_audio_device_module_blocks_recording_when_mic_disabled_and_toggles_safely() {
        let cfg = loopback_config("audio-guard");
        let session =
            LibWebRtcSession::create_internal(cfg, Arc::new(|_| {}), false).expect("创建会话失败");

        let t0 = session.audio_telemetry();
        assert!(
            !t0.recording_initialized && !t0.recording_active && !t0.local_audio_track_bound,
            "默认闭麦时绝不应初始化或绑定本地录音音轨"
        );

        // 先创建标准 audio sendrecv transceiver，验证懒加载开麦时能绑定到发送轨
        let _offer = session.create_offer(false).expect("生成 Offer 失败");
        let t_pre = session.audio_telemetry();
        assert!(
            !t_pre.local_audio_track_bound && !t_pre.recording_initialized,
            "仅建 Offer 未开麦时不应触发录音或绑定本地音轨"
        );

        session
            .set_microphone_enabled(true)
            .expect("开启麦克风开关失败");
        let t_on = session.audio_telemetry();
        assert!(
            t_on.local_audio_track_bound,
            "开麦后应按需创建并绑定本地上行 AudioTrack"
        );

        session
            .set_microphone_enabled(false)
            .expect("关闭麦克风开关失败");
        let t1 = session.audio_telemetry();
        assert!(
            !t1.recording_initialized && !t1.recording_active && !t1.local_audio_track_bound,
            "闭麦后应解绑上行音轨并彻底停止录音会话"
        );

        session.close();
    }

    #[test]
    fn audio_output_volume_and_mute_apply_through_bridge_and_clamp() {
        let cfg = loopback_config("audio-output");
        let session =
            LibWebRtcSession::create_internal(cfg, Arc::new(|_| {}), false).expect("创建会话失败");

        session
            .set_audio_output(true, 0.35)
            .expect("静音与音量下发失败");
        let t0 = session.audio_telemetry();
        assert!(t0.muted);
        assert!((t0.volume - 0.35).abs() < 1e-5);

        session
            .set_audio_output(false, 1.8)
            .expect("取消静音并夹紧音量失败");
        let t1 = session.audio_telemetry();
        assert!(!t1.muted);
        assert!((t1.volume - 1.0).abs() < 1e-5);

        session
            .set_audio_output(false, -0.5)
            .expect("负音量夹紧失败");
        let t2 = session.audio_telemetry();
        assert!((t2.volume - 0.0).abs() < 1e-5);

        session.close();
        assert!(session.set_audio_output(false, 0.5).is_err());
    }

    #[test]
    fn repeated_create_and_destroy_sessions_are_clean_and_safe() {
        let backend = LibWebRtcBackend::new();
        for round in 0..3 {
            let cfg = loopback_config(&format!("lifecycle-{round}"));
            let session = backend
                .create_session(cfg, Arc::new(|_| {}))
                .expect("创建会话失败");
            let offer = session.create_offer(false).expect("create_offer 失败");
            session
                .set_local_offer(&offer)
                .expect("set_local_offer 失败");
            session.close();
            session.close();
            assert_eq!(session.connection_state(), RtcConnectionState::Closed);
        }
    }

    #[test]
    fn field_trials_validation_and_injection_work() {
        let backend = LibWebRtcBackend::new();

        // 非法格式被拦截
        let mut bad_cfg = loopback_config("bad-trials");
        bad_cfg.jitter_and_trials.field_trials = "WebRTC-InvalidWithoutSlash".to_string();
        assert!(backend.create_session(bad_cfg, Arc::new(|_| {})).is_err());

        // 合法格式成功创建真实 libwebrtc 会话
        let mut ok_cfg = loopback_config("ok-trials");
        ok_cfg.jitter_and_trials.field_trials =
            "WebRTC-ZeroPlayoutDelay/min_pacing:0ms/".to_string();
        let session = backend
            .create_session(ok_cfg, Arc::new(|_| {}))
            .expect("合法 FieldTrials 应成功创建会话");
        session.close();
    }

    #[test]
    fn create_offer_supports_ice_restart_and_reentrant_callback_does_not_deadlock() {
        let session_slot: Arc<Mutex<Option<Arc<LibWebRtcSession>>>> = Arc::new(Mutex::new(None));
        let slot_cb = Arc::clone(&session_slot);
        let mut cfg = loopback_config("reentrant-test");
        cfg.audio.muted = true;
        cfg.audio.volume = 0.35;

        let session = Arc::new(
            LibWebRtcSession::create_internal(
                cfg,
                Arc::new(move |evt| {
                    if let RtcEvent::DataChannelStateChanged { channel, .. } = evt {
                        // 在 C++ RegisterChannel 回调中同步重入 session 方法，不得死锁
                        if let Some(s) = slot_cb.lock().as_ref().cloned() {
                            let _ = s.data_channel_buffered_amount(channel);
                            let _ = s.send_data_channel(channel, b"probe", false);
                        }
                    }
                }),
                false,
            )
            .expect("create session"),
        );
        *session_slot.lock() = Some(Arc::clone(&session));

        let initial_offer = session.create_offer(false).expect("initial offer");
        session
            .set_local_offer(&initial_offer)
            .expect("set local offer");

        let extract_ufrag = |sdp: &str| -> Option<String> {
            sdp.lines()
                .find(|l| l.starts_with("a=ice-ufrag:"))
                .map(|l| l.trim().to_string())
        };
        let ufrag_before = extract_ufrag(&initial_offer).expect("ufrag before");
        let restart_offer = session.create_offer(true).expect("ice restart offer");
        let ufrag_after = extract_ufrag(&restart_offer).expect("ufrag after");
        assert_ne!(
            ufrag_before, ufrag_after,
            "ice_restart=true 应生成新的 ice-ufrag"
        );

        let telem = session.audio_telemetry();
        assert!(telem.muted);
        assert!((telem.volume - 0.35).abs() < 1e-4);
        session.close();
    }
}
