//! Tauri 原生手柄宿主服务：承载 `OhMyGamepadRuntime`、Tauri 事件推送、配置总线同步、
//! 热启停（支持纯浏览器/纯原生双引擎切换）、进程内直连 Sink 槽与 1Hz Schema v3 trace。

use crate::mods::config::ConfigProviderRef;
use crate::mods::runtime_trace::RuntimeTraceRecorderRef;
use ohmygamepad::{
    BackgroundPolicy, ButtonKey, GameControlSource, GameControls, GamepadPreferences, InputOwner,
    LogicalPadState, NativeInputSnapshot, NavigationDispatch, OhMyGamepadRuntime, RumbleEffect,
    RumbleResult, RumbleSource, RuntimeCallbacks, SamplingObservation, ShortcutTarget,
    StreamGamepadFrame, StreamShortcuts, VibrationChannels, VibrationStrength,
};
use parking_lot::Mutex;
use serde_json::{Map, Value};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use tauri::{AppHandle, Emitter};

pub const EVENT_GAMEPAD_SNAPSHOT: &str = "gamepad:snapshot";
pub const EVENT_GAMEPAD_STREAM_FRAME: &str = "gamepad:stream-frame";
pub const EVENT_GAMEPAD_SHORTCUT: &str = "gamepad:shortcut";
pub const EVENT_GAMEPAD_NAVIGATION: &str = "gamepad:navigation";
pub const EVENT_GAMEPAD_NEEDS_RESYNC: &str = "gamepad:needs-resync";

pub type GamepadServiceRef = Arc<GamepadService>;
pub type StreamFrameSink = Arc<dyn Fn(&StreamGamepadFrame) + Send + Sync>;
pub type DevicePresenceSink = Arc<dyn Fn(bool) + Send + Sync>;
pub type ShortcutSink = Arc<dyn Fn(ShortcutTarget) -> bool + Send + Sync>;

#[derive(Clone, Copy, Default, serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct InputRoutingObservation {
    owner: InputOwner,
    stream_ready: bool,
    ui_capturing: bool,
    exclusive_capture: bool,
    physical_active: bool,
    keyboard_active: bool,
    game_active: bool,
}

struct TauriGamepadCallbacks {
    app_handle: Option<AppHandle>,
    runtime_trace: RuntimeTraceRecorderRef,
    stream_frame_sink: Mutex<Option<StreamFrameSink>>,
    input_routing: Mutex<InputRoutingObservation>,
    device_presence_sink: Mutex<Option<DevicePresenceSink>>,
    shortcut_sink: Mutex<Option<ShortcutSink>>,
    has_active_device: AtomicBool,
    native_keyboard_available: AtomicBool,
}

impl TauriGamepadCallbacks {
    fn new(app_handle: Option<AppHandle>, runtime_trace: RuntimeTraceRecorderRef) -> Self {
        Self {
            app_handle,
            runtime_trace,
            stream_frame_sink: Mutex::new(None),
            input_routing: Mutex::new(InputRoutingObservation::default()),
            device_presence_sink: Mutex::new(None),
            shortcut_sink: Mutex::new(None),
            has_active_device: AtomicBool::new(false),
            native_keyboard_available: AtomicBool::new(false),
        }
    }
}

impl RuntimeCallbacks for TauriGamepadCallbacks {
    fn monotonic_now_ms(&self) -> u64 {
        crate::mods::streaming::clock::monotonic_now_ms() as u64
    }
    fn on_snapshot(&self, mut snapshot: NativeInputSnapshot) {
        snapshot.native_keyboard_available = self.native_keyboard_available.load(Ordering::Relaxed);
        *self.input_routing.lock() = InputRoutingObservation {
            owner: snapshot.owner,
            stream_ready: snapshot.stream_ready,
            ui_capturing: snapshot.ui_capturing,
            exclusive_capture: snapshot.exclusive_capture,
            physical_active: snapshot.physical_state != LogicalPadState::neutral(),
            keyboard_active: snapshot.keyboard_state != LogicalPadState::neutral(),
            game_active: snapshot.game_state != LogicalPadState::neutral(),
        };
        let now_present = snapshot.active_device_id.is_some();
        let prev_present = self.has_active_device.swap(now_present, Ordering::Relaxed);
        if now_present != prev_present {
            let sink = self.device_presence_sink.lock().clone();
            if let Some(sink) = sink {
                sink(now_present);
            }
        }
        if let Some(ref handle) = self.app_handle {
            let _ = handle.emit(EVENT_GAMEPAD_SNAPSHOT, &snapshot);
        }
    }

    fn on_stream_frame(&self, frame: StreamGamepadFrame) {
        let sink = self.stream_frame_sink.lock().clone();
        if let Some(sink) = sink {
            // 已装配进程内串流直连时由原生 sink 消费持续采样。
            sink(&frame);
        } else if let Some(ref handle) = self.app_handle {
            let _ = handle.emit(EVENT_GAMEPAD_STREAM_FRAME, &frame);
        }
    }

    fn on_shortcut(&self, target: ShortcutTarget) {
        let sink = self.shortcut_sink.lock().clone();
        if let Some(sink) = sink {
            if sink(target) {
                return;
            }
        }
        if let Some(ref handle) = self.app_handle {
            let _ = handle.emit(EVENT_GAMEPAD_SHORTCUT, &target);
        }
    }

    fn on_navigation(&self, dispatch: NavigationDispatch) {
        if let Some(ref handle) = self.app_handle {
            let _ = handle.emit(EVENT_GAMEPAD_NAVIGATION, &dispatch);
        }
    }

    fn on_observation(&self, observation: SamplingObservation) {
        let mut payload = serde_json::to_value(&observation).unwrap_or(Value::Null);
        if let Some(fields) = payload.as_object_mut() {
            fields.insert(
                "routing".to_string(),
                serde_json::to_value(*self.input_routing.lock()).unwrap_or(Value::Null),
            );
        }
        self.runtime_trace
            .record_snapshot("input", "sampling", None, payload);
    }

    fn on_needs_resync(&self, reason: &'static str) {
        self.runtime_trace.record_event(
            "input",
            "needsResync",
            None,
            serde_json::json!({ "reason": reason }),
        );
        if let Some(ref handle) = self.app_handle {
            let _ = handle.emit(
                EVENT_GAMEPAD_NEEDS_RESYNC,
                serde_json::json!({ "reason": reason }),
            );
        }
    }
}

pub struct GamepadService {
    runtime: Mutex<Option<OhMyGamepadRuntime>>,
    callbacks: Arc<TauriGamepadCallbacks>,
    config: ConfigProviderRef,
    keyboard_control_source: AtomicBool,
    keyboard_mapper: Mutex<ohmygamepad::keyboard::KeyboardMapper>,
    keyboard_editing: AtomicBool,
    native_mkb_capturing: AtomicBool,
}

impl GamepadService {
    pub fn new(
        app_handle: AppHandle,
        config: ConfigProviderRef,
        runtime_trace: RuntimeTraceRecorderRef,
    ) -> Self {
        Self::new_with_initial_enabled(Some(app_handle), config, runtime_trace, true)
    }

    /// 按初始启停状态构建原生手柄宿主服务（测试版纯浏览器模式下可延迟启动，避免抢占硬件句柄）。
    pub fn new_with_initial_enabled(
        app_handle: Option<AppHandle>,
        config: ConfigProviderRef,
        runtime_trace: RuntimeTraceRecorderRef,
        initial_enabled: bool,
    ) -> Self {
        let callbacks = Arc::new(TauriGamepadCallbacks::new(app_handle, runtime_trace));
        let runtime = if initial_enabled {
            let cb: Arc<dyn RuntimeCallbacks> = callbacks.clone();
            Some(OhMyGamepadRuntime::start(cb))
        } else {
            None
        };
        let service = Self {
            runtime: Mutex::new(runtime),
            callbacks,
            config,
            keyboard_control_source: AtomicBool::new(false),
            keyboard_mapper: Mutex::new(ohmygamepad::keyboard::KeyboardMapper::default()),
            keyboard_editing: AtomicBool::new(false),
            native_mkb_capturing: AtomicBool::new(false),
        };
        if initial_enabled {
            service.sync_preferences_from_config();
        }
        service
    }

    /// 供 `shell::build_services` 启动后台配置总线监听：
    /// - 设置页修改手柄相关配置时自动同步到原生运行时。
    pub fn spawn_config_watcher(self: &Arc<Self>) {
        let Some(mut rx) = self.config.subscribe_changes() else {
            return;
        };
        let weak = Arc::downgrade(self);
        tokio::spawn(async move {
            while rx.changed().await.is_ok() {
                let Some(service) = weak.upgrade() else {
                    break;
                };
                let snapshot = rx.borrow().values.clone();
                if service.is_enabled() {
                    let prefs = preferences_from_config_map(&snapshot);
                    service.configure(prefs);
                    service.configure_keyboard_mapping(&snapshot);
                }
            }
        });
    }

    /// 热启停原生采集线程，统一管理 HID/WGI/GCController 句柄。
    pub fn set_enabled(&self, enabled: bool) -> bool {
        let mut guard = self.runtime.lock();
        if enabled {
            if guard.is_none() {
                let cb: Arc<dyn RuntimeCallbacks> = self.callbacks.clone();
                let rt = OhMyGamepadRuntime::start(cb);
                *guard = Some(rt);
                drop(guard);
                self.sync_preferences_from_config();
                return true;
            }
            return true;
        }
        if let Some(rt) = guard.take() {
            drop(guard);
            rt.shutdown();
            self.callbacks
                .has_active_device
                .store(false, Ordering::Relaxed);
        }
        false
    }

    pub fn is_enabled(&self) -> bool {
        self.runtime.lock().is_some()
    }

    /// 挂载进程内串流手柄帧直连槽（供 `native_rtc::input_bridge` 零 IPC 消费）。
    pub fn set_stream_frame_sink(&self, sink: Option<StreamFrameSink>) {
        *self.callbacks.stream_frame_sink.lock() = sink;
    }

    /// 挂载进程内活动设备插拔直连槽（供 `native_rtc::input_bridge` 自动发送 `gamepadChanged`）。
    pub fn set_device_presence_sink(&self, sink: Option<DevicePresenceSink>) {
        *self.callbacks.device_presence_sink.lock() = sink;
    }

    /// 挂载进程内组合快捷键直连槽（供未来 `OverlayCoordinator` 在隐藏 WebView 时唤醒菜单）。
    pub fn set_shortcut_sink(&self, sink: Option<ShortcutSink>) {
        *self.callbacks.shortcut_sink.lock() = sink;
    }

    /// 供进程内单元测试直接触发一帧回调验证桥接闭环。
    #[cfg(all(test, feature = "native-rtc"))]
    pub(crate) fn dispatch_stream_frame_for_test(&self, frame: StreamGamepadFrame) {
        self.callbacks.on_stream_frame(frame);
    }

    /// 供进程内单元测试直接触发快照回调验证热插拔通知闭环。
    #[cfg(all(test, feature = "native-rtc"))]
    pub(crate) fn dispatch_snapshot_for_test(&self, snapshot: NativeInputSnapshot) {
        self.callbacks.on_snapshot(snapshot);
    }

    pub fn sync_preferences_from_config(&self) {
        let keys = [
            "gamepad_background_policy",
            "gamepad_control_source",
            "gamepad_keyboard_mapping",
            "gamepad_game_controls",
            "vibration",
            "vibration_strength",
            "vibration_channels",
            "stream_menu_shortcuts",
            "ui_haptics",
            "dualsense_trigger_rumble_emulation",
            "gamepad_led_feedback",
        ]
        .map(str::to_owned);

        if let Ok(value) = self.config.get_by_keys(&keys) {
            if let Some(map) = value.as_object() {
                let prefs = preferences_from_config_map(map);
                self.configure(prefs);
                self.configure_keyboard_mapping(map);
            }
        }
    }

    pub fn snapshot(&self) -> NativeInputSnapshot {
        let mut snapshot = self
            .runtime
            .lock()
            .as_ref()
            .map(OhMyGamepadRuntime::snapshot)
            .unwrap_or_default();
        snapshot.native_keyboard_available = self.native_keyboard_available();
        snapshot
    }

    pub fn native_keyboard_available(&self) -> bool {
        self.callbacks
            .native_keyboard_available
            .load(Ordering::Relaxed)
    }
    pub fn set_native_keyboard_available(&self, available: bool) {
        self.callbacks
            .native_keyboard_available
            .store(available, Ordering::Relaxed);
        self.clear_native_keyboard();
        self.callbacks.on_snapshot(self.snapshot());
    }
    fn configure_keyboard_mapping(&self, config: &Map<String, Value>) {
        let mapping = config
            .get("gamepad_keyboard_mapping")
            .cloned()
            .and_then(|value| serde_json::from_value(value).ok())
            .unwrap_or_default();
        self.keyboard_mapper.lock().replace_mapping(mapping);
        if self.native_keyboard_available() {
            self.publish_native_keyboard();
        }
    }
    fn publish_native_keyboard(&self) {
        let (game, ui) = self.keyboard_mapper.lock().states();
        if let Some(runtime) = self.runtime.lock().as_ref() {
            runtime.set_keyboard_state(game, Some(ui));
        }
    }
    pub fn clear_native_keyboard(&self) {
        self.keyboard_mapper.lock().clear();
        self.publish_native_keyboard();
    }
    pub fn set_native_keyboard_editing(&self, editing: bool) {
        if self.keyboard_editing.swap(editing, Ordering::Relaxed) != editing {
            self.clear_native_keyboard();
        }
    }
    pub fn set_native_mkb_capturing(&self, capturing: bool) {
        if self.native_mkb_capturing.swap(capturing, Ordering::Relaxed) != capturing {
            self.clear_native_keyboard();
        }
    }
    pub fn native_keyboard_key(&self, key: u8, pressed: bool, modifiers: bool) -> bool {
        let snapshot = self.snapshot();
        let enabled = self.native_keyboard_available()
            && !modifiers
            && !self.keyboard_editing.load(Ordering::Relaxed)
            && !(self.native_mkb_capturing.load(Ordering::Relaxed)
                && snapshot.owner == InputOwner::Stream)
            && (!snapshot.exclusive_capture || snapshot.keyboard_observing)
            && (self.keyboard_control_source.load(Ordering::Relaxed)
                || snapshot.keyboard_observing)
            && snapshot.is_background != Some(true);
        let consumed = {
            let mut mapper = self.keyboard_mapper.lock();
            mapper.key(key, pressed, enabled);
            enabled
                && mapper.is_mapped(key, snapshot.owner == InputOwner::Ui)
                && (snapshot.owner == InputOwner::Stream || !matches!(key, 9 | 13 | 27))
        };
        self.publish_native_keyboard();
        consumed
    }

    pub fn current_owner(&self) -> InputOwner {
        self.snapshot().owner
    }

    pub fn keyboard_controls_require_webview(&self) -> bool {
        self.keyboard_control_source.load(Ordering::Relaxed)
    }

    pub fn configure(&self, preferences: GamepadPreferences) {
        if self.keyboard_control_source.swap(
            preferences.control_source == GameControlSource::Keyboard,
            Ordering::Relaxed,
        ) != (preferences.control_source == GameControlSource::Keyboard)
        {
            self.clear_native_keyboard();
        }
        if let Some(rt) = self.runtime.lock().as_ref() {
            rt.configure(preferences);
        }
    }

    pub fn set_background(&self, is_background: Option<bool>) {
        if let Some(rt) = self.runtime.lock().as_ref() {
            rt.set_background(is_background);
        }
    }

    pub fn on_window_focused(&self, focused: bool) {
        if !focused {
            self.clear_native_keyboard();
        }
        self.set_background(Some(!focused));
    }

    pub fn set_stream_ready(&self, ready: bool) {
        if let Some(rt) = self.runtime.lock().as_ref() {
            rt.set_stream_ready(ready);
        }
    }

    pub fn set_ui_capture(&self, key: String, active: bool, exclusive: bool) {
        if let Some(rt) = self.runtime.lock().as_ref() {
            rt.set_ui_capture(key, active, exclusive);
        }
    }

    pub fn set_keyboard_observation(&self, key: String, active: bool) {
        if let Some(rt) = self.runtime.lock().as_ref() {
            rt.set_keyboard_observation(key, active);
        }
    }

    pub fn set_raw_observation(&self, enabled: bool) {
        if let Some(rt) = self.runtime.lock().as_ref() {
            rt.set_raw_observation(enabled);
        }
    }

    pub fn select_device(&self, id: String) -> bool {
        self.runtime
            .lock()
            .as_ref()
            .map(|rt| rt.select_device(id))
            .unwrap_or(false)
    }

    pub fn set_keyboard_state(&self, state: LogicalPadState, ui_state: Option<LogicalPadState>) {
        if self.native_keyboard_available() {
            return;
        }
        if let Some(rt) = self.runtime.lock().as_ref() {
            rt.set_keyboard_state(state, ui_state);
        }
    }

    pub fn set_virtual_state(&self, state: LogicalPadState) {
        if let Some(rt) = self.runtime.lock().as_ref() {
            rt.set_virtual_state(state);
        }
    }

    pub fn set_system_home(&self, pressed: bool) {
        if let Some(rt) = self.runtime.lock().as_ref() {
            rt.set_system_home(pressed);
        }
    }

    pub fn rumble(&self, effect: RumbleEffect, source: RumbleSource) -> RumbleResult {
        self.runtime
            .lock()
            .as_ref()
            .map(|rt| rt.rumble(effect, source))
            .unwrap_or(RumbleResult::Unsupported)
    }

    pub fn stop_rumble(&self) {
        if let Some(rt) = self.runtime.lock().as_ref() {
            rt.stop_rumble();
        }
    }

    pub fn rescan(&self) {
        if let Some(rt) = self.runtime.lock().as_ref() {
            rt.rescan();
        }
    }

    pub fn shutdown(&self) {
        let _ = self.set_enabled(false);
    }
}

fn parse_strength(value: Option<&Value>, fallback: VibrationStrength) -> VibrationStrength {
    match value.and_then(Value::as_str) {
        Some("full") => VibrationStrength::Full,
        Some("enhanced") => VibrationStrength::Enhanced,
        Some("realistic") => VibrationStrength::Realistic,
        _ => fallback,
    }
}

pub fn preferences_from_config_map(map: &Map<String, Value>) -> GamepadPreferences {
    let mut prefs = GamepadPreferences::default();

    if map.get("gamepad_background_policy").and_then(Value::as_str) == Some("follow-app") {
        prefs.background_policy = BackgroundPolicy::FollowApp;
    }

    if map.get("gamepad_control_source").and_then(Value::as_str) == Some("keyboard") {
        prefs.control_source = GameControlSource::Keyboard;
    }

    if let Some(controls_val) = map.get("gamepad_game_controls") {
        if let Ok(parsed) = serde_json::from_value::<GameControls>(controls_val.clone()) {
            prefs.game_controls = parsed;
        }
    }

    if let Some(vib) = map.get("vibration").and_then(Value::as_bool) {
        prefs.vibration = vib;
    }

    let strength = parse_strength(map.get("vibration_strength"), VibrationStrength::Realistic);
    prefs.vibration_strength = strength;
    prefs.vibration_channels = match map.get("vibration_channels").and_then(Value::as_object) {
        Some(obj) => VibrationChannels {
            left_grip: parse_strength(obj.get("leftGrip"), strength),
            right_grip: parse_strength(obj.get("rightGrip"), strength),
            left_trigger: parse_strength(obj.get("leftTrigger"), strength),
            right_trigger: parse_strength(obj.get("rightTrigger"), strength),
        },
        None => VibrationChannels::uniform(strength),
    };

    if let Some(shortcuts_val) = map.get("stream_menu_shortcuts") {
        if let Ok(parsed) = serde_json::from_value::<StreamShortcuts>(shortcuts_val.clone()) {
            prefs.stream_shortcuts = parsed;
        } else if let Some(obj) = shortcuts_val.as_object() {
            let parse_keys = |key: &str, fallback: Vec<ButtonKey>| {
                obj.get(key)
                    .and_then(|v| serde_json::from_value::<Vec<ButtonKey>>(v.clone()).ok())
                    .unwrap_or(fallback)
            };
            prefs.stream_shortcuts = StreamShortcuts {
                menu: parse_keys("menu", vec![ButtonKey::Menu, ButtonKey::View]),
                diagnostics: parse_keys("diagnostics", Vec::new()),
            };
        }
    }

    if let Some(ui_haptics) = map.get("ui_haptics").and_then(Value::as_bool) {
        prefs.ui_haptics = ui_haptics;
    }
    if let Some(ds_trig) = map
        .get("dualsense_trigger_rumble_emulation")
        .and_then(Value::as_bool)
    {
        prefs.dualsense_trigger_rumble_emulation = ds_trig;
    }
    if let Some(led) = map.get("gamepad_led_feedback").and_then(Value::as_bool) {
        prefs.gamepad_led_feedback = led;
    }

    prefs
}
