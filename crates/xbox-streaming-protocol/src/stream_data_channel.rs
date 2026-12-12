pub const XBOX_STREAM_INPUT_CHANNEL_LABEL: &str = "input";
pub const XBOX_STREAM_CONTROL_CHANNEL_LABEL: &str = "control";
pub const XBOX_STREAM_CHAT_CHANNEL_LABEL: &str = "chat";
pub const XBOX_STREAM_MESSAGE_CHANNEL_LABEL: &str = "message";
pub const XBOX_STREAM_DEFAULT_VIEWPORT_WIDTH: u32 = 1920;
pub const XBOX_STREAM_DEFAULT_VIEWPORT_HEIGHT: u32 = 1080;

const MESSAGE_HANDSHAKE_ID: &str = "f9c5f412-0e69-4ede-8e62-92c7f5358c56";
const MESSAGE_TRANSACTION_ID: &str = "41f93d5a-900f-4d33-b7a1-2d4ca6747072";
const MESSAGE_CLIENT_APP_INSTALL_ID: &str = "c11ddb2e-c7e3-4f02-a62b-fd5448e0b851";
const CONTROL_ACCESS_KEY: &str = "4BDB3609-C1F1-4195-9B37-FEFF45DA8B8E";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct XboxStreamDataChannelProfile {
    pub label: &'static str,
    pub ordered: bool,
    pub protocol_name: &'static str,
}

pub const XBOX_STREAM_DATA_CHANNEL_PROFILES: [XboxStreamDataChannelProfile; 4] = [
    XboxStreamDataChannelProfile {
        label: XBOX_STREAM_INPUT_CHANNEL_LABEL,
        ordered: true,
        protocol_name: "1.0",
    },
    XboxStreamDataChannelProfile {
        label: XBOX_STREAM_CONTROL_CHANNEL_LABEL,
        ordered: true,
        protocol_name: "controlV1",
    },
    XboxStreamDataChannelProfile {
        label: XBOX_STREAM_CHAT_CHANNEL_LABEL,
        ordered: true,
        protocol_name: "chatV1",
    },
    XboxStreamDataChannelProfile {
        label: XBOX_STREAM_MESSAGE_CHANNEL_LABEL,
        ordered: true,
        protocol_name: "messageV1",
    },
];

pub fn build_xbox_stream_message_handshake_payload() -> String {
    serde_json::json!({
        "type": "Handshake",
        "version": "messageV1",
        "id": MESSAGE_HANDSHAKE_ID,
        "cv": "",
    })
    .to_string()
}

pub fn build_xbox_stream_post_handshake_payloads(width: u32, height: u32) -> Vec<String> {
    let width = width.max(1);
    let height = height.max(1);
    vec![
        build_message_payload(
            "/streaming/systemUi/configuration",
            serde_json::json!({
                "version": [8, 0],
                "systemUis": [0],
            }),
        ),
        build_message_payload(
            "/streaming/properties/clientappinstallidchanged",
            serde_json::json!({
                "clientAppInstallId": MESSAGE_CLIENT_APP_INSTALL_ID,
            }),
        ),
        build_message_payload(
            "/streaming/characteristics/orientationchanged",
            serde_json::json!({ "orientation": 0 }),
        ),
        build_message_payload(
            "/streaming/characteristics/touchinputenabledchanged",
            serde_json::json!({ "touchInputEnabled": false }),
        ),
        build_message_payload(
            "/streaming/characteristics/clientdevicecapabilities",
            serde_json::json!({}),
        ),
        build_xbox_stream_dimensions_changed_payload(width, height),
    ]
}

pub fn build_xbox_stream_dimensions_changed_payload(width: u32, height: u32) -> String {
    let width = width.max(1);
    let height = height.max(1);
    build_message_payload(
        "/streaming/characteristics/dimensionschanged",
        serde_json::json!({
            "horizontal": width,
            "vertical": height,
            "preferredWidth": width,
            "preferredHeight": height,
            "safeAreaLeft": 0,
            "safeAreaTop": 0,
            "safeAreaRight": width,
            "safeAreaBottom": height,
            "supportsCustomResolution": true,
        }),
    )
}

pub fn is_xbox_stream_message_handshake_ack(payload: &str) -> bool {
    serde_json::from_str::<serde_json::Value>(payload)
        .ok()
        .and_then(|json| {
            json.get("type")
                .and_then(|value| value.as_str())
                .map(str::to_owned)
        })
        .is_some_and(|kind| kind == "HandshakeAck")
}

pub fn build_xbox_stream_control_authorization_payload() -> String {
    serde_json::json!({
        "message": "authorizationRequest",
        "accessKey": CONTROL_ACCESS_KEY,
    })
    .to_string()
}

pub fn build_xbox_stream_control_video_keyframe_requested_payload() -> String {
    serde_json::json!({
        "message": "videoKeyframeRequested",
        "ifrRequested": true,
    })
    .to_string()
}

pub fn build_xbox_stream_control_gamepad_changed_payload(added: bool) -> String {
    serde_json::json!({
        "message": "gamepadChanged",
        "gamepadIndex": 0,
        "wasAdded": added,
    })
    .to_string()
}

pub fn build_xbox_stream_input_metadata_bootstrap_packet(
    time: f64,
    max_touchpoints: u8,
) -> Vec<u8> {
    let mut packet = Vec::with_capacity(15);
    packet.extend_from_slice(&8u16.to_le_bytes());
    packet.extend_from_slice(&0u32.to_le_bytes());
    packet.extend_from_slice(&time.to_le_bytes());
    packet.push(max_touchpoints);
    packet
}

pub(crate) fn build_message_payload(target: &str, content: serde_json::Value) -> String {
    serde_json::json!({
        "type": "Message",
        "content": content.to_string(),
        "id": MESSAGE_TRANSACTION_ID,
        "target": target,
        "cv": "",
    })
    .to_string()
}

/// Xbox `message` 通道解析出的结构化下行事件。
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum XboxStreamMessageEvent {
    HandshakeAck,
    TitleInfo {
        title_id_hex: String,
        title_id: Option<u32>,
    },
    TransactionStart {
        id: String,
        target: String,
        content: String,
    },
    GenericMessage {
        target: String,
        content: String,
    },
}

/// 构造 `message` 通道事务完成报文（对应前端 `MessageChannel.sendTransaction`）。
pub fn build_xbox_stream_message_transaction_complete(
    id: &str,
    data: &serde_json::Value,
) -> String {
    serde_json::json!({
        "type": "TransactionComplete",
        "content": data.to_string(),
        "id": id,
        "cv": "",
    })
    .to_string()
}

/// 构造 `message` 通道虚拟键盘文本输入事务回执。
pub fn build_xbox_stream_text_input_transaction(id: &str, text: &str) -> String {
    build_xbox_stream_message_transaction_complete(id, &serde_json::json!({ "Text": text }))
}

/// 解析 `message` 通道文本下行事件（`HandshakeAck` / `/titleinfo` / `TransactionStart`）。
pub fn parse_xbox_stream_message_event(raw: &str) -> Option<XboxStreamMessageEvent> {
    let json: serde_json::Value = serde_json::from_str(raw).ok()?;
    let msg_type = json
        .get("type")
        .and_then(|v| v.as_str())
        .unwrap_or_default();
    if msg_type == "HandshakeAck" {
        return Some(XboxStreamMessageEvent::HandshakeAck);
    }

    let target = json
        .get("target")
        .and_then(|v| v.as_str())
        .unwrap_or_default()
        .to_string();
    let content = json
        .get("content")
        .and_then(|v| v.as_str())
        .unwrap_or_default()
        .to_string();

    if target.contains("/titleinfo") || raw.contains("/titleinfo") {
        if let Ok(parsed) = serde_json::from_str::<serde_json::Value>(&content) {
            if let Some(hex) = parsed.get("titleid").and_then(|v| v.as_str()) {
                let trimmed = hex.trim().trim_start_matches("0x").trim_start_matches("0X");
                let title_id = u32::from_str_radix(trimmed, 16).ok();
                return Some(XboxStreamMessageEvent::TitleInfo {
                    title_id_hex: hex.to_string(),
                    title_id,
                });
            }
        }
    }

    if msg_type == "TransactionStart" {
        let id = json
            .get("id")
            .and_then(|v| v.as_str())
            .unwrap_or_default()
            .to_string();
        return Some(XboxStreamMessageEvent::TransactionStart {
            id,
            target,
            content,
        });
    }

    if !target.is_empty() {
        return Some(XboxStreamMessageEvent::GenericMessage { target, content });
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn profile_and_bootstrap_payloads_match_xbox_contract() {
        assert_eq!(XBOX_STREAM_DATA_CHANNEL_PROFILES.len(), 4);
        assert_eq!(
            XBOX_STREAM_DATA_CHANNEL_PROFILES[3].protocol_name,
            "messageV1"
        );
        assert!(build_xbox_stream_message_handshake_payload().contains("messageV1"));
        assert_eq!(
            build_xbox_stream_post_handshake_payloads(1920, 1080).len(),
            6
        );
        assert!(build_xbox_stream_control_authorization_payload().contains("authorizationRequest"));
        assert!(build_xbox_stream_control_video_keyframe_requested_payload()
            .contains("videoKeyframeRequested"));
        assert!(build_xbox_stream_control_gamepad_changed_payload(false)
            .contains(r#""wasAdded":false"#));
        assert_eq!(
            build_xbox_stream_input_metadata_bootstrap_packet(0.0, 64).len(),
            15
        );
    }

    #[test]
    fn handshake_ack_parser_and_dimensions_are_bounded() {
        assert!(is_xbox_stream_message_handshake_ack(
            r#"{"type":"HandshakeAck"}"#
        ));
        assert!(!is_xbox_stream_message_handshake_ack("{}"));
        let payload = build_xbox_stream_dimensions_changed_payload(0, 0);
        assert!(payload.contains(r#"\"horizontal\":1"#));
        assert!(payload.contains(r#"\"vertical\":1"#));
    }

    #[test]
    fn parses_titleinfo_transaction_and_builds_transaction_complete() {
        let title_msg = r#"{"type":"Message","target":"/streaming/properties/titleinfo","content":"{\"titleid\":\"1b849b2f\"}"}"#;
        assert_eq!(
            parse_xbox_stream_message_event(title_msg),
            Some(XboxStreamMessageEvent::TitleInfo {
                title_id_hex: "1b849b2f".to_string(),
                title_id: Some(0x1b84_9b2f),
            })
        );

        let tx_msg = r#"{"type":"TransactionStart","id":"tx-1","target":"/streaming/systemUi/messages/ShowVirtualKeyboard","content":"{}"}"#;
        assert_eq!(
            parse_xbox_stream_message_event(tx_msg),
            Some(XboxStreamMessageEvent::TransactionStart {
                id: "tx-1".to_string(),
                target: "/streaming/systemUi/messages/ShowVirtualKeyboard".to_string(),
                content: "{}".to_string(),
            })
        );

        let complete = build_xbox_stream_text_input_transaction("tx-1", "hello");
        let parsed: serde_json::Value = serde_json::from_str(&complete).unwrap();
        assert_eq!(parsed["type"], "TransactionComplete");
        assert_eq!(parsed["id"], "tx-1");
        assert!(parsed["content"].as_str().unwrap().contains("hello"));
    }
}
