//! 桌面串流系统协同：Rust 持有四态、系统生命周期与原生键鼠输入。
mod environment_policy;
mod mkb_input;
mod native_events;
mod overlay_policy;

use parking_lot::Mutex;
use serde_json::json;
use tauri::{AppHandle, Manager};
use tauri_plugin_keepawake::TauriPluginKeepawakeExt;

use crate::mods::native_rtc::{
    events,
    types::{NativeRtcHostEvent, NativeRtcSendInputParams},
};
use crate::mods::streaming::clock;
use crate::AppState;
use environment_policy::SystemEnvironmentMonitor;
use mkb_input::MkbInput;
use overlay_policy::OverlayCoordinator;
pub use overlay_policy::{DesktopUiFacts, OverlayState};

#[derive(Default)]
struct DesktopState {
    session_id: Option<String>,
    overlay: OverlayCoordinator,
    environment: SystemEnvironmentMonitor,
    applied_overlay: Option<OverlayState>,
    applied_keepawake: bool,
    keepawake_retry_at: f64,
    mkb_supported: bool,
    mkb_requested: bool,
    mkb_capturing: bool,
    ui_capturing: bool,
    mkb: MkbInput,
}

pub struct DesktopStreamHost {
    app: AppHandle,
    state: Mutex<DesktopState>,
    native: native_events::NativeDesktopEvents,
}

impl DesktopStreamHost {
    pub fn install(app: &AppHandle) {
        app.manage(Self {
            app: app.clone(),
            state: Mutex::new(DesktopState::default()),
            native: native_events::NativeDesktopEvents::new(),
        });
        let host = app.state::<Self>();
        match host.native.start(app) {
            Ok(()) => {}
            Err(error) => log::warn!("Native desktop events unavailable: {error}"),
        }
    }

    pub fn start_session(&self, session_id: &str, mkb_supported: bool) {
        let mut state = self.state.lock();
        let wake_armed = state.overlay.wake_armed;
        let focused = state.overlay.focused;
        let fullscreen = state.overlay.fullscreen;
        let compute_pressure = state.environment.compute_pressure;
        let power_saver = state.environment.power_saver;
        let sleeping = state.environment.sleeping;
        *state = DesktopState::default();
        state.session_id = Some(session_id.into());
        state.mkb_supported = mkb_supported;
        state.overlay = OverlayCoordinator {
            active: true,
            focused,
            fullscreen,
            hud_visible: true,
            wake_armed,
            ..Default::default()
        };
        state.environment = SystemEnvironmentMonitor {
            active: true,
            compute_pressure,
            power_saver,
            sleeping,
            ..Default::default()
        };
        self.app
            .state::<crate::mods::native_video::Sessions>()
            .set_environment_constrained(state.environment.constrained());
        self.native.set_active(true);
        self.apply(&mut state);
    }

    pub fn close_session(&self, session_id: &str) {
        let mut state = self.state.lock();
        if state.session_id.as_deref() != Some(session_id) {
            return;
        }
        self.native.set_active(false);
        state.overlay.active = false;
        state.environment.active = false;
        state.mkb_requested = false;
        self.apply(&mut state);
        state.session_id = None;
        state.mkb = MkbInput::default();
    }

    pub fn update_ui(&self, facts: DesktopUiFacts) -> Result<OverlayState, String> {
        let mut state = self.state.lock();
        if state.session_id.as_deref() != Some(&facts.session_id) {
            return Err("桌面串流会话已过期".into());
        }
        state.overlay.update_ui(&facts);
        state.mkb_requested = facts.mkb_enabled;
        self.apply(&mut state);
        Ok(state.overlay.state())
    }

    pub fn window_changed(&self) {
        // 只在 Tauri 主线程窗口事件中读取窗口事实，避免持锁跨主线程等待。
        let Some(window) = self.app.get_webview_window("main") else {
            return;
        };
        let fullscreen = window.is_fullscreen().unwrap_or(false);
        let focused = window.is_focused().unwrap_or(false) && window.is_visible().unwrap_or(false);
        if let Some(app) = self.app.try_state::<AppState>() {
            app.gamepad.on_window_focused(focused);
        }
        let mut state = self.state.lock();
        state.overlay.fullscreen = fullscreen;
        state.overlay.focused = focused && !state.environment.sleeping;
        self.apply(&mut state);
    }

    pub fn wake_menu(&self, target: &str) -> bool {
        let mut state = self.state.lock();
        if !state.overlay.active || state.environment.sleeping {
            return false;
        }
        if state.overlay.modal_visible {
            state.overlay.wake_pending = false;
        } else {
            state.overlay.wake();
        }
        let app = self.app.clone();
        let _ = self.app.run_on_main_thread(move || {
            if let Some(window) = app.get_webview_window("main") {
                let _ = window.show();
                let _ = window.set_focus();
            }
        });
        state.overlay.focused = true;
        // 恢复原生表面可见性后再发送菜单事件，前端定时器独立于唤醒路径。
        self.apply(&mut state);
        if let Some(session_id) = &state.session_id {
            let _ = events::emit_native_rtc_event(
                &self.app,
                &NativeRtcHostEvent::MenuWakeRequested {
                    session_id: session_id.clone(),
                    target: target.into(),
                },
            );
        }
        true
    }

    fn flush_mkb(&self, state: &mut DesktopState) {
        if let Some(app) = self.app.try_state::<AppState>() {
            if let Some(now_ms) = app.native_rtc.current_session_elapsed_ms() {
                state.mkb.flush(now_ms, |payload| {
                    app.native_rtc
                        .send_input_packet(NativeRtcSendInputParams { payload })
                        .unwrap_or(false)
                });
            }
        }
    }

    fn apply(&self, state: &mut DesktopState) {
        if let Some(app) = self.app.try_state::<AppState>() {
            app.gamepad.set_native_mkb_capturing(
                state.overlay.active && state.mkb_supported && state.mkb_requested,
            );
            state.overlay.direct_input_ready = (!app.gamepad.keyboard_controls_require_webview()
                || app.gamepad.native_keyboard_available())
                || (state.mkb_supported && state.mkb_requested);
        }
        let overlay = state.overlay.state();
        if state.applied_overlay != Some(overlay) {
            let sessions = self.app.state::<crate::mods::native_video::Sessions>();
            let visible = overlay != OverlayState::PureDirect;
            match sessions.set_active_overlay_visible(visible) {
                Ok(_) => state.applied_overlay = Some(overlay),
                Err(error) => {
                    log::warn!("Desktop overlay transition failed: {error}");
                    state.overlay.wake_armed = false;
                }
            }
            if let Some(app) = self.app.try_state::<AppState>() {
                app.runtime_trace.record_state(
                    "native-rtc",
                    "desktopOverlay",
                    state.session_id.as_deref(),
                    json!({ "engine": "native", "layer": "dynamic", "state": overlay }),
                );
            }
        }
        let keepawake = state.environment.keepawake();
        if state.applied_keepawake != keepawake
            && (!keepawake || clock::monotonic_now_ms() >= state.keepawake_retry_at)
        {
            state.keepawake_retry_at = clock::monotonic_now_ms() + 1_000.0;
            let result = if keepawake {
                self.app.tauri_plugin_keepawake().start(
                    &self.app,
                    Some(tauri_plugin_keepawake::KeepAwakeConfig {
                        display: true,
                        idle: true,
                        sleep: false,
                    }),
                )
            } else {
                self.app.tauri_plugin_keepawake().stop(&self.app)
            };
            match result {
                Ok(_) => state.applied_keepawake = keepawake,
                Err(error) => log::warn!("Streaming keepawake failed: {error}"),
            }
        }
        if let Some(app) = self.app.try_state::<AppState>() {
            let capturing =
                state.overlay.active && (state.overlay.wake_pending || state.overlay.modal_visible);
            if state.ui_capturing != capturing {
                app.gamepad
                    .set_ui_capture("native:overlay".into(), capturing, false);
                state.ui_capturing = capturing;
            }
            let mkb = state.mkb_supported
                && state.mkb_requested
                && state.overlay.active
                && state.overlay.ready
                && state.overlay.focused
                && !state.environment.sleeping
                && !state.overlay.modal_visible
                && !state.overlay.wake_pending
                && app.gamepad.current_owner() == ohmygamepad::InputOwner::Stream;
            if state.mkb_capturing != mkb {
                if !mkb {
                    state.mkb.release();
                    self.flush_mkb(state);
                }
                state.mkb_capturing = mkb;
                self.native.set_capture(mkb);
            }
        }
    }

    /// 平台输入回调返回 1 表示原生游戏输入已消费。
    pub fn native_event(&self, kind: u32, x: i32, y: i32, buttons: u32) -> i32 {
        if kind == 1 {
            self.wake_menu("menu");
            return 1;
        }
        let keyboard_consumed = if matches!(kind, 10 | 11) && (1..=255).contains(&x) {
            self.app
                .state::<AppState>()
                .gamepad
                .native_keyboard_key(x as u8, kind == 10, y != 0)
        } else {
            false
        };
        let mut state = self.state.lock();
        match kind {
            2 => {
                state.environment.sleeping = true;
                state.overlay.focused = false;
                self.app
                    .state::<AppState>()
                    .gamepad
                    .on_window_focused(false);
            }
            3 => {
                state.environment.sleeping = false;
                state.overlay.hud_visible = true;
                let app = self.app.clone();
                let _ = self.app.run_on_main_thread(move || {
                    if let Some(host) = app.try_state::<Self>() {
                        host.window_changed();
                    }
                });
            }
            5 => state.environment.compute_pressure = x.clamp(0, 3) as u8,
            6 => state.environment.power_saver = x != 0,
            _ => {}
        }
        if matches!(kind, 2..=6) {
            self.apply(&mut state);
            self.app
                .state::<crate::mods::native_video::Sessions>()
                .set_environment_constrained(state.environment.constrained());
            if let Some(app) = self.app.try_state::<AppState>() {
                app.runtime_trace.record_event("native-rtc", "systemEnvironment", state.session_id.as_deref(), json!({ "engine": "native", "layer": "dynamic", "kind": kind, "computePressure": state.environment.compute_pressure, "powerSaver": state.environment.power_saver, "sleeping": state.environment.sleeping }));
                if matches!(kind, 3 | 4)
                    && state.environment.allow_restart(clock::monotonic_now_ms())
                {
                    app.native_rtc.request_environment_restart(if kind == 3 {
                        "system-wake"
                    } else {
                        "network-roaming"
                    });
                }
            }
        }
        if matches!(kind, 10..=13 | 20) {
            self.apply(&mut state);
            let capture = state.mkb_capturing;
            if !capture {
                match kind {
                    10 | 11 => state
                        .mkb
                        .observe_disabled_key(x.clamp(0, 255) as u8, kind == 10),
                    12 | 13 => state.mkb.observe_disabled_buttons(buttons as u8),
                    _ => {}
                }
            }
            if capture {
                match kind {
                    10 | 11 => state.mkb.key(x.clamp(0, 255) as u8, kind == 10),
                    12 | 13 => state.mkb.mouse(x, y, kind == 13, buttons as u8),
                    _ => {}
                }
            }
            self.flush_mkb(&mut state);
            return i32::from(capture || keyboard_consumed);
        }
        0
    }

    pub fn shutdown(&self) {
        self.app
            .state::<AppState>()
            .gamepad
            .set_native_keyboard_available(false);
        self.native.stop();
    }
}
