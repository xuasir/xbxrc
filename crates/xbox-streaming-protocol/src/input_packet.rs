//! Xbox 串流 `input` DataChannel 二进制手柄编包与下行震动报文解码。
//!
//! 字节布局与前端 `InputPacketEncoder.ts` / `RumbleService.ts` 保持 1:1 严格一致，
//! 供 Rust 原生串流链路零 IPC 闭环复用。

pub const XBOX_INPUT_REPORT_TYPE_GAMEPAD: u16 = 2;
pub const XBOX_INPUT_REPORT_TYPE_MOUSE: u16 = 32;
pub const XBOX_INPUT_REPORT_TYPE_KEYBOARD: u16 = 64;
pub const XBOX_INPUT_REPORT_TYPE_VIBRATION: u16 = 128;
pub const XBOX_GAMEPAD_PACKET_BYTES: usize = 38;

/// 校验可附带帧反馈的原始输入报告，统一手柄与键鼠报文。
pub fn is_xbox_input_packet(packet: &[u8]) -> bool {
    if packet.len() < 15 {
        return false;
    }
    let report = u16::from_le_bytes([packet[0], packet[1]]);
    if report == 0 || report & !(2 | 32 | 64) != 0 {
        return false;
    }
    let mut offset = 14;
    for (flag, bytes) in [(2, 23), (32, 18), (64, 3)] {
        if report & flag != 0 {
            let Some(count) = packet.get(offset) else {
                return false;
            };
            if *count == 0 {
                return false;
            }
            offset += 1 + usize::from(*count) * bytes;
            if offset > packet.len() {
                return false;
            }
        }
    }
    offset == packet.len()
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct XboxMouseInputFrame {
    pub x: i32,
    pub y: i32,
    pub wheel_x: i32,
    pub wheel_y: i32,
    pub buttons: u8,
    pub relative: bool,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct XboxKeyboardInputFrame {
    pub pressed: bool,
    /// Windows virtual-key，与浏览器 KeyboardEvent.keyCode 使用同一线协议。
    pub key_code: u8,
}

/// 报告按 Mouse → Keyboard 排列；计数和字段宽度与 InputPacketEncoder 一致。
pub fn encode_xbox_mkb_input_packet(
    sequence: u32,
    timestamp_ms: f64,
    mouse: &[XboxMouseInputFrame],
    keyboard: &[XboxKeyboardInputFrame],
) -> Option<Vec<u8>> {
    if mouse.len() > 255 || keyboard.len() > 255 || (mouse.is_empty() && keyboard.is_empty()) {
        return None;
    }
    let report = if mouse.is_empty() {
        0
    } else {
        XBOX_INPUT_REPORT_TYPE_MOUSE
    } | if keyboard.is_empty() {
        0
    } else {
        XBOX_INPUT_REPORT_TYPE_KEYBOARD
    };
    let mut packet = Vec::with_capacity(14 + 1 + mouse.len() * 18 + 1 + keyboard.len() * 3);
    packet.extend_from_slice(&report.to_le_bytes());
    packet.extend_from_slice(&sequence.to_le_bytes());
    let timestamp = if timestamp_ms.is_finite() && timestamp_ms >= 0.0 {
        timestamp_ms
    } else {
        0.0
    };
    packet.extend_from_slice(&timestamp.to_le_bytes());
    if !mouse.is_empty() {
        packet.push(mouse.len() as u8);
        for frame in mouse {
            for value in [frame.x, frame.y, frame.wheel_x, frame.wheel_y] {
                packet.extend_from_slice(&value.to_le_bytes());
            }
            packet.extend_from_slice(&[frame.buttons, u8::from(frame.relative)]);
        }
    }
    if !keyboard.is_empty() {
        packet.push(keyboard.len() as u8);
        for frame in keyboard {
            packet.extend_from_slice(&[2, u8::from(frame.pressed), frame.key_code]);
        }
    }
    Some(packet)
}

const RUMBLE_KIND_FOUR_MOTOR: u8 = 0;
const RUMBLE_PACKET_SIZE_PRE_V8: usize = 12;
const RUMBLE_PACKET_SIZE_V8: usize = 13;
const RUMBLE_LEGACY_HEADER_SIZE: usize = 2;
const RUMBLE_LEGACY_RECORD_SIZE: usize = 12;

/// 逻辑手柄输入帧（摇杆 Y 轴保持常规上负下正，编码时自动翻转为 Xbox ThumbYAxis）。
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct XboxGamepadInputFrame {
    pub gamepad_index: u8,
    pub home: bool,
    pub menu: bool,
    pub view: bool,
    pub south: bool,
    pub east: bool,
    pub west: bool,
    pub north: bool,
    pub dpad_up: bool,
    pub dpad_down: bool,
    pub dpad_left: bool,
    pub dpad_right: bool,
    pub l1: bool,
    pub r1: bool,
    pub l3: bool,
    pub r3: bool,
    pub left_stick_x: f32,
    pub left_stick_y: f32,
    pub right_stick_x: f32,
    pub right_stick_y: f32,
    pub left_trigger: f32,
    pub right_trigger: f32,
}

/// Xbox 下行四路震动指令（对应官方 `delay/duration/repeat` 调度模型）。
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct XboxRumblePacketEffect {
    pub strong_magnitude: f32,
    pub weak_magnitude: f32,
    pub left_trigger: f32,
    pub right_trigger: f32,
    pub duration_ms: u32,
    pub start_delay_ms: u32,
    pub repeat: u8,
}

impl XboxRumblePacketEffect {
    pub fn is_zero(&self) -> bool {
        self.strong_magnitude <= 0.0
            && self.weak_magnitude <= 0.0
            && self.left_trigger <= 0.0
            && self.right_trigger <= 0.0
    }
}

fn normalize_axis(value: f32) -> i16 {
    if !value.is_finite() {
        return 0;
    }
    let scaled = (f64::from(value) * 32767.0).clamp(-32767.0, 32767.0);
    scaled as i16
}

fn normalize_trigger(value: f32) -> u16 {
    if !value.is_finite() || value <= 0.0 {
        return 0;
    }
    let scaled = (f64::from(value) * 65535.0).clamp(0.0, 65535.0);
    scaled as u16
}

fn normalize_unit(value: f32) -> f32 {
    if !value.is_finite() {
        return 0.0;
    }
    value.clamp(0.0, 1.0)
}

/// 将单帧逻辑手柄输入编码为 38 字节标准 Xbox Input 二进制报文。
pub fn encode_xbox_gamepad_input_packet(
    sequence: u32,
    timestamp_ms: f64,
    frame: &XboxGamepadInputFrame,
) -> [u8; XBOX_GAMEPAD_PACKET_BYTES] {
    let mut packet = [0u8; XBOX_GAMEPAD_PACKET_BYTES];
    packet[0..2].copy_from_slice(&XBOX_INPUT_REPORT_TYPE_GAMEPAD.to_le_bytes());
    packet[2..6].copy_from_slice(&sequence.to_le_bytes());
    let ts = if timestamp_ms.is_finite() && timestamp_ms >= 0.0 {
        timestamp_ms
    } else {
        0.0
    };
    packet[6..14].copy_from_slice(&ts.to_le_bytes());
    // gamepad count = 1
    packet[14] = 1;
    packet[15] = frame.gamepad_index;

    let mut mask: u16 = 0;
    if frame.home {
        mask |= 2;
    }
    if frame.menu {
        mask |= 4;
    }
    if frame.view {
        mask |= 8;
    }
    if frame.south {
        mask |= 16;
    }
    if frame.east {
        mask |= 32;
    }
    if frame.west {
        mask |= 64;
    }
    if frame.north {
        mask |= 128;
    }
    if frame.dpad_up {
        mask |= 256;
    }
    if frame.dpad_down {
        mask |= 512;
    }
    if frame.dpad_left {
        mask |= 1024;
    }
    if frame.dpad_right {
        mask |= 2048;
    }
    if frame.l1 {
        mask |= 4096;
    }
    if frame.r1 {
        mask |= 8192;
    }
    if frame.l3 {
        mask |= 16384;
    }
    if frame.r3 {
        mask |= 32768;
    }
    packet[16..18].copy_from_slice(&mask.to_le_bytes());
    packet[18..20].copy_from_slice(&normalize_axis(frame.left_stick_x).to_le_bytes());
    // Xbox 协议 ThumbYAxis 上正下负，与常规上负下正逻辑态相反。
    packet[20..22].copy_from_slice(&normalize_axis(-frame.left_stick_y).to_le_bytes());
    packet[22..24].copy_from_slice(&normalize_axis(frame.right_stick_x).to_le_bytes());
    packet[24..26].copy_from_slice(&normalize_axis(-frame.right_stick_y).to_le_bytes());
    packet[26..28].copy_from_slice(&normalize_trigger(frame.left_trigger).to_le_bytes());
    packet[28..30].copy_from_slice(&normalize_trigger(frame.right_trigger).to_le_bytes());
    // [30..38] physicality + reserved 保持 0
    packet
}

/// 解码 Xbox `input` 通道下行震动二进制报文（兼容 Pre-V8 12B / V8 13B / Legacy 10-bit）。
/// 返回 `None` 表示非震动报文；返回 `Some(vec)` 表示已识别震动报文（空 vec 表示非 0 号手柄忽略）。
pub fn decode_xbox_rumble_packet(bytes: &[u8]) -> Option<Vec<XboxRumblePacketEffect>> {
    decode_better_xcloud_rumble(bytes).or_else(|| decode_legacy_rumble(bytes))
}

fn decode_better_xcloud_rumble(bytes: &[u8]) -> Option<Vec<XboxRumblePacketEffect>> {
    if bytes.len() != RUMBLE_PACKET_SIZE_PRE_V8 && bytes.len() != RUMBLE_PACKET_SIZE_V8 {
        return None;
    }
    let (msg_type, mut offset) = if bytes.len() == RUMBLE_PACKET_SIZE_V8 {
        (u16::from_le_bytes([bytes[0], bytes[1]]), 2usize)
    } else {
        (u16::from(bytes[0]), 1usize)
    };
    if (msg_type & XBOX_INPUT_REPORT_TYPE_VIBRATION) == 0 {
        return None;
    }
    let vibration_type = bytes[offset];
    offset += 1;
    if vibration_type != RUMBLE_KIND_FOUR_MOTOR || offset + 10 > bytes.len() {
        return None;
    }
    let gamepad_index = bytes[offset];
    if gamepad_index != 0 {
        return Some(Vec::new());
    }
    let strong = normalize_unit(f32::from(bytes[offset + 1]) / 100.0);
    let weak = normalize_unit(f32::from(bytes[offset + 2]) / 100.0);
    let left_trigger = normalize_unit(f32::from(bytes[offset + 3]) / 100.0);
    let right_trigger = normalize_unit(f32::from(bytes[offset + 4]) / 100.0);
    let duration_ms = u32::from(u16::from_le_bytes([bytes[offset + 5], bytes[offset + 6]]));
    let start_delay_ms = u32::from(u16::from_le_bytes([bytes[offset + 7], bytes[offset + 8]]));
    let repeat = bytes[offset + 9];

    Some(vec![XboxRumblePacketEffect {
        strong_magnitude: strong,
        weak_magnitude: weak,
        left_trigger,
        right_trigger,
        duration_ms,
        start_delay_ms,
        repeat,
    }])
}

fn decode_legacy_rumble(bytes: &[u8]) -> Option<Vec<XboxRumblePacketEffect>> {
    if bytes.len() < RUMBLE_LEGACY_HEADER_SIZE + RUMBLE_LEGACY_RECORD_SIZE {
        return None;
    }
    if bytes[0] != XBOX_INPUT_REPORT_TYPE_VIBRATION as u8 {
        return None;
    }
    let mut effects = Vec::new();
    let mut offset = RUMBLE_LEGACY_HEADER_SIZE;
    while offset + RUMBLE_LEGACY_RECORD_SIZE <= bytes.len() {
        let gamepad_index = bytes[offset + 1];
        if gamepad_index == 0 {
            let left_trigger = normalize_unit(
                f32::from(u16::from_le_bytes([bytes[offset + 2], bytes[offset + 3]])) / 1023.0,
            );
            let right_trigger = normalize_unit(
                f32::from(u16::from_le_bytes([bytes[offset + 4], bytes[offset + 5]])) / 1023.0,
            );
            let weak = normalize_unit(
                f32::from(u16::from_le_bytes([bytes[offset + 6], bytes[offset + 7]])) / 1023.0,
            );
            let strong = normalize_unit(
                f32::from(u16::from_le_bytes([bytes[offset + 8], bytes[offset + 9]])) / 1023.0,
            );
            let duration_ms =
                u32::from(u16::from_le_bytes([bytes[offset + 10], bytes[offset + 11]]));
            effects.push(XboxRumblePacketEffect {
                strong_magnitude: strong,
                weak_magnitude: weak,
                left_trigger,
                right_trigger,
                duration_ms,
                start_delay_ms: 0,
                repeat: 0,
            });
        }
        offset += RUMBLE_LEGACY_RECORD_SIZE;
    }
    Some(effects)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{append_xbox_stream_input_frame_metadata, XboxStreamFrameMetadata};

    #[test]
    fn mkb_matches_browser_encoder_vectors_and_preserves_frame_feedback() {
        let vectors: serde_json::Value =
            serde_json::from_str(include_str!("../tests/fixtures/mkb-browser-vectors.json"))
                .unwrap();
        for case in vectors["cases"].as_array().unwrap() {
            let mouse: Vec<_> = case["mouse"]
                .as_array()
                .unwrap()
                .iter()
                .map(|frame| XboxMouseInputFrame {
                    x: frame["X"].as_i64().unwrap() as i32,
                    y: frame["Y"].as_i64().unwrap() as i32,
                    wheel_x: frame["WheelX"].as_i64().unwrap() as i32,
                    wheel_y: frame["WheelY"].as_i64().unwrap() as i32,
                    buttons: frame["Buttons"].as_u64().unwrap() as u8,
                    relative: frame["Relative"].as_u64().unwrap() != 0,
                })
                .collect();
            let keyboard: Vec<_> = case["keyboard"]
                .as_array()
                .unwrap()
                .iter()
                .map(|frame| XboxKeyboardInputFrame {
                    key_code: frame["keyCode"].as_u64().unwrap() as u8,
                    pressed: frame["pressed"].as_bool().unwrap(),
                })
                .collect();
            let packet = encode_xbox_mkb_input_packet(
                case["sequence"].as_u64().unwrap() as u32,
                case["timestamp"].as_f64().unwrap(),
                &mouse,
                &keyboard,
            )
            .unwrap();
            let hex: String = packet.iter().map(|byte| format!("{byte:02x}")).collect();
            assert_eq!(hex, case["hex"].as_str().unwrap(), "{}", case["name"]);
            let merged = append_xbox_stream_input_frame_metadata(
                &packet,
                &[XboxStreamFrameMetadata {
                    server_data_key: 9,
                    arrival_time_ms: 10.0,
                    submitted_time_ms: 11.0,
                    decoded_time_ms: 12.0,
                    rendered_time_ms: 13.0,
                }],
                case["timestamp"].as_f64().unwrap(),
                false,
            )
            .unwrap();
            assert_eq!(merged[0], packet[0] | 1);
            assert_eq!(&merged[43..], &packet[14..]);
            assert!(is_xbox_input_packet(&packet));
            assert!(!is_xbox_input_packet(&packet[..packet.len() - 1]));
        }
        assert!(encode_xbox_mkb_input_packet(0, 0.0, &[], &[]).is_none());
        assert!(encode_xbox_mkb_input_packet(
            0,
            0.0,
            &vec![XboxMouseInputFrame::default(); 256],
            &[]
        )
        .is_none());
    }

    #[test]
    fn encodes_38_byte_gamepad_packet_with_inverted_y_and_feedback_compatibility() {
        let frame = XboxGamepadInputFrame {
            gamepad_index: 0,
            home: true,
            south: true,
            r1: true,
            r3: true,
            left_stick_x: 0.5,
            left_stick_y: -1.0, // up -> +32767
            right_stick_x: -1.0,
            right_stick_y: 0.5, // down -> -16383
            left_trigger: 0.5,
            right_trigger: 1.0,
            ..Default::default()
        };
        let pkt = encode_xbox_gamepad_input_packet(42, 123.5, &frame);
        assert_eq!(pkt.len(), XBOX_GAMEPAD_PACKET_BYTES);
        assert_eq!(u16::from_le_bytes([pkt[0], pkt[1]]), 2);
        assert_eq!(u32::from_le_bytes([pkt[2], pkt[3], pkt[4], pkt[5]]), 42);
        assert_eq!(f64::from_le_bytes(pkt[6..14].try_into().unwrap()), 123.5);
        assert_eq!(pkt[14], 1);
        assert_eq!(pkt[15], 0);
        let mask = u16::from_le_bytes([pkt[16], pkt[17]]);
        assert_eq!(mask, 2 | 16 | 8192 | 32768);
        assert_eq!(i16::from_le_bytes([pkt[18], pkt[19]]), 16383);
        assert_eq!(i16::from_le_bytes([pkt[20], pkt[21]]), 32767);
        assert_eq!(i16::from_le_bytes([pkt[22], pkt[23]]), -32767);
        assert_eq!(i16::from_le_bytes([pkt[24], pkt[25]]), -16383);
        assert_eq!(u16::from_le_bytes([pkt[26], pkt[27]]), 32767);
        assert_eq!(u16::from_le_bytes([pkt[28], pkt[29]]), 65535);

        // 与 frame_feedback 28B 附带契约无缝衔接
        let merged = append_xbox_stream_input_frame_metadata(
            &pkt,
            &[XboxStreamFrameMetadata {
                server_data_key: 9000,
                arrival_time_ms: 100.0,
                submitted_time_ms: 101.0,
                decoded_time_ms: 105.0,
                rendered_time_ms: 112.0,
            }],
            123.5,
            false,
        )
        .expect("merged packet");
        assert_eq!(merged.len(), 38 + 1 + 28);
        assert_eq!(u16::from_le_bytes([merged[0], merged[1]]), 3);
    }

    #[test]
    fn decodes_pre_v8_v8_and_legacy_rumble_packets() {
        // V8 (13 bytes)
        let mut v8 = [0u8; 13];
        v8[0..2].copy_from_slice(&128u16.to_le_bytes());
        v8[2] = 0; // four-motor
        v8[3] = 0; // gamepadIndex
        v8[4] = 80; // strong
        v8[5] = 40; // weak
        v8[6] = 60; // leftTrigger
        v8[7] = 20; // rightTrigger
        v8[8..10].copy_from_slice(&350u16.to_le_bytes());
        v8[10..12].copy_from_slice(&50u16.to_le_bytes());
        v8[12] = 2; // repeat
        let parsed_v8 = decode_xbox_rumble_packet(&v8).expect("v8");
        assert_eq!(parsed_v8.len(), 1);
        assert!((parsed_v8[0].strong_magnitude - 0.8).abs() < 1e-5);
        assert!((parsed_v8[0].weak_magnitude - 0.4).abs() < 1e-5);
        assert!((parsed_v8[0].left_trigger - 0.6).abs() < 1e-5);
        assert!((parsed_v8[0].right_trigger - 0.2).abs() < 1e-5);
        assert_eq!(parsed_v8[0].duration_ms, 350);
        assert_eq!(parsed_v8[0].start_delay_ms, 50);
        assert_eq!(parsed_v8[0].repeat, 2);

        // Pre-V8 (12 bytes), non-zero gamepad index ignored
        let mut pre_v8 = [0u8; 12];
        pre_v8[0] = 128;
        pre_v8[1] = 0;
        pre_v8[2] = 1; // gamepadIndex != 0
        assert_eq!(decode_xbox_rumble_packet(&pre_v8), Some(Vec::new()));

        // Legacy (14 bytes = 2 header + 12 record)
        let mut legacy = [0u8; 14];
        legacy[0] = 128;
        legacy[3] = 0; // gamepadIndex = 0
        legacy[4..6].copy_from_slice(&1023u16.to_le_bytes()); // leftTrigger = 1.0
        legacy[6..8].copy_from_slice(&511u16.to_le_bytes()); // rightTrigger ~ 0.5
        legacy[8..10].copy_from_slice(&0u16.to_le_bytes());
        legacy[10..12].copy_from_slice(&1023u16.to_le_bytes()); // strong = 1.0
        legacy[12..14].copy_from_slice(&200u16.to_le_bytes()); // duration
        let parsed_legacy = decode_xbox_rumble_packet(&legacy).expect("legacy");
        assert_eq!(parsed_legacy.len(), 1);
        assert!((parsed_legacy[0].left_trigger - 1.0).abs() < 1e-5);
        assert!((parsed_legacy[0].strong_magnitude - 1.0).abs() < 1e-5);
        assert_eq!(parsed_legacy[0].duration_ms, 200);
    }
}
