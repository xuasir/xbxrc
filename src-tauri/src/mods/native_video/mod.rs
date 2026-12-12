//! 跨平台原生视频入口：一份平台无关 Rust 调度核心，对称驱动 macOS (VideoToolbox/Metal)
//! 与 Windows (Media Foundation H.264 MFT / D3D11 / DirectComposition)。

pub mod backend;
pub mod core;
pub mod types;

#[cfg(target_os = "macos")]
pub mod macos;

#[cfg(target_os = "windows")]
pub mod windows;

use backend::NativeVideoBackend;
use core::scheduler::UnifiedPresentationScheduler;
use parking_lot::Mutex;
use std::sync::Arc;
use tauri::{
    ipc::{Channel, InvokeBody, Request, Response},
    Manager, State, WebviewWindow,
};
use types::{
    EncodedAccessUnit, NativeVideoRenderConfig, PipelineDiagnosticsSnapshot, PresentReceipt,
};

/// 跨平台高精单调时钟（毫秒）。
pub fn clock_ms() -> f64 {
    crate::mods::streaming::clock::monotonic_now_ms()
}

#[no_mangle]
pub extern "C" fn xbx_process_monotonic_clock_ms() -> f64 {
    clock_ms()
}

/// 只读上屏回执观察者（例如供 `native_rtc` 将真实原帧回执自动回灌为 28B Xbox 帧反馈）。
pub type PresentReceiptObserver = Arc<dyn Fn(&PresentReceipt) + Send + Sync>;

/// 原生编码帧投递结果：区分无活跃视频会话与真实硬解错误，避免窗口未开时误触发 PLI。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum NativeVideoIngressOutcome {
    Submitted,
    NoActiveSession,
    DecodeFailed(String),
}

/// 回执上下文：所有平台回执统一先经过 `UnifiedPresentationScheduler` 补齐代际与成本学习，再发往前端 Channel 与可选宿主观察者。
struct ReceiptBridge {
    scheduler: Arc<Mutex<UnifiedPresentationScheduler>>,
    channel: Channel<PresentReceipt>,
    observer: Arc<Mutex<Option<PresentReceiptObserver>>>,
}

impl ReceiptBridge {
    fn emit(&self, receipt: &PresentReceipt) {
        let mut enriched = *receipt;
        self.scheduler.lock().observe_receipt(&mut enriched);
        let _ = self.channel.send(enriched);
        let observer = self.observer.lock().clone();
        if let Some(observer) = observer {
            observer(&enriched);
        }
    }
}

#[cfg(target_os = "macos")]
extern "C" fn mac_receipt_trampoline(context: *const std::ffi::c_void, event: &PresentReceipt) {
    let bridge = unsafe { &*context.cast::<ReceiptBridge>() };
    bridge.emit(event);
}

#[cfg(target_os = "macos")]
extern "C" fn mac_release_trampoline(context: *const std::ffi::c_void) {
    drop(unsafe { Box::from_raw(context.cast_mut().cast::<ReceiptBridge>()) });
}

struct SessionHandle {
    backend: Arc<dyn NativeVideoBackend>,
    scheduler: Arc<Mutex<UnifiedPresentationScheduler>>,
    effects: Mutex<(NativeVideoRenderConfig, bool)>,
}

impl SessionHandle {
    fn new(
        backend: Arc<dyn NativeVideoBackend>,
        scheduler: Arc<Mutex<UnifiedPresentationScheduler>>,
    ) -> Arc<Self> {
        let config = scheduler.lock().render_config.clone();
        Arc::new(Self {
            backend,
            scheduler,
            effects: Mutex::new((config, false)),
        })
    }

    fn decode(&self, au: &EncodedAccessUnit) -> Result<(), String> {
        let (seed, dirty_params) = {
            let mut sch = self.scheduler.lock();
            sch.sync_display_clock(self.backend.display_clock_snapshot());
            let epochs = sch.epochs;
            let dirty_params = sch.take_dirty_shader_params();
            let seed = PresentReceipt {
                rtp: au.rtp,
                ssrc: au.ssrc,
                ingress: au.ingress_ms,
                target: au.target_ms,
                format_epoch: epochs.format,
                effect_epoch: epochs.effect,
                display_clock_epoch: epochs.display_clock,
                ..Default::default()
            };
            (seed, dirty_params)
        };
        if let Some(params) = dirty_params {
            let _ = self.backend.update_render_params(&params);
        }
        self.backend.decode_frame(au, &seed)
    }

    fn update_config(&self, config: NativeVideoRenderConfig) -> Result<(), String> {
        let mut effects = self.effects.lock();
        effects.0 = config;
        self.apply_effects(&effects)
    }

    fn set_environment_constrained(&self, constrained: bool) -> Result<(), String> {
        let mut effects = self.effects.lock();
        if effects.1 == constrained {
            return Ok(());
        }
        effects.1 = constrained;
        self.apply_effects(&effects)
    }

    fn apply_effects(&self, effects: &(NativeVideoRenderConfig, bool)) -> Result<(), String> {
        let mut config = effects.0.clone();
        if effects.1 {
            config.super_resolution_enabled = false;
            config.frame_generation_enabled = false;
        }
        let params = {
            let mut sch = self.scheduler.lock();
            sch.update_config(config).map(|plan| plan.params)
        };
        if let Some(params) = params {
            self.backend.update_render_params(&params)?;
        }
        Ok(())
    }

    fn set_overlay_visible(&self, visible: bool) -> Result<bool, String> {
        let changed = self.backend.set_overlay_visible(visible)?;
        if changed {
            self.scheduler.lock().set_overlay_visible(visible);
        }
        Ok(changed)
    }

    fn capture(&self) -> Result<Vec<u8>, String> {
        let frame = self.backend.capture_frame()?;
        Ok(frame.into_ipc_bytes())
    }

    fn diagnostics(&self) -> PipelineDiagnosticsSnapshot {
        let mut sch = self.scheduler.lock();
        sch.sync_display_clock(self.backend.display_clock_snapshot());
        sch.diagnostics(clock_ms())
    }

    fn close(&self) {
        self.backend.close();
    }
}

#[derive(Default)]
struct SessionsInner {
    active: Mutex<Option<(u32, Option<Arc<SessionHandle>>)>>,
    receipt_observer: Arc<Mutex<Option<PresentReceiptObserver>>>,
}

#[derive(Clone, Default)]
pub struct Sessions {
    inner: Arc<SessionsInner>,
}

impl Sessions {
    pub fn reset(&self) {
        let previous = self.inner.active.lock().take();
        if let Some((_, Some(handle))) = previous {
            handle.close();
        }
    }

    /// 注册或清除上屏回执观察者（回调在释放内部锁后执行）。
    pub fn set_receipt_observer(&self, observer: Option<PresentReceiptObserver>) {
        *self.inner.receipt_observer.lock() = observer;
    }

    pub fn set_active_overlay_visible(&self, visible: bool) -> Result<bool, String> {
        let handle = self
            .inner
            .active
            .lock()
            .as_ref()
            .and_then(|(_, handle)| handle.clone());
        match handle {
            Some(handle) => handle.set_overlay_visible(visible),
            None => Ok(false),
        }
    }

    pub fn set_environment_constrained(&self, constrained: bool) {
        let handle = self
            .inner
            .active
            .lock()
            .as_ref()
            .and_then(|(_, handle)| handle.clone());
        if let Some(handle) = handle {
            if let Err(error) = handle.set_environment_constrained(constrained) {
                log::warn!("Native effect constraint failed: {error}");
            }
        }
    }

    pub fn has_active_session(&self) -> bool {
        matches!(self.inner.active.lock().as_ref(), Some((_, Some(_))))
    }

    /// 获取当前活跃原生视频管线的只读诊断快照（供 `NativeStreamCoordinator` 进程内直读）。
    pub fn active_diagnostics(&self) -> Option<PipelineDiagnosticsSnapshot> {
        let handle = {
            let guard = self.inner.active.lock();
            match guard.as_ref() {
                Some((_, Some(handle))) => Some(Arc::clone(handle)),
                _ => None,
            }
        }?;
        Some(handle.diagnostics())
    }

    /// 将 Rust 原生 WebRTC 透传出的 AVCC H.264 帧直接送入当前活跃的 `native_video` 硬解后端。
    pub fn submit_encoded_frame(
        &self,
        rtp: u32,
        ssrc: u32,
        is_key: bool,
        ingress_ms: f64,
        target_ms: f64,
        avcc_data: Vec<u8>,
    ) -> NativeVideoIngressOutcome {
        let current = {
            let guard = self.inner.active.lock();
            match guard.as_ref() {
                Some((epoch, Some(handle))) => Some((*epoch, Arc::clone(handle))),
                _ => None,
            }
        };
        let Some((epoch, handle)) = current else {
            return NativeVideoIngressOutcome::NoActiveSession;
        };
        let au = EncodedAccessUnit {
            epoch,
            rtp,
            ssrc,
            is_key,
            ingress_ms,
            target_ms,
            data: avcc_data,
        };
        match handle.decode(&au) {
            Ok(()) => NativeVideoIngressOutcome::Submitted,
            Err(err) => NativeVideoIngressOutcome::DecodeFailed(err),
        }
    }

    fn active_handle(&self, epoch: u32) -> Result<Arc<SessionHandle>, String> {
        let guard = self.inner.active.lock();
        let Some((current, Some(handle))) = guard.as_ref() else {
            return Err("native video session closed".to_owned());
        };
        if *current != epoch {
            return Err("expired native video session".to_owned());
        }
        Ok(Arc::clone(handle))
    }

    #[cfg(test)]
    pub fn install_test_backend(&self, epoch: u32, backend: Arc<dyn NativeVideoBackend>) {
        let scheduler = Arc::new(Mutex::new(UnifiedPresentationScheduler::new(epoch)));
        let handle = SessionHandle::new(backend, scheduler);
        *self.inner.active.lock() = Some((epoch, Some(handle)));
    }

    #[cfg(test)]
    pub fn emit_test_receipt(&self, receipt: &PresentReceipt) {
        let observer = self.inner.receipt_observer.lock().clone();
        if let Some(observer) = observer {
            observer(receipt);
        }
    }
}

fn require_main(window: &WebviewWindow) -> Result<(), String> {
    if window.label() == "main" {
        Ok(())
    } else {
        Err("native video requires main webview".to_owned())
    }
}

#[tauri::command]
pub fn native_video_clock(window: WebviewWindow) -> Result<f64, String> {
    require_main(&window)?;
    Ok(clock_ms())
}

#[tauri::command]
pub async fn native_video_open(
    window: WebviewWindow,
    epoch: u32,
    events: Channel<PresentReceipt>,
    config: Option<NativeVideoRenderConfig>,
) -> Result<(), String> {
    require_main(&window)?;
    let app = window.app_handle().clone();
    let previous = app
        .state::<Sessions>()
        .inner
        .active
        .lock()
        .replace((epoch, None));
    if let Some((_, Some(handle))) = previous {
        let _ = tokio::task::spawn_blocking(move || handle.close()).await;
    }

    let scheduler = Arc::new(Mutex::new(UnifiedPresentationScheduler::new(epoch)));
    if let Some(initial) = config {
        scheduler.lock().update_config(initial);
    }
    let initial_params = scheduler.lock().effective_shader_params();

    #[cfg(target_os = "macos")]
    {
        let (tx, rx) = tokio::sync::oneshot::channel();
        let scheduler_clone = Arc::clone(&scheduler);
        window
            .with_webview(move |web| {
                let state = app.state::<Sessions>();
                let observer = Arc::clone(&state.inner.receipt_observer);
                let mut active = state.inner.active.lock();
                let result = match active.as_mut() {
                    Some((current, slot)) if *current == epoch => {
                        let bridge = Box::into_raw(Box::new(ReceiptBridge {
                            scheduler: Arc::clone(&scheduler_clone),
                            channel: events,
                            observer,
                        }))
                        .cast();
                        match unsafe {
                            macos::MacOsBackend::open(
                                web.inner(),
                                bridge,
                                mac_receipt_trampoline,
                                mac_release_trampoline,
                            )
                        } {
                            Ok(backend) => {
                                let _ = backend.update_render_params(&initial_params);
                                *slot =
                                    Some(SessionHandle::new(Arc::new(backend), scheduler_clone));
                                Ok(())
                            }
                            Err(err) => {
                                mac_release_trampoline(bridge);
                                Err(err)
                            }
                        }
                    }
                    _ => Err("expired native video session".to_owned()),
                };
                let _ = tx.send(result);
            })
            .map_err(|e| e.to_string())?;
        rx.await.map_err(|e| e.to_string())?
    }

    #[cfg(target_os = "windows")]
    {
        let state = app.state::<Sessions>();
        let bridge = Arc::new(ReceiptBridge {
            scheduler: Arc::clone(&scheduler),
            channel: events,
            observer: Arc::clone(&state.inner.receipt_observer),
        });
        let backend = windows::WindowsBackend::open(&window, move |receipt| {
            bridge.emit(&receipt);
        })?;
        let _ = backend.update_render_params(&initial_params);
        let mut active = state.inner.active.lock();
        match active.as_mut() {
            Some((current, slot)) if *current == epoch => {
                *slot = Some(SessionHandle::new(Arc::new(backend), scheduler));
                Ok(())
            }
            _ => {
                backend.close();
                Err("expired native video session".to_owned())
            }
        }
    }

    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        let _ = (events, initial_params);
        Err("native video backend is unsupported on this platform".to_owned())
    }
}

/// 32 字节小端帧头 + 4 字节大端长度前缀的 H.264 NAL 访问单元。
#[tauri::command]
pub async fn native_video_frame(
    window: WebviewWindow,
    state: State<'_, Sessions>,
    request: Request<'_>,
) -> Result<(), String> {
    require_main(&window)?;
    let InvokeBody::Raw(bytes) = request.body() else {
        return Err("expected binary access unit".to_owned());
    };
    if !(37..=8_388_608).contains(&bytes.len()) {
        return Err("invalid access unit size".to_owned());
    }
    let word = |i: usize| u32::from_le_bytes(bytes[i..i + 4].try_into().unwrap());
    let time = |i: usize| f64::from_le_bytes(bytes[i..i + 8].try_into().unwrap());
    let epoch = word(0);
    let rtp = word(4);
    let ssrc = word(8);
    let key = word(12);
    let ingress_ms = time(16);
    let target_ms = time(24);
    if !ingress_ms.is_finite() || !target_ms.is_finite() || key > 1 {
        return Err("invalid access unit header".to_owned());
    }
    let handle = state.active_handle(epoch)?;
    let au = EncodedAccessUnit {
        epoch,
        rtp,
        ssrc,
        is_key: key == 1,
        ingress_ms,
        target_ms,
        data: bytes[32..].to_vec(),
    };
    tokio::task::spawn_blocking(move || handle.decode(&au))
        .await
        .map_err(|e| format!("decode task failed: {e}"))?
}

#[tauri::command]
pub async fn native_video_config(
    window: WebviewWindow,
    state: State<'_, Sessions>,
    epoch: u32,
    config: NativeVideoRenderConfig,
) -> Result<(), String> {
    require_main(&window)?;
    let handle = state.active_handle(epoch)?;
    tokio::task::spawn_blocking(move || handle.update_config(config))
        .await
        .map_err(|e| format!("config task failed: {e}"))?
}

#[tauri::command]
pub async fn native_video_overlay(
    window: WebviewWindow,
    state: State<'_, Sessions>,
    epoch: u32,
    visible: bool,
) -> Result<bool, String> {
    require_main(&window)?;
    let handle = state.active_handle(epoch)?;
    tokio::task::spawn_blocking(move || handle.set_overlay_visible(visible))
        .await
        .map_err(|e| format!("overlay task failed: {e}"))?
}

/// 将原生视频管线捕获的 `[u32 width][u32 height][RGBA8...]` 原始字节在进程内直接编码为 PNG。
pub fn encode_rgba_capture_to_png(raw: &[u8]) -> Result<Vec<u8>, String> {
    if raw.len() < 8 {
        return Err("原生截图数据头不完整".to_string());
    }
    let width = u32::from_le_bytes([raw[0], raw[1], raw[2], raw[3]]);
    let height = u32::from_le_bytes([raw[4], raw[5], raw[6], raw[7]]);
    if width == 0 || height == 0 {
        return Err(format!("原生截图尺寸无效: {width}x{height}"));
    }
    let expected = (width as usize)
        .checked_mul(height as usize)
        .and_then(|pixels| pixels.checked_mul(4))
        .ok_or_else(|| "原生截图尺寸溢出".to_string())?;
    if raw.len() < 8 + expected {
        return Err(format!(
            "原生截图字节长度不足: 实际 {}，需要 {}",
            raw.len(),
            8 + expected
        ));
    }

    let mut out = Vec::with_capacity((expected / 4).max(1024));
    {
        let mut encoder = png::Encoder::new(&mut out, width, height);
        encoder.set_color(png::ColorType::Rgba);
        encoder.set_depth(png::BitDepth::Eight);
        encoder.set_compression(png::Compression::Fast);
        let mut writer = encoder
            .write_header()
            .map_err(|e| format!("PNG 头部写入失败: {e}"))?;
        writer
            .write_image_data(&raw[8..8 + expected])
            .map_err(|e| format!("PNG 像素编码失败: {e}"))?;
    }
    Ok(out)
}

#[tauri::command]
pub async fn native_video_capture(
    window: WebviewWindow,
    state: State<'_, Sessions>,
    epoch: u32,
) -> Result<Response, String> {
    require_main(&window)?;
    let handle = state.active_handle(epoch)?;
    let bytes = tokio::task::spawn_blocking(move || handle.capture())
        .await
        .map_err(|e| format!("capture task failed: {e}"))??;
    Ok(Response::new(bytes))
}

/// 零 Base64 原生截图直写：进程内捕获 RGBA → PNG 编码 → 直接写入本地相册。
#[tauri::command]
pub async fn native_video_save_screenshot(
    window: WebviewWindow,
    state: State<'_, Sessions>,
    app_state: State<'_, crate::AppState>,
    epoch: u32,
    title_name: String,
    xbox_title_id: Option<String>,
) -> Result<crate::mods::data::LocalMedia, String> {
    require_main(&window)?;
    let handle = state.active_handle(epoch)?;
    let png_bytes = tokio::task::spawn_blocking(move || {
        let raw = handle.capture()?;
        encode_rgba_capture_to_png(&raw)
    })
    .await
    .map_err(|e| format!("screenshot task failed: {e}"))??;

    app_state
        .data
        .save_local_screenshot_bytes(&png_bytes, title_name, xbox_title_id)
        .await
        .map_err(|e| e.to_string())
}

#[tauri::command]
pub fn native_video_diagnostics(
    window: WebviewWindow,
    state: State<'_, Sessions>,
    epoch: u32,
) -> Result<PipelineDiagnosticsSnapshot, String> {
    require_main(&window)?;
    let handle = state.active_handle(epoch)?;
    Ok(handle.diagnostics())
}

#[tauri::command]
pub async fn native_video_close(
    window: WebviewWindow,
    state: State<'_, Sessions>,
    epoch: u32,
) -> Result<(), String> {
    require_main(&window)?;
    let removed = {
        let mut active = state.inner.active.lock();
        if active
            .as_ref()
            .is_some_and(|(current, _)| *current == epoch)
        {
            active.take()
        } else {
            None
        }
    };
    if let Some((_, Some(handle))) = removed {
        let _ = tokio::task::spawn_blocking(move || handle.close()).await;
    }
    Ok(())
}

#[cfg(test)]
mod screenshot_tests {
    use super::encode_rgba_capture_to_png;

    #[test]
    fn encodes_rgba_capture_header_and_pixels_to_valid_png() {
        let mut raw = Vec::new();
        raw.extend_from_slice(&2u32.to_le_bytes());
        raw.extend_from_slice(&2u32.to_le_bytes());
        // 2x2 RGBA 像素
        raw.extend_from_slice(&[
            255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255,
        ]);

        let encoded = encode_rgba_capture_to_png(&raw).expect("RGBA 转 PNG 失败");
        assert!(encoded.starts_with(&[137, 80, 78, 71, 13, 10, 26, 10]));

        let decoder = png::Decoder::new(encoded.as_slice());
        let mut reader = decoder.read_info().expect("PNG 解码头部失败");
        let mut pixels = vec![0u8; reader.output_buffer_size()];
        let info = reader.next_frame(&mut pixels).expect("PNG 解码帧失败");
        assert_eq!(info.width, 2);
        assert_eq!(info.height, 2);
        assert_eq!(&pixels[..16], &raw[8..24]);
    }

    #[test]
    fn rejects_truncated_or_empty_capture_buffers() {
        assert!(encode_rgba_capture_to_png(&[0, 1, 2]).is_err());
        let mut zero_dims = Vec::new();
        zero_dims.extend_from_slice(&0u32.to_le_bytes());
        zero_dims.extend_from_slice(&2u32.to_le_bytes());
        assert!(encode_rgba_capture_to_png(&zero_dims).is_err());

        let mut truncated = Vec::new();
        truncated.extend_from_slice(&4u32.to_le_bytes());
        truncated.extend_from_slice(&4u32.to_le_bytes());
        truncated.extend_from_slice(&[0u8; 10]);
        assert!(encode_rgba_capture_to_png(&truncated).is_err());
    }
}
