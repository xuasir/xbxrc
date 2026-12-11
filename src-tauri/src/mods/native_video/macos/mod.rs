//! macOS 原生视频硬件后端：封装 VideoToolbox + Metal 单 Pass 画质增强 + MetalFX/FSR1 空间超分 + 异步截图 + 只读显示时钟。

use crate::mods::native_video::backend::NativeVideoBackend;
use crate::mods::native_video::types::{
    CaptureFrame, DisplayClockSnapshot, EncodedAccessUnit, PresentReceipt, ShaderRenderParams,
};
use parking_lot::{Mutex, RwLock};
use std::ffi::c_void;
use std::slice;

const STREAMING_METAL_SHADER: &str = include_str!("shaders/streaming.metal");

#[repr(C)]
struct XbxCaptureOutput {
    width: u32,
    height: u32,
    rgba: *mut u8,
    rgba_len: usize,
}

extern "C" {
    fn xbx_mac_clock() -> f64;
    fn xbx_mac_open(
        webview: *mut c_void,
        shader_source: *const u8,
        shader_len: usize,
        context: *const c_void,
        receipt: extern "C" fn(*const c_void, &PresentReceipt),
        release: extern "C" fn(*const c_void),
    ) -> *mut c_void;
    fn xbx_mac_frame(
        session: *mut c_void,
        data: *const u8,
        size: usize,
        frame: &PresentReceipt,
        key: u32,
    ) -> i32;
    fn xbx_mac_update_config(session: *mut c_void, params: &ShaderRenderParams) -> i32;
    fn xbx_mac_set_overlay_visible(session: *mut c_void, visible: u32) -> i32;
    fn xbx_mac_capture(session: *mut c_void, out: *mut XbxCaptureOutput) -> i32;
    fn xbx_mac_capture_free(rgba: *mut u8);
    fn xbx_mac_display_clock(session: *mut c_void, out: *mut DisplayClockSnapshot);
    fn xbx_mac_close(session: *mut c_void);
}

pub fn clock_ms() -> f64 {
    unsafe { xbx_mac_clock() }
}

struct RawSession(*mut c_void);
// SAFETY: `MacOsBackend` 使用 `RwLock` 保证关闭时等待所有在途 FFI 返回，`decode_lock` 串行化 VideoToolbox 解码；
// Metal 渲染、PSO 预热与离屏截图各自在专用 GCD 队列上调度。
unsafe impl Send for RawSession {}
unsafe impl Sync for RawSession {}
impl Drop for RawSession {
    fn drop(&mut self) {
        unsafe { xbx_mac_close(self.0) };
    }
}

pub struct MacOsBackend {
    session: RwLock<Option<RawSession>>,
    decode_lock: Mutex<()>,
}

impl MacOsBackend {
    /// 必须在 AppKit 主线程（`WebviewWindow::with_webview` 回调内）调用。
    pub unsafe fn open(
        webview: *mut c_void,
        context: *const c_void,
        receipt: extern "C" fn(*const c_void, &PresentReceipt),
        release: extern "C" fn(*const c_void),
    ) -> Result<Self, String> {
        let ptr = xbx_mac_open(
            webview,
            STREAMING_METAL_SHADER.as_ptr(),
            STREAMING_METAL_SHADER.len(),
            context,
            receipt,
            release,
        );
        if ptr.is_null() {
            Err("macOS Metal surface unavailable".to_owned())
        } else {
            Ok(Self {
                session: RwLock::new(Some(RawSession(ptr))),
                decode_lock: Mutex::new(()),
            })
        }
    }
}

impl NativeVideoBackend for MacOsBackend {
    fn decode_frame(&self, au: &EncodedAccessUnit, seed: &PresentReceipt) -> Result<(), String> {
        let _decode_guard = self.decode_lock.lock();
        let guard = self.session.read();
        let Some(session) = guard.as_ref() else {
            return Err("native video session closed".to_owned());
        };
        let status = unsafe {
            xbx_mac_frame(
                session.0,
                au.data.as_ptr(),
                au.data.len(),
                seed,
                u32::from(au.is_key),
            )
        };
        if status == 0 {
            Ok(())
        } else {
            Err(format!("VideoToolbox status {status}"))
        }
    }

    fn update_render_params(&self, params: &ShaderRenderParams) -> Result<(), String> {
        let guard = self.session.read();
        let Some(session) = guard.as_ref() else {
            return Err("native video session closed".to_owned());
        };
        let rc = unsafe { xbx_mac_update_config(session.0, params) };
        if rc == 0 {
            Ok(())
        } else {
            Err(format!("macOS config update failed ({rc})"))
        }
    }

    fn set_overlay_visible(&self, visible: bool) -> Result<bool, String> {
        let guard = self.session.read();
        let Some(session) = guard.as_ref() else {
            return Err("native video session closed".to_owned());
        };
        let rc = unsafe { xbx_mac_set_overlay_visible(session.0, u32::from(visible)) };
        if rc < 0 {
            Err(format!("macOS overlay visibility update failed ({rc})"))
        } else {
            Ok(rc > 0)
        }
    }

    fn capture_frame(&self) -> Result<CaptureFrame, String> {
        let guard = self.session.read();
        let Some(session) = guard.as_ref() else {
            return Err("native video session closed".to_owned());
        };
        let mut out = XbxCaptureOutput {
            width: 0,
            height: 0,
            rgba: std::ptr::null_mut(),
            rgba_len: 0,
        };
        let rc = unsafe { xbx_mac_capture(session.0, &mut out) };
        if rc != 0 || out.rgba.is_null() || out.width == 0 || out.height == 0 {
            if !out.rgba.is_null() {
                unsafe { xbx_mac_capture_free(out.rgba) };
            }
            return Err(format!("macOS native capture unavailable ({rc})"));
        }
        let rgba = unsafe { slice::from_raw_parts(out.rgba, out.rgba_len).to_vec() };
        unsafe { xbx_mac_capture_free(out.rgba) };
        Ok(CaptureFrame {
            width: out.width,
            height: out.height,
            rgba,
        })
    }

    fn display_clock_snapshot(&self) -> DisplayClockSnapshot {
        let guard = self.session.read();
        let Some(session) = guard.as_ref() else {
            return DisplayClockSnapshot::default();
        };
        let mut out = DisplayClockSnapshot::default();
        unsafe { xbx_mac_display_clock(session.0, &mut out) };
        out
    }

    fn close(&self) {
        self.session.write().take();
    }
}
