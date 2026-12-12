//! Windows 原生视频硬件后端：零 FFmpeg 依赖，基于 Media Foundation H.264 MFT + D3D11 + DirectComposition。

pub mod d3d11_engine;
pub mod decoder_mf;
pub mod surface_host;

use std::sync::{Arc, OnceLock};

use parking_lot::Mutex;
use tauri::WebviewWindow;
use windows::Win32::System::Performance::{QueryPerformanceCounter, QueryPerformanceFrequency};

use crate::mods::native_video::backend::NativeVideoBackend;
use crate::mods::native_video::core::budget::DEFAULT_DESKTOP_TEXTURE_BUDGET_BYTES;
use crate::mods::native_video::core::frame_generation::resolve_fg_work_size;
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
    fg_prev_frame: Option<(DecodedD3d11Frame, PresentReceipt)>,
    fg_timeline_primed: bool,
    fg_last_rtp: u32,
    fg_last_format_epoch: u32,
    fg_last_arrival_ms: f64,
    fg_last_target_ms: f64,
    fg_source_interval_ms: f64,
    decoded_count: u32,
    submit_count: u32,
    closed: bool,
}

impl WindowsPipelineState {
    fn reset_fg_state(&mut self) {
        self.engine.release_fg_pool();
        self.fg_prev_frame = None;
        self.fg_timeline_primed = false;
        self.fg_source_interval_ms = 0.0;
        self.fg_last_target_ms = 0.0;
    }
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
                fg_prev_frame: None,
                fg_timeline_primed: false,
                fg_last_rtp: 0,
                fg_last_format_epoch: 0,
                fg_last_arrival_ms: 0.0,
                fg_last_target_ms: 0.0,
                fg_source_interval_ms: 0.0,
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
        let receipts: Vec<PresentReceipt> = {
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
                    st.reset_fg_state();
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
            receipt.frame_kind = 0;
            receipt.fg_work_height = 0;
            receipt.fg_gpu_ms = 0.0;
            receipt.fg_scene_cut = 0;

            let params = st.params;
            if params.fg_enabled == 0
                && (st.engine.fg_pool_bytes() > 0 || st.fg_prev_frame.is_some())
            {
                st.reset_fg_state();
            }

            let device = st.engine.device.clone();
            let (rtv, dst_w, dst_h) = st.surface.ensure_size_and_rtv(&device)?;
            let dclock = st.surface.display_clock_snapshot();
            let mut emitted: Vec<PresentReceipt> = Vec::with_capacity(2);
            let mut orig_target_ms = 0.0;

            // Phase 4 固定前瞻帧生成：满足 30->60 / 60->120 节奏、连续 RTP 与预算时先呈现 G(A,B)。
            if params.fg_enabled != 0 {
                let now_ms = clock_ms();
                let refresh_hz = if dclock.sample_count >= 3 && dclock.interval_ms > 0.0 {
                    1000.0 / dclock.interval_ms
                } else {
                    f64::from(dclock.maximum_hz.max(60))
                };

                let mut rtp_interval_ms = 0.0;
                let mut continuous_rtp = false;
                if st.fg_timeline_primed && receipt.format_epoch == st.fg_last_format_epoch {
                    let ticks = receipt.rtp.wrapping_sub(st.fg_last_rtp);
                    if ticks > 0 && ticks <= 45_000 && (now_ms - st.fg_last_arrival_ms) < 500.0 {
                        rtp_interval_ms = f64::from(ticks) / 90.0;
                        continuous_rtp = true;
                    }
                }
                if continuous_rtp {
                    if st.fg_source_interval_ms <= 0.0 {
                        st.fg_source_interval_ms = rtp_interval_ms;
                    } else {
                        st.fg_source_interval_ms =
                            st.fg_source_interval_ms * 0.75 + rtp_interval_ms * 0.25;
                    }
                }

                let slot_ms = if (26.0..=42.0).contains(&st.fg_source_interval_ms)
                    && refresh_hz >= 58.0
                {
                    1000.0 / 60.0
                } else if (13.0..=21.0).contains(&st.fg_source_interval_ms) && refresh_hz >= 115.0 {
                    1000.0 / 120.0
                } else {
                    0.0
                };

                if slot_ms > 0.0 {
                    let hold_slots = params.fg_hold_slots.clamp(1, 3);
                    let hold_ms = f64::from(hold_slots) * slot_ms;
                    let earliest_ms = now_ms + 4.0;
                    let latest_ms = now_ms + hold_ms + slot_ms * 2.5;

                    let reanchored = if !continuous_rtp || !st.fg_timeline_primed {
                        orig_target_ms = now_ms + hold_ms;
                        true
                    } else {
                        let candidate = st.fg_last_target_ms + rtp_interval_ms;
                        if candidate < earliest_ms || candidate > latest_ms {
                            orig_target_ms = now_ms + hold_ms;
                            true
                        } else {
                            orig_target_ms = candidate;
                            false
                        }
                    };

                    if !reanchored && params.fg_degrade_level < 3 {
                        if let Some((prev_frame, prev_receipt)) = st.fg_prev_frame.clone() {
                            if prev_receipt.format_epoch == receipt.format_epoch {
                                if let Some((work_w, work_h)) = resolve_fg_work_size(
                                    frame.width,
                                    frame.height,
                                    params.fg_work_height,
                                ) {
                                    let total_budget = if params.sr_budget_bytes > 0 {
                                        params.sr_budget_bytes
                                    } else {
                                        DEFAULT_DESKTOP_TEXTURE_BUDGET_BYTES
                                    };
                                    let fg_budget =
                                        total_budget.saturating_sub(st.engine.sr_pool_bytes());
                                    if let Ok(fg_out) = st.engine.dispatch_fg_optical_flow(
                                        &prev_frame,
                                        &frame,
                                        work_w,
                                        work_h,
                                        0.5,
                                        fg_budget,
                                    ) {
                                        if let Ok(gen_outcome) = st.engine.render_rgba_to_rtv(
                                            &fg_out.interp_srv,
                                            frame.width,
                                            frame.height,
                                            &rtv,
                                            dst_w,
                                            dst_h,
                                            &params,
                                        ) {
                                            let gen_submitted = clock_ms();
                                            st.submit_count = st.submit_count.wrapping_add(1);
                                            let gen_presented_stat =
                                                st.surface.present_immediate().unwrap_or(0.0);
                                            let gen_now = clock_ms();
                                            let mut gen_receipt = receipt;
                                            gen_receipt.frame_kind = 1;
                                            gen_receipt.fg_work_height = fg_out.work_height;
                                            gen_receipt.fg_gpu_ms = fg_out.gpu_ms;
                                            gen_receipt.fg_scene_cut = u32::from(fg_out.scene_cut);
                                            gen_receipt.sr_active = gen_outcome.sr_active;
                                            gen_receipt.allocated_texture_bytes =
                                                gen_outcome.allocated_texture_bytes;
                                            gen_receipt.submitted = gen_submitted;
                                            gen_receipt.submit_count = st.submit_count;
                                            gen_receipt.target =
                                                0.5 * (st.fg_last_target_ms + orig_target_ms);
                                            gen_receipt.gpu_completed = gen_now;
                                            gen_receipt.presented = if gen_presented_stat > 0.0
                                                && gen_presented_stat >= gen_submitted
                                            {
                                                gen_presented_stat
                                            } else {
                                                gen_now
                                            };
                                            gen_receipt.effect_epoch = params.effect_epoch;
                                            gen_receipt.display_clock_epoch = dclock.epoch;
                                            emitted.push(gen_receipt);
                                        }
                                    }
                                }
                            }
                        }
                    }

                    st.fg_timeline_primed = true;
                    st.fg_last_target_ms = orig_target_ms;
                } else {
                    st.fg_timeline_primed = false;
                }

                st.fg_last_rtp = receipt.rtp;
                st.fg_last_format_epoch = receipt.format_epoch;
                st.fg_last_arrival_ms = now_ms;
                st.fg_prev_frame = Some((frame.clone(), receipt));
            }

            // 呈现原帧 B（`frame_kind = 0`）
            let outcome = st
                .engine
                .render_frame_to_rtv(&frame, &rtv, dst_w, dst_h, &params)?;
            receipt.sr_active = outcome.sr_active;
            receipt.allocated_texture_bytes = outcome.allocated_texture_bytes;
            receipt.submitted = clock_ms();
            receipt.target = orig_target_ms;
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
            receipt.display_clock_epoch = dclock.epoch;
            st.last_frame = Some(frame);
            emitted.push(receipt);
            emitted
        };

        for receipt in receipts {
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
        if params.fg_enabled == 0 {
            st.reset_fg_state();
        }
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
        st.reset_fg_state();
        st.engine.release_sr_pool();
        st.decoder.flush();
        st.surface.restore_webview();
    }
}
