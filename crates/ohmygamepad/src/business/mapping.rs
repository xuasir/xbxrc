//! 17+4 设备映射、组合键吸收、圆形死区重映射与偏好校验。

use crate::types::{
    AxisRange, ButtonBindingMode, ButtonKey, DeviceInputBinding, DeviceMapping, ExtraButtonBinding,
    GameControls, GamepadPreferences, LogicalPadState, LogicalStick, MappingTarget, RawPadState,
    StickAxisTarget, MAX_DEVICE_MAPPINGS, MAX_EXTRA_BINDINGS, MAX_LAYOUT_KEY_LENGTH, MAX_RAW_AXES,
    MAX_RAW_BUTTONS, STANDARD_BUTTON_COUNT,
};
use std::collections::{BTreeMap, HashMap, HashSet};

pub const TRIGGER_DEADZONE: f32 = 0.03;
pub const MAX_STICK_DEADZONE: f32 = 0.30;

/// 校验并规整 `DeviceMapping` 列表（对齐前端 `parseDeviceMappings`）。
pub fn sanitize_device_mappings(mappings: &[DeviceMapping]) -> Vec<DeviceMapping> {
    let mut layouts = HashSet::new();
    let mut out = Vec::new();
    for item in mappings.iter().take(MAX_DEVICE_MAPPINGS) {
        if item.layout.is_empty()
            || item.layout.len() > MAX_LAYOUT_KEY_LENGTH
            || !layouts.insert(item.layout.clone())
        {
            continue;
        }
        let mut seen_targets = HashSet::new();
        let mut seen_chords = HashSet::new();
        let mut bindings = Vec::new();
        for binding in item.bindings.iter().take(21) {
            match binding {
                DeviceInputBinding::Buttons {
                    target,
                    buttons,
                    mode,
                } => {
                    let target_key = MappingTarget::Button(*target);
                    if seen_targets.contains(&target_key) {
                        continue;
                    }
                    let max_len = match mode {
                        ButtonBindingMode::Any => MAX_RAW_BUTTONS,
                        ButtonBindingMode::All => 4,
                    };
                    if buttons.is_empty() || buttons.len() > max_len {
                        continue;
                    }
                    let mut uniq = HashSet::new();
                    if buttons
                        .iter()
                        .any(|&idx| idx >= MAX_RAW_BUTTONS || !uniq.insert(idx))
                    {
                        continue;
                    }
                    if *mode == ButtonBindingMode::All && buttons.len() > 1 {
                        let mut sorted = buttons.clone();
                        sorted.sort_unstable();
                        if !seen_chords.insert(sorted) {
                            continue;
                        }
                    }
                    seen_targets.insert(target_key);
                    bindings.push(DeviceInputBinding::Buttons {
                        target: *target,
                        buttons: buttons.clone(),
                        mode: *mode,
                    });
                }
                DeviceInputBinding::Axis {
                    target,
                    axis,
                    invert,
                    range,
                } => {
                    if *axis >= MAX_RAW_AXES || seen_targets.contains(target) {
                        continue;
                    }
                    let effective_range = match target {
                        MappingTarget::StickAxis(_) => AxisRange::Signed,
                        MappingTarget::Button(_) => match range {
                            AxisRange::Full => AxisRange::Full,
                            _ => AxisRange::Positive,
                        },
                    };
                    seen_targets.insert(*target);
                    bindings.push(DeviceInputBinding::Axis {
                        target: *target,
                        axis: *axis,
                        invert: *invert,
                        range: effective_range,
                    });
                }
            }
        }
        out.push(DeviceMapping {
            layout: item.layout.clone(),
            bindings,
        });
    }
    out
}

/// 校验并规整 `GameControls`（双射检查、扳机角色保护、死区裁剪、扩展键去重）。
pub fn sanitize_game_controls(input: &GameControls) -> GameControls {
    let mut out = GameControls::default();

    // 标准按钮保持双射；扳机只能互换或保持自身。
    let mapped_values: Vec<ButtonKey> = ButtonKey::ALL
        .iter()
        .map(|k| *input.buttons.get(k).unwrap_or(k))
        .collect();
    let unique_count = mapped_values.iter().copied().collect::<HashSet<_>>().len();
    let l2_mapped = *input.buttons.get(&ButtonKey::L2).unwrap_or(&ButtonKey::L2);
    let r2_mapped = *input.buttons.get(&ButtonKey::R2).unwrap_or(&ButtonKey::R2);
    if unique_count == STANDARD_BUTTON_COUNT && l2_mapped.is_trigger() && r2_mapped.is_trigger() {
        let mut valid_map = BTreeMap::new();
        for (idx, key) in ButtonKey::ALL.iter().enumerate() {
            valid_map.insert(*key, mapped_values[idx]);
        }
        out.buttons = valid_map;
    }

    if input.left_deadzone.is_finite() {
        out.left_deadzone = input.left_deadzone.clamp(0.0, MAX_STICK_DEADZONE);
    }
    if input.right_deadzone.is_finite() {
        out.right_deadzone = input.right_deadzone.clamp(0.0, MAX_STICK_DEADZONE);
    }
    out.invert_left_y = input.invert_left_y;
    out.invert_right_y = input.invert_right_y;

    let mut seen_extra = HashSet::new();
    for item in input.extra_buttons.iter().take(MAX_EXTRA_BINDINGS) {
        if item.layout.is_empty()
            || item.layout.len() > MAX_LAYOUT_KEY_LENGTH
            || item.button < STANDARD_BUTTON_COUNT
            || item.button >= MAX_RAW_BUTTONS
            || item.target.is_trigger()
        {
            continue;
        }
        if seen_extra.insert((item.layout.clone(), item.button)) {
            out.extra_buttons.push(item.clone());
        }
    }

    out.device_mappings = sanitize_device_mappings(&input.device_mappings);
    out
}

/// 校验并规整完整 `GamepadPreferences`。
pub fn sanitize_preferences(input: &GamepadPreferences) -> GamepadPreferences {
    let mut out = input.clone();
    out.game_controls = sanitize_game_controls(&input.game_controls);

    let sanitize_shortcut = |keys: &[ButtonKey], fallback: &[ButtonKey]| -> Vec<ButtonKey> {
        let uniq: HashSet<ButtonKey> = keys.iter().copied().collect();
        if keys.len() <= 4 && uniq.len() == keys.len() {
            keys.to_vec()
        } else {
            fallback.to_vec()
        }
    };
    out.stream_shortcuts.menu = sanitize_shortcut(
        &input.stream_shortcuts.menu,
        &[ButtonKey::Menu, ButtonKey::View],
    );
    out.stream_shortcuts.diagnostics = sanitize_shortcut(&input.stream_shortcuts.diagnostics, &[]);
    out
}

pub fn default_device_mapping(
    layout: &str,
    standard: bool,
    buttons: &BTreeMap<ButtonKey, ButtonKey>,
    extras: &[ExtraButtonBinding],
) -> DeviceMapping {
    let mut bindings = Vec::new();
    if standard {
        for target in ButtonKey::ALL {
            let mapped = *buttons.get(&target).unwrap_or(&target);
            let mut sources = vec![mapped.standard_slot_index()];
            for extra in extras {
                if extra.layout == layout
                    && extra.target == target
                    && !sources.contains(&extra.button)
                {
                    sources.push(extra.button);
                }
            }
            bindings.push(DeviceInputBinding::Buttons {
                target,
                buttons: sources,
                mode: ButtonBindingMode::Any,
            });
        }
    }
    for (axis, target) in StickAxisTarget::ALL.iter().enumerate() {
        bindings.push(DeviceInputBinding::Axis {
            target: MappingTarget::StickAxis(*target),
            axis,
            invert: false,
            range: AxisRange::Signed,
        });
    }
    DeviceMapping {
        layout: layout.to_string(),
        bindings,
    }
}

fn write_target(output: &mut LogicalPadState, target: MappingTarget, value: f32) {
    match target {
        MappingTarget::StickAxis(StickAxisTarget::LeftStickX) => output.left_stick.x = value,
        MappingTarget::StickAxis(StickAxisTarget::LeftStickY) => output.left_stick.y = value,
        MappingTarget::StickAxis(StickAxisTarget::RightStickX) => output.right_stick.x = value,
        MappingTarget::StickAxis(StickAxisTarget::RightStickY) => output.right_stick.y = value,
        MappingTarget::Button(key) => output.buttons.set(key, value),
    }
}

/// 将原始控件按设备映射投影为标准 Xbox 逻辑态；组合键成立时吸收组成单键输出。
pub fn apply_device_mapping(
    state: &LogicalPadState,
    raw: Option<&RawPadState>,
    mapping: &DeviceMapping,
    standard: bool,
) -> LogicalPadState {
    let mut output = LogicalPadState::neutral();
    let fallback_raw;
    let effective_raw = match raw {
        Some(r) => r,
        None if standard => {
            fallback_raw = RawPadState::from_standard_with_extras(state, &[]);
            &fallback_raw
        }
        None => return output,
    };

    let mut consumed = HashSet::new();
    let mut active_chord_targets = HashSet::new();
    for binding in &mapping.bindings {
        if let DeviceInputBinding::Buttons {
            target,
            buttons,
            mode: ButtonBindingMode::All,
        } = binding
        {
            if buttons.len() > 1
                && buttons
                    .iter()
                    .all(|&idx| effective_raw.buttons.get(idx).copied().unwrap_or(0.0) > 0.5)
            {
                active_chord_targets.insert(*target);
                for &idx in buttons {
                    consumed.insert(idx);
                }
            }
        }
    }

    for binding in &mapping.bindings {
        match binding {
            DeviceInputBinding::Buttons {
                target,
                buttons,
                mode,
            } => {
                let value = if *mode == ButtonBindingMode::All && buttons.len() > 1 {
                    if active_chord_targets.contains(target) {
                        1.0
                    } else {
                        0.0
                    }
                } else {
                    buttons
                        .iter()
                        .map(|&idx| {
                            if consumed.contains(&idx) {
                                0.0
                            } else {
                                effective_raw.buttons.get(idx).copied().unwrap_or(0.0)
                            }
                        })
                        .fold(0.0f32, f32::max)
                };
                write_target(&mut output, MappingTarget::Button(*target), value);
            }
            DeviceInputBinding::Axis {
                target,
                axis,
                invert,
                range,
            } => {
                let rest = match range {
                    AxisRange::Full => {
                        if *invert {
                            1.0
                        } else {
                            -1.0
                        }
                    }
                    _ => 0.0,
                };
                let raw_val = effective_raw
                    .axes
                    .get(*axis)
                    .copied()
                    .unwrap_or(rest)
                    .clamp(-1.0, 1.0)
                    * if *invert { -1.0 } else { 1.0 };
                let value = match range {
                    AxisRange::Signed => raw_val,
                    AxisRange::Full => (raw_val + 1.0) * 0.5,
                    AxisRange::Positive => raw_val.max(0.0),
                };
                write_target(&mut output, *target, value);
            }
        }
    }

    output.left_trigger = output.buttons.l2;
    output.right_trigger = output.buttons.r2;
    output
}

/// 收集设备映射中所有轴的静息点（供原始释放屏障使用）。
pub fn device_axis_rest(mapping: Option<&DeviceMapping>) -> HashMap<usize, f32> {
    let mut rests = HashMap::new();
    if let Some(m) = mapping {
        for binding in &m.bindings {
            if let DeviceInputBinding::Axis {
                axis,
                invert,
                range,
                ..
            } = binding
            {
                let rest = match range {
                    AxisRange::Full => {
                        if *invert {
                            1.0
                        } else {
                            -1.0
                        }
                    }
                    _ => 0.0,
                };
                rests.insert(*axis, rest);
            }
        }
    }
    rests
}

/// 圆形死区重映射：死区内归零，死区外线性平滑重映射至 `[0, 1]`。
pub fn apply_circular_deadzone(stick: LogicalStick, zone: f32) -> LogicalStick {
    let magnitude = stick.x.hypot(stick.y);
    if magnitude <= zone || magnitude == 0.0 {
        return LogicalStick::default();
    }
    let denom = (1.0 - zone).max(f32::EPSILON);
    let scale = ((magnitude - zone) / denom).min(1.0) / magnitude;
    LogicalStick {
        x: stick.x * scale,
        y: stick.y * scale,
    }
}

/// 将物理态经游戏改键、扩展键、设备映射、死区与独立 Y 轴反转投影为游戏输出态。
pub fn apply_game_controls(
    state: &LogicalPadState,
    config: &GameControls,
    raw: Option<&RawPadState>,
    layout_key: Option<&str>,
    standard: bool,
) -> LogicalPadState {
    let mut output = *state;
    for key in ButtonKey::ALL {
        let source_key = *config.buttons.get(&key).unwrap_or(&key);
        output.buttons.set(key, state.buttons.get(source_key));
    }

    if standard {
        if let (Some(raw_state), Some(layout)) = (raw, layout_key) {
            for binding in &config.extra_buttons {
                if binding.layout == layout {
                    let extra_val = raw_state
                        .buttons
                        .get(binding.button)
                        .copied()
                        .unwrap_or(0.0);
                    let merged = output.buttons.get(binding.target).max(extra_val);
                    output.buttons.set(binding.target, merged);
                }
            }
        }
    }

    let l2_src = *config.buttons.get(&ButtonKey::L2).unwrap_or(&ButtonKey::L2);
    let r2_src = *config.buttons.get(&ButtonKey::R2).unwrap_or(&ButtonKey::R2);
    output.left_trigger = if l2_src == ButtonKey::R2 {
        state.right_trigger
    } else {
        state.left_trigger
    };
    output.right_trigger = if r2_src == ButtonKey::L2 {
        state.left_trigger
    } else {
        state.right_trigger
    };
    if output.left_trigger <= TRIGGER_DEADZONE {
        output.left_trigger = 0.0;
    }
    if output.right_trigger <= TRIGGER_DEADZONE {
        output.right_trigger = 0.0;
    }
    output.buttons.l2 = output.left_trigger;
    output.buttons.r2 = output.right_trigger;

    let explicit_mapping = layout_key.and_then(|key| {
        config
            .device_mappings
            .iter()
            .find(|item| item.layout == key)
    });
    if let Some(mapping) = explicit_mapping {
        output = apply_device_mapping(&output, raw, mapping, standard);
    } else if !standard {
        let fallback =
            default_device_mapping(layout_key.unwrap_or(""), false, &config.buttons, &[]);
        output = apply_device_mapping(&output, raw, &fallback, false);
    }

    output.left_stick = apply_circular_deadzone(output.left_stick, config.left_deadzone);
    output.right_stick = apply_circular_deadzone(output.right_stick, config.right_deadzone);
    if config.invert_left_y {
        output.left_stick.y = -output.left_stick.y;
    }
    if config.invert_right_y {
        output.right_stick.y = -output.right_stick.y;
    }
    output
}
