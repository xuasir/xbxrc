//! 跨平台（macOS / Windows）共享 PlayStation Sony HID 驱动（基于 `hidapi 2.6`）。

use crate::business::haptics::{AdaptiveTriggersState, LedColor};
use crate::driver::{classify_device, DriverPollResult, InputDriver};
use crate::sony_hid::{
    identify_sony_family, sony_display_name, sony_extra_button_descriptors,
    windows_hid_write_completed, SonyHidProtocol, SonyOutputState, SonyTransport,
    SONY_BT_MIN_OUTPUT_INTERVAL_MS,
};
use crate::types::{
    ConnectionKind, DeviceCapabilities, DeviceFamily, DeviceSample, DriverKind, InputDeviceInfo,
    LogicalPadState, RawPadState, RumbleEffect,
};
use hidapi::{BusType, HidApi, HidDevice};
use std::collections::{HashMap, HashSet};

const RESCAN_INTERVAL_MS: u64 = 1000;

struct OpenSonyDevice {
    id: String,
    path: String,
    hid: HidDevice,
    protocol: SonyHidProtocol,
    info: InputDeviceInfo,
    last_state: LogicalPadState,
    last_raw: Option<RawPadState>,
    desired_output: SonyOutputState,
    pending_output: bool,
    last_output_ms: u64,
    failed_reads: u32,
}

pub struct SonyHidDriver {
    api: Option<HidApi>,
    devices: HashMap<String, OpenSonyDevice>,
    last_scan_ms: u64,
}

impl SonyHidDriver {
    pub fn new() -> Self {
        let api = match HidApi::new() {
            Ok(api) => Some(api),
            Err(err) => {
                tracing::warn!("[ohmygamepad][sony-hid] HidApi init failed: {err}");
                None
            }
        };
        Self {
            api,
            devices: HashMap::new(),
            last_scan_ms: 0,
        }
    }

    fn enumerate_now(&mut self, now_ms: u64) {
        self.last_scan_ms = now_ms;
        let Some(api) = self.api.as_mut() else {
            return;
        };
        if let Err(err) = api.refresh_devices() {
            tracing::warn!("[ohmygamepad][sony-hid] refresh_devices failed: {err}");
            return;
        }

        let mut alive_paths = HashSet::new();
        let candidates: Vec<(String, u16, u16, DeviceFamily, SonyTransport, String)> = api
            .device_list()
            .filter_map(|dev| {
                let vid = dev.vendor_id();
                let pid = dev.product_id();
                let family = identify_sony_family(vid, pid)?;
                // 仅打开 Gamepad Usage Page (0x01 / Usage 0x05) 或无 usage 元数据的接口，避免抢占音频 HID 接口
                let usage_page = dev.usage_page();
                let usage = dev.usage();
                if usage_page != 0 && !(usage_page == 0x01 && (usage == 0x05 || usage == 0x04)) {
                    return None;
                }
                let path = dev.path().to_string_lossy().into_owned();
                let transport = match dev.bus_type() {
                    BusType::Bluetooth => SonyTransport::Bluetooth,
                    _ => SonyTransport::Usb,
                };
                let serial = dev
                    .serial_number()
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty())
                    .unwrap_or_else(|| path.clone());
                Some((path, vid, pid, family, transport, serial))
            })
            .collect();

        for (path, vid, pid, family, transport, serial) in candidates {
            alive_paths.insert(path.clone());
            if self.devices.values().any(|d| d.path == path) {
                continue;
            }
            let Ok(c_path) = std::ffi::CString::new(path.as_str()) else {
                continue;
            };
            let Ok(hid) = api.open_path(&c_path) else {
                continue;
            };
            let _ = hid.set_blocking_mode(false);

            let mut protocol = SonyHidProtocol::new(family, pid, transport);
            // 读取校准报告以唤醒 DualSense / DS4 蓝牙完整 78B 报告模式
            let mut wake_buf = [0u8; 64];
            wake_buf[0] = protocol.wakeup_feature_report_id();
            let _ = hid.get_feature_report(&mut wake_buf);

            if family.is_dualsense() {
                let mut fw_buf = [0u8; 64];
                fw_buf[0] = 0x20;
                if let Ok(n) = hid.get_feature_report(&mut fw_buf) {
                    protocol.ingest_firmware_report(&fw_buf[..n]);
                }
            }

            let name = sony_display_name(family).to_string();
            let id = format!("sony:{pid:04x}:{serial}");
            let layout_key = format!("sony:{vid:04x}:{pid:04x}");
            let extras = sony_extra_button_descriptors(family);
            let classification = classify_device(&name, Some(vid), Some(pid));

            let info = InputDeviceInfo {
                id: id.clone(),
                name,
                standard: true,
                rumble: true,
                trigger_rumble: family.is_dualsense(),
                adaptive_triggers: family.is_dualsense(),
                layout_key: Some(layout_key),
                driver: DriverKind::SonyHid,
                family,
                connection: ConnectionKind::from(transport),
                power_state: protocol.power_state,
                battery_percent: protocol.battery_percent,
                vendor_id: Some(vid),
                product_id: Some(pid),
                player_index: None,
                classification,
                capabilities: DeviceCapabilities {
                    standard: true,
                    rumble: true,
                    trigger_rumble: family.is_dualsense(),
                    adaptive_triggers: family.is_dualsense(),
                    battery: true,
                    led: true,
                    touchpad: true,
                    extra_buttons: extras,
                },
            };

            self.devices.insert(
                id.clone(),
                OpenSonyDevice {
                    id,
                    path,
                    hid,
                    protocol,
                    info,
                    last_state: LogicalPadState::neutral(),
                    last_raw: None,
                    desired_output: SonyOutputState::default(),
                    pending_output: false,
                    last_output_ms: 0,
                    failed_reads: 0,
                },
            );
        }

        self.devices
            .retain(|_, dev| alive_paths.contains(&dev.path));
    }

    fn flush_output(dev: &mut OpenSonyDevice, now_ms: u64, force: bool) -> bool {
        let needs_refresh = dev.protocol.needs_led_refresh();
        if !dev.pending_output && !needs_refresh {
            return true;
        }
        if !force
            && dev.protocol.transport == SonyTransport::Bluetooth
            && now_ms.saturating_sub(dev.last_output_ms) < SONY_BT_MIN_OUTPUT_INTERVAL_MS
        {
            return true;
        }
        let reports = dev.protocol.build_output_reports(&dev.desired_output);
        for rep in &reports {
            match dev.hid.write(rep) {
                Ok(written) => {
                    #[cfg(target_os = "windows")]
                    if !windows_hid_write_completed(written, rep.len()) {
                        return false;
                    }
                    #[cfg(not(target_os = "windows"))]
                    let _ = (written, windows_hid_write_completed);
                }
                Err(_) => return false,
            }
        }
        dev.protocol.mark_output_completed();
        dev.pending_output = false;
        dev.last_output_ms = now_ms;
        true
    }
}

impl Default for SonyHidDriver {
    fn default() -> Self {
        Self::new()
    }
}

impl InputDriver for SonyHidDriver {
    fn name(&self) -> &'static str {
        "sony-hid"
    }

    fn rescan(&mut self, now_ms: u64) {
        self.enumerate_now(now_ms);
    }

    fn poll(&mut self, now_ms: u64) -> DriverPollResult {
        if self.last_scan_ms == 0 || now_ms.saturating_sub(self.last_scan_ms) >= RESCAN_INTERVAL_MS
        {
            self.enumerate_now(now_ms);
        }

        let mut disconnected = Vec::new();
        let mut buf = [0u8; 128];

        for (id, dev) in self.devices.iter_mut() {
            // 非阻塞排空本周期队列，取最新物理态（不堆积延迟）
            let mut read_any = false;
            for _ in 0..16 {
                match dev.hid.read(&mut buf) {
                    Ok(0) => break,
                    Ok(n) => {
                        read_any = true;
                        dev.failed_reads = 0;
                        if let Some(parsed) = dev.protocol.parse_input(&buf[..n]) {
                            dev.last_state = parsed.state;
                            dev.last_raw = Some(parsed.raw);
                            dev.info.connection = ConnectionKind::from(dev.protocol.transport);
                            dev.info.battery_percent = parsed.battery_percent;
                            dev.info.power_state = parsed.power_state;
                        }
                    }
                    Err(_) => {
                        dev.failed_reads = dev.failed_reads.saturating_add(1);
                        if dev.failed_reads >= 3 {
                            disconnected.push(id.clone());
                        }
                        break;
                    }
                }
            }
            let _ = read_any;
            if !Self::flush_output(dev, now_ms, false) {
                disconnected.push(id.clone());
            }
        }

        for id in disconnected {
            self.devices.remove(&id);
        }

        let mut devices = Vec::with_capacity(self.devices.len());
        let mut samples = Vec::with_capacity(self.devices.len());
        for dev in self.devices.values() {
            devices.push(dev.info.clone());
            samples.push(DeviceSample {
                device_id: dev.id.clone(),
                state: dev.last_state,
                raw: dev.last_raw.clone(),
            });
        }
        devices.sort_by(|a, b| a.id.cmp(&b.id));
        samples.sort_by(|a, b| a.device_id.cmp(&b.device_id));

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
        adaptive_triggers: AdaptiveTriggersState,
        now_ms: u64,
    ) -> bool {
        let Some(dev) = self.devices.get_mut(device_id) else {
            return false;
        };
        dev.desired_output =
            SonyOutputState::from_rumble(effect, adaptive_triggers, dev.desired_output.led);
        dev.pending_output = true;
        Self::flush_output(dev, now_ms, false)
    }

    fn stop_rumble(&mut self, device_id: &str, now_ms: u64) -> bool {
        let Some(dev) = self.devices.get_mut(device_id) else {
            return false;
        };
        dev.desired_output.rumble_strong = 0;
        dev.desired_output.rumble_weak = 0;
        dev.desired_output.triggers = AdaptiveTriggersState::off();
        dev.pending_output = true;
        Self::flush_output(dev, now_ms, true)
    }

    fn set_led(&mut self, device_id: &str, color: LedColor, now_ms: u64) -> bool {
        let Some(dev) = self.devices.get_mut(device_id) else {
            return false;
        };
        dev.desired_output.led = color;
        dev.pending_output = true;
        Self::flush_output(dev, now_ms, false)
    }

    fn shutdown(&mut self) {
        for dev in self.devices.values_mut() {
            dev.desired_output = SonyOutputState {
                rumble_strong: 0,
                rumble_weak: 0,
                triggers: AdaptiveTriggersState::off(),
                led: LedColor::OFF,
            };
            dev.pending_output = true;
            let _ = Self::flush_output(dev, u64::MAX, true);
        }
        self.devices.clear();
    }
}
