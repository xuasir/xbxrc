use std::collections::BTreeSet;
use xbox_native_rtc::{encode_xbox_mkb_input_packet, XboxKeyboardInputFrame, XboxMouseInputFrame};

#[derive(Default)]
pub struct MkbInput {
    keys: BTreeSet<u8>,
    blocked_keys: BTreeSet<u8>,
    blocked_buttons: u8,
    keyboard: Vec<XboxKeyboardInputFrame>,
    mouse: XboxMouseInputFrame,
    mouse_dirty: bool,
}

impl MkbInput {
    pub fn observe_disabled_key(&mut self, key_code: u8, pressed: bool) {
        if pressed {
            self.blocked_keys.insert(key_code);
        } else {
            self.blocked_keys.remove(&key_code);
        }
    }
    pub fn observe_disabled_buttons(&mut self, buttons: u8) {
        self.blocked_buttons = buttons;
    }
    pub fn key(&mut self, key_code: u8, pressed: bool) {
        if pressed && self.blocked_keys.contains(&key_code) {
            return;
        }
        if !pressed {
            self.blocked_keys.remove(&key_code);
        }
        let changed = if pressed {
            self.keys.insert(key_code)
        } else {
            self.keys.remove(&key_code)
        };
        if !changed {
            return;
        }
        if self.keyboard.len() >= 254 {
            self.release();
            return;
        }
        self.keyboard
            .push(XboxKeyboardInputFrame { pressed, key_code });
    }

    pub fn mouse(&mut self, x: i32, y: i32, wheel: bool, buttons: u8) {
        if wheel {
            self.mouse.wheel_x = self.mouse.wheel_x.saturating_add(x);
            self.mouse.wheel_y = self.mouse.wheel_y.saturating_add(y);
        } else {
            self.mouse.x = self.mouse.x.saturating_add(x);
            self.mouse.y = self.mouse.y.saturating_add(y);
        }
        self.blocked_buttons &= buttons;
        self.mouse.buttons = buttons & !self.blocked_buttons;
        self.mouse.relative = true;
        self.mouse_dirty = true;
    }

    pub fn release(&mut self) {
        // 收到 UI/失焦时发送所有已观测按键的松键，防止远端持续持按。
        self.blocked_keys.extend(self.keys.iter());
        self.blocked_buttons |= self.mouse.buttons;
        let mut keys = self.keys.clone();
        keys.extend(self.keyboard.iter().map(|key| key.key_code));
        self.keyboard = keys
            .into_iter()
            .map(|key_code| XboxKeyboardInputFrame {
                pressed: false,
                key_code,
            })
            .collect();
        self.keys.clear();
        self.mouse_dirty |= self.mouse.buttons != 0;
        self.mouse = XboxMouseInputFrame {
            relative: true,
            ..Default::default()
        };
    }

    pub fn flush(&mut self, now_ms: f64, send: impl FnOnce(Vec<u8>) -> bool) {
        let mouse = if self.mouse_dirty {
            vec![self.mouse]
        } else {
            Vec::new()
        };
        let Some(packet) = encode_xbox_mkb_input_packet(0, now_ms, &mouse, &self.keyboard) else {
            return;
        };
        if send(packet) {
            self.keyboard.clear();
            self.mouse_dirty = false;
            self.mouse.x = 0;
            self.mouse.y = 0;
            self.mouse.wheel_x = 0;
            self.mouse.wheel_y = 0;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn backpressure_preserves_edges_and_ui_handoff_releases_remote_keys() {
        let mut input = MkbInput::default();
        input.key(65, true);
        input.key(65, true);
        input.flush(1.0, |_| false);
        input.key(65, false);
        input.flush(2.0, |packet| {
            assert_eq!(&packet[14..], &[2, 2, 1, 65, 2, 0, 65]);
            true
        });
        input.key(66, true);
        input.mouse(5, -2, false, 1);
        input.flush(3.0, |_| true);
        input.release();
        input.flush(4.0, |packet| {
            assert_eq!(packet[31], 0);
            assert_eq!(&packet[33..], &[1, 2, 0, 66]);
            true
        });
    }
}
