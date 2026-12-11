//! Windows 原生视频硬件后端：零 FFmpeg 依赖，基于 Media Foundation H.264 MFT + D3D11 + DirectComposition。

pub mod d3d11_engine;
pub mod decoder_mf;
pub mod surface_host;

use std::sync::{Arc, OnceLock};

use parking_lot::Mutex;
use tauri::WebviewWindow;
use windows::Win32::System::Performance::{QueryPerformanceCounter, QueryPerformanceFrequency};

use crate::mods::native_video::backend::NativeVideoBackend;
use crate::mods::native_video::types::{
    CaptureFrame, DisplayClockSnapshot, EncodedAccessUnit, PresentReceipt, ShaderRenderParams,
};

use d3d11_engine::D3d11Engine;
use decoder_mf::{DecodedD3d11Frame, MfH264Decoder};
use surface_host::WindowsSurfaceHost;

static QPC_FREQ_KHZ: OnceLock<f64> = OnceLock::new();

fn qpc_freq_khz() -> f64 {
    *QPC_FREQ_KHZ.get_or_init(|| unsafe {
        let mut freq = 0i64;
        if QueryPerformanceFrequency(&mut freq).is_ok() && freq > 0 {
            (freq as f64) / 1000.0
        } else {
            1.0
        }
    })
}

pub fn qpc_to_ms(qpc: i64) -> f64 {
    (qpc as f64) / qpc_freq_khz()
}

pub fn clock_ms() -> f64 {
    unsafe {
        let mut counter = 0i64;
        if QueryPerformanceCounter(&mut counter).is_ok() {
            qpc_to_ms(counter)
        } else {
            0.0
        }
    }
}

struct WindowsPipelineState {
    engine: D3d11Engine,
    decoder: MfH264Decoder,
    surface: WindowsSurfaceHost,
    params: ShaderRenderParams,
    last_frame: Option<DecodedD3d11Frame>,
    decoded_count: u32,
    submit_count: u32,
    closed: bool,
}

// SAFETY: `WindowsPipelineState` 仅在 `Mutex` 独占锁内访问，且底层 D3D11 设备已启用 `SetMultithreadProtected(true)`。
unsafe impl Send for WindowsPipelineState {}

pub struct WindowsBackend {
    state: Mutex<WindowsPipelineState>,
    on_receipt: Arc<dyn Fn(PresentReceipt) + Send + Sync>,
}

impl WindowsBackend {
    pub fn open<F>(window: &WebviewWindow, on_receipt: F) -> Result<Self, String>
    where
        F: Fn(PresentReceipt) + Send + Sync + 'static,
    {
        let engine = D3d11Engine::new()?;
        let decoder = MfH264Decoder::new(&engine.device)?;
        let surface = WindowsSurfaceHost::new(window, &engine.device)?;
        Ok(Self {
            state: Mutex::new(WindowsPipelineState {
                engine,
                decoder,
                surface,
                params: ShaderRenderParams::default(),
                last_frame: None,
                decoded_count: 0,
                submit_count: 0,
                closed: false,
            }),
            on_receipt: Arc::new(on_receipt),
        })
    }
}

impl NativeVideoBackend for WindowsBackend {
    fn decode_frame(&self, au: &EncodedAccessUnit, seed: &PresentReceipt) -> Result<(), String> {
        let receipt_opt = {
            let mut st = self.state.lock();
            if st.closed {
                return Err("native video session closed".to_owned());
            }
            let mut receipt = *seed;
            receipt.decode_start = clock_ms();
            let decoded = match st.decoder.decode_access_unit(&au.data) {
                Ok(frame) => frame,
                Err(err) => {
                    st.decoder.flush();
                    return Err(err);
                }
            };
            let Some(frame) = decoded else {
                return Ok(());
            };
            receipt.decoded = clock_ms();
            st.decoded_count = st.decoded_count.wrapping_add(1);
            receipt.decoded_count = st.decoded_count;
            receipt.width = frame.width;
            receipt.height = frame.height;

            let params = st.params;
            let device = st.engine.device.clone();
            let (rtv, dst_w, dst_h) = st.surface.ensure_size_and_rtv(&device)?;
            let outcome = st
                .engine
                .render_frame_to_rtv(&frame, &rtv, dst_w, dst_h, &params)?;
            receipt.sr_active = outcome.sr_active;
            receipt.allocated_texture_bytes = outcome.allocated_texture_bytes;
            receipt.submitted = clock_ms();
            st.submit_count = st.submit_count.wrapping_add(1);
            receipt.submit_count = st.submit_count;

            let presented_stat = st.surface.present_immediate()?;
            let now = clock_ms();
            receipt.gpu_completed = now;
            receipt.presented = if presented_stat > 0.0 && presented_stat >= receipt.submitted {
                presented_stat
            } else {
                now
            };
            receipt.effect_epoch = params.effect_epoch;
            receipt.display_clock_epoch = st.surface.display_clock_snapshot().epoch;
            st.last_frame = Some(frame);
            Some(receipt)
        };

        if let Some(receipt) = receipt_opt {
            (self.on_receipt)(receipt);
        }
        Ok(())
    }

    fn update_render_params(&self, params: &ShaderRenderParams) -> Result<(), String> {
        let mut st = self.state.lock();
        if st.closed {
            return Err("native video session closed".to_owned());
        }
        st.params = *params;
        Ok(())
    }

    fn set_overlay_visible(&self, visible: bool) -> Result<bool, String> {
        let mut st = self.state.lock();
        if st.closed {
            return Err("native video session closed".to_owned());
        }
        st.surface.set_overlay_visible(visible)
    }

    fn capture_frame(&self) -> Result<CaptureFrame, String> {
        let mut st = self.state.lock();
        if st.closed {
            return Err("native video session closed".to_owned());
        }
        let Some(frame) = st.last_frame.clone() else {
            return Err("no decoded frame available for capture".to_owned());
        };
        let params = st.params;
        st.engine.capture_nv12(&frame, &params)
    }

    fn display_clock_snapshot(&self) -> DisplayClockSnapshot {
        self.state.lock().surface.display_clock_snapshot()
    }

    fn close(&self) {
        let mut st = self.state.lock();
        if st.closed {
            return;
        }
        st.closed = true;
        st.last_frame = None;
        st.engine.release_sr_pool();
        st.decoder.flush();
        st.surface.restore_webview();
    }
}
