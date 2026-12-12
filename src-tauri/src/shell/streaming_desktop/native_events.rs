use super::DesktopStreamHost;
use parking_lot::Mutex;
use std::sync::Arc;
use tauri::{AppHandle, Manager};

type Callback = extern "C" fn(*const std::ffi::c_void, u32, i32, i32, u32) -> i32;
extern "C" {
    fn xbx_desktop_start(
        window: *mut std::ffi::c_void,
        context: *const std::ffi::c_void,
        callback: Callback,
    ) -> *mut std::ffi::c_void;
    fn xbx_desktop_active(token: *mut std::ffi::c_void, active: i32);
    fn xbx_desktop_capture(token: *mut std::ffi::c_void, capture: i32);
    fn xbx_desktop_stop(token: *mut std::ffi::c_void);
}

extern "C" fn callback(
    context: *const std::ffi::c_void,
    kind: u32,
    x: i32,
    y: i32,
    buttons: u32,
) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let app = unsafe { &*context.cast::<AppHandle>() };
        app.try_state::<DesktopStreamHost>()
            .map_or(0, |host| host.native_event(kind, x, y, buttons))
    }))
    .unwrap_or(0)
}

pub struct NativeDesktopEvents {
    handle: Arc<Mutex<Option<(usize, usize)>>>,
}

impl NativeDesktopEvents {
    pub fn new() -> Self {
        Self {
            handle: Arc::new(Mutex::new(None)),
        }
    }
    pub fn start(&self, app: &AppHandle) -> Result<(), String> {
        let window = app.get_webview_window("main").ok_or("主窗口不可用")?;
        #[cfg(target_os = "windows")]
        let hwnd = window.hwnd().map_err(|error| error.to_string())?.0 as usize;
        let app = app.clone();
        let slot = self.handle.clone();
        window
            .with_webview(move |web| {
                #[cfg(target_os = "macos")]
                let native_window = web.inner();
                #[cfg(target_os = "windows")]
                let native_window = hwnd as *mut std::ffi::c_void;
                let context = Box::into_raw(Box::new(app.clone()));
                let token = unsafe { xbx_desktop_start(native_window, context.cast(), callback) };
                if token.is_null() {
                    unsafe {
                        drop(Box::from_raw(context));
                    }
                    log::warn!("Native desktop hotkey registration failed");
                } else {
                    *slot.lock() = Some((token as usize, context as usize));
                    if let Some(host) = app.try_state::<DesktopStreamHost>() {
                        host.state.lock().overlay.wake_armed = true;
                        if let Some(state) = app.try_state::<crate::AppState>() {
                            state.gamepad.set_native_keyboard_available(true);
                        }
                    }
                }
            })
            .map_err(|error| error.to_string())
    }
    pub fn set_active(&self, active: bool) {
        if let Some((token, _)) = *self.handle.lock() {
            unsafe {
                xbx_desktop_active(token as *mut _, i32::from(active));
            }
        }
    }
    pub fn set_capture(&self, enabled: bool) {
        if let Some((token, _)) = *self.handle.lock() {
            unsafe {
                xbx_desktop_capture(token as *mut _, i32::from(enabled));
            }
        }
    }
    pub fn stop(&self) {
        let removed = self.handle.lock().take();
        if let Some((token, context)) = removed {
            unsafe {
                xbx_desktop_stop(token as *mut _);
                drop(Box::from_raw(context as *mut AppHandle));
            }
        }
    }
}
