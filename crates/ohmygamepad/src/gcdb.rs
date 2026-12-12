//! 轻量开源 SDL_GameControllerDB (`gamecontrollerdb.txt`) 解析与映射器。
//!
//! 复用仓库现成的社区映射库，用于为 Windows WGI `RawGameController` 等非标准第三方手柄
//! 提供开箱即用的标准 Xbox 投影，无需引入 SDL3 运行时。

use crate::types::{clamp_axis, clamp_button, ButtonKey, LogicalPadState, RawPadState};
use std::collections::HashMap;

/// 内嵌仓库既有社区覆盖映射表。
const EMBEDDED_GCDB: &str = include_str!("../../../src-tauri/resources/gamecontrollerdb.txt");

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum GcdbSource {
    Button(usize),
    Axis {
        index: usize,
        half: AxisHalf,
        invert: bool,
    },
    Hat {
        index: usize,
        mask: u8,
    },
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AxisHalf {
    Full,
    Positive,
    Negative,
}

#[derive(Clone, Debug)]
pub struct GcdbEntry {
    pub guid: String,
    pub vendor_id: Option<u16>,
    pub product_id: Option<u16>,
    pub name: String,
    pub buttons: HashMap<ButtonKey, GcdbSource>,
    pub left_x: Option<GcdbSource>,
    pub left_y: Option<GcdbSource>,
    pub right_x: Option<GcdbSource>,
    pub right_y: Option<GcdbSource>,
}

#[derive(Clone, Debug, Default)]
pub struct GcdbResolver {
    by_vid_pid: HashMap<(u16, u16), GcdbEntry>,
}

impl GcdbResolver {
    pub fn embedded() -> Self {
        let mut resolver = Self::default();
        resolver.load_str(EMBEDDED_GCDB, current_platform_name());
        resolver
    }

    pub fn load_str(&mut self, text: &str, platform: &str) {
        for raw_line in text.lines() {
            let line = raw_line.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            if let Some(entry) = parse_gcdb_line(line, platform) {
                if let (Some(vid), Some(pid)) = (entry.vendor_id, entry.product_id) {
                    self.by_vid_pid.insert((vid, pid), entry);
                }
            }
        }
    }

    pub fn find_by_vid_pid(&self, vendor_id: u16, product_id: u16) -> Option<&GcdbEntry> {
        self.by_vid_pid.get(&(vendor_id, product_id))
    }

    pub fn entry_count(&self) -> usize {
        self.by_vid_pid.len()
    }
}

impl GcdbEntry {
    /// 将原始按钮/轴/Hat（支持 4-bit SDL Hat 掩码：up=1, right=2, down=4, left=8）投影为标准态。
    pub fn apply(&self, raw: &RawPadState, hats: &[u8]) -> LogicalPadState {
        let mut out = LogicalPadState::neutral();
        for (&key, &src) in &self.buttons {
            let val = read_button_source(src, raw, hats);
            out.buttons.set(key, val);
        }
        out.left_trigger = out.buttons.l2;
        out.right_trigger = out.buttons.r2;
        if let Some(src) = self.left_x {
            out.left_stick.x = read_axis_source(src, raw);
        }
        if let Some(src) = self.left_y {
            out.left_stick.y = read_axis_source(src, raw);
        }
        if let Some(src) = self.right_x {
            out.right_stick.x = read_axis_source(src, raw);
        }
        if let Some(src) = self.right_y {
            out.right_stick.y = read_axis_source(src, raw);
        }
        out
    }
}

fn current_platform_name() -> &'static str {
    if cfg!(target_os = "macos") {
        "Mac OS X"
    } else if cfg!(target_os = "windows") {
        "Windows"
    } else {
        "Linux"
    }
}

fn parse_gcdb_line(line: &str, target_platform: &str) -> Option<GcdbEntry> {
    let mut parts = line.split(',');
    let guid = parts.next()?.trim().to_owned();
    let name = parts.next()?.trim().to_owned();
    if guid.len() != 32 {
        return None;
    }

    let (vendor_id, product_id) = parse_sdl_guid_vid_pid(&guid);
    let mut buttons = HashMap::new();
    let mut left_x = None;
    let mut left_y = None;
    let mut right_x = None;
    let mut right_y = None;
    let mut entry_platform: Option<&str> = None;

    for token in parts {
        let token = token.trim();
        if token.is_empty() {
            continue;
        }
        let Some((key, value)) = token.split_once(':') else {
            continue;
        };
        if key == "platform" {
            entry_platform = Some(value);
            continue;
        }
        let Some(src) = parse_source(value) else {
            continue;
        };
        match key {
            "a" => {
                buttons.insert(ButtonKey::South, src);
            }
            "b" => {
                buttons.insert(ButtonKey::East, src);
            }
            "x" => {
                buttons.insert(ButtonKey::West, src);
            }
            "y" => {
                buttons.insert(ButtonKey::North, src);
            }
            "leftshoulder" => {
                buttons.insert(ButtonKey::L1, src);
            }
            "rightshoulder" => {
                buttons.insert(ButtonKey::R1, src);
            }
            "lefttrigger" => {
                buttons.insert(ButtonKey::L2, src);
            }
            "righttrigger" => {
                buttons.insert(ButtonKey::R2, src);
            }
            "leftstick" => {
                buttons.insert(ButtonKey::L3, src);
            }
            "rightstick" => {
                buttons.insert(ButtonKey::R3, src);
            }
            "back" => {
                buttons.insert(ButtonKey::View, src);
            }
            "start" => {
                buttons.insert(ButtonKey::Menu, src);
            }
            "guide" => {
                buttons.insert(ButtonKey::Home, src);
            }
            "dpup" => {
                buttons.insert(ButtonKey::DpadUp, src);
            }
            "dpdown" => {
                buttons.insert(ButtonKey::DpadDown, src);
            }
            "dpleft" => {
                buttons.insert(ButtonKey::DpadLeft, src);
            }
            "dpright" => {
                buttons.insert(ButtonKey::DpadRight, src);
            }
            "leftx" => left_x = Some(src),
            "lefty" => left_y = Some(src),
            "rightx" => right_x = Some(src),
            "righty" => right_y = Some(src),
            _ => {}
        }
    }

    if let Some(p) = entry_platform {
        if !p.eq_ignore_ascii_case(target_platform) {
            return None;
        }
    }

    Some(GcdbEntry {
        guid,
        vendor_id,
        product_id,
        name,
        buttons,
        left_x,
        left_y,
        right_x,
        right_y,
    })
}

/// 解析 SDL 32-hex GUID 中小端编码的 VID (bytes 4..6) 与 PID (bytes 8..10)。
fn parse_sdl_guid_vid_pid(guid: &str) -> (Option<u16>, Option<u16>) {
    let bytes: Vec<u8> = (0..16)
        .filter_map(|i| u8::from_str_radix(&guid[i * 2..i * 2 + 2], 16).ok())
        .collect();
    if bytes.len() != 16 {
        return (None, None);
    }
    let vid = u16::from_le_bytes([bytes[4], bytes[5]]);
    let pid = u16::from_le_bytes([bytes[8], bytes[9]]);
    if vid == 0 || pid == 0 {
        (None, None)
    } else {
        (Some(vid), Some(pid))
    }
}

fn parse_source(raw: &str) -> Option<GcdbSource> {
    let mut s = raw.trim();
    let invert = s.ends_with('~');
    if invert {
        s = &s[..s.len() - 1];
    }
    let (half, rest) = if let Some(r) = s.strip_prefix('+') {
        (AxisHalf::Positive, r)
    } else if let Some(r) = s.strip_prefix('-') {
        (AxisHalf::Negative, r)
    } else {
        (AxisHalf::Full, s)
    };
    if let Some(num) = rest.strip_prefix('b') {
        return Some(GcdbSource::Button(num.parse().ok()?));
    }
    if let Some(num) = rest.strip_prefix('a') {
        return Some(GcdbSource::Axis {
            index: num.parse().ok()?,
            half,
            invert,
        });
    }
    if let Some(hat) = rest.strip_prefix('h') {
        let (idx, mask) = hat.split_once('.')?;
        return Some(GcdbSource::Hat {
            index: idx.parse().ok()?,
            mask: mask.parse().ok()?,
        });
    }
    None
}

fn read_button_source(src: GcdbSource, raw: &RawPadState, hats: &[u8]) -> f32 {
    match src {
        GcdbSource::Button(idx) => clamp_button(raw.buttons.get(idx).copied().unwrap_or(0.0)),
        GcdbSource::Axis {
            index,
            half,
            invert,
        } => {
            let mut v = clamp_axis(raw.axes.get(index).copied().unwrap_or(0.0));
            if invert {
                v = -v;
            }
            match half {
                AxisHalf::Full => clamp_button((v + 1.0) * 0.5),
                AxisHalf::Positive => clamp_button(v.max(0.0)),
                AxisHalf::Negative => clamp_button((-v).max(0.0)),
            }
        }
        GcdbSource::Hat { index, mask } => {
            if (hats.get(index).copied().unwrap_or(0) & mask) != 0 {
                1.0
            } else {
                0.0
            }
        }
    }
}

fn read_axis_source(src: GcdbSource, raw: &RawPadState) -> f32 {
    match src {
        GcdbSource::Axis { index, invert, .. } => {
            let v = clamp_axis(raw.axes.get(index).copied().unwrap_or(0.0));
            if invert {
                -v
            } else {
                v
            }
        }
        _ => 0.0,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_embedded_windows_overlay_and_projects_buttons_and_hat() {
        let mut resolver = GcdbResolver::default();
        resolver.load_str(EMBEDDED_GCDB, "Windows");
        // Backbone One: GUID 03000000 8a35 0000 0102 0000 ... => vid=0x358a, pid=0x0201
        let entry = resolver
            .find_by_vid_pid(0x358a, 0x0201)
            .expect("backbone one mapping should parse");
        assert_eq!(entry.name, "Backbone One");
        let mut buttons = vec![0.0; 20];
        buttons[4] = 1.0; // a:b4
        buttons[12] = 0.75; // lefttrigger:b12
        let raw = RawPadState {
            buttons,
            axes: vec![0.5, -0.25, 0.0, 0.8, -0.6],
        };
        let state = entry.apply(&raw, &[0x01 | 0x02]); // up + right
        assert_eq!(state.buttons.south, 1.0);
        assert_eq!(state.left_trigger, 0.75);
        assert_eq!(state.buttons.dpad_up, 1.0);
        assert_eq!(state.buttons.dpad_right, 1.0);
        assert_eq!(state.buttons.dpad_down, 0.0);
        assert_eq!(state.left_stick.x, 0.5);
        assert_eq!(state.right_stick.x, 0.8);
        assert_eq!(state.right_stick.y, -0.6);
    }
}
