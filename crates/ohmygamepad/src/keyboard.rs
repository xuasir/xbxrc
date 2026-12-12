//! 聚焦原生键盘映射。参考 rust 分支的 OhMyGamepadKeyboardMapper，复用现有配置与释放屏障。
use crate::LogicalPadState;
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;

#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum KeyboardControl {
    LeftStickUp,
    LeftStickDown,
    LeftStickLeft,
    LeftStickRight,
    RightStickUp,
    RightStickDown,
    RightStickLeft,
    RightStickRight,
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

#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
pub struct KeyboardBinding {
    pub key: String,
    pub control: KeyboardControl,
}
#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
pub struct KeyboardChord {
    pub keys: Vec<String>,
    pub control: KeyboardControl,
}
#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
pub struct KeyboardMapping {
    pub bindings: Vec<KeyboardBinding>,
    #[serde(default)]
    pub chords: Vec<KeyboardChord>,
}

impl Default for KeyboardMapping {
    fn default() -> Self {
        serde_json::from_str(include_str!(
            "../../../src/shared/gamepad/keyboard-defaults.json"
        ))
        .expect("shared keyboard defaults")
    }
}

fn key_code(key: &str) -> Option<u8> {
    if key.len() == 4 && key.starts_with("key") {
        return key
            .as_bytes()
            .get(3)
            .copied()
            .filter(u8::is_ascii_uppercase);
    }
    if key.len() == 6 && key.starts_with("digit") {
        return key.as_bytes().get(5).copied().filter(u8::is_ascii_digit);
    }
    match key {
        "enter" => Some(13),
        "tab" => Some(9),
        "escape" => Some(27),
        "space" => Some(32),
        "arrowUp" => Some(38),
        "arrowDown" => Some(40),
        "arrowLeft" => Some(37),
        "arrowRight" => Some(39),
        _ => None,
    }
}

pub struct KeyboardMapper {
    mapping: KeyboardMapping,
    defaults: KeyboardMapping,
    pressed: BTreeSet<u8>,
    blocked: BTreeSet<u8>,
    modifiers: BTreeSet<u8>,
}

impl Default for KeyboardMapper {
    fn default() -> Self {
        Self {
            mapping: KeyboardMapping::default(),
            defaults: KeyboardMapping::default(),
            pressed: BTreeSet::new(),
            blocked: BTreeSet::new(),
            modifiers: BTreeSet::new(),
        }
    }
}

impl KeyboardMapper {
    pub fn replace_mapping(&mut self, mapping: KeyboardMapping) {
        if self.mapping != mapping {
            self.clear();
            self.mapping = mapping;
        }
    }
    pub fn clear(&mut self) {
        self.blocked.append(&mut self.pressed);
        self.modifiers.clear();
    }
    pub fn key(&mut self, key: u8, pressed: bool, enabled: bool) {
        if matches!(key, 17 | 18 | 91 | 92) {
            if pressed {
                self.modifiers.insert(key);
                self.blocked.append(&mut self.pressed);
            } else {
                self.modifiers.remove(&key);
            }
            return;
        }
        if !pressed {
            self.pressed.remove(&key);
            self.blocked.remove(&key);
            return;
        }
        if !enabled || !self.modifiers.is_empty() {
            self.blocked.insert(key);
            return;
        }
        if !self.blocked.contains(&key) {
            self.pressed.insert(key);
        }
    }
    pub fn is_mapped(&self, key: u8, ui: bool) -> bool {
        let mapping = if ui { &self.defaults } else { &self.mapping };
        mapping
            .bindings
            .iter()
            .any(|binding| key_code(&binding.key) == Some(key))
            || mapping.chords.iter().any(|binding| {
                binding
                    .keys
                    .iter()
                    .any(|candidate| key_code(candidate) == Some(key))
            })
    }
    pub fn states(&self) -> (LogicalPadState, LogicalPadState) {
        (self.state(&self.mapping), self.state(&self.defaults))
    }
    fn state(&self, mapping: &KeyboardMapping) -> LogicalPadState {
        let chords: Vec<_> = mapping
            .chords
            .iter()
            .filter(|binding| {
                binding.keys.len() >= 2
                    && binding.keys.len() <= 4
                    && binding
                        .keys
                        .iter()
                        .all(|key| key_code(key).is_some_and(|code| self.pressed.contains(&code)))
            })
            .collect();
        let consumed: BTreeSet<_> = chords
            .iter()
            .flat_map(|binding| binding.keys.iter().filter_map(|key| key_code(key)))
            .collect();
        let mut state = LogicalPadState::neutral();
        for binding in &mapping.bindings {
            if key_code(&binding.key)
                .is_some_and(|key| self.pressed.contains(&key) && !consumed.contains(&key))
            {
                apply(&mut state, &binding.control);
            }
        }
        for chord in chords {
            apply(&mut state, &chord.control);
        }
        state.left_stick.x = state.left_stick.x.clamp(-1.0, 1.0);
        state.left_stick.y = state.left_stick.y.clamp(-1.0, 1.0);
        state.right_stick.x = state.right_stick.x.clamp(-1.0, 1.0);
        state.right_stick.y = state.right_stick.y.clamp(-1.0, 1.0);
        state
    }
}

fn apply(state: &mut LogicalPadState, control: &KeyboardControl) {
    use KeyboardControl::*;
    match control {
        LeftStickUp => state.left_stick.y -= 1.0,
        LeftStickDown => state.left_stick.y += 1.0,
        LeftStickLeft => state.left_stick.x -= 1.0,
        LeftStickRight => state.left_stick.x += 1.0,
        RightStickUp => state.right_stick.y -= 1.0,
        RightStickDown => state.right_stick.y += 1.0,
        RightStickLeft => state.right_stick.x -= 1.0,
        RightStickRight => state.right_stick.x += 1.0,
        South => state.buttons.south = 1.0,
        East => state.buttons.east = 1.0,
        West => state.buttons.west = 1.0,
        North => state.buttons.north = 1.0,
        L1 => state.buttons.l1 = 1.0,
        R1 => state.buttons.r1 = 1.0,
        L2 => {
            state.buttons.l2 = 1.0;
            state.left_trigger = 1.0;
        }
        R2 => {
            state.buttons.r2 = 1.0;
            state.right_trigger = 1.0;
        }
        L3 => state.buttons.l3 = 1.0,
        R3 => state.buttons.r3 = 1.0,
        View => state.buttons.view = 1.0,
        Menu => state.buttons.menu = 1.0,
        Home => state.buttons.home = 1.0,
        DpadUp => state.buttons.dpad_up = 1.0,
        DpadDown => state.buttons.dpad_down = 1.0,
        DpadLeft => state.buttons.dpad_left = 1.0,
        DpadRight => state.buttons.dpad_right = 1.0,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn native_chords_fixed_ui_mapping_and_focus_release_match_existing_keyboard_contract() {
        let mut mapper = KeyboardMapper::default();
        mapper.key(87, true, true);
        assert_eq!(mapper.states().0.left_stick.y, -1.0);
        mapper.clear();
        mapper.key(87, true, true);
        assert_eq!(mapper.states().0, LogicalPadState::neutral());
        mapper.key(87, false, true);
        mapper.replace_mapping(KeyboardMapping {
            bindings: vec![KeyboardBinding {
                key: "keyJ".into(),
                control: KeyboardControl::West,
            }],
            chords: vec![KeyboardChord {
                keys: vec!["keyJ".into(), "keyK".into()],
                control: KeyboardControl::Home,
            }],
        });
        mapper.key(74, true, true);
        assert_eq!(mapper.states().0.buttons.west, 1.0);
        assert_eq!(mapper.states().1.buttons.south, 1.0);
        mapper.key(75, true, true);
        assert_eq!(mapper.states().0.buttons.home, 1.0);
        assert_eq!(mapper.states().0.buttons.west, 0.0);
        mapper.key(17, true, true);
        assert_eq!(mapper.states().0, LogicalPadState::neutral());
        mapper.key(17, false, true);
        mapper.key(74, false, true);
        mapper.key(75, false, true);
        mapper.key(74, true, false);
        mapper.key(74, true, true);
        assert_eq!(mapper.states().0, LogicalPadState::neutral());
        mapper.key(74, false, true);
        mapper.key(74, true, true);
        assert_eq!(mapper.states().0.buttons.west, 1.0);
    }
}
