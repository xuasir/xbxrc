//! macOS 纯 Rust `objc2-game-controller` + `objc2-core-haptics` 驱动（零 Obj-C `.m`、零 SDL3）。
//! 跳过 DualSense / DualShock（由 `SonyHidDriver` 独占），专注 Xbox / Switch / MFi 控制器采样、电量、Elite 拨片与 4-locality CoreHaptics。

use crate::business::haptics::{AdaptiveTriggersState, LedColor};
use crate::driver::{classify_device, infer_device_family, DriverPollResult, InputDriver};
use crate::types::{
    ConnectionKind, DeviceCapabilities, DeviceFamily, DeviceSample, DriverKind,
    ExtraButtonDescriptor, InputDeviceInfo, LogicalPadState, PowerState, RawPadState, RumbleEffect,
};
use objc2::{msg_send, rc::Retained, runtime::ProtocolObject, sel, AnyThread};
use objc2_core_haptics::{
    CHHapticEngine, CHHapticEvent, CHHapticEventParameter, CHHapticEventParameterIDHapticIntensity,
    CHHapticEventParameterIDHapticSharpness, CHHapticEventTypeHapticContinuous, CHHapticPattern,
    CHHapticPatternPlayer, CHHapticTimeImmediate,
};
use objc2_foundation::{NSArray, NSSet};
use objc2_game_controller::{
    GCController, GCDevice, GCDeviceBatteryState, GCDeviceHaptics, GCDualSenseGamepad,
    GCDualShockGamepad, GCExtendedGamepad, GCHapticsLocality, GCHapticsLocalityDefault,
    GCHapticsLocalityHandles, GCHapticsLocalityLeftHandle, GCHapticsLocalityLeftTrigger,
    GCHapticsLocalityRightHandle, GCHapticsLocalityRightTrigger, GCHapticsLocalityTriggers,
    GCSystemGestureState, GCXboxGamepad,
};
use std::collections::HashMap;
use std::time::{Duration, Instant};

const LOCALITY_MERGE_WINDOW_MS: u64 = 8;
const HANDLE_MIN_DURATION_MS: u32 = 16;
const TRIGGER_MIN_DURATION_MS: u32 = 12;
const LOCALITY_DURATION_TRIM_MS: u32 = 8;
const LOCALITY_REPLACE_EPSILON: f32 = 0.08;
const COMBINED_INTENSITY_CEILING: f32 = 0.72;
const HANDLE_INTENSITY_CEILING: f32 = 0.74;
const TRIGGER_INTENSITY_CEILING: f32 = 0.64;

#[derive(Clone, Copy, Debug)]
struct LocalizedEffect {
    intensity: f32,
    sharpness: f32,
    duration_secs: f64,
}

#[derive(Clone, Copy, Debug)]
enum LocalityProfile {
    HandleLeft,
    HandleRight,
    TriggerLeft,
    TriggerRight,
}

struct LocalityPlayback {
    engine: Option<Retained<CHHapticEngine>>,
    player: Option<Retained<ProtocolObject<dyn CHHapticPatternPlayer>>>,
    last_effect: Option<LocalizedEffect>,
    last_started_at: Option<Instant>,
}

struct TrackedController {
    controller: Retained<GCController>,
    localities: HashMap<String, LocalityPlayback>,
}

pub struct MacosGcDriver {
    tracked: HashMap<String, TrackedController>,
}

impl MacosGcDriver {
    pub fn new() -> Self {
        // 允许后台继续接收 GCController 事件（具体拦截由业务层 BackgroundPolicy 统一裁决）。
        unsafe {
            GCController::setShouldMonitorBackgroundEvents(true);
        }
        Self {
            tracked: HashMap::new(),
        }
    }

    fn controller_id(controller: &GCController, index: usize) -> String {
        let vendor = unsafe { controller.vendorName() }
            .map(|s| s.to_string())
            .unwrap_or_else(|| "Controller".to_string());
        let category = unsafe { controller.productCategory() }.to_string();
        let ptr = controller as *const GCController as usize;
        format!("macos-gc:{ptr:x}:{index}:{category}:{vendor}")
    }

    fn is_sony_controller(controller: &GCController, name: &str) -> bool {
        if let Some(ext) = unsafe { controller.extendedGamepad() } {
            if ext.downcast_ref::<GCDualSenseGamepad>().is_some()
                || ext.downcast_ref::<GCDualShockGamepad>().is_some()
            {
                return true;
            }
        }
        let lower = name.to_ascii_lowercase();
        lower.contains("dualsense") || lower.contains("dualshock")
    }

    fn suppress_system_gestures(ext: &GCExtendedGamepad) {
        // 抑制 macOS 游戏中心长按手势抢占 Home / Options 键。
        unsafe {
            if let Some(home) = ext.buttonHome() {
                home.setPreferredSystemGestureState(GCSystemGestureState::Disabled);
            }
            if let Some(options) = ext.buttonOptions() {
                options.setPreferredSystemGestureState(GCSystemGestureState::Disabled);
            }
            ext.buttonMenu()
                .setPreferredSystemGestureState(GCSystemGestureState::Disabled);
        }
    }

    fn read_extended_gamepad(
        ext: &GCExtendedGamepad,
    ) -> (LogicalPadState, RawPadState, Vec<ExtraButtonDescriptor>) {
        let mut state = LogicalPadState::neutral();
        unsafe {
            state.buttons.south = ext.buttonA().value();
            state.buttons.east = ext.buttonB().value();
            state.buttons.west = ext.buttonX().value();
            state.buttons.north = ext.buttonY().value();

            state.buttons.l1 = ext.leftShoulder().value();
            state.buttons.r1 = ext.rightShoulder().value();

            state.left_trigger = ext.leftTrigger().value();
            state.right_trigger = ext.rightTrigger().value();
            state.buttons.l2 = state.left_trigger;
            state.buttons.r2 = state.right_trigger;

            state.buttons.l3 = ext.leftThumbstickButton().map(|b| b.value()).unwrap_or(0.0);
            state.buttons.r3 = ext
                .rightThumbstickButton()
                .map(|b| b.value())
                .unwrap_or(0.0);

            state.buttons.view = ext.buttonOptions().map(|b| b.value()).unwrap_or(0.0);
            state.buttons.menu = ext.buttonMenu().value();
            state.buttons.home = ext.buttonHome().map(|b| b.value()).unwrap_or(0.0);

            let dpad = ext.dpad();
            state.buttons.dpad_up = dpad.up().value();
            state.buttons.dpad_down = dpad.down().value();
            state.buttons.dpad_left = dpad.left().value();
            state.buttons.dpad_right = dpad.right().value();

            let ls = ext.leftThumbstick();
            state.left_stick.x = ls.xAxis().value();
            // GameController Y 轴向上为正；Xbox/W3C 标准向下为正
            state.left_stick.y = -ls.yAxis().value();

            let rs = ext.rightThumbstick();
            state.right_stick.x = rs.xAxis().value();
            state.right_stick.y = -rs.yAxis().value();
        }

        let mut extra_values = Vec::new();
        let mut extra_descs = Vec::new();
        if let Some(xbox) = ext.downcast_ref::<GCXboxGamepad>() {
            let paddles = unsafe {
                [
                    ("Paddle 1", xbox.paddleButton1()),
                    ("Paddle 2", xbox.paddleButton2()),
                    ("Paddle 3", xbox.paddleButton3()),
                    ("Paddle 4", xbox.paddleButton4()),
                ]
            };
            for (label, maybe_btn) in paddles {
                if let Some(btn) = maybe_btn {
                    let idx = 17 + extra_values.len();
                    extra_values.push(unsafe { btn.value() });
                    extra_descs.push(ExtraButtonDescriptor {
                        index: idx,
                        label: label.to_string(),
                    });
                }
            }
            if let Some(share) = unsafe { xbox.buttonShare() } {
                let idx = 17 + extra_values.len();
                extra_values.push(unsafe { share.value() });
                extra_descs.push(ExtraButtonDescriptor {
                    index: idx,
                    label: "Share".to_string(),
                });
            }
        }

        let raw = RawPadState::from_standard_with_extras(&state, &extra_values);
        (state, raw, extra_descs)
    }

    fn read_battery(controller: &GCController) -> (PowerState, Option<u8>, bool) {
        let Some(battery) = (unsafe { controller.battery() }) else {
            return (PowerState::Unknown, None, false);
        };
        let level = unsafe { battery.batteryLevel() };
        let pct = if (0.0..=1.0).contains(&level) {
            Some((level * 100.0).round() as u8)
        } else {
            None
        };
        let state = match unsafe { battery.batteryState() } {
            GCDeviceBatteryState::Charging => PowerState::Charging,
            GCDeviceBatteryState::Full => PowerState::Charged,
            GCDeviceBatteryState::Discharging => PowerState::OnBattery,
            _ => PowerState::Unknown,
        };
        (state, pct, true)
    }

    fn inspect_haptics(controller: &GCController) -> (bool, bool) {
        let Some(haptics) = (unsafe { controller.haptics() }) else {
            return (false, false);
        };
        if !supports_haptics_engine(&haptics) {
            return (false, false);
        }
        let locs = unsafe { haptics.supportedLocalities() };
        let any_rumble = !locs.is_empty();
        let trigger_rumble = supports_locality(&locs, unsafe { GCHapticsLocalityLeftTrigger })
            || supports_locality(&locs, unsafe { GCHapticsLocalityRightTrigger })
            || supports_locality(&locs, unsafe { GCHapticsLocalityTriggers });
        (any_rumble, trigger_rumble)
    }
}

impl Default for MacosGcDriver {
    fn default() -> Self {
        Self::new()
    }
}

impl InputDriver for MacosGcDriver {
    fn name(&self) -> &'static str {
        "macos-gc"
    }

    fn rescan(&mut self, _now_ms: u64) {
        // `GCController::controllers()` 始终返回实时系统列表。
    }

    fn poll(&mut self, _now_ms: u64) -> DriverPollResult {
        let controllers = unsafe { GCController::controllers() };
        let mut devices = Vec::new();
        let mut samples = Vec::new();
        let mut seen_ids = std::collections::HashSet::new();

        for (index, controller) in controllers.iter().enumerate() {
            let name = unsafe { controller.vendorName() }
                .map(|s| s.to_string())
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| unsafe { controller.productCategory() }.to_string());

            // DualSense / DualShock 由共享 `SonyHidDriver` 独占，防止重复枚举。
            if Self::is_sony_controller(&controller, &name) {
                continue;
            }
            let Some(ext) = (unsafe { controller.extendedGamepad() }) else {
                continue;
            };

            let id = Self::controller_id(&controller, index);
            seen_ids.insert(id.clone());

            if !self.tracked.contains_key(&id) {
                Self::suppress_system_gestures(&ext);
                self.tracked.insert(
                    id.clone(),
                    TrackedController {
                        controller: controller.clone(),
                        localities: HashMap::new(),
                    },
                );
            }

            let (state, raw, extra_buttons) = Self::read_extended_gamepad(&ext);
            let (power_state, battery_percent, has_battery) = Self::read_battery(&controller);
            let (has_rumble, has_trigger_rumble) = Self::inspect_haptics(&controller);

            let mut family = infer_device_family(&name, None, None);
            if ext.downcast_ref::<GCXboxGamepad>().is_some()
                && !matches!(
                    family,
                    DeviceFamily::Xbox360
                        | DeviceFamily::XboxOne
                        | DeviceFamily::XboxSeries
                        | DeviceFamily::XboxElite
                )
            {
                family = if !extra_buttons.is_empty() {
                    DeviceFamily::XboxElite
                } else {
                    DeviceFamily::XboxSeries
                };
            }

            let classification = classify_device(&name, None, None);
            let connection = if has_battery {
                ConnectionKind::Bluetooth
            } else {
                ConnectionKind::Usb
            };
            let layout_key = format!("macos-gc:{}", name.to_ascii_lowercase());

            devices.push(InputDeviceInfo {
                id: id.clone(),
                name,
                standard: true,
                rumble: has_rumble,
                trigger_rumble: has_trigger_rumble,
                adaptive_triggers: false,
                layout_key: Some(layout_key),
                driver: DriverKind::MacosGc,
                family,
                connection,
                power_state,
                battery_percent,
                vendor_id: None,
                product_id: None,
                player_index: Some(index as u16),
                classification,
                capabilities: DeviceCapabilities {
                    standard: true,
                    rumble: has_rumble,
                    trigger_rumble: has_trigger_rumble,
                    adaptive_triggers: false,
                    battery: has_battery,
                    led: false,
                    touchpad: false,
                    extra_buttons,
                },
            });

            samples.push(DeviceSample {
                device_id: id,
                state,
                raw: Some(raw),
            });
        }

        self.tracked.retain(|id, tracked| {
            let keep = seen_ids.contains(id);
            if !keep {
                stop_all_localities(&mut tracked.localities);
            }
            keep
        });

        DriverPollResult {
            devices,
            samples,
            fse_active: false,
        }
    }

    fn apply_rumble(
        &mut self,
        device_id: &str,
        effect: RumbleEffect,
        _adaptive_triggers: AdaptiveTriggersState,
        _now_ms: u64,
    ) -> bool {
        let Some(tracked) = self.tracked.get_mut(device_id) else {
            return false;
        };
        let Some(haptics) = (unsafe { tracked.controller.haptics() }) else {
            return false;
        };
        if !supports_haptics_engine(&haptics) {
            return false;
        }
        let locs = unsafe { haptics.supportedLocalities() };
        let mut dispatched = false;

        let channels = [
            (
                unsafe { GCHapticsLocalityLeftHandle },
                LocalityProfile::HandleLeft,
                effect.strong_magnitude,
            ),
            (
                unsafe { GCHapticsLocalityRightHandle },
                LocalityProfile::HandleRight,
                effect.weak_magnitude,
            ),
            (
                unsafe { GCHapticsLocalityLeftTrigger },
                LocalityProfile::TriggerLeft,
                effect.left_trigger,
            ),
            (
                unsafe { GCHapticsLocalityRightTrigger },
                LocalityProfile::TriggerRight,
                effect.right_trigger,
            ),
        ];

        for (locality, profile, mag) in channels {
            if let Some(localized) = localize_channel(profile, mag, effect.duration_ms) {
                if supports_locality(&locs, locality)
                    && dispatch_locality(&haptics, locality, localized, &mut tracked.localities)
                {
                    dispatched = true;
                }
            }
        }

        if dispatched {
            return true;
        }

        // 回退至组合 locality（Handles / Triggers / Default）
        let fallback_locality = if (effect.strong_magnitude > 0.0 || effect.weak_magnitude > 0.0)
            && supports_locality(&locs, unsafe { GCHapticsLocalityHandles })
        {
            Some(unsafe { GCHapticsLocalityHandles })
        } else if (effect.left_trigger > 0.0 || effect.right_trigger > 0.0)
            && supports_locality(&locs, unsafe { GCHapticsLocalityTriggers })
        {
            Some(unsafe { GCHapticsLocalityTriggers })
        } else if supports_locality(&locs, unsafe { GCHapticsLocalityDefault }) {
            Some(unsafe { GCHapticsLocalityDefault })
        } else {
            None
        };

        if let Some(loc) = fallback_locality {
            if let Some(combined) = localize_combined(effect) {
                return dispatch_locality(&haptics, loc, combined, &mut tracked.localities);
            }
        }
        false
    }

    fn stop_rumble(&mut self, device_id: &str, _now_ms: u64) -> bool {
        let Some(tracked) = self.tracked.get_mut(device_id) else {
            return false;
        };
        stop_all_localities(&mut tracked.localities);
        true
    }

    fn set_led(&mut self, _device_id: &str, _color: LedColor, _now_ms: u64) -> bool {
        false
    }

    fn shutdown(&mut self) {
        for tracked in self.tracked.values_mut() {
            stop_all_localities(&mut tracked.localities);
        }
        self.tracked.clear();
    }
}

fn supports_haptics_engine(haptics: &GCDeviceHaptics) -> bool {
    unsafe { msg_send![haptics, respondsToSelector: sel!(createEngineWithLocality:)] }
}

fn supports_locality(locs: &NSSet<GCHapticsLocality>, target: &GCHapticsLocality) -> bool {
    let target_name = target.to_string();
    locs.iter().any(|item| item.to_string() == target_name)
}

fn localize_channel(
    profile: LocalityProfile,
    magnitude: f32,
    duration_ms: u32,
) -> Option<LocalizedEffect> {
    let mag = magnitude.clamp(0.0, 1.0);
    if mag < 0.01 {
        return None;
    }
    let (ceiling, sharpness, min_dur) = match profile {
        LocalityProfile::HandleLeft => (HANDLE_INTENSITY_CEILING, 0.25, HANDLE_MIN_DURATION_MS),
        LocalityProfile::HandleRight => (HANDLE_INTENSITY_CEILING, 0.72, HANDLE_MIN_DURATION_MS),
        LocalityProfile::TriggerLeft | LocalityProfile::TriggerRight => {
            (TRIGGER_INTENSITY_CEILING, 0.65, TRIGGER_MIN_DURATION_MS)
        }
    };
    let effective_ms = duration_ms
        .saturating_sub(LOCALITY_DURATION_TRIM_MS)
        .max(min_dur)
        .min(5_000);
    Some(LocalizedEffect {
        intensity: (mag * ceiling).clamp(0.02, ceiling),
        sharpness,
        duration_secs: f64::from(effective_ms) / 1000.0,
    })
}

fn localize_combined(effect: RumbleEffect) -> Option<LocalizedEffect> {
    let peak = effect
        .strong_magnitude
        .max(effect.weak_magnitude)
        .max(effect.left_trigger)
        .max(effect.right_trigger)
        .clamp(0.0, 1.0);
    if peak < 0.01 {
        return None;
    }
    let effective_ms = effect
        .duration_ms
        .saturating_sub(LOCALITY_DURATION_TRIM_MS)
        .max(HANDLE_MIN_DURATION_MS)
        .min(5_000);
    Some(LocalizedEffect {
        intensity: (peak * COMBINED_INTENSITY_CEILING).clamp(0.02, COMBINED_INTENSITY_CEILING),
        sharpness: 0.45,
        duration_secs: f64::from(effective_ms) / 1000.0,
    })
}

fn dispatch_locality(
    haptics: &GCDeviceHaptics,
    locality: &GCHapticsLocality,
    effect: LocalizedEffect,
    cache: &mut HashMap<String, LocalityPlayback>,
) -> bool {
    let key = locality.to_string();
    let entry = cache.entry(key).or_insert_with(|| LocalityPlayback {
        engine: None,
        player: None,
        last_effect: None,
        last_started_at: None,
    });

    if entry.engine.is_none() {
        let engine: Option<Retained<CHHapticEngine>> =
            unsafe { msg_send![haptics, createEngineWithLocality: locality] };
        let Some(engine) = engine else {
            return false;
        };
        if unsafe { engine.startAndReturnError() }.is_err() {
            return false;
        }
        entry.engine = Some(engine);
    }

    // 8ms 合并窗口：防止短时间高频抖动反复重建 CoreHaptics player。
    if let (Some(prev), Some(started_at)) = (entry.last_effect, entry.last_started_at) {
        if started_at.elapsed() < Duration::from_millis(LOCALITY_MERGE_WINDOW_MS)
            && (prev.intensity - effect.intensity).abs() < LOCALITY_REPLACE_EPSILON
        {
            return true;
        }
    }

    if let Some(player) = entry.player.take() {
        let _ = unsafe { player.stopAtTime_error(CHHapticTimeImmediate) };
    }

    let Some(engine) = entry.engine.as_ref() else {
        return false;
    };
    let Some(pattern) = build_continuous_pattern(effect) else {
        return false;
    };
    let Ok(player) = (unsafe { engine.createPlayerWithPattern_error(&pattern) }) else {
        // 引擎休眠或失效时尝试重建一次
        entry.engine = None;
        return false;
    };
    if unsafe { player.startAtTime_error(CHHapticTimeImmediate) }.is_err() {
        return false;
    }
    entry.player = Some(player);
    entry.last_effect = Some(effect);
    entry.last_started_at = Some(Instant::now());
    true
}

fn build_continuous_pattern(effect: LocalizedEffect) -> Option<Retained<CHHapticPattern>> {
    unsafe {
        let intensity_param = CHHapticEventParameter::initWithParameterID_value(
            CHHapticEventParameter::alloc(),
            CHHapticEventParameterIDHapticIntensity,
            effect.intensity,
        );
        let sharpness_param = CHHapticEventParameter::initWithParameterID_value(
            CHHapticEventParameter::alloc(),
            CHHapticEventParameterIDHapticSharpness,
            effect.sharpness,
        );
        let params = NSArray::from_retained_slice(&[intensity_param, sharpness_param]);
        let event = CHHapticEvent::initWithEventType_parameters_relativeTime_duration(
            CHHapticEvent::alloc(),
            CHHapticEventTypeHapticContinuous,
            &params,
            0.0,
            effect.duration_secs,
        );
        let events = NSArray::from_retained_slice(&[event]);
        let empty_params: Retained<NSArray<CHHapticEventParameter>> = NSArray::new();
        // `initWithEvents_parameters_error` 的第 2 参数类型在 objc2-core-haptics 0.3 中为 CHHapticDynamicParameter；
        // 使用空数组通过 msg_send 兼容构造或直接用类型安全的空 NSArray。
        let _ = empty_params;
        CHHapticPattern::initWithEvents_parameters_error(
            CHHapticPattern::alloc(),
            &events,
            &NSArray::new(),
        )
        .ok()
    }
}

fn stop_all_localities(cache: &mut HashMap<String, LocalityPlayback>) {
    for entry in cache.values_mut() {
        if let Some(player) = entry.player.take() {
            let _ = unsafe { player.stopAtTime_error(CHHapticTimeImmediate) };
        }
        entry.last_effect = None;
        entry.last_started_at = None;
    }
}
