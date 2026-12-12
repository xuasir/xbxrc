//! Windows 纯 Rust `WGI (Windows.Gaming.Input)` + 动态 `XInputGetStateEx` (Guide 键 + FSE 冷启动直连) + `GamingExperience.dll` FSE 探测驱动。
//! 跳过由 `SonyHidDriver` 独占的 PlayStation DualSense / Edge / DS4 设备，保留 Xbox 四路扳机震动与掌机内置控制器分类。

use crate::business::haptics::{AdaptiveTriggersState, LedColor};
use crate::driver::{classify_device, infer_device_family, DriverPollResult, InputDriver};
use crate::gcdb::GcdbResolver;
use crate::sony_hid::identify_sony_family;
use crate::types::{
    ConnectionKind, DeviceCapabilities, DeviceFamily, DeviceSample, DriverKind, InputDeviceInfo,
    LogicalPadState, PowerState, RawPadState, RumbleEffect,
};
use std::collections::HashMap;
use std::ffi::c_void;
use windows::core::{s, PCSTR};
use windows::Gaming::Input::{
    GameControllerSwitchPosition, Gamepad, GamepadButtons, GamepadReading, GamepadVibration,
    RawGameController,
};
use windows::System::Power::BatteryStatus;
use windows::Win32::Foundation::HMODULE;
use windows::Win32::System::Com::{CoInitializeEx, COINIT_MULTITHREADED};
use windows::Win32::System::LibraryLoader::{GetProcAddress, LoadLibraryA};

const XINPUT_MAX_USERS: u32 = 4;
const XINPUT_GAMEPAD_GUIDE: u16 = 0x0400;

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct XInputGamepadEx {
    w_buttons: u16,
    b_left_trigger: u8,
    b_right_trigger: u8,
    s_thumb_lx: i16,
    s_thumb_ly: i16,
    s_thumb_rx: i16,
    s_thumb_ry: i16,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct XInputStateEx {
    dw_packet_number: u32,
    gamepad: XInputGamepadEx,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct XInputVibrationRaw {
    w_left_motor_speed: u16,
    w_right_motor_speed: u16,
}

type FnXInputGetStateEx = unsafe extern "system" fn(u32, *mut XInputStateEx) -> u32;
type FnXInputSetState = unsafe extern "system" fn(u32, *mut XInputVibrationRaw) -> u32;
type FnIsFseActive = unsafe extern "system" fn() -> i32;

struct DynamicApis {
    _xinput_mod: Option<HMODULE>,
    xinput_get_state_ex: Option<FnXInputGetStateEx>,
    xinput_set_state: Option<FnXInputSetState>,
    _fse_mod: Option<HMODULE>,
    is_fse_active: Option<FnIsFseActive>,
}

impl DynamicApis {
    fn load() -> Self {
        let mut xinput_mod = None;
        let mut xinput_get_state_ex = None;
        let mut xinput_set_state = None;

        for dll in [
            s!("xinput1_4.dll"),
            s!("xinput1_3.dll"),
            s!("xinput9_1_0.dll"),
        ] {
            if let Ok(module) = unsafe { LoadLibraryA(dll) } {
                // 序数 100 为未公开的 XInputGetStateEx，可读取 Xbox Guide 键 (0x0400)
                let get_ex = unsafe { GetProcAddress(module, PCSTR(100usize as *const u8)) }
                    .or_else(|| unsafe { GetProcAddress(module, s!("XInputGetState")) });
                let set_st = unsafe { GetProcAddress(module, s!("XInputSetState")) };
                if get_ex.is_some() {
                    xinput_mod = Some(module);
                    xinput_get_state_ex = get_ex.map(|p| unsafe {
                        std::mem::transmute::<*const c_void, FnXInputGetStateEx>(p as *const c_void)
                    });
                    xinput_set_state = set_st.map(|p| unsafe {
                        std::mem::transmute::<*const c_void, FnXInputSetState>(p as *const c_void)
                    });
                    break;
                }
            }
        }

        let mut fse_mod = None;
        let mut is_fse_active = None;
        if let Ok(module) = unsafe { LoadLibraryA(s!("GamingExperience.dll")) } {
            if let Some(proc) =
                unsafe { GetProcAddress(module, s!("IsGamingFullScreenExperienceActive")) }
            {
                fse_mod = Some(module);
                is_fse_active = Some(unsafe {
                    std::mem::transmute::<*const c_void, FnIsFseActive>(proc as *const c_void)
                });
            }
        }

        Self {
            _xinput_mod: xinput_mod,
            xinput_get_state_ex,
            xinput_set_state,
            _fse_mod: fse_mod,
            is_fse_active,
        }
    }

    fn poll_xinput_user(&self, user: u32) -> Option<XInputStateEx> {
        let func = self.xinput_get_state_ex?;
        let mut state = XInputStateEx::default();
        let res = unsafe { func(user, &mut state) };
        if res == 0 {
            Some(state)
        } else {
            None
        }
    }

    fn set_xinput_vibration(&self, user: u32, left: f32, right: f32) -> bool {
        let Some(func) = self.xinput_set_state else {
            return false;
        };
        let mut vib = XInputVibrationRaw {
            w_left_motor_speed: (left.clamp(0.0, 1.0) * 65535.0).round() as u16,
            w_right_motor_speed: (right.clamp(0.0, 1.0) * 65535.0).round() as u16,
        };
        unsafe { func(user, &mut vib) == 0 }
    }

    fn detect_fse(&self) -> bool {
        self.is_fse_active
            .map(|f| unsafe { f() != 0 })
            .unwrap_or(false)
    }
}

enum WindowsDeviceHandle {
    Wgi {
        gamepad: Gamepad,
        xinput_slot: Option<u32>,
    },
    XInputDirect {
        user: u32,
    },
}

pub struct WindowsDriver {
    apis: DynamicApis,
    handles: HashMap<String, WindowsDeviceHandle>,
    gcdb: GcdbResolver,
    last_fse_active: bool,
}

impl WindowsDriver {
    pub fn new() -> Self {
        unsafe {
            let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        }
        Self {
            apis: DynamicApis::load(),
            handles: HashMap::new(),
            gcdb: GcdbResolver::embedded(),
            last_fse_active: false,
        }
    }

    fn parse_wgi_reading(reading: &GamepadReading, guide_pressed: bool) -> LogicalPadState {
        let b = reading.Buttons;
        let has = |flag: GamepadButtons| -> f32 {
            if (b & flag) == flag {
                1.0
            } else {
                0.0
            }
        };
        let mut state = LogicalPadState::neutral();
        state.buttons.south = has(GamepadButtons::A);
        state.buttons.east = has(GamepadButtons::B);
        state.buttons.west = has(GamepadButtons::X);
        state.buttons.north = has(GamepadButtons::Y);
        state.buttons.l1 = has(GamepadButtons::LeftShoulder);
        state.buttons.r1 = has(GamepadButtons::RightShoulder);
        state.buttons.l3 = has(GamepadButtons::LeftThumbstick);
        state.buttons.r3 = has(GamepadButtons::RightThumbstick);
        state.buttons.view = has(GamepadButtons::View);
        state.buttons.menu = has(GamepadButtons::Menu);
        state.buttons.home = if guide_pressed { 1.0 } else { 0.0 };
        state.buttons.dpad_up = has(GamepadButtons::DPadUp);
        state.buttons.dpad_down = has(GamepadButtons::DPadDown);
        state.buttons.dpad_left = has(GamepadButtons::DPadLeft);
        state.buttons.dpad_right = has(GamepadButtons::DPadRight);

        state.left_trigger = (reading.LeftTrigger as f32).clamp(0.0, 1.0);
        state.right_trigger = (reading.RightTrigger as f32).clamp(0.0, 1.0);
        state.buttons.l2 = state.left_trigger;
        state.buttons.r2 = state.right_trigger;

        // WGI 摇杆 Y 轴向上为正；统一转换为向下为正
        state.left_stick.x = (reading.LeftThumbstickX as f32).clamp(-1.0, 1.0);
        state.left_stick.y = -(reading.LeftThumbstickY as f32).clamp(-1.0, 1.0);
        state.right_stick.x = (reading.RightThumbstickX as f32).clamp(-1.0, 1.0);
        state.right_stick.y = -(reading.RightThumbstickY as f32).clamp(-1.0, 1.0);
        state
    }

    fn parse_xinput_state(st: &XInputGamepadEx) -> LogicalPadState {
        let mut state = LogicalPadState::neutral();
        let b = st.w_buttons;
        let has = |mask: u16| if (b & mask) != 0 { 1.0 } else { 0.0 };

        state.buttons.dpad_up = has(0x0001);
        state.buttons.dpad_down = has(0x0002);
        state.buttons.dpad_left = has(0x0004);
        state.buttons.dpad_right = has(0x0008);
        state.buttons.menu = has(0x0010);
        state.buttons.view = has(0x0020);
        state.buttons.l3 = has(0x0040);
        state.buttons.r3 = has(0x0080);
        state.buttons.l1 = has(0x0100);
        state.buttons.r1 = has(0x0200);
        state.buttons.home = has(XINPUT_GAMEPAD_GUIDE);
        state.buttons.south = has(0x1000);
        state.buttons.east = has(0x2000);
        state.buttons.west = has(0x4000);
        state.buttons.north = has(0x8000);

        state.left_trigger = f32::from(st.b_left_trigger) / 255.0;
        state.right_trigger = f32::from(st.b_right_trigger) / 255.0;
        state.buttons.l2 = state.left_trigger;
        state.buttons.r2 = state.right_trigger;

        let norm = |v: i16| -> f32 {
            if v >= 0 {
                f32::from(v) / 32767.0
            } else {
                f32::from(v) / 32768.0
            }
            .clamp(-1.0, 1.0)
        };
        state.left_stick.x = norm(st.s_thumb_lx);
        state.left_stick.y = -norm(st.s_thumb_ly);
        state.right_stick.x = norm(st.s_thumb_rx);
        state.right_stick.y = -norm(st.s_thumb_ry);
        state
    }

    fn read_wgi_battery(gamepad: &Gamepad) -> (PowerState, Option<u8>, bool) {
        let Ok(report) = gamepad.TryGetBatteryReport() else {
            return (PowerState::Unknown, None, false);
        };
        let status = match report.Status() {
            Ok(BatteryStatus::Charging) => PowerState::Charging,
            Ok(BatteryStatus::Discharging) => PowerState::OnBattery,
            Ok(BatteryStatus::Idle) => PowerState::Charged,
            _ => PowerState::Unknown,
        };
        let rem = report
            .RemainingCapacityInMilliwattHours()
            .ok()
            .and_then(|r| r.Value().ok());
        let full = report
            .FullChargeCapacityInMilliwattHours()
            .ok()
            .and_then(|r| r.Value().ok());
        let pct = match (rem, full) {
            (Some(r), Some(f)) if f > 0 => {
                Some(((r as f32 / f as f32) * 100.0).round().clamp(0.0, 100.0) as u8)
            }
            _ => None,
        };
        (status, pct, pct.is_some() || status != PowerState::Unknown)
    }

    fn map_switch_position(pos: GameControllerSwitchPosition) -> u8 {
        match pos {
            GameControllerSwitchPosition::Up => 1,
            GameControllerSwitchPosition::UpRight => 1 | 2,
            GameControllerSwitchPosition::Right => 2,
            GameControllerSwitchPosition::DownRight => 4 | 2,
            GameControllerSwitchPosition::Down => 4,
            GameControllerSwitchPosition::DownLeft => 4 | 8,
            GameControllerSwitchPosition::Left => 8,
            GameControllerSwitchPosition::UpLeft => 1 | 8,
            _ => 0,
        }
    }
}

impl Default for WindowsDriver {
    fn default() -> Self {
        Self::new()
    }
}

impl InputDriver for WindowsDriver {
    fn name(&self) -> &'static str {
        "windows-wgi-xinput"
    }

    fn rescan(&mut self, _now_ms: u64) {
        self.handles.clear();
    }

    fn poll(&mut self, _now_ms: u64) -> DriverPollResult {
        let fse_active = self.apis.detect_fse();
        if fse_active != self.last_fse_active {
            tracing::info!(
                "[ohmygamepad][windows] FSE active changed: {} -> {}",
                self.last_fse_active,
                fse_active
            );
            self.last_fse_active = fse_active;
        }

        // 先读取 XInput 4 个槽位，既用于为 WGI 补齐 Guide 键，也作为 FSE 冷启动下的 XInputDirect 保底
        let mut xinput_states: [Option<XInputStateEx>; 4] = [None; 4];
        for user in 0..XINPUT_MAX_USERS {
            xinput_states[user as usize] = self.apis.poll_xinput_user(user);
        }

        let mut devices = Vec::new();
        let mut samples = Vec::new();
        let mut next_handles = HashMap::new();
        let mut claimed_xinput = [false; 4];

        // 1. WGI Gamepad 主路径（完整 4 路扳机震动 + 电量 + RawGameController 身份）
        if let Ok(gamepads) = Gamepad::Gamepads() {
            let count = gamepads.Size().unwrap_or(0);
            for i in 0..count {
                let Ok(gamepad) = gamepads.GetAt(i) else {
                    continue;
                };
                let raw_ctrl = RawGameController::FromGameController(&gamepad).ok();
                let (vid, pid, display_name) = if let Some(rc) = raw_ctrl.as_ref() {
                    let v = rc.HardwareVendorId().ok();
                    let p = rc.HardwareProductId().ok();
                    let n = rc
                        .DisplayName()
                        .ok()
                        .map(|s| s.to_string())
                        .filter(|s| !s.is_empty())
                        .unwrap_or_else(|| format!("Xbox Controller #{}", i + 1));
                    (v, p, n)
                } else {
                    (None, None, format!("Xbox Controller #{}", i + 1))
                };

                // Sony DualSense / Edge / DS4 由共享 `SonyHidDriver` 独占
                if let (Some(v), Some(p)) = (vid, pid) {
                    if identify_sony_family(v, p).is_some() {
                        continue;
                    }
                }

                let Ok(reading) = gamepad.GetCurrentReading() else {
                    continue;
                };

                // 关联同索引 XInput 槽位以获取 Guide 键
                let xinput_slot = if (i as usize) < 4 && xinput_states[i as usize].is_some() {
                    claimed_xinput[i as usize] = true;
                    Some(i)
                } else {
                    None
                };
                let guide_pressed = xinput_slot
                    .and_then(|slot| xinput_states[slot as usize])
                    .is_some_and(|st| (st.gamepad.w_buttons & XINPUT_GAMEPAD_GUIDE) != 0);

                let state = Self::parse_wgi_reading(&reading, guide_pressed);
                let raw = RawPadState::from_standard_with_extras(&state, &[]);
                let (power_state, battery_percent, has_battery) = Self::read_wgi_battery(&gamepad);
                let classification = classify_device(&display_name, vid, pid);
                let family = infer_device_family(&display_name, vid, pid);
                let connection = if classification.is_handheld_builtin {
                    ConnectionKind::BuiltinHandheld
                } else if has_battery {
                    ConnectionKind::Bluetooth
                } else {
                    ConnectionKind::Usb
                };
                let id = match (vid, pid) {
                    (Some(v), Some(p)) => format!("wgi:{v:04x}:{p:04x}:{i}"),
                    _ => format!("wgi:pad:{i}"),
                };
                let layout_key = match (vid, pid) {
                    (Some(v), Some(p)) => format!("wgi:{v:04x}:{p:04x}"),
                    _ => format!("wgi:{}", display_name.to_ascii_lowercase()),
                };

                devices.push(InputDeviceInfo {
                    id: id.clone(),
                    name: display_name,
                    standard: true,
                    rumble: true,
                    trigger_rumble: true,
                    adaptive_triggers: false,
                    layout_key: Some(layout_key),
                    driver: DriverKind::WindowsWgi,
                    family,
                    connection,
                    power_state,
                    battery_percent,
                    vendor_id: vid,
                    product_id: pid,
                    player_index: Some(i as u16),
                    classification,
                    capabilities: DeviceCapabilities {
                        standard: true,
                        rumble: true,
                        trigger_rumble: true,
                        adaptive_triggers: false,
                        battery: has_battery,
                        led: false,
                        touchpad: false,
                        extra_buttons: Vec::new(),
                    },
                });
                samples.push(DeviceSample {
                    device_id: id.clone(),
                    state,
                    raw: Some(raw),
                });
                next_handles.insert(
                    id,
                    WindowsDeviceHandle::Wgi {
                        gamepad,
                        xinput_slot,
                    },
                );
            }
        }

        // 2. 非标准 RawGameController 补充（通过内置 GCDB 尝试投影标准布局）
        if let Ok(raw_list) = RawGameController::RawGameControllers() {
            let count = raw_list.Size().unwrap_or(0);
            for i in 0..count {
                let Ok(rc) = raw_list.GetAt(i) else {
                    continue;
                };
                // 已是标准 Gamepad 的跳过
                if Gamepad::FromGameController(&rc).is_ok() {
                    continue;
                }
                let vid = rc.HardwareVendorId().ok();
                let pid = rc.HardwareProductId().ok();
                if let (Some(v), Some(p)) = (vid, pid) {
                    if identify_sony_family(v, p).is_some() {
                        continue;
                    }
                }
                let name = rc
                    .DisplayName()
                    .ok()
                    .map(|s| s.to_string())
                    .filter(|s| !s.is_empty())
                    .unwrap_or_else(|| format!("HID Controller #{}", i + 1));

                let btn_count = rc.ButtonCount().unwrap_or(0).clamp(0, 128) as usize;
                let sw_count = rc.SwitchCount().unwrap_or(0).clamp(0, 8) as usize;
                let axis_count = rc.AxisCount().unwrap_or(0).clamp(0, 64) as usize;
                let mut btns = vec![false; btn_count];
                let mut switches = vec![GameControllerSwitchPosition::Center; sw_count];
                let mut axes_f64 = vec![0.0f64; axis_count];
                if rc
                    .GetCurrentReading(&mut btns, &mut switches, &mut axes_f64)
                    .is_err()
                {
                    continue;
                }
                let raw_buttons: Vec<f32> =
                    btns.iter().map(|&b| if b { 1.0 } else { 0.0 }).collect();
                let raw_axes: Vec<f32> = axes_f64
                    .iter()
                    .map(|&v| ((v as f32) * 2.0 - 1.0).clamp(-1.0, 1.0))
                    .collect();
                let hats: Vec<u8> = switches
                    .iter()
                    .map(|&s| Self::map_switch_position(s))
                    .collect();
                let sanitized_raw = RawPadState::sanitized(raw_buttons, raw_axes);
                let gcdb_entry = vid
                    .zip(pid)
                    .and_then(|(v, p)| self.gcdb.find_by_vid_pid(v, p));
                let (standard, state) = if let Some(entry) = gcdb_entry {
                    (true, entry.apply(&sanitized_raw, &hats))
                } else {
                    (false, LogicalPadState::neutral())
                };

                let id = match (vid, pid) {
                    (Some(v), Some(p)) => format!("wgi-raw:{v:04x}:{p:04x}:{i}"),
                    _ => format!("wgi-raw:{i}"),
                };
                let layout_key = match (vid, pid) {
                    (Some(v), Some(p)) => format!("wgi-raw:{v:04x}:{p:04x}"),
                    _ => format!("wgi-raw:{}", name.to_ascii_lowercase()),
                };
                let classification = classify_device(&name, vid, pid);
                let family = infer_device_family(&name, vid, pid);

                devices.push(InputDeviceInfo {
                    id: id.clone(),
                    name,
                    standard,
                    rumble: false,
                    trigger_rumble: false,
                    adaptive_triggers: false,
                    layout_key: Some(layout_key),
                    driver: DriverKind::GenericHid,
                    family,
                    connection: ConnectionKind::Usb,
                    power_state: PowerState::Unknown,
                    battery_percent: None,
                    vendor_id: vid,
                    product_id: pid,
                    player_index: None,
                    classification,
                    capabilities: DeviceCapabilities {
                        standard,
                        ..Default::default()
                    },
                });
                samples.push(DeviceSample {
                    device_id: id,
                    state,
                    raw: Some(sanitized_raw),
                });
            }
        }

        // 3. XInputDirect 保底：覆盖掌机 FSE 冷启动时 WGI 尚未枚举到但 XInput 已在线的场景
        for user in 0..XINPUT_MAX_USERS {
            if claimed_xinput[user as usize] {
                continue;
            }
            let Some(st) = xinput_states[user as usize] else {
                continue;
            };
            let state = Self::parse_xinput_state(&st.gamepad);
            let raw = RawPadState::from_standard_with_extras(&state, &[]);
            let id = format!("xinput:user:{user}");
            let name = format!("XInput Controller #{}", user + 1);
            let classification = classify_device(&name, None, None);

            devices.push(InputDeviceInfo {
                id: id.clone(),
                name,
                standard: true,
                rumble: true,
                trigger_rumble: false,
                adaptive_triggers: false,
                layout_key: Some("xinput:standard".to_string()),
                driver: DriverKind::WindowsXInput,
                family: DeviceFamily::Xbox360,
                connection: if fse_active {
                    ConnectionKind::BuiltinHandheld
                } else {
                    ConnectionKind::Unknown
                },
                power_state: PowerState::Unknown,
                battery_percent: None,
                vendor_id: None,
                product_id: None,
                player_index: Some(user as u16),
                classification,
                capabilities: DeviceCapabilities {
                    standard: true,
                    rumble: true,
                    ..Default::default()
                },
            });
            samples.push(DeviceSample {
                device_id: id.clone(),
                state,
                raw: Some(raw),
            });
            next_handles.insert(id, WindowsDeviceHandle::XInputDirect { user });
        }

        self.handles = next_handles;
        DriverPollResult {
            devices,
            samples,
            fse_active,
        }
    }

    fn apply_rumble(
        &mut self,
        device_id: &str,
        effect: RumbleEffect,
        _adaptive_triggers: AdaptiveTriggersState,
        _now_ms: u64,
    ) -> bool {
        let Some(handle) = self.handles.get(device_id) else {
            return false;
        };
        match handle {
            WindowsDeviceHandle::Wgi {
                gamepad,
                xinput_slot,
            } => {
                let vib = GamepadVibration {
                    LeftMotor: f64::from(effect.strong_magnitude.clamp(0.0, 1.0)),
                    RightMotor: f64::from(effect.weak_magnitude.clamp(0.0, 1.0)),
                    LeftTrigger: f64::from(effect.left_trigger.clamp(0.0, 1.0)),
                    RightTrigger: f64::from(effect.right_trigger.clamp(0.0, 1.0)),
                };
                if gamepad.SetVibration(vib).is_ok() {
                    return true;
                }
                if let Some(slot) = *xinput_slot {
                    return self.apis.set_xinput_vibration(
                        slot,
                        effect.strong_magnitude,
                        effect.weak_magnitude,
                    );
                }
                false
            }
            WindowsDeviceHandle::XInputDirect { user } => self.apis.set_xinput_vibration(
                *user,
                effect.strong_magnitude,
                effect.weak_magnitude,
            ),
        }
    }

    fn stop_rumble(&mut self, device_id: &str, _now_ms: u64) -> bool {
        let Some(handle) = self.handles.get(device_id) else {
            return false;
        };
        match handle {
            WindowsDeviceHandle::Wgi {
                gamepad,
                xinput_slot,
            } => {
                let ok = gamepad.SetVibration(GamepadVibration::default()).is_ok();
                if let Some(slot) = *xinput_slot {
                    let _ = self.apis.set_xinput_vibration(slot, 0.0, 0.0);
                }
                ok
            }
            WindowsDeviceHandle::XInputDirect { user } => {
                self.apis.set_xinput_vibration(*user, 0.0, 0.0)
            }
        }
    }

    fn set_led(&mut self, _device_id: &str, _color: LedColor, _now_ms: u64) -> bool {
        false
    }

    fn shutdown(&mut self) {
        for handle in self.handles.values() {
            match handle {
                WindowsDeviceHandle::Wgi {
                    gamepad,
                    xinput_slot,
                } => {
                    let _ = gamepad.SetVibration(GamepadVibration::default());
                    if let Some(slot) = *xinput_slot {
                        let _ = self.apis.set_xinput_vibration(slot, 0.0, 0.0);
                    }
                }
                WindowsDeviceHandle::XInputDirect { user } => {
                    let _ = self.apis.set_xinput_vibration(*user, 0.0, 0.0);
                }
            }
        }
        self.handles.clear();
    }
}
