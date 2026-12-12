//! 稳定前后端与内部 DTO：覆盖基础设备能力、双轨采样状态、映射偏好、触觉与诊断统计。

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub const STANDARD_BUTTON_COUNT: usize = 17;
pub const MAX_RAW_BUTTONS: usize = 128;
pub const MAX_RAW_AXES: usize = 64;
pub const MAX_EXTRA_BINDINGS: usize = 128;
pub const MAX_DEVICE_MAPPINGS: usize = 64;
pub const MAX_LAYOUT_KEY_LENGTH: usize = 2048;

/// 17 个标准 Xbox 逻辑按钮键名（与前端 `BUTTON_KEYS` 顺序与命名保持一致）。
#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ButtonKey {
    South,
    East,
    West,
    North,
    L1,
    R1,
    L2,
    R2,
    L3,
    R3,
    View,
    Menu,
    Home,
    DpadUp,
    DpadDown,
    DpadLeft,
    DpadRight,
}

impl ButtonKey {
    pub const ALL: [ButtonKey; STANDARD_BUTTON_COUNT] = [
        Self::South,
        Self::East,
        Self::West,
        Self::North,
        Self::L1,
        Self::R1,
        Self::L2,
        Self::R2,
        Self::L3,
        Self::R3,
        Self::View,
        Self::Menu,
        Self::Home,
        Self::DpadUp,
        Self::DpadDown,
        Self::DpadLeft,
        Self::DpadRight,
    ];

    /// 标准 W3C / Xbox 原始按钮槽位（0..16），与前端 `STANDARD_INPUT_BUTTONS` 一一对应。
    pub const STANDARD_SLOTS: [ButtonKey; STANDARD_BUTTON_COUNT] = [
        Self::South,
        Self::East,
        Self::West,
        Self::North,
        Self::L1,
        Self::R1,
        Self::L2,
        Self::R2,
        Self::View,
        Self::Menu,
        Self::L3,
        Self::R3,
        Self::DpadUp,
        Self::DpadDown,
        Self::DpadLeft,
        Self::DpadRight,
        Self::Home,
    ];

    pub fn standard_slot_index(self) -> usize {
        Self::STANDARD_SLOTS
            .iter()
            .position(|item| *item == self)
            .unwrap_or(0)
    }

    pub fn is_trigger(self) -> bool {
        matches!(self, Self::L2 | Self::R2)
    }
}

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum StickAxisTarget {
    LeftStickX,
    LeftStickY,
    RightStickX,
    RightStickY,
}

impl StickAxisTarget {
    pub const ALL: [StickAxisTarget; 4] = [
        Self::LeftStickX,
        Self::LeftStickY,
        Self::RightStickX,
        Self::RightStickY,
    ];

    pub fn is_left(self) -> bool {
        matches!(self, Self::LeftStickX | Self::LeftStickY)
    }
}

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum MappingTarget {
    Button(ButtonKey),
    StickAxis(StickAxisTarget),
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LogicalStick {
    pub x: f32,
    pub y: f32,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct LogicalButtonsState {
    pub south: f32,
    pub east: f32,
    pub west: f32,
    pub north: f32,
    pub l1: f32,
    pub r1: f32,
    pub l2: f32,
    pub r2: f32,
    pub l3: f32,
    pub r3: f32,
    pub view: f32,
    pub menu: f32,
    pub home: f32,
    pub dpad_up: f32,
    pub dpad_down: f32,
    pub dpad_left: f32,
    pub dpad_right: f32,
}

impl LogicalButtonsState {
    pub fn get(&self, key: ButtonKey) -> f32 {
        match key {
            ButtonKey::South => self.south,
            ButtonKey::East => self.east,
            ButtonKey::West => self.west,
            ButtonKey::North => self.north,
            ButtonKey::L1 => self.l1,
            ButtonKey::R1 => self.r1,
            ButtonKey::L2 => self.l2,
            ButtonKey::R2 => self.r2,
            ButtonKey::L3 => self.l3,
            ButtonKey::R3 => self.r3,
            ButtonKey::View => self.view,
            ButtonKey::Menu => self.menu,
            ButtonKey::Home => self.home,
            ButtonKey::DpadUp => self.dpad_up,
            ButtonKey::DpadDown => self.dpad_down,
            ButtonKey::DpadLeft => self.dpad_left,
            ButtonKey::DpadRight => self.dpad_right,
        }
    }

    pub fn set(&mut self, key: ButtonKey, value: f32) {
        let clamped = clamp_button(value);
        match key {
            ButtonKey::South => self.south = clamped,
            ButtonKey::East => self.east = clamped,
            ButtonKey::West => self.west = clamped,
            ButtonKey::North => self.north = clamped,
            ButtonKey::L1 => self.l1 = clamped,
            ButtonKey::R1 => self.r1 = clamped,
            ButtonKey::L2 => self.l2 = clamped,
            ButtonKey::R2 => self.r2 = clamped,
            ButtonKey::L3 => self.l3 = clamped,
            ButtonKey::R3 => self.r3 = clamped,
            ButtonKey::View => self.view = clamped,
            ButtonKey::Menu => self.menu = clamped,
            ButtonKey::Home => self.home = clamped,
            ButtonKey::DpadUp => self.dpad_up = clamped,
            ButtonKey::DpadDown => self.dpad_down = clamped,
            ButtonKey::DpadLeft => self.dpad_left = clamped,
            ButtonKey::DpadRight => self.dpad_right = clamped,
        }
    }

    /// 将数字按钮状态压缩为位掩码（用于边沿检测与 FIFO 比较）。
    pub fn digital_mask(&self) -> u32 {
        let mut mask = 0u32;
        for (idx, key) in ButtonKey::ALL.iter().enumerate() {
            if self.get(*key) > 0.5 {
                mask |= 1 << idx;
            }
        }
        mask
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct LogicalPadState {
    pub buttons: LogicalButtonsState,
    pub left_stick: LogicalStick,
    pub right_stick: LogicalStick,
    pub left_trigger: f32,
    pub right_trigger: f32,
}

impl LogicalPadState {
    pub fn neutral() -> Self {
        Self::default()
    }

    /// 合并两个逻辑态：数字按钮与扳机取最大值；第二来源活动摇杆优先。
    pub fn merge(primary: &Self, secondary: &Self) -> Self {
        let mut out = *primary;
        for key in ButtonKey::ALL {
            out.buttons.set(
                key,
                primary.buttons.get(key).max(secondary.buttons.get(key)),
            );
        }
        if secondary.left_stick.x != 0.0 || secondary.left_stick.y != 0.0 {
            out.left_stick = secondary.left_stick;
        }
        if secondary.right_stick.x != 0.0 || secondary.right_stick.y != 0.0 {
            out.right_stick = secondary.right_stick;
        }
        out.left_trigger = primary.left_trigger.max(secondary.left_trigger);
        out.right_trigger = primary.right_trigger.max(secondary.right_trigger);
        out
    }

    pub fn any_physical_activity(&self) -> bool {
        ButtonKey::ALL.iter().any(|k| self.buttons.get(*k) > 0.5)
            || self.left_stick.x.abs() > 0.5
            || self.left_stick.y.abs() > 0.5
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct RawPadState {
    pub buttons: Vec<f32>,
    pub axes: Vec<f32>,
}

impl RawPadState {
    pub fn sanitized(buttons: Vec<f32>, axes: Vec<f32>) -> Self {
        Self {
            buttons: buttons
                .into_iter()
                .take(MAX_RAW_BUTTONS)
                .map(clamp_button)
                .collect(),
            axes: axes
                .into_iter()
                .take(MAX_RAW_AXES)
                .map(clamp_axis)
                .collect(),
        }
    }

    /// 从标准态构造默认 17 按钮 + 4 轴原始视图，并附带扩展键槽位（17+）。
    pub fn from_standard_with_extras(state: &LogicalPadState, extras: &[f32]) -> Self {
        let mut buttons = Vec::with_capacity(STANDARD_BUTTON_COUNT + extras.len());
        for key in ButtonKey::STANDARD_SLOTS {
            buttons.push(clamp_button(state.buttons.get(key)));
        }
        for &val in extras {
            if buttons.len() >= MAX_RAW_BUTTONS {
                break;
            }
            buttons.push(clamp_button(val));
        }
        let axes = vec![
            clamp_axis(state.left_stick.x),
            clamp_axis(state.left_stick.y),
            clamp_axis(state.right_stick.x),
            clamp_axis(state.right_stick.y),
        ];
        Self { buttons, axes }
    }
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum DeviceFamily {
    Xbox360,
    XboxOne,
    XboxSeries,
    XboxElite,
    DualSense,
    DualSenseEdge,
    DualShock4,
    SwitchPro,
    JoyCon,
    #[default]
    Generic,
}

impl DeviceFamily {
    pub fn is_sony(self) -> bool {
        matches!(
            self,
            Self::DualSense | Self::DualSenseEdge | Self::DualShock4
        )
    }

    pub fn is_dualsense(self) -> bool {
        matches!(self, Self::DualSense | Self::DualSenseEdge)
    }
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ConnectionKind {
    Usb,
    Bluetooth,
    WirelessDongle,
    BuiltinHandheld,
    #[default]
    Unknown,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum PowerState {
    #[default]
    Unknown,
    Wired,
    OnBattery,
    Charging,
    Charged,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum DriverKind {
    SonyHid,
    MacosGc,
    WindowsWgi,
    WindowsXInput,
    #[default]
    GenericHid,
}

impl DriverKind {
    /// 跨驱动互斥优先级：数值越小优先级越高。
    pub fn priority(self) -> u8 {
        match self {
            Self::SonyHid => 0,
            Self::MacosGc | Self::WindowsWgi => 1,
            Self::WindowsXInput => 2,
            Self::GenericHid => 3,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExtraButtonDescriptor {
    pub index: usize,
    pub label: String,
}

#[derive(Clone, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct DeviceClassification {
    pub is_handheld_builtin: bool,
    pub is_steam_virtual: bool,
    pub is_virtual_controller: bool,
}

#[derive(Clone, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct DeviceCapabilities {
    pub standard: bool,
    pub rumble: bool,
    pub trigger_rumble: bool,
    pub adaptive_triggers: bool,
    pub battery: bool,
    pub led: bool,
    pub touchpad: bool,
    pub extra_buttons: Vec<ExtraButtonDescriptor>,
}

/// 统一设备信息 DTO（字段向后兼容前端 `InputDevice`）。
#[derive(Clone, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct InputDeviceInfo {
    pub id: String,
    pub name: String,
    pub standard: bool,
    pub rumble: bool,
    pub trigger_rumble: bool,
    pub adaptive_triggers: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub layout_key: Option<String>,
    pub driver: DriverKind,
    pub family: DeviceFamily,
    pub connection: ConnectionKind,
    pub power_state: PowerState,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub battery_percent: Option<u8>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub vendor_id: Option<u16>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub product_id: Option<u16>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub player_index: Option<u16>,
    pub classification: DeviceClassification,
    pub capabilities: DeviceCapabilities,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct DeviceSample {
    pub device_id: String,
    pub state: LogicalPadState,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub raw: Option<RawPadState>,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum BackgroundPolicy {
    FollowApp,
    #[default]
    KeepActive,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum InputOwner {
    #[default]
    Ui,
    Stream,
    Blocked,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum GameControlSource {
    #[default]
    Gamepad,
    Keyboard,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum VibrationStrength {
    #[default]
    Realistic,
    Enhanced,
    Full,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct VibrationChannels {
    pub left_grip: VibrationStrength,
    pub right_grip: VibrationStrength,
    pub left_trigger: VibrationStrength,
    pub right_trigger: VibrationStrength,
}

impl VibrationChannels {
    pub fn uniform(strength: VibrationStrength) -> Self {
        Self {
            left_grip: strength,
            right_grip: strength,
            left_trigger: strength,
            right_trigger: strength,
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExtraButtonBinding {
    pub layout: String,
    pub button: usize,
    pub target: ButtonKey,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ButtonBindingMode {
    #[default]
    All,
    Any,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum AxisRange {
    #[default]
    Positive,
    Signed,
    Full,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "kebab-case")]
pub enum DeviceInputBinding {
    Buttons {
        target: ButtonKey,
        buttons: Vec<usize>,
        #[serde(default)]
        mode: ButtonBindingMode,
    },
    Axis {
        target: MappingTarget,
        axis: usize,
        #[serde(default)]
        invert: bool,
        #[serde(default)]
        range: AxisRange,
    },
}

#[derive(Clone, Debug, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct DeviceMapping {
    pub layout: String,
    pub bindings: Vec<DeviceInputBinding>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct GameControls {
    pub buttons: BTreeMap<ButtonKey, ButtonKey>,
    pub left_deadzone: f32,
    pub right_deadzone: f32,
    pub invert_left_y: bool,
    pub invert_right_y: bool,
    pub extra_buttons: Vec<ExtraButtonBinding>,
    pub device_mappings: Vec<DeviceMapping>,
}

impl Default for GameControls {
    fn default() -> Self {
        Self {
            buttons: ButtonKey::ALL.into_iter().map(|k| (k, k)).collect(),
            left_deadzone: 0.1,
            right_deadzone: 0.1,
            invert_left_y: false,
            invert_right_y: false,
            extra_buttons: Vec::new(),
            device_mappings: Vec::new(),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct StreamShortcuts {
    pub menu: Vec<ButtonKey>,
    pub diagnostics: Vec<ButtonKey>,
}

impl Default for StreamShortcuts {
    fn default() -> Self {
        Self {
            menu: vec![ButtonKey::Menu, ButtonKey::View],
            diagnostics: Vec::new(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct GamepadPreferences {
    pub background_policy: BackgroundPolicy,
    pub control_source: GameControlSource,
    pub game_controls: GameControls,
    pub vibration: bool,
    pub vibration_strength: VibrationStrength,
    pub vibration_channels: VibrationChannels,
    pub stream_shortcuts: StreamShortcuts,
    pub ui_haptics: bool,
    /// 将 Xbox 扳机震动转译为 DualSense 自适应扳机振动（首版默认开启）。
    pub dualsense_trigger_rumble_emulation: bool,
    /// DualSense / DS4 连接与电量 LED 状态指示（首版默认开启）。
    pub gamepad_led_feedback: bool,
}

impl Default for GamepadPreferences {
    fn default() -> Self {
        Self {
            background_policy: BackgroundPolicy::KeepActive,
            control_source: GameControlSource::Gamepad,
            game_controls: GameControls::default(),
            vibration: true,
            vibration_strength: VibrationStrength::Realistic,
            vibration_channels: VibrationChannels::uniform(VibrationStrength::Realistic),
            stream_shortcuts: StreamShortcuts::default(),
            ui_haptics: false,
            dualsense_trigger_rumble_emulation: true,
            gamepad_led_feedback: true,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct RumbleEffect {
    pub start_delay_ms: u32,
    pub duration_ms: u32,
    pub strong_magnitude: f32,
    pub weak_magnitude: f32,
    pub left_trigger: f32,
    pub right_trigger: f32,
    pub repeat: u8,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum RumbleSource {
    Game,
    Ui,
    Test,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum RumbleResult {
    Applied,
    Unsupported,
    Failed,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ShortcutTarget {
    Menu,
    Diagnostics,
}

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum NavigationIntent {
    Up,
    Down,
    Left,
    Right,
    Action,
    Back,
    PagePrev,
    PageNext,
    TabPrev,
    TabNext,
    View,
    Menu,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ResetReason {
    OwnerChanged,
    DeviceChanged,
    ControlsChanged,
}

/// 面向串流发送线的紧凑游戏帧（供 Phase 1 IPC 与 Phase 2 原生 WebRTC 共用）。
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StreamGamepadFrame {
    pub state: LogicalPadState,
    pub sequence: u64,
    pub sampled_at_ms: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reset_reason: Option<ResetReason>,
}

/// 1 Hz 运行时采样健康摘要（对齐 Schema v3 诊断合同）。
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct SamplingObservation {
    pub source: String,
    pub sampled_at_ms: u64,
    pub poll_count: u64,
    pub published_count: u64,
    pub polling_hz: f32,
    pub published_hz: f32,
    pub gap_p95_ms: f32,
    pub gap_max_ms: f32,
    pub read_p95_ms: f32,
    pub fifo_depth_max: usize,
    pub fifo_expired_count: u64,
    pub resync_count: u64,
    pub rumble_dispatched: u64,
    pub rumble_fallback_count: u64,
    pub owner_transitions: u64,
    pub fse_active: bool,
}

/// 对齐前端 `InputSnapshot` 的统一业务快照投影。
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct NativeInputSnapshot {
    pub native_keyboard_available: bool,
    pub devices: Vec<InputDeviceInfo>,
    pub active_device_id: Option<String>,
    pub owner: InputOwner,
    pub stream_ready: bool,
    pub ui_capturing: bool,
    pub exclusive_capture: bool,
    pub keyboard_observing: bool,
    pub keyboard_state: LogicalPadState,
    pub is_background: Option<bool>,
    pub physical_state: LogicalPadState,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub physical_raw: Option<RawPadState>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub device_samples: Vec<DeviceSample>,
    pub ui_state: LogicalPadState,
    pub game_state: LogicalPadState,
    pub sequence: u64,
    pub observed_at_ms: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub sampling: Option<SamplingObservation>,
}

pub fn clamp_axis(value: f32) -> f32 {
    if value.is_finite() {
        value.clamp(-1.0, 1.0)
    } else {
        0.0
    }
}

pub fn clamp_button(value: f32) -> f32 {
    if value.is_finite() {
        value.clamp(0.0, 1.0)
    } else {
        0.0
    }
}
