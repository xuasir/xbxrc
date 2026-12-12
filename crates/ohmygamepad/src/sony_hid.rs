//! PlayStation DualSense / DualSense Edge / DualShock 4 原生 USB & Bluetooth HID 协议引擎。
//! 聚焦输入采样、电量、马达震动、Xbox 扳机震动→自适应扳机转译与 LED 状态反馈（不包含音频/麦克风流）。

use crate::business::haptics::{AdaptiveTriggerEffect, AdaptiveTriggersState, LedColor};
use crate::types::{
    ConnectionKind, DeviceFamily, ExtraButtonDescriptor, LogicalPadState, PowerState, RawPadState,
    RumbleEffect,
};

pub const SONY_VENDOR_ID: u16 = 0x054C;
pub const PID_DUALSENSE: u16 = 0x0CE6;
pub const PID_DUALSENSE_EDGE: u16 = 0x0DF2;
pub const PID_DUALSHOCK4_V1: u16 = 0x05C4;
pub const PID_DUALSHOCK4_V2: u16 = 0x09CC;
pub const PID_DUALSHOCK4_DONGLE: u16 = 0x0BA0;

pub const SONY_BT_MIN_OUTPUT_INTERVAL_MS: u64 = 10;

/// 识别 Sony 控制器家族。
pub fn identify_sony_family(vendor_id: u16, product_id: u16) -> Option<DeviceFamily> {
    if vendor_id != SONY_VENDOR_ID {
        return None;
    }
    match product_id {
        PID_DUALSENSE => Some(DeviceFamily::DualSense),
        PID_DUALSENSE_EDGE => Some(DeviceFamily::DualSenseEdge),
        PID_DUALSHOCK4_V1 | PID_DUALSHOCK4_V2 | PID_DUALSHOCK4_DONGLE => {
            Some(DeviceFamily::DualShock4)
        }
        _ => None,
    }
}

pub fn sony_display_name(family: DeviceFamily) -> &'static str {
    match family {
        DeviceFamily::DualSense => "DualSense Wireless Controller",
        DeviceFamily::DualSenseEdge => "DualSense Edge Wireless Controller",
        DeviceFamily::DualShock4 => "DualShock 4 Wireless Controller",
        _ => "Sony Controller",
    }
}

pub fn sony_extra_button_descriptors(family: DeviceFamily) -> Vec<ExtraButtonDescriptor> {
    let mut extras = vec![ExtraButtonDescriptor {
        index: 17,
        label: "Touchpad Click".to_string(),
    }];
    if family.is_dualsense() {
        extras.push(ExtraButtonDescriptor {
            index: 18,
            label: "Mute".to_string(),
        });
    }
    if family == DeviceFamily::DualSenseEdge {
        extras.push(ExtraButtonDescriptor {
            index: 19,
            label: "Fn Left".to_string(),
        });
        extras.push(ExtraButtonDescriptor {
            index: 20,
            label: "Fn Right".to_string(),
        });
        extras.push(ExtraButtonDescriptor {
            index: 21,
            label: "Back Left".to_string(),
        });
        extras.push(ExtraButtonDescriptor {
            index: 22,
            label: "Back Right".to_string(),
        });
    }
    extras
}

/// Sony 蓝牙 HID CRC-32（使用 `crc32fast`，先喂入 1 字节协议前缀再喂入报文主体）。
pub fn sony_bt_crc32(prefix: u8, payload: &[u8]) -> u32 {
    let mut hasher = crc32fast::Hasher::new();
    hasher.update(&[prefix]);
    hasher.update(payload);
    hasher.finalize()
}

/// hidapi `windows-native` 同步 WriteFile 成功返回 0，异步成功返回补齐后的长度。
pub fn windows_hid_write_completed(written: usize, report_length: usize) -> bool {
    written == 0 || written >= report_length
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum SonyTransport {
    Usb,
    Bluetooth,
}

impl From<SonyTransport> for ConnectionKind {
    fn from(value: SonyTransport) -> Self {
        match value {
            SonyTransport::Usb => ConnectionKind::Usb,
            SonyTransport::Bluetooth => ConnectionKind::Bluetooth,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct SonyParsedInput {
    pub state: LogicalPadState,
    pub raw: RawPadState,
    pub battery_percent: Option<u8>,
    pub power_state: PowerState,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct SonyOutputState {
    pub rumble_strong: u8,
    pub rumble_weak: u8,
    pub triggers: AdaptiveTriggersState,
    pub led: LedColor,
}

impl SonyOutputState {
    pub fn from_rumble(
        effect: RumbleEffect,
        triggers: AdaptiveTriggersState,
        led: LedColor,
    ) -> Self {
        Self {
            rumble_strong: (effect.strong_magnitude.clamp(0.0, 1.0) * 255.0).round() as u8,
            rumble_weak: (effect.weak_magnitude.clamp(0.0, 1.0) * 255.0).round() as u8,
            triggers,
            led,
        }
    }
}

/// 将单侧自适应扳机效果编码为 DualSense 11 字节触发块。
pub fn encode_dualsense_trigger(effect: AdaptiveTriggerEffect) -> [u8; 11] {
    let mut block = [0u8; 11];
    match effect {
        AdaptiveTriggerEffect::Off => {
            // 0x05 = Off / Reset
            block[0] = 0x05;
        }
        AdaptiveTriggerEffect::Vibration {
            position,
            amplitude,
            frequency,
        } => {
            // 0x26 = DualSense 标准 Vibration 模式：
            // param[0..2] = 10-zone 激活掩码（从 position 起连续激活）
            // param[2..7] = 每区 3-bit 振幅（1..8 映射为 0..7）
            // param[8]    = 振动频率 (Hz)
            block[0] = 0x26;
            let start = position.min(9) as usize;
            let amp = amplitude.saturating_sub(1).min(7) as u32;
            let mut active_zones: u16 = 0;
            let mut force_bits: u32 = 0;
            for zone in start..10 {
                active_zones |= 1u16 << zone;
                force_bits |= amp << (zone * 3);
            }
            block[1] = (active_zones & 0xFF) as u8;
            block[2] = ((active_zones >> 8) & 0x03) as u8;
            let force_bytes = force_bits.to_le_bytes();
            block[3] = force_bytes[0];
            block[4] = force_bytes[1];
            block[5] = force_bytes[2];
            block[6] = force_bytes[3];
            block[9] = frequency.clamp(1, 200);
        }
    }
    block
}

/// 单个 Sony HID 设备的协议状态机。
#[derive(Clone, Debug)]
pub struct SonyHidProtocol {
    pub family: DeviceFamily,
    pub product_id: u16,
    pub transport: SonyTransport,
    pub firmware: u16,
    pub battery_percent: Option<u8>,
    pub power_state: PowerState,
    sequence: u8,
    led_ready: bool,
    led_reset_done: bool,
}

impl SonyHidProtocol {
    pub fn new(family: DeviceFamily, product_id: u16, transport: SonyTransport) -> Self {
        Self {
            family,
            product_id,
            transport,
            firmware: 0,
            battery_percent: None,
            power_state: if transport == SonyTransport::Usb {
                PowerState::Wired
            } else {
                PowerState::OnBattery
            },
            sequence: 0,
            led_ready: transport == SonyTransport::Usb,
            led_reset_done: transport == SonyTransport::Usb,
        }
    }

    /// 读取用于触发蓝牙完整报告模式的 Feature Report ID。
    pub fn wakeup_feature_report_id(&self) -> u8 {
        if self.family.is_dualsense() || self.transport == SonyTransport::Bluetooth {
            0x05
        } else {
            0x02
        }
    }

    /// 解析 DualSense 固件信息 Feature Report（Report ID `0x20`）。
    pub fn ingest_firmware_report(&mut self, data: &[u8]) {
        if self.family.is_dualsense() && data.len() >= 46 && data[0] == 0x20 {
            self.firmware = u16::from_le_bytes([data[44], data[45]]);
        }
    }

    pub fn needs_led_refresh(&self) -> bool {
        self.family.is_dualsense()
            && self.transport == SonyTransport::Bluetooth
            && self.led_ready
            && !self.led_reset_done
    }

    pub fn mark_output_completed(&mut self) {
        if self.needs_led_refresh() {
            self.led_reset_done = true;
        }
    }

    /// 解析一条 USB 或 Bluetooth 输入报告，返回标准 Xbox 逻辑态与含扩展键的原始态。
    pub fn parse_input(&mut self, report: &[u8]) -> Option<SonyParsedInput> {
        let report_id = *report.first()?;
        let is_dualsense = self.family.is_dualsense();

        if (is_dualsense && report_id == 0x31) || (!is_dualsense && report_id == 0x11) {
            if report.len() < 78 {
                return None;
            }
            let expected = u32::from_le_bytes(report[74..78].try_into().ok()?);
            if sony_bt_crc32(0xA1, &report[..74]) != expected {
                return None;
            }
            if self.transport != SonyTransport::Bluetooth {
                self.transport = SonyTransport::Bluetooth;
                self.led_ready = false;
                self.led_reset_done = false;
            }
            if is_dualsense && !matches!(report[1] & 0x0F, 0 | 1) {
                return None;
            }
        }

        let (data, simple) = match (is_dualsense, report_id) {
            (true, 0x31) => (report.get(2..)?, false),
            (true, 0x01) => (report.get(1..)?, report.len() < 64),
            (false, 0x11) => (report.get(3..)?, false),
            (false, 0x01) => (report.get(1..)?, false),
            _ => return None,
        };
        if data.len() < 9 {
            return None;
        }

        let norm_stick = |b: u8| -> f32 { ((f32::from(b) - 127.5) / 127.5).clamp(-1.0, 1.0) };
        let mut state = LogicalPadState::neutral();
        state.left_stick.x = norm_stick(data[0]);
        state.left_stick.y = norm_stick(data[1]);
        state.right_stick.x = norm_stick(data[2]);
        state.right_stick.y = norm_stick(data[3]);

        let button_offset = if is_dualsense && !simple { 7 } else { 4 };
        let trigger_offset = if is_dualsense && !simple { 4 } else { 7 };
        let b = data.get(button_offset..button_offset + 3)?;
        let trig = data.get(trigger_offset..trigger_offset + 2)?;

        state.left_trigger = f32::from(trig[0]) / 255.0;
        state.right_trigger = f32::from(trig[1]) / 255.0;
        state.buttons.l2 = state.left_trigger;
        state.buttons.r2 = state.right_trigger;

        // PlayStation 物理位置 → Xbox 逻辑位置：
        // Cross(0x20)->South, Circle(0x40)->East, Square(0x10)->West, Triangle(0x80)->North
        state.buttons.south = if b[0] & 0x20 != 0 { 1.0 } else { 0.0 };
        state.buttons.east = if b[0] & 0x40 != 0 { 1.0 } else { 0.0 };
        state.buttons.west = if b[0] & 0x10 != 0 { 1.0 } else { 0.0 };
        state.buttons.north = if b[0] & 0x80 != 0 { 1.0 } else { 0.0 };

        let hat = b[0] & 0x0F;
        state.buttons.dpad_up = if matches!(hat, 0 | 1 | 7) { 1.0 } else { 0.0 };
        state.buttons.dpad_right = if matches!(hat, 1 | 2 | 3) { 1.0 } else { 0.0 };
        state.buttons.dpad_down = if matches!(hat, 3 | 4 | 5) { 1.0 } else { 0.0 };
        state.buttons.dpad_left = if matches!(hat, 5 | 6 | 7) { 1.0 } else { 0.0 };

        state.buttons.l1 = if b[1] & 0x01 != 0 { 1.0 } else { 0.0 };
        state.buttons.r1 = if b[1] & 0x02 != 0 { 1.0 } else { 0.0 };
        state.buttons.view = if b[1] & 0x10 != 0 { 1.0 } else { 0.0 };
        state.buttons.menu = if b[1] & 0x20 != 0 { 1.0 } else { 0.0 };
        state.buttons.l3 = if b[1] & 0x40 != 0 { 1.0 } else { 0.0 };
        state.buttons.r3 = if b[1] & 0x80 != 0 { 1.0 } else { 0.0 };
        state.buttons.home = if b[2] & 0x01 != 0 { 1.0 } else { 0.0 };

        // 扩展按钮槽位：17=TouchpadClick, 18=Mute(DS), 19..22=Edge Fn/Back 拨片
        let touchpad_click = if b[2] & 0x02 != 0 { 1.0 } else { 0.0 };
        let mut extras = vec![touchpad_click];
        if is_dualsense {
            let mute = if !simple && (b[2] & 0x04 != 0) {
                1.0
            } else {
                0.0
            };
            extras.push(mute);
            if self.product_id == PID_DUALSENSE_EDGE {
                let edge_bits = if !simple {
                    data.get(9).copied().unwrap_or(0) >> 4
                } else {
                    0
                };
                for bit in 0..4 {
                    extras.push(if edge_bits & (1 << bit) != 0 {
                        1.0
                    } else {
                        0.0
                    });
                }
            }
        }

        if !simple {
            if is_dualsense {
                if let Some(&bat_byte) = data.get(52) {
                    let raw_level = bat_byte & 0x0F;
                    let status = bat_byte >> 4;
                    let pct = ((u16::from(raw_level) * 10) + 5).min(100) as u8;
                    self.battery_percent = Some(pct);
                    self.power_state = match status {
                        0x0 => PowerState::OnBattery,
                        0x1 => PowerState::Charging,
                        0x2 => {
                            self.battery_percent = Some(100);
                            PowerState::Charged
                        }
                        _ => PowerState::Unknown,
                    };
                }
                if self.transport == SonyTransport::Bluetooth && data.len() >= 31 {
                    let sensor_ts = u32::from_le_bytes([data[27], data[28], data[29], data[30]]);
                    if sensor_ts >= 10_200_000 {
                        self.led_ready = true;
                    }
                }
            } else if let Some(&bat_byte) = data.get(29) {
                let cable_connected = (bat_byte & 0x10) != 0;
                let level = bat_byte & 0x0F;
                if cable_connected {
                    if level >= 10 {
                        self.battery_percent = Some(100);
                        self.power_state = PowerState::Charged;
                    } else {
                        self.battery_percent = Some((level * 10).min(100));
                        self.power_state = PowerState::Charging;
                    }
                } else {
                    self.battery_percent = Some(((u16::from(level) * 10) + 5).min(100) as u8);
                    self.power_state = PowerState::OnBattery;
                }
            }
        }

        let raw = RawPadState::from_standard_with_extras(&state, &extras);
        Some(SonyParsedInput {
            state,
            raw,
            battery_percent: self.battery_percent,
            power_state: self.power_state,
        })
    }

    /// 构造本次需发送的一条或两条（蓝牙灯光复位 + 完整效果）输出报告。
    pub fn build_output_reports(&mut self, output: &SonyOutputState) -> Vec<Vec<u8>> {
        let mut reports = Vec::with_capacity(2);
        if self.needs_led_refresh() {
            // DualSense 蓝牙启动动画结束后先发送独立灯光复位包，再发送真实状态包。
            let mut reset = self.build_single_output(output);
            if reset.len() >= 78 {
                reset[3..50].fill(0);
                reset[4] = 0x08;
                let checksum = sony_bt_crc32(0xA2, &reset[..74]);
                reset[74..78].copy_from_slice(&checksum.to_le_bytes());
                reports.push(reset);
            }
        }
        reports.push(self.build_single_output(output));
        reports
    }

    /// 构造单条 DualSense 或 DS4 输出报告（USB 或 Bluetooth）。
    pub fn build_single_output(&mut self, output: &SonyOutputState) -> Vec<u8> {
        let bt = self.transport == SonyTransport::Bluetooth;
        let is_dualsense = self.family.is_dualsense();
        let len = if bt {
            78
        } else if is_dualsense {
            48
        } else {
            32
        };
        let mut buf = vec![0u8; len];

        if is_dualsense {
            let o = if bt {
                buf[0] = 0x31;
                buf[1] = (self.sequence & 0x0F) << 4;
                buf[2] = 0x10;
                3
            } else {
                buf[0] = 0x02;
                1
            };
            self.sequence = self.sequence.wrapping_add(1);

            // 兼容固件 0x0224 前后的震动标志位与幅值缩放（不修改音频/麦克风路由位）。
            let new_fw = self.firmware >= 0x0224;
            buf[o] = 0x0C | if new_fw { 0x02 } else { 0x03 };
            if new_fw {
                buf[o + 38] = 0x04;
            }
            buf[o + 1] = if !bt || self.led_ready {
                0x04 | 0x10
            } else {
                0x00
            };

            let scale = if new_fw { 1 } else { 2 };
            buf[o + 2] = output.rumble_weak / scale;
            buf[o + 3] = output.rumble_strong / scale;

            let right_trig = encode_dualsense_trigger(output.triggers.right);
            let left_trig = encode_dualsense_trigger(output.triggers.left);
            buf[o + 10..o + 21].copy_from_slice(&right_trig);
            buf[o + 21..o + 32].copy_from_slice(&left_trig);

            buf[o + 43] = output.led.player_leds & 0x1F;
            buf[o + 44] = output.led.r;
            buf[o + 45] = output.led.g;
            buf[o + 46] = output.led.b;
        } else {
            let o = if bt {
                buf[0] = 0x11;
                buf[1] = 0xC0;
                buf[3] = 0x07;
                6
            } else {
                buf[0] = 0x05;
                buf[1] = 0x07;
                4
            };
            buf[o] = output.rumble_weak;
            buf[o + 1] = output.rumble_strong;
            buf[o + 2] = output.led.r;
            buf[o + 3] = output.led.g;
            buf[o + 4] = output.led.b;
        }

        if bt {
            let checksum = sony_bt_crc32(0xA2, &buf[..74]);
            buf[74..78].copy_from_slice(&checksum.to_le_bytes());
        }
        buf
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn identifies_sony_models_and_extra_buttons() {
        assert_eq!(
            identify_sony_family(SONY_VENDOR_ID, PID_DUALSENSE),
            Some(DeviceFamily::DualSense)
        );
        assert_eq!(
            identify_sony_family(SONY_VENDOR_ID, PID_DUALSENSE_EDGE),
            Some(DeviceFamily::DualSenseEdge)
        );
        assert_eq!(
            identify_sony_family(SONY_VENDOR_ID, PID_DUALSHOCK4_V2),
            Some(DeviceFamily::DualShock4)
        );
        assert_eq!(identify_sony_family(0x045E, 0x0B12), None);
        assert_eq!(
            sony_extra_button_descriptors(DeviceFamily::DualSenseEdge).len(),
            6
        );
    }

    #[test]
    fn parses_dualsense_usb_and_bt_with_crc_and_edge_paddles() {
        let mut proto = SonyHidProtocol::new(
            DeviceFamily::DualSenseEdge,
            PID_DUALSENSE_EDGE,
            SonyTransport::Usb,
        );
        let mut usb = [0u8; 64];
        usb[0] = 0x01;
        usb[1..5].fill(128);
        usb[5] = 128; // L2
        usb[6] = 255; // R2
        usb[8] = 0x20 | 0x00; // Cross + Hat Up
        usb[9] = 0x01 | 0x20; // L1 + Options(Menu)
        usb[10] = 0x01 | 0x02 | 0x04; // PS + TouchpadClick + Mute
        usb[10] |= 0;
        usb[10] = 0x07;
        // data[9] 对应 usb[10] 吗？不：usb[1..] 是 data，所以 data[9] 是 usb[10]！
        // 验证：usb[10] 高 4 位是 Edge 拨片
        usb[10] = 0x57; // low: PS+Touch+Mute, high: bit0(FnL) + bit2(BackL)
        usb[53] = 0x15; // data[52]: status=1(charging), level=5 -> 55%

        let parsed = proto.parse_input(&usb).expect("valid usb report");
        assert_eq!(parsed.state.buttons.south, 1.0);
        assert_eq!(parsed.state.buttons.dpad_up, 1.0);
        assert_eq!(parsed.state.buttons.l1, 1.0);
        assert_eq!(parsed.state.buttons.menu, 1.0);
        assert_eq!(parsed.state.buttons.home, 1.0);
        assert!((parsed.state.right_trigger - 1.0).abs() < 1e-3);
        assert_eq!(parsed.raw.buttons[17], 1.0); // Touchpad Click
        assert_eq!(parsed.raw.buttons[18], 1.0); // Mute
        assert_eq!(parsed.raw.buttons[19], 1.0); // Fn Left
        assert_eq!(parsed.raw.buttons[20], 0.0); // Fn Right
        assert_eq!(parsed.raw.buttons[21], 1.0); // Back Left
        assert_eq!(parsed.battery_percent, Some(55));
        assert_eq!(parsed.power_state, PowerState::Charging);

        // 构造合法蓝牙 0x31 报文并验证 CRC 校验与篡改拒收
        let mut bt = [0u8; 78];
        bt[0] = 0x31;
        bt[1] = 0x01;
        bt[2..65].copy_from_slice(&usb[1..64]);
        bt[29..33].copy_from_slice(&10_200_000u32.to_le_bytes()); // data[27..31]
        let crc = sony_bt_crc32(0xA1, &bt[..74]);
        bt[74..78].copy_from_slice(&crc.to_le_bytes());
        assert!(proto.parse_input(&bt).is_some());
        assert_eq!(proto.transport, SonyTransport::Bluetooth);
        assert!(proto.needs_led_refresh());

        // 篡改 1 bit 必须拒收
        bt[12] ^= 0x01;
        assert!(proto.parse_input(&bt).is_none());
    }

    #[test]
    fn encodes_dualsense_firmware_rumble_triggers_and_bt_led_reset() {
        let mut proto =
            SonyHidProtocol::new(DeviceFamily::DualSense, PID_DUALSENSE, SonyTransport::Usb);
        let out_state = SonyOutputState {
            rumble_strong: 100,
            rumble_weak: 200,
            triggers: AdaptiveTriggersState {
                left: AdaptiveTriggerEffect::Vibration {
                    position: 1,
                    amplitude: 6,
                    frequency: 40,
                },
                right: AdaptiveTriggerEffect::Off,
            },
            led: LedColor {
                r: 0x06,
                g: 0x2C,
                b: 0x12,
                player_leds: 0x04,
            },
        };

        // 旧固件缩放 1/2
        let legacy = proto.build_single_output(&out_state);
        assert_eq!(legacy.len(), 48);
        assert_eq!(legacy[3], 100); // weak/2
        assert_eq!(legacy[4], 50); // strong/2
        assert_eq!(legacy[11], 0x05); // right trigger Off
        assert_eq!(legacy[22], 0x26); // left trigger Vibration
        assert_eq!(legacy[31], 40); // left trigger frequency
        assert_eq!(legacy[44], 0x04); // player LEDs
        assert_eq!(&legacy[45..48], &[0x06, 0x2C, 0x12]);

        // 固件 >= 0x0224 全幅输出并置位兼容标记
        let mut fw = [0u8; 64];
        fw[0] = 0x20;
        fw[44..46].copy_from_slice(&0x0224u16.to_le_bytes());
        proto.ingest_firmware_report(&fw);
        let modern = proto.build_single_output(&out_state);
        assert_eq!(modern[3], 200);
        assert_eq!(modern[4], 100);
        assert_eq!(modern[39] & 0x04, 0x04);

        // 蓝牙 LED 动画结束后先发复位包再发主包，CRC 全部合法
        proto.transport = SonyTransport::Bluetooth;
        proto.led_ready = true;
        proto.led_reset_done = false;
        let reports = proto.build_output_reports(&out_state);
        assert_eq!(reports.len(), 2);
        assert_eq!(reports[0][4], 0x08);
        for rep in &reports {
            assert_eq!(rep.len(), 78);
            assert_eq!(
                sony_bt_crc32(0xA2, &rep[..74]),
                u32::from_le_bytes(rep[74..78].try_into().unwrap())
            );
        }
        proto.mark_output_completed();
        assert!(!proto.needs_led_refresh());
        assert_eq!(proto.build_output_reports(&out_state).len(), 1);
    }

    #[test]
    fn parses_and_encodes_dualshock4_usb_and_bt() {
        let mut proto = SonyHidProtocol::new(
            DeviceFamily::DualShock4,
            PID_DUALSHOCK4_V2,
            SonyTransport::Usb,
        );
        let mut usb = [0u8; 64];
        usb[0] = 0x01;
        usb[1..5].fill(128);
        usb[5] = 0x40 | 0x02; // Circle(East) + Hat Right
        usb[8] = 128; // L2
        usb[30] = 0x08; // battery level 8, on battery -> 85%

        let parsed = proto.parse_input(&usb).expect("valid ds4 usb");
        assert_eq!(parsed.state.buttons.east, 1.0);
        assert_eq!(parsed.state.buttons.dpad_right, 1.0);
        assert_eq!(parsed.battery_percent, Some(85));
        assert_eq!(parsed.power_state, PowerState::OnBattery);

        let mut bt = [0u8; 78];
        bt[0] = 0x11;
        bt[3..66].copy_from_slice(&usb[1..64]);
        let crc = sony_bt_crc32(0xA1, &bt[..74]);
        bt[74..78].copy_from_slice(&crc.to_le_bytes());
        assert!(proto.parse_input(&bt).is_some());
        assert_eq!(proto.transport, SonyTransport::Bluetooth);

        let out = proto.build_single_output(&SonyOutputState {
            rumble_strong: 180,
            rumble_weak: 90,
            triggers: AdaptiveTriggersState::off(),
            led: LedColor {
                r: 0x10,
                g: 0x20,
                b: 0x30,
                player_leds: 0,
            },
        });
        assert_eq!(out.len(), 78);
        assert_eq!(out[6], 90);
        assert_eq!(out[7], 180);
        assert_eq!(&out[8..11], &[0x10, 0x20, 0x30]);
        assert_eq!(
            sony_bt_crc32(0xA2, &out[..74]),
            u32::from_le_bytes(out[74..78].try_into().unwrap())
        );
    }

    #[test]
    fn windows_hid_write_completion_semantics() {
        assert!(windows_hid_write_completed(0, 48));
        assert!(windows_hid_write_completed(48, 48));
        assert!(windows_hid_write_completed(64, 48));
        assert!(!windows_hid_write_completed(47, 48));
    }
}
