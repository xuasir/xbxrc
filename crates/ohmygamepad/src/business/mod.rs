//! 权威手柄业务引擎：归属状态机、单活跃设备仲裁、5 路释放屏障、映射/死区/反转、快捷键吸收、触觉与导航投影。

pub mod barrier;
pub mod haptics;
pub mod mapping;

use crate::business::barrier::{DigitalEdgeFifo, PadReleaseBarrier, RawButtonReleaseBarrier};
use crate::business::haptics::{
    derive_led_color, scale_game_rumble, translate_trigger_rumble_to_adaptive,
    AdaptiveTriggersState, LedColor, RumbleScheduler,
};
use crate::business::mapping::{
    apply_device_mapping, apply_game_controls, default_device_mapping, device_axis_rest,
    sanitize_preferences,
};
use crate::types::{
    AxisRange, BackgroundPolicy, ButtonKey, DeviceInputBinding, DeviceSample, GameControlSource,
    GameControls, GamepadPreferences, InputDeviceInfo, InputOwner, LogicalPadState, MappingTarget,
    NativeInputSnapshot, NavigationIntent, ResetReason, RumbleEffect, RumbleResult, RumbleSource,
    SamplingObservation, ShortcutTarget, StreamGamepadFrame,
};
use std::collections::{HashMap, HashSet};

pub const NAV_REPEAT_DELAY_MS: u64 = 450;
pub const NAV_REPEAT_RATE_MS: u64 = 140;

#[derive(Clone, Debug, PartialEq)]
pub enum HardwareOutputCommand {
    Rumble {
        device_id: String,
        effect: RumbleEffect,
        adaptive_triggers: AdaptiveTriggersState,
    },
    StopRumble {
        device_id: String,
    },
    SetLed {
        device_id: String,
        color: LedColor,
    },
}

#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NavigationDispatch {
    pub intent: NavigationIntent,
    pub source: GameControlSource,
}

#[derive(Clone, Debug, Default)]
pub struct StepEffects {
    pub snapshot_changed: bool,
    pub stream_frame: Option<StreamGamepadFrame>,
    pub shortcuts: Vec<ShortcutTarget>,
    pub navigations: Vec<NavigationDispatch>,
    pub hardware_commands: Vec<HardwareOutputCommand>,
}

/// 根据后台策略与前台/串流/UI 捕获推导当前输入归属。
pub fn derive_input_owner(
    policy: BackgroundPolicy,
    is_background: Option<bool>,
    stream_ready: bool,
    ui_capture: bool,
) -> InputOwner {
    if policy == BackgroundPolicy::FollowApp && is_background == Some(true) {
        return InputOwner::Blocked;
    }
    if stream_ready && !ui_capture {
        InputOwner::Stream
    } else {
        InputOwner::Ui
    }
}

#[derive(Clone, Debug)]
struct NavRepeatState {
    next_fire_at_ms: u64,
}

/// 统一 Rust 业务控制器（单权威、无 I/O 依赖，可被运行线程与单元测试直接驱动）。
#[derive(Debug)]
pub struct NativeInputController {
    preferences: GamepadPreferences,
    devices: Vec<InputDeviceInfo>,
    samples: Vec<DeviceSample>,
    selected_id: Option<String>,
    stream_ready: bool,
    is_background: Option<bool>,
    captures: HashMap<String, bool>,
    keyboard_observers: HashSet<String>,
    raw_observation: bool,
    keyboard: LogicalPadState,
    keyboard_ui: LogicalPadState,
    virtual_pad: LogicalPadState,
    system_home: bool,
    ui_barrier: PadReleaseBarrier,
    keyboard_ui_barrier: PadReleaseBarrier,
    game_barrier: PadReleaseBarrier,
    virtual_barrier: PadReleaseBarrier,
    raw_game_barrier: RawButtonReleaseBarrier,
    digital_fifo: DigitalEdgeFifo,
    rumble_scheduler: RumbleScheduler,
    owner: InputOwner,
    owner_transitions: u64,
    combo_held: bool,
    diagnostics_combo_held: bool,
    nav_pressed: HashMap<NavigationIntent, Option<NavRepeatState>>,
    last_led: HashMap<String, LedColor>,
    sequence: u64,
    observed_at_ms: u64,
    error: Option<String>,
    sampling: Option<SamplingObservation>,
    current: NativeInputSnapshot,
    pending_reset_reason: Option<ResetReason>,
}

impl Default for NativeInputController {
    fn default() -> Self {
        Self::new()
    }
}

impl NativeInputController {
    pub fn new() -> Self {
        let mut ctrl = Self {
            preferences: GamepadPreferences::default(),
            devices: Vec::new(),
            samples: Vec::new(),
            selected_id: None,
            stream_ready: false,
            is_background: None,
            captures: HashMap::new(),
            keyboard_observers: HashSet::new(),
            raw_observation: false,
            keyboard: LogicalPadState::neutral(),
            keyboard_ui: LogicalPadState::neutral(),
            virtual_pad: LogicalPadState::neutral(),
            system_home: false,
            ui_barrier: PadReleaseBarrier::default(),
            keyboard_ui_barrier: PadReleaseBarrier::default(),
            game_barrier: PadReleaseBarrier::default(),
            virtual_barrier: PadReleaseBarrier::default(),
            raw_game_barrier: RawButtonReleaseBarrier::default(),
            digital_fifo: DigitalEdgeFifo::default(),
            rumble_scheduler: RumbleScheduler::default(),
            owner: InputOwner::Ui,
            owner_transitions: 0,
            combo_held: false,
            diagnostics_combo_held: false,
            nav_pressed: HashMap::new(),
            last_led: HashMap::new(),
            sequence: 0,
            observed_at_ms: 0,
            error: None,
            sampling: None,
            current: NativeInputSnapshot::default(),
            pending_reset_reason: None,
        };
        ctrl.current = ctrl.build_snapshot();
        ctrl
    }

    pub fn snapshot(&self) -> &NativeInputSnapshot {
        &self.current
    }

    pub fn preferences(&self) -> &GamepadPreferences {
        &self.preferences
    }

    pub fn owner(&self) -> InputOwner {
        self.owner
    }

    pub fn active_device_id(&self) -> Option<&str> {
        self.current.active_device_id.as_deref()
    }

    pub fn owner_transitions(&self) -> u64 {
        self.owner_transitions
    }

    pub fn fifo_metrics(&self) -> (usize, u64) {
        (
            self.digital_fifo.max_depth(),
            self.digital_fifo.expired_count(),
        )
    }

    pub fn reset_fifo_metrics(&mut self) {
        self.digital_fifo.reset_metrics();
    }

    pub fn set_sampling_observation(&mut self, observation: SamplingObservation) {
        self.sampling = Some(observation);
        self.current.sampling = self.sampling.clone();
    }

    pub fn set_error(&mut self, error: Option<String>) {
        self.error = error;
        self.current.error = self.error.clone();
    }

    pub fn set_raw_observation(&mut self, enabled: bool) {
        if self.raw_observation != enabled {
            self.raw_observation = enabled;
            self.current = self.build_snapshot();
        }
    }

    pub fn raw_observation(&self) -> bool {
        self.raw_observation
    }

    pub fn has_pending_timers(&self) -> bool {
        self.rumble_scheduler.has_pending() || self.nav_pressed.values().any(Option::is_some)
    }

    /// 更新用户偏好：在改键/来源/快捷键变化时重装释放屏障，在关闭震动或切换来源时立即停震。
    pub fn configure(&mut self, raw_prefs: GamepadPreferences, now_ms: u64) -> StepEffects {
        let mut effects = StepEffects::default();
        let next = sanitize_preferences(&raw_prefs);
        let old = self.preferences.clone();
        self.preferences = next.clone();

        if old.control_source != next.control_source || old.game_controls != next.game_controls {
            self.rearm();
            self.pending_reset_reason = Some(ResetReason::ControlsChanged);
        }
        if old.stream_shortcuts != next.stream_shortcuts {
            self.combo_held = false;
            self.diagnostics_combo_held = false;
            self.rearm();
        }
        if (old.vibration && !next.vibration)
            || (old.ui_haptics && !next.ui_haptics)
            || old.control_source != next.control_source
        {
            self.stop_rumble_into(&mut effects.hardware_commands);
        }

        self.sync_leds(&mut effects.hardware_commands);
        self.publish(now_ms, &mut effects);
        effects
    }

    pub fn set_background(&mut self, is_background: Option<bool>, now_ms: u64) -> StepEffects {
        let mut effects = StepEffects::default();
        if self.is_background == is_background {
            return effects;
        }
        self.is_background = is_background;
        self.publish(now_ms, &mut effects);
        effects
    }

    pub fn set_stream_ready(&mut self, ready: bool, now_ms: u64) -> StepEffects {
        let mut effects = StepEffects::default();
        if self.stream_ready == ready {
            return effects;
        }
        self.stream_ready = ready;
        if !ready {
            self.virtual_pad = LogicalPadState::neutral();
            self.system_home = false;
            self.digital_fifo.clear();
        }
        self.sync_leds(&mut effects.hardware_commands);
        self.publish(now_ms, &mut effects);
        effects
    }

    pub fn set_ui_capture(
        &mut self,
        key: String,
        active: bool,
        exclusive: bool,
        now_ms: u64,
    ) -> StepEffects {
        let mut effects = StepEffects::default();
        let unchanged = if active {
            self.captures.get(&key) == Some(&exclusive)
        } else {
            !self.captures.contains_key(&key)
        };
        if unchanged {
            return effects;
        }
        if active {
            if exclusive {
                self.system_home = false;
            }
            self.captures.insert(key, exclusive);
        } else {
            self.captures.remove(&key);
        }
        self.rearm();
        self.publish(now_ms, &mut effects);
        effects
    }

    pub fn set_keyboard_observation(
        &mut self,
        key: String,
        active: bool,
        now_ms: u64,
    ) -> StepEffects {
        let mut effects = StepEffects::default();
        if self.keyboard_observers.contains(&key) == active {
            return effects;
        }
        if active {
            self.keyboard_observers.insert(key);
        } else {
            self.keyboard_observers.remove(&key);
        }
        self.publish(now_ms, &mut effects);
        effects
    }

    pub fn select_device(&mut self, id: &str, now_ms: u64) -> (bool, StepEffects) {
        let mut effects = StepEffects::default();
        if !self.devices.iter().any(|d| d.id == id) {
            return (false, effects);
        }
        if self.selected_id.as_deref() != Some(id) {
            self.stop_rumble_into(&mut effects.hardware_commands);
            self.selected_id = Some(id.to_string());
            self.combo_held = false;
            self.diagnostics_combo_held = false;
            self.rearm();
            self.pending_reset_reason = Some(ResetReason::DeviceChanged);
            self.sync_leds(&mut effects.hardware_commands);
            self.publish(now_ms, &mut effects);
        }
        (true, effects)
    }

    pub fn set_keyboard_state(
        &mut self,
        state: LogicalPadState,
        ui_state: Option<LogicalPadState>,
        now_ms: u64,
    ) -> StepEffects {
        let mut effects = StepEffects::default();
        self.keyboard = state;
        self.keyboard_ui = ui_state.unwrap_or(state);
        if self.preferences.control_source == GameControlSource::Keyboard {
            self.check_menu_combo(true, &mut effects.shortcuts);
        }
        self.publish(now_ms, &mut effects);
        effects
    }

    pub fn set_virtual_state(&mut self, state: LogicalPadState, now_ms: u64) -> StepEffects {
        let mut effects = StepEffects::default();
        self.virtual_pad = state;
        self.publish(now_ms, &mut effects);
        effects
    }

    pub fn set_system_home(&mut self, pressed: bool, now_ms: u64) -> StepEffects {
        let mut effects = StepEffects::default();
        self.system_home = pressed
            && self.stream_ready
            && self.owner != InputOwner::Blocked
            && !self.captures.values().copied().any(|exclusive| exclusive);
        self.publish(now_ms, &mut effects);
        effects
    }

    /// 接收驱动层采集到的最新设备列表与原始/标准样本。
    pub fn ingest_hardware_snapshot(
        &mut self,
        devices: Vec<InputDeviceInfo>,
        samples: Vec<DeviceSample>,
        now_ms: u64,
    ) -> StepEffects {
        let mut effects = StepEffects::default();
        let prev_devices = std::mem::replace(&mut self.devices, devices);
        let prev_samples = std::mem::replace(&mut self.samples, samples);
        let prev_id = self.selected_id.clone();
        let previously_connected = prev_id
            .as_deref()
            .is_some_and(|id| prev_devices.iter().any(|d| d.id == id));

        self.last_led
            .retain(|id, _| self.devices.iter().any(|d| &d.id == id));

        if self.selected_id.is_none() && self.devices.len() == 1 {
            self.selected_id = Some(self.devices[0].id.clone());
        } else if self
            .selected_id
            .as_deref()
            .is_none_or(|id| !self.devices.iter().any(|d| d.id == id))
        {
            let activated = self.devices.iter().find(|device| {
                let before = prev_samples.iter().find(|s| s.device_id == device.id);
                let after = self.samples.iter().find(|s| s.device_id == device.id);
                let (Some(b), Some(a)) = (before, after) else {
                    return false;
                };
                let std_edge = ButtonKey::ALL.iter().any(|&k| {
                    !k.is_trigger() && b.state.buttons.get(k) <= 0.5 && a.state.buttons.get(k) > 0.5
                });
                let raw_edge = a.raw.as_ref().is_some_and(|after_raw| {
                    after_raw.buttons.iter().enumerate().any(|(idx, &val)| {
                        let prev_val = b
                            .raw
                            .as_ref()
                            .and_then(|r| r.buttons.get(idx).copied())
                            .unwrap_or(0.0);
                        val > 0.5 && prev_val <= 0.5
                    })
                });
                std_edge || raw_edge
            });
            if let Some(dev) = activated {
                self.selected_id = Some(dev.id.clone());
            }
        }

        let prev_dev = prev_id
            .as_deref()
            .and_then(|id| prev_devices.iter().find(|d| d.id == id));
        let cur_dev = self
            .selected_id
            .as_deref()
            .and_then(|id| self.devices.iter().find(|d| d.id == id));
        let layout_changed = prev_dev.map(|d| (&d.layout_key, d.standard))
            != cur_dev.map(|d| (&d.layout_key, d.standard));
        let active_disconnected = previously_connected
            && prev_id
                .as_deref()
                .is_some_and(|id| !self.devices.iter().any(|d| d.id == id));

        if prev_id != self.selected_id || layout_changed || active_disconnected {
            self.rumble_scheduler.cancel();
            if let Some(id) = prev_id.as_ref() {
                effects
                    .hardware_commands
                    .push(HardwareOutputCommand::StopRumble {
                        device_id: id.clone(),
                    });
            }
            self.rearm();
            self.pending_reset_reason = Some(ResetReason::DeviceChanged);
        }

        self.sequence = self.sequence.wrapping_add(1);
        self.observed_at_ms = now_ms;

        let allow_combo = prev_id == self.selected_id && previously_connected;
        self.check_menu_combo(allow_combo, &mut effects.shortcuts);
        self.sync_leds(&mut effects.hardware_commands);
        self.publish(now_ms, &mut effects);
        effects
    }

    /// 推进时间驱动状态：官方震动调度器 & UI 导航连发定时器。
    pub fn tick(&mut self, now_ms: u64) -> StepEffects {
        let mut effects = StepEffects::default();

        for (device_id, maybe_effect) in self.rumble_scheduler.tick(now_ms) {
            match maybe_effect {
                Some(effect) => {
                    let adaptive = self.adaptive_for_device(&device_id, effect);
                    effects
                        .hardware_commands
                        .push(HardwareOutputCommand::Rumble {
                            device_id,
                            effect,
                            adaptive_triggers: adaptive,
                        });
                }
                None => {
                    effects
                        .hardware_commands
                        .push(HardwareOutputCommand::StopRumble { device_id });
                }
            }
        }

        self.tick_navigation_repeats(now_ms, &mut effects.navigations);
        effects
    }

    /// 受理震动请求（游戏 / UI / 测试），按归属、开关与曲线规则产出硬件指令。
    pub fn request_rumble(
        &mut self,
        effect: RumbleEffect,
        source: RumbleSource,
        now_ms: u64,
    ) -> (RumbleResult, Vec<HardwareOutputCommand>) {
        let mut cmds = Vec::new();
        let Some(active_id) = self.current.active_device_id.clone() else {
            return (RumbleResult::Unsupported, cmds);
        };
        if self.owner == InputOwner::Blocked {
            return (RumbleResult::Unsupported, cmds);
        }
        match source {
            RumbleSource::Game => {
                if self.owner != InputOwner::Stream
                    || !self.preferences.vibration
                    || self.preferences.control_source == GameControlSource::Keyboard
                {
                    return (RumbleResult::Unsupported, cmds);
                }
                let scaled = scale_game_rumble(
                    effect,
                    self.preferences.vibration_strength,
                    Some(self.preferences.vibration_channels),
                );
                if let Some((dev_id, immediate)) =
                    self.rumble_scheduler.schedule(active_id, scaled, now_ms)
                {
                    let adaptive = self.adaptive_for_device(&dev_id, immediate);
                    cmds.push(HardwareOutputCommand::Rumble {
                        device_id: dev_id,
                        effect: immediate,
                        adaptive_triggers: adaptive,
                    });
                }
                (RumbleResult::Applied, cmds)
            }
            RumbleSource::Ui => {
                if self.owner != InputOwner::Ui
                    || !self.preferences.ui_haptics
                    || self.current.exclusive_capture
                {
                    return (RumbleResult::Unsupported, cmds);
                }
                self.rumble_scheduler.cancel();
                let adaptive = self.adaptive_for_device(&active_id, effect);
                cmds.push(HardwareOutputCommand::Rumble {
                    device_id: active_id,
                    effect,
                    adaptive_triggers: adaptive,
                });
                (RumbleResult::Applied, cmds)
            }
            RumbleSource::Test => {
                if self.owner != InputOwner::Ui {
                    return (RumbleResult::Unsupported, cmds);
                }
                self.rumble_scheduler.cancel();
                let scaled = scale_game_rumble(
                    effect,
                    self.preferences.vibration_strength,
                    Some(self.preferences.vibration_channels),
                );
                let adaptive = self.adaptive_for_device(&active_id, scaled);
                cmds.push(HardwareOutputCommand::Rumble {
                    device_id: active_id,
                    effect: scaled,
                    adaptive_triggers: adaptive,
                });
                (RumbleResult::Applied, cmds)
            }
        }
    }

    pub fn stop_rumble(&mut self) -> Vec<HardwareOutputCommand> {
        let mut cmds = Vec::new();
        self.stop_rumble_into(&mut cmds);
        cmds
    }

    /// 消费下一帧发送给串流链路的紧凑手柄帧（优先弹出数字边沿 FIFO）。
    pub fn take_stream_frame(&mut self, now_ms: u64) -> StreamGamepadFrame {
        let state = if self.owner == InputOwner::Stream {
            self.digital_fifo
                .pop_or_latest(&self.current.game_state, now_ms)
        } else {
            self.digital_fifo.clear();
            self.current.game_state
        };
        StreamGamepadFrame {
            state,
            sequence: self.sequence,
            sampled_at_ms: now_ms,
            reset_reason: self.pending_reset_reason.take(),
        }
    }

    /// 退出或重置时生成所有活跃设备的停震与 LED 复位指令。
    pub fn shutdown_commands(&mut self) -> Vec<HardwareOutputCommand> {
        let mut cmds = Vec::new();
        self.rumble_scheduler.cancel();
        for device in &self.devices {
            cmds.push(HardwareOutputCommand::StopRumble {
                device_id: device.id.clone(),
            });
            if device.capabilities.led {
                cmds.push(HardwareOutputCommand::SetLed {
                    device_id: device.id.clone(),
                    color: LedColor::OFF,
                });
            }
        }
        self.last_led.clear();
        cmds
    }

    fn adaptive_for_device(&self, device_id: &str, effect: RumbleEffect) -> AdaptiveTriggersState {
        let supports = self
            .devices
            .iter()
            .find(|d| d.id == device_id)
            .is_some_and(|d| d.capabilities.adaptive_triggers);
        if !supports {
            return AdaptiveTriggersState::off();
        }
        translate_trigger_rumble_to_adaptive(
            effect.left_trigger,
            effect.right_trigger,
            self.preferences.dualsense_trigger_rumble_emulation,
        )
    }

    fn stop_rumble_into(&mut self, cmds: &mut Vec<HardwareOutputCommand>) {
        let cancelled = self.rumble_scheduler.cancel();
        let target = self.selected_id.clone().or(cancelled);
        if let Some(device_id) = target {
            cmds.push(HardwareOutputCommand::StopRumble { device_id });
        }
    }

    fn sync_leds(&mut self, cmds: &mut Vec<HardwareOutputCommand>) {
        let enabled = self.preferences.gamepad_led_feedback;
        let streaming = self.stream_ready && self.owner == InputOwner::Stream;
        for device in &self.devices {
            if !device.capabilities.led {
                continue;
            }
            let is_active = self.selected_id.as_deref() == Some(device.id.as_str());
            let color = if is_active {
                derive_led_color(
                    device.family,
                    enabled,
                    true,
                    streaming,
                    device.power_state,
                    device.battery_percent,
                )
            } else {
                LedColor::OFF
            };
            if self.last_led.get(&device.id) != Some(&color) {
                self.last_led.insert(device.id.clone(), color);
                cmds.push(HardwareOutputCommand::SetLed {
                    device_id: device.id.clone(),
                    color,
                });
            }
        }
    }

    fn active_sample(&self) -> Option<&DeviceSample> {
        let id = self.selected_id.as_deref()?;
        self.samples.iter().find(|s| s.device_id == id)
    }

    fn active_device(&self) -> Option<&InputDeviceInfo> {
        let id = self.selected_id.as_deref()?;
        self.devices.iter().find(|d| d.id == id)
    }

    fn physical(&self) -> LogicalPadState {
        let sample = self.active_sample();
        let device = self.active_device();
        let base = sample
            .map(|s| s.state)
            .unwrap_or_else(LogicalPadState::neutral);
        let Some(dev) = device else {
            return base;
        };
        if dev.standard {
            return base;
        }
        let layout = dev.layout_key.as_deref().unwrap_or("");
        let explicit = self
            .preferences
            .game_controls
            .device_mappings
            .iter()
            .find(|m| m.layout == layout);
        if let Some(mapping) = explicit {
            apply_device_mapping(&base, sample.and_then(|s| s.raw.as_ref()), mapping, false)
        } else {
            let fallback =
                default_device_mapping(layout, false, &self.preferences.game_controls.buttons, &[]);
            apply_device_mapping(&base, sample.and_then(|s| s.raw.as_ref()), &fallback, false)
        }
    }

    fn game_input(&self) -> LogicalPadState {
        if self.preferences.control_source == GameControlSource::Keyboard {
            self.keyboard
        } else {
            self.physical()
        }
    }

    fn keyboard_ui_input(&self) -> LogicalPadState {
        if self.preferences.control_source == GameControlSource::Keyboard {
            self.keyboard_ui
        } else {
            LogicalPadState::neutral()
        }
    }

    fn rearm(&mut self) {
        let phys = self.physical();
        self.ui_barrier.capture(&phys);
        let kb_ui = self.keyboard_ui_input();
        self.keyboard_ui_barrier.capture(&kb_ui);

        self.game_barrier = PadReleaseBarrier::new(
            self.preferences.game_controls.left_deadzone,
            self.preferences.game_controls.right_deadzone,
        );
        let gi = self.game_input();
        self.game_barrier.capture(&gi);
        self.virtual_barrier.capture(&self.virtual_pad);

        let device = self.active_device().cloned();
        let raw = self.active_sample().and_then(|s| s.raw.clone());
        let fallback_mapping;
        let mapping = if let Some(dev) = device.as_ref() {
            let layout = dev.layout_key.as_deref().unwrap_or("");
            if let Some(explicit) = self
                .preferences
                .game_controls
                .device_mappings
                .iter()
                .find(|m| m.layout == layout)
            {
                Some(explicit)
            } else if dev.standard {
                fallback_mapping = default_device_mapping(
                    layout,
                    true,
                    &self.preferences.game_controls.buttons,
                    &[],
                );
                Some(&fallback_mapping)
            } else {
                None
            }
        } else {
            None
        };

        let rests = device_axis_rest(mapping);
        let mut thresholds = HashMap::new();
        if let Some(m) = mapping {
            for binding in &m.bindings {
                if let DeviceInputBinding::Axis {
                    target,
                    axis,
                    range,
                    ..
                } = binding
                {
                    let threshold = match range {
                        AxisRange::Signed => {
                            let dz = match target {
                                MappingTarget::StickAxis(s) if s.is_left() => {
                                    self.preferences.game_controls.left_deadzone
                                }
                                MappingTarget::StickAxis(_) => {
                                    self.preferences.game_controls.right_deadzone
                                }
                                MappingTarget::Button(_) => 0.03,
                            };
                            dz.max(0.03)
                        }
                        AxisRange::Full => 0.06,
                        AxisRange::Positive => 0.03,
                    };
                    thresholds.insert(*axis, threshold);
                }
            }
        }
        self.raw_game_barrier
            .capture(raw.as_ref(), &rests, &thresholds);
    }

    fn check_menu_combo(&mut self, allow_trigger: bool, out: &mut Vec<ShortcutTarget>) {
        let device = self.active_device();
        let raw = self.active_sample().and_then(|s| s.raw.as_ref());
        let phys = self.physical();
        let mapped_phys = if self.stream_ready {
            apply_game_controls(
                &phys,
                &self.preferences.game_controls,
                raw,
                device.and_then(|d| d.layout_key.as_deref()),
                device.map(|d| d.standard).unwrap_or(true),
            )
        } else {
            phys
        };

        let mut sources = vec![mapped_phys];
        if self.preferences.control_source == GameControlSource::Keyboard {
            sources.push(self.keyboard);
        }

        let exclusive = self.captures.values().copied().any(|v| v);
        let targets = [
            (
                ShortcutTarget::Menu,
                self.preferences.stream_shortcuts.menu.clone(),
            ),
            (
                ShortcutTarget::Diagnostics,
                self.preferences.stream_shortcuts.diagnostics.clone(),
            ),
        ];

        for (target, keys) in targets {
            let held_flag = match target {
                ShortcutTarget::Menu => &mut self.combo_held,
                ShortcutTarget::Diagnostics => &mut self.diagnostics_combo_held,
            };
            if keys.is_empty()
                || sources
                    .iter()
                    .all(|st| keys.iter().all(|k| st.buttons.get(*k) <= 0.5))
            {
                *held_flag = false;
            }
            if !keys.is_empty()
                && sources
                    .iter()
                    .any(|st| keys.iter().all(|k| st.buttons.get(*k) > 0.5))
                && !*held_flag
            {
                *held_flag = true;
                if allow_trigger && self.owner != InputOwner::Blocked && !exclusive {
                    out.push(target);
                }
            }
        }
    }

    fn build_snapshot(&mut self) -> NativeInputSnapshot {
        let exclusive = self.captures.values().copied().any(|v| v);
        let physical_state = self.physical();
        let ui_phys = self.ui_barrier.apply(&physical_state);
        let ui_kb = self.keyboard_ui_barrier.apply(&self.keyboard_ui_input());
        let mut ui = LogicalPadState::merge(&ui_phys, &ui_kb);

        let game_in = self.game_barrier.apply(&self.game_input());
        let raw = self.active_sample().and_then(|s| s.raw.clone());
        let device = self.active_device().cloned();
        let effective_controls = if self.preferences.control_source == GameControlSource::Keyboard {
            GameControls::default()
        } else {
            self.preferences.game_controls.clone()
        };
        let filtered_raw = if self.preferences.control_source == GameControlSource::Gamepad {
            self.raw_game_barrier.apply(raw.as_ref())
        } else {
            None
        };
        let mapped_game = apply_game_controls(
            &game_in,
            &effective_controls,
            filtered_raw.as_ref(),
            device.as_ref().and_then(|d| d.layout_key.as_deref()),
            device.as_ref().map(|d| d.standard).unwrap_or(true),
        );
        let virtual_applied = self.virtual_barrier.apply(&self.virtual_pad);
        let mut game = LogicalPadState::merge(&mapped_game, &virtual_applied);

        let mut consumed_keys = Vec::new();
        if self.combo_held {
            consumed_keys.extend_from_slice(&self.preferences.stream_shortcuts.menu);
        }
        if self.diagnostics_combo_held {
            consumed_keys.extend_from_slice(&self.preferences.stream_shortcuts.diagnostics);
        }
        for key in consumed_keys {
            ui.buttons.set(key, 0.0);
            game.buttons.set(key, 0.0);
            if key == ButtonKey::L2 {
                ui.left_trigger = 0.0;
                game.left_trigger = 0.0;
            }
            if key == ButtonKey::R2 {
                ui.right_trigger = 0.0;
                game.right_trigger = 0.0;
            }
        }

        let mut game_state = if self.owner == InputOwner::Stream {
            game
        } else {
            LogicalPadState::neutral()
        };
        if self.stream_ready && self.owner != InputOwner::Blocked && !exclusive && self.system_home
        {
            game_state.buttons.home = 1.0;
        }

        let ui_state = if self.owner == InputOwner::Ui && !exclusive {
            ui
        } else {
            LogicalPadState::neutral()
        };

        let (physical_raw, device_samples) = if self.raw_observation {
            (raw, self.samples.clone())
        } else {
            (None, Vec::new())
        };

        NativeInputSnapshot {
            native_keyboard_available: false,
            devices: self.devices.clone(),
            active_device_id: device.map(|d| d.id),
            owner: self.owner,
            stream_ready: self.stream_ready,
            ui_capturing: !self.captures.is_empty(),
            exclusive_capture: exclusive,
            keyboard_observing: !self.keyboard_observers.is_empty(),
            keyboard_state: self.keyboard,
            is_background: self.is_background,
            physical_state,
            physical_raw,
            device_samples,
            ui_state,
            game_state,
            sequence: self.sequence,
            observed_at_ms: self.observed_at_ms,
            error: self.error.clone(),
            sampling: self.sampling.clone(),
        }
    }

    fn publish(&mut self, now_ms: u64, effects: &mut StepEffects) {
        let next_owner = derive_input_owner(
            self.preferences.background_policy,
            self.is_background,
            self.stream_ready,
            !self.captures.is_empty(),
        );
        if next_owner != self.owner {
            self.stop_rumble_into(&mut effects.hardware_commands);
            if next_owner == InputOwner::Blocked {
                self.system_home = false;
            }
            self.owner = next_owner;
            self.owner_transitions = self.owner_transitions.saturating_add(1);
            self.rearm();
            self.digital_fifo.clear();
            self.pending_reset_reason = Some(ResetReason::OwnerChanged);
            self.sync_leds(&mut effects.hardware_commands);
        }

        let prev_snapshot = self.current.clone();
        self.current = self.build_snapshot();
        effects.snapshot_changed = self.current != prev_snapshot;

        if self.owner == InputOwner::Stream
            || self.current.game_state.buttons.home > 0.5
            || prev_snapshot.game_state.buttons.home > 0.5
        {
            // 菜单中的受控 Home 同样持续交付，松开后补一帧中性态；其他 UI 按键沿捕获规则隔离。
            self.digital_fifo.record(&self.current.game_state, now_ms);
            let stream_state = self
                .digital_fifo
                .pop_or_latest(&self.current.game_state, now_ms);
            let reset_reason = self.pending_reset_reason.take();
            // 每次采样交付最新逻辑态，串流桥统一节流；同值帧接住模拟轴末次变化与持键。
            effects.stream_frame = Some(StreamGamepadFrame {
                state: stream_state,
                sequence: self.sequence,
                sampled_at_ms: now_ms,
                reset_reason,
            });
        } else if let Some(reason) = self.pending_reset_reason.take() {
            if prev_snapshot.owner == InputOwner::Stream {
                effects.stream_frame = Some(StreamGamepadFrame {
                    state: LogicalPadState::neutral(),
                    sequence: self.sequence,
                    sampled_at_ms: now_ms,
                    reset_reason: Some(reason),
                });
            }
        }

        self.evaluate_navigation(now_ms, &mut effects.navigations);
    }

    fn is_once_intent(intent: NavigationIntent) -> bool {
        matches!(
            intent,
            NavigationIntent::Action
                | NavigationIntent::Back
                | NavigationIntent::View
                | NavigationIntent::Menu
        )
    }

    fn current_nav_source(&self) -> GameControlSource {
        if self.preferences.control_source == GameControlSource::Keyboard
            && !self.current.physical_state.any_physical_activity()
        {
            GameControlSource::Keyboard
        } else {
            GameControlSource::Gamepad
        }
    }

    fn evaluate_navigation(&mut self, now_ms: u64, out: &mut Vec<NavigationDispatch>) {
        if self.owner != InputOwner::Ui || self.current.exclusive_capture {
            self.nav_pressed.clear();
            return;
        }
        let b = &self.current.ui_state.buttons;
        let stick = &self.current.ui_state.left_stick;
        let checks = [
            (NavigationIntent::Action, b.south > 0.5),
            (NavigationIntent::Back, b.east > 0.5),
            (NavigationIntent::PagePrev, b.l1 > 0.5),
            (NavigationIntent::PageNext, b.r1 > 0.5),
            (NavigationIntent::TabPrev, b.l2 > 0.5),
            (NavigationIntent::TabNext, b.r2 > 0.5),
            (NavigationIntent::View, b.view > 0.5),
            (NavigationIntent::Menu, b.menu > 0.5),
            (NavigationIntent::Up, b.dpad_up > 0.5 || stick.y < -0.5),
            (NavigationIntent::Down, b.dpad_down > 0.5 || stick.y > 0.5),
            (NavigationIntent::Left, b.dpad_left > 0.5 || stick.x < -0.5),
            (NavigationIntent::Right, b.dpad_right > 0.5 || stick.x > 0.5),
        ];

        let source = self.current_nav_source();
        for (intent, active) in checks {
            if active && !self.nav_pressed.contains_key(&intent) {
                let repeat = if Self::is_once_intent(intent) {
                    None
                } else {
                    Some(NavRepeatState {
                        next_fire_at_ms: now_ms.saturating_add(NAV_REPEAT_DELAY_MS),
                    })
                };
                self.nav_pressed.insert(intent, repeat);
                out.push(NavigationDispatch { intent, source });
            } else if !active {
                self.nav_pressed.remove(&intent);
            }
        }
    }

    fn tick_navigation_repeats(&mut self, now_ms: u64, out: &mut Vec<NavigationDispatch>) {
        if self.owner != InputOwner::Ui || self.current.exclusive_capture {
            self.nav_pressed.clear();
            return;
        }
        let source = self.current_nav_source();
        for (&intent, repeat_opt) in self.nav_pressed.iter_mut() {
            if let Some(repeat) = repeat_opt {
                if now_ms >= repeat.next_fire_at_ms {
                    out.push(NavigationDispatch { intent, source });
                    repeat.next_fire_at_ms = now_ms.saturating_add(NAV_REPEAT_RATE_MS);
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::{
        ButtonBindingMode, DeviceCapabilities, DeviceFamily, DeviceMapping, DriverKind,
        ExtraButtonBinding, PowerState, RawPadState, StickAxisTarget, VibrationChannels,
        VibrationStrength,
    };

    fn make_device(id: &str, standard: bool, family: DeviceFamily) -> InputDeviceInfo {
        InputDeviceInfo {
            id: id.to_string(),
            name: id.to_string(),
            standard,
            rumble: true,
            trigger_rumble: !family.is_sony(),
            adaptive_triggers: family.is_dualsense(),
            layout_key: Some(format!("layout:{id}")),
            driver: DriverKind::SonyHid,
            family,
            capabilities: DeviceCapabilities {
                standard,
                rumble: true,
                trigger_rumble: !family.is_sony(),
                adaptive_triggers: family.is_dualsense(),
                battery: true,
                led: family.is_sony(),
                touchpad: family.is_sony(),
                extra_buttons: Vec::new(),
            },
            ..Default::default()
        }
    }

    fn make_sample(id: &str, state: LogicalPadState, raw: Option<RawPadState>) -> DeviceSample {
        DeviceSample {
            device_id: id.to_string(),
            state,
            raw,
        }
    }

    #[test]
    fn stream_samples_preserve_steady_analog_held_and_neutral_states() {
        let mut ctrl = NativeInputController::new();
        let device = make_device("pad-1", true, DeviceFamily::XboxSeries);
        ctrl.ingest_hardware_snapshot(
            vec![device.clone()],
            vec![make_sample("pad-1", LogicalPadState::neutral(), None)],
            90,
        );
        ctrl.set_stream_ready(true, 95);
        let mut state = LogicalPadState::neutral();
        state.buttons.south = 1.0;
        state.left_stick.x = 0.4;
        let mut sample = |at, state| {
            ctrl.ingest_hardware_snapshot(
                vec![device.clone()],
                vec![make_sample("pad-1", state, None)],
                at,
            )
            .stream_frame
            .expect("每次串流采样都应交付最新逻辑状态")
        };
        sample(100, state);
        state.left_stick.x = 0.6;
        let changed = sample(104, state);
        let steady = sample(108, state);
        assert_eq!(steady.state, changed.state);
        assert_eq!(steady.state.buttons.south, 1.0);
        assert_eq!(steady.sampled_at_ms, 108);
        sample(112, LogicalPadState::neutral());
        assert_eq!(
            sample(116, LogicalPadState::neutral()).state,
            LogicalPadState::neutral()
        );
        ctrl.set_ui_capture("menu".to_string(), true, false, 120);
        let ui_sample = ctrl.ingest_hardware_snapshot(
            vec![device],
            vec![make_sample("pad-1", state, None)],
            124,
        );
        assert!(ui_sample.stream_frame.is_none());
    }

    #[test]
    fn system_home_survives_menu_capture_and_releases_with_a_neutral_frame() {
        let mut ctrl = NativeInputController::new();
        ctrl.set_stream_ready(true, 10);
        ctrl.set_ui_capture("stream:menu".to_string(), true, false, 20);
        assert_eq!(ctrl.owner(), InputOwner::Ui);
        let pressed = ctrl
            .set_system_home(true, 30)
            .stream_frame
            .expect("菜单中 Xbox 按下应交付");
        assert_eq!(pressed.state.buttons.home, 1.0);
        let held = ctrl
            .ingest_hardware_snapshot(Vec::new(), Vec::new(), 500)
            .stream_frame
            .unwrap();
        assert_eq!(held.state.buttons.home, 1.0);
        let released = ctrl
            .set_system_home(false, 1030)
            .stream_frame
            .expect("松键应交付复位帧");
        assert_eq!(released.state, LogicalPadState::neutral());
        assert!(ctrl
            .ingest_hardware_snapshot(Vec::new(), Vec::new(), 1040)
            .stream_frame
            .is_none());
        ctrl.set_ui_capture("text".to_string(), true, true, 1050);
        assert!(ctrl.set_system_home(true, 1060).stream_frame.is_none());
        assert_eq!(ctrl.snapshot().game_state, LogicalPadState::neutral());
        ctrl.set_system_home(false, 1070);
        ctrl.set_ui_capture("text".to_string(), false, true, 1080);
        ctrl.set_system_home(true, 1090);
        ctrl.set_stream_ready(false, 1100);
        assert_eq!(ctrl.snapshot().game_state, LogicalPadState::neutral());
    }

    #[test]
    fn ownership_and_release_barrier_isolate_held_inputs() {
        let mut ctrl = NativeInputController::new();
        let dev = make_device("pad-1", true, DeviceFamily::XboxSeries);
        let mut pressed = LogicalPadState::neutral();
        pressed.buttons.south = 1.0;
        pressed.left_stick.x = 0.8;

        ctrl.ingest_hardware_snapshot(
            vec![dev.clone()],
            vec![make_sample("pad-1", LogicalPadState::neutral(), None)],
            5,
        );
        ctrl.ingest_hardware_snapshot(
            vec![dev.clone()],
            vec![make_sample("pad-1", pressed, None)],
            10,
        );
        assert_eq!(ctrl.owner(), InputOwner::Ui);
        assert_eq!(ctrl.snapshot().ui_state.buttons.south, 1.0);

        let eff = ctrl.set_stream_ready(true, 20);
        assert_eq!(ctrl.owner(), InputOwner::Stream);
        assert_eq!(ctrl.snapshot().game_state.buttons.south, 0.0);
        assert_eq!(ctrl.snapshot().game_state.left_stick.x, 0.0);
        assert!(eff
            .hardware_commands
            .iter()
            .any(|c| matches!(c, HardwareOutputCommand::StopRumble { .. })));

        let mut still_held = pressed;
        still_held.buttons.east = 1.0;
        ctrl.ingest_hardware_snapshot(
            vec![dev.clone()],
            vec![make_sample("pad-1", still_held, None)],
            30,
        );
        assert_eq!(ctrl.snapshot().game_state.buttons.east, 1.0);
        assert_eq!(ctrl.snapshot().game_state.buttons.south, 0.0);

        let mut released = still_held;
        released.buttons.south = 0.0;
        ctrl.ingest_hardware_snapshot(
            vec![dev.clone()],
            vec![make_sample("pad-1", released, None)],
            40,
        );
        let mut re_pressed = released;
        re_pressed.buttons.south = 1.0;
        ctrl.ingest_hardware_snapshot(vec![dev], vec![make_sample("pad-1", re_pressed, None)], 50);
        assert_eq!(ctrl.snapshot().game_state.buttons.south, 1.0);
    }

    #[test]
    fn background_policy_follow_app_blocks_input_and_stops_rumble() {
        let mut ctrl = NativeInputController::new();
        let mut prefs = GamepadPreferences::default();
        prefs.background_policy = BackgroundPolicy::FollowApp;
        ctrl.configure(prefs, 0);
        let dev = make_device("pad-1", true, DeviceFamily::XboxSeries);
        ctrl.ingest_hardware_snapshot(
            vec![dev],
            vec![make_sample("pad-1", LogicalPadState::neutral(), None)],
            10,
        );
        ctrl.set_stream_ready(true, 20);
        assert_eq!(ctrl.owner(), InputOwner::Stream);

        let eff = ctrl.set_background(Some(true), 30);
        assert_eq!(ctrl.owner(), InputOwner::Blocked);
        assert!(eff
            .hardware_commands
            .iter()
            .any(|c| matches!(c, HardwareOutputCommand::StopRumble { .. })));
    }

    #[test]
    fn single_active_device_waits_for_explicit_button_edge_after_disconnect() {
        let mut ctrl = NativeInputController::new();
        let d1 = make_device("pad-1", true, DeviceFamily::XboxSeries);
        let d2 = make_device("pad-2", true, DeviceFamily::DualSense);
        let neutral = LogicalPadState::neutral();

        ctrl.ingest_hardware_snapshot(
            vec![d1.clone(), d2.clone()],
            vec![
                make_sample("pad-1", neutral, None),
                make_sample("pad-2", neutral, None),
            ],
            10,
        );
        ctrl.select_device("pad-1", 15);
        assert_eq!(ctrl.active_device_id(), Some("pad-1"));

        ctrl.ingest_hardware_snapshot(
            vec![d2.clone()],
            vec![make_sample("pad-2", neutral, None)],
            20,
        );
        assert_eq!(ctrl.active_device_id(), None);

        let mut press = neutral;
        press.buttons.north = 1.0;
        ctrl.ingest_hardware_snapshot(vec![d2], vec![make_sample("pad-2", press, None)], 30);
        assert_eq!(ctrl.active_device_id(), Some("pad-2"));
    }

    #[test]
    fn chord_mapping_absorbs_constituent_buttons_and_applies_deadzone_invert() {
        let mut ctrl = NativeInputController::new();
        let dev = make_device("pad-custom", false, DeviceFamily::Generic);
        let mut prefs = GamepadPreferences::default();
        prefs.game_controls.left_deadzone = 0.2;
        prefs.game_controls.invert_left_y = true;
        prefs.game_controls.device_mappings = vec![DeviceMapping {
            layout: "layout:pad-custom".to_string(),
            bindings: vec![
                DeviceInputBinding::Buttons {
                    target: ButtonKey::South,
                    buttons: vec![0],
                    mode: ButtonBindingMode::Any,
                },
                DeviceInputBinding::Buttons {
                    target: ButtonKey::East,
                    buttons: vec![1],
                    mode: ButtonBindingMode::Any,
                },
                DeviceInputBinding::Buttons {
                    target: ButtonKey::Home,
                    buttons: vec![0, 1],
                    mode: ButtonBindingMode::All,
                },
                DeviceInputBinding::Axis {
                    target: MappingTarget::StickAxis(StickAxisTarget::LeftStickY),
                    axis: 1,
                    invert: false,
                    range: AxisRange::Signed,
                },
            ],
        }];
        ctrl.configure(prefs, 0);
        ctrl.set_stream_ready(true, 1);

        let raw = RawPadState {
            buttons: vec![1.0, 1.0, 0.0],
            axes: vec![0.0, 0.6, 0.0, 0.0],
        };
        ctrl.ingest_hardware_snapshot(
            vec![dev.clone()],
            vec![make_sample(
                "pad-custom",
                LogicalPadState::neutral(),
                Some(RawPadState {
                    buttons: vec![0.0; 3],
                    axes: vec![0.0; 4],
                }),
            )],
            5,
        );
        ctrl.ingest_hardware_snapshot(
            vec![dev],
            vec![make_sample(
                "pad-custom",
                LogicalPadState::neutral(),
                Some(raw),
            )],
            10,
        );
        let game = ctrl.snapshot().game_state;
        assert_eq!(game.buttons.home, 1.0);
        assert_eq!(game.buttons.south, 0.0);
        assert_eq!(game.buttons.east, 0.0);
        assert!((game.left_stick.y + 0.5).abs() < 1e-4);
    }

    #[test]
    fn extra_buttons_merge_into_standard_game_state() {
        let mut ctrl = NativeInputController::new();
        let dev = make_device("edge", true, DeviceFamily::DualSenseEdge);
        let mut prefs = GamepadPreferences::default();
        prefs.game_controls.extra_buttons = vec![ExtraButtonBinding {
            layout: "layout:edge".to_string(),
            button: 19,
            target: ButtonKey::South,
        }];
        ctrl.configure(prefs, 0);
        ctrl.set_stream_ready(true, 1);

        let mut raw_buttons = vec![0.0; 22];
        raw_buttons[19] = 1.0;
        let raw = RawPadState {
            buttons: raw_buttons,
            axes: vec![0.0; 4],
        };
        ctrl.ingest_hardware_snapshot(
            vec![dev.clone()],
            vec![make_sample(
                "edge",
                LogicalPadState::neutral(),
                Some(RawPadState {
                    buttons: vec![0.0; 22],
                    axes: vec![0.0; 4],
                }),
            )],
            5,
        );
        ctrl.ingest_hardware_snapshot(
            vec![dev],
            vec![make_sample("edge", LogicalPadState::neutral(), Some(raw))],
            10,
        );
        assert_eq!(ctrl.snapshot().game_state.buttons.south, 1.0);
    }

    #[test]
    fn shortcuts_trigger_once_and_absorb_keys() {
        let mut ctrl = NativeInputController::new();
        let dev = make_device("pad-1", true, DeviceFamily::XboxSeries);
        let neutral = LogicalPadState::neutral();
        ctrl.ingest_hardware_snapshot(
            vec![dev.clone()],
            vec![make_sample("pad-1", neutral, None)],
            10,
        );
        ctrl.set_stream_ready(true, 15);

        let mut combo = neutral;
        combo.buttons.menu = 1.0;
        combo.buttons.view = 1.0;
        let eff = ctrl.ingest_hardware_snapshot(
            vec![dev.clone()],
            vec![make_sample("pad-1", combo, None)],
            20,
        );
        assert_eq!(eff.shortcuts, vec![ShortcutTarget::Menu]);
        assert_eq!(ctrl.snapshot().game_state.buttons.menu, 0.0);
        assert_eq!(ctrl.snapshot().game_state.buttons.view, 0.0);

        let eff2 =
            ctrl.ingest_hardware_snapshot(vec![dev], vec![make_sample("pad-1", combo, None)], 30);
        assert!(eff2.shortcuts.is_empty());
    }

    #[test]
    fn rumble_scheduler_respects_delay_duration_repeat_and_dualsense_triggers() {
        let mut ctrl = NativeInputController::new();
        let dev = make_device("ds", true, DeviceFamily::DualSense);
        ctrl.ingest_hardware_snapshot(
            vec![dev],
            vec![make_sample("ds", LogicalPadState::neutral(), None)],
            0,
        );
        ctrl.set_stream_ready(true, 10);

        let effect = RumbleEffect {
            start_delay_ms: 50,
            duration_ms: 100,
            strong_magnitude: 1.0,
            weak_magnitude: 0.5,
            left_trigger: 0.8,
            right_trigger: 0.0,
            repeat: 1,
        };
        let (res, immediate) = ctrl.request_rumble(effect, RumbleSource::Game, 100);
        assert_eq!(res, RumbleResult::Applied);
        assert!(immediate.is_empty());

        let t1 = ctrl.tick(150);
        assert_eq!(t1.hardware_commands.len(), 1);
        match &t1.hardware_commands[0] {
            HardwareOutputCommand::Rumble {
                adaptive_triggers, ..
            } => {
                assert!(matches!(
                    adaptive_triggers.left,
                    haptics::AdaptiveTriggerEffect::Vibration { .. }
                ));
                assert_eq!(adaptive_triggers.right, haptics::AdaptiveTriggerEffect::Off);
            }
            other => panic!("unexpected command: {other:?}"),
        }

        let t_stop = ctrl.tick(250);
        assert!(matches!(
            t_stop.hardware_commands.first(),
            Some(HardwareOutputCommand::StopRumble { .. })
        ));

        let t2 = ctrl.tick(300);
        assert!(matches!(
            t2.hardware_commands.first(),
            Some(HardwareOutputCommand::Rumble { .. })
        ));
    }

    #[test]
    fn navigation_repeats_directional_but_not_once_intents() {
        let mut ctrl = NativeInputController::new();
        let dev = make_device("pad-1", true, DeviceFamily::XboxSeries);
        let mut state = LogicalPadState::neutral();
        state.buttons.dpad_down = 1.0;
        state.buttons.south = 1.0;

        ctrl.ingest_hardware_snapshot(
            vec![dev.clone()],
            vec![make_sample("pad-1", LogicalPadState::neutral(), None)],
            990,
        );
        let eff =
            ctrl.ingest_hardware_snapshot(vec![dev], vec![make_sample("pad-1", state, None)], 1000);
        assert!(eff
            .navigations
            .iter()
            .any(|n| n.intent == NavigationIntent::Down));
        assert!(eff
            .navigations
            .iter()
            .any(|n| n.intent == NavigationIntent::Action));

        let rep1 = ctrl.tick(1450);
        assert_eq!(rep1.navigations.len(), 1);
        assert_eq!(rep1.navigations[0].intent, NavigationIntent::Down);

        let rep2 = ctrl.tick(1590);
        assert_eq!(rep2.navigations.len(), 1);
        assert_eq!(rep2.navigations[0].intent, NavigationIntent::Down);
    }

    #[test]
    fn digital_edge_fifo_preserves_short_tap_and_expires_after_64ms() {
        let mut fifo = DigitalEdgeFifo::default();
        let neutral = LogicalPadState::neutral();
        let mut tap = neutral;
        tap.buttons.south = 1.0;

        fifo.record(&neutral, 100);
        fifo.record(&tap, 104);
        fifo.record(&neutral, 108);
        assert_eq!(fifo.len(), 2);

        let first = fifo.pop_or_latest(&neutral, 112);
        assert_eq!(first.buttons.south, 1.0);
        let second = fifo.pop_or_latest(&neutral, 116);
        assert_eq!(second.buttons.south, 0.0);

        fifo.record(&tap, 200);
        let after_ttl = fifo.pop_or_latest(&neutral, 300);
        assert_eq!(after_ttl.buttons.south, 0.0);
        assert!(fifo.expired_count() >= 1);
    }

    #[test]
    fn led_feedback_tracks_streaming_and_low_battery() {
        let streaming = derive_led_color(
            DeviceFamily::DualSense,
            true,
            true,
            true,
            PowerState::OnBattery,
            Some(80),
        );
        assert_eq!(streaming.player_leds, 0x04);
        assert!(streaming.g > streaming.b);

        let low_bat = derive_led_color(
            DeviceFamily::DualSense,
            true,
            true,
            true,
            PowerState::OnBattery,
            Some(10),
        );
        assert!(low_bat.r > low_bat.g);

        let off = derive_led_color(
            DeviceFamily::DualSense,
            false,
            true,
            true,
            PowerState::OnBattery,
            Some(80),
        );
        assert_eq!(off, LedColor::OFF);
    }

    #[test]
    fn rumble_curves_match_frontend_presets() {
        let raw = RumbleEffect {
            duration_ms: 100,
            strong_magnitude: 0.5,
            weak_magnitude: 1.0,
            left_trigger: 0.5,
            right_trigger: 1.0,
            ..Default::default()
        };
        let scaled = scale_game_rumble(
            raw,
            VibrationStrength::Realistic,
            Some(VibrationChannels {
                left_grip: VibrationStrength::Realistic,
                right_grip: VibrationStrength::Full,
                left_trigger: VibrationStrength::Enhanced,
                right_trigger: VibrationStrength::Realistic,
            }),
        );
        assert!((scaled.strong_magnitude - 0.5f32.powf(1.32) * 0.66).abs() < 1e-5);
        assert!((scaled.weak_magnitude - 1.0).abs() < 1e-5);
        assert!((scaled.left_trigger - 0.5f32.powf(1.14) * 0.74).abs() < 1e-5);
        assert!((scaled.right_trigger - 0.58).abs() < 1e-5);
    }
}
