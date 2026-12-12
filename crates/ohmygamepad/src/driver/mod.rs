//! 平台原生驱动抽象、设备分类（掌机内置/Steam Virtual）与跨驱动去重。

#[cfg(any(target_os = "macos", target_os = "windows"))]
pub mod hid_sony;
#[cfg(target_os = "macos")]
pub mod macos;
#[cfg(target_os = "windows")]
pub mod windows;

use crate::business::haptics::{AdaptiveTriggersState, LedColor};
use crate::types::{
    DeviceClassification, DeviceFamily, DeviceSample, InputDeviceInfo, RumbleEffect,
};
use std::collections::HashMap;

const KNOWN_HANDHELD_IDS: &[(u16, u16)] = &[
    (0x28DE, 0x1205), // Steam Deck
    (0x0B05, 0x1ABE), // ROG Ally
    (0x0B05, 0x1B4C), // ROG Xbox Ally X
    (0x17EF, 0x6182), // Legion Go
    (0x0DB0, 0x1901), // MSI Claw
];

const KNOWN_STEAM_VIRTUAL_IDS: &[(u16, u16)] = &[
    (0x28DE, 0x11FF), // Steam Virtual Gamepad
];

/// 按 VID/PID 与名称识别设备分类（掌机内置、Steam Virtual、通用虚拟手柄）。
pub fn classify_device(
    name: &str,
    vendor_id: Option<u16>,
    product_id: Option<u16>,
) -> DeviceClassification {
    let lower = name.to_ascii_lowercase();
    let vid_pid = vendor_id.zip(product_id);
    let is_handheld_builtin = vid_pid.is_some_and(|vp| KNOWN_HANDHELD_IDS.contains(&vp))
        || ["rog ally", "steam deck", "legion go", "msi claw"]
            .iter()
            .any(|p| lower.contains(p));
    let is_steam_virtual = vid_pid.is_some_and(|vp| KNOWN_STEAM_VIRTUAL_IDS.contains(&vp))
        || lower.contains("steam virtual")
        || lower.contains("steam controller virtual");
    let is_virtual_controller = is_steam_virtual
        || ["vjoy", "vigem", "virtual", "hidguardian"]
            .iter()
            .any(|p| lower.contains(p));
    DeviceClassification {
        is_handheld_builtin,
        is_steam_virtual,
        is_virtual_controller,
    }
}

/// 按 VID/PID 与名称推导设备家族（非 Sony 设备）。
pub fn infer_device_family(
    name: &str,
    vendor_id: Option<u16>,
    product_id: Option<u16>,
) -> DeviceFamily {
    if let (Some(vid), Some(pid)) = (vendor_id, product_id) {
        if let Some(sony) = crate::sony_hid::identify_sony_family(vid, pid) {
            return sony;
        }
        if vid == 0x045E {
            return match pid {
                0x028E | 0x028F | 0x02A1 | 0x0719 => DeviceFamily::Xbox360,
                0x02E3 | 0x0B00 | 0x0B05 | 0x0B22 => DeviceFamily::XboxElite,
                0x0B12 | 0x0B13 | 0x0B20 | 0x0B21 => DeviceFamily::XboxSeries,
                _ => DeviceFamily::XboxOne,
            };
        }
        if vid == 0x057E {
            return match pid {
                0x2009 => DeviceFamily::SwitchPro,
                0x2006 | 0x2007 | 0x200E => DeviceFamily::JoyCon,
                _ => DeviceFamily::Generic,
            };
        }
    }
    let lower = name.to_ascii_lowercase();
    if lower.contains("dualsense edge") {
        DeviceFamily::DualSenseEdge
    } else if lower.contains("dualsense") {
        DeviceFamily::DualSense
    } else if lower.contains("dualshock") {
        DeviceFamily::DualShock4
    } else if lower.contains("elite") {
        DeviceFamily::XboxElite
    } else if lower.contains("xbox 360") {
        DeviceFamily::Xbox360
    } else if lower.contains("xbox") {
        DeviceFamily::XboxSeries
    } else if lower.contains("pro controller") {
        DeviceFamily::SwitchPro
    } else if lower.contains("joy-con") {
        DeviceFamily::JoyCon
    } else {
        DeviceFamily::Generic
    }
}

/// 跨驱动去重：相同物理身份（Sony 家族 / VID:PID+player / 标准化名称）按 `DriverKind::priority()` 保留最优实例。
pub fn deduplicate_devices(
    devices: Vec<InputDeviceInfo>,
    samples: Vec<DeviceSample>,
) -> (Vec<InputDeviceInfo>, Vec<DeviceSample>) {
    let mut best_by_key: HashMap<String, InputDeviceInfo> = HashMap::new();
    let mut order: Vec<String> = Vec::new();

    for dev in devices {
        let dedup_key = if let (Some(v), Some(p)) = (dev.vendor_id, dev.product_id) {
            if dev.family.is_sony() {
                format!("sony:{v:04x}:{p:04x}:{}", dev.id)
            } else if let Some(slot) = dev.player_index {
                format!("vidpid:{v:04x}:{p:04x}:slot:{slot}")
            } else {
                format!("vidpid:{v:04x}:{p:04x}:{}", dev.id)
            }
        } else {
            format!("id:{}", dev.id)
        };

        // 防止 SonyHid 已经接管的 Sony 手柄在其它通用驱动里重复出现
        let replace = match best_by_key.get(&dedup_key) {
            None => true,
            Some(existing) => dev.driver.priority() < existing.driver.priority(),
        };
        if replace {
            if !best_by_key.contains_key(&dedup_key) {
                order.push(dedup_key.clone());
            }
            best_by_key.insert(dedup_key, dev);
        }
    }

    let kept_devices: Vec<InputDeviceInfo> = order
        .into_iter()
        .filter_map(|k| best_by_key.remove(&k))
        .collect();
    let kept_ids: std::collections::HashSet<&str> =
        kept_devices.iter().map(|d| d.id.as_str()).collect();
    let kept_samples: Vec<DeviceSample> = samples
        .into_iter()
        .filter(|s| kept_ids.contains(s.device_id.as_str()))
        .collect();

    (kept_devices, kept_samples)
}

/// 驱动层单次轮询返回。
#[derive(Clone, Debug, Default)]
pub struct DriverPollResult {
    pub devices: Vec<InputDeviceInfo>,
    pub samples: Vec<DeviceSample>,
    pub fse_active: bool,
}

/// 驱动层统一接口。
pub trait InputDriver {
    fn name(&self) -> &'static str;
    fn poll(&mut self, now_ms: u64) -> DriverPollResult;
    fn rescan(&mut self, now_ms: u64);
    fn apply_rumble(
        &mut self,
        device_id: &str,
        effect: RumbleEffect,
        adaptive_triggers: AdaptiveTriggersState,
        now_ms: u64,
    ) -> bool;
    fn stop_rumble(&mut self, device_id: &str, now_ms: u64) -> bool;
    fn set_led(&mut self, device_id: &str, color: LedColor, now_ms: u64) -> bool;
    fn shutdown(&mut self);
}
