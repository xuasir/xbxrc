//! 切入点 3 & 4：Xbox 四通道 DataChannel 协议桥、握手编排、下行事件解析与 28B 逐帧反馈队列。
//!
//! 100% 复用 `crates/xbox-streaming-protocol` 的线协议编码与解析，避免双份协议实现。

use std::collections::VecDeque;

use serde::{Deserialize, Serialize};
use xbox_streaming_protocol::{
    append_xbox_stream_input_frame_metadata, build_xbox_stream_control_authorization_payload,
    build_xbox_stream_control_gamepad_changed_payload,
    build_xbox_stream_control_video_keyframe_requested_payload,
    build_xbox_stream_dimensions_changed_payload,
    build_xbox_stream_input_metadata_bootstrap_packet, build_xbox_stream_message_handshake_payload,
    build_xbox_stream_message_transaction_complete, build_xbox_stream_post_handshake_payloads,
    build_xbox_stream_text_input_transaction, parse_xbox_stream_message_event,
    XboxStreamFrameMetadata, XboxStreamMessageEvent, XBOX_INPUT_MAX_FRAME_METADATA,
};

use crate::types::{DataChannelMessage, DataChannelState, XboxDataChannelKind};

/// 通道桥发往底层 DataChannel 的出站报文。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OutboundChannelPacket {
    pub channel: XboxDataChannelKind,
    pub is_binary: bool,
    pub payload: Vec<u8>,
}

/// 通道桥从下行 DataChannel 报文解析出的高价值事件。
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum InboundChannelEvent {
    /// `/streaming/properties/titleinfo` 当前游戏 TitleId 变更。
    TitleInfo {
        title_id_hex: String,
        title_id: Option<u32>,
    },
    /// `/streaming/systemUi/...` 等 `TransactionStart` 交互请求（虚拟键盘、系统弹窗等）。
    TransactionStart {
        id: String,
        target: String,
        content: String,
    },
    /// `input` 通道二进制下行负载（主机震动指令等）。
    InputBinary(Vec<u8>),
}

/// 4 条 Xbox 通道的握手与运行状态快照。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct XboxChannelStateSnapshot {
    pub input: DataChannelState,
    pub control: DataChannelState,
    pub chat: DataChannelState,
    pub message: DataChannelState,
    pub message_handshake_sent: bool,
    pub message_handshake_acked: bool,
    pub control_authorized: bool,
    pub input_bootstrapped: bool,
}

impl XboxChannelStateSnapshot {
    pub fn all_open(&self) -> bool {
        self.input == DataChannelState::Open
            && self.control == DataChannelState::Open
            && self.chat == DataChannelState::Open
            && self.message == DataChannelState::Open
    }
}

/// Xbox 四通道协议编排器（纯状态机，无 I/O，便于单测和双后端共享）。
pub struct XboxChannelCoordinator {
    state: XboxChannelStateSnapshot,
    viewport_width: u32,
    viewport_height: u32,
    pending_feedback: VecDeque<XboxStreamFrameMetadata>,
    feedback_max_age_ms: f64,
    prevent_resolution_drops: bool,
    dropped_expired_feedback: u64,
    gamepad_add_due_ms: Option<f64>,
    handshake_in_flight: bool,
    control_bootstrap_in_flight: bool,
    input_bootstrap_in_flight: bool,
    pending_post_handshake: Vec<OutboundChannelPacket>,
    post_handshake_in_flight: usize,
}

impl XboxChannelCoordinator {
    pub fn new(
        viewport_width: u32,
        viewport_height: u32,
        feedback_max_age_ms: u32,
        prevent_resolution_drops: bool,
    ) -> Self {
        Self {
            state: XboxChannelStateSnapshot::default(),
            viewport_width: viewport_width.max(1),
            viewport_height: viewport_height.max(1),
            pending_feedback: VecDeque::with_capacity(XBOX_INPUT_MAX_FRAME_METADATA),
            feedback_max_age_ms: f64::from(feedback_max_age_ms.max(1)),
            prevent_resolution_drops,
            dropped_expired_feedback: 0,
            gamepad_add_due_ms: None,
            handshake_in_flight: false,
            control_bootstrap_in_flight: false,
            input_bootstrap_in_flight: false,
            pending_post_handshake: Vec::new(),
            post_handshake_in_flight: 0,
        }
    }

    pub fn snapshot(&self) -> XboxChannelStateSnapshot {
        self.state
    }

    pub fn dropped_expired_feedback(&self) -> u64 {
        self.dropped_expired_feedback
    }

    pub fn set_prevent_resolution_drops(&mut self, enabled: bool) {
        self.prevent_resolution_drops = enabled;
    }

    /// 通道状态变更时自动生成必须的握手/鉴权/引导报文。
    pub fn on_channel_state(
        &mut self,
        channel: XboxDataChannelKind,
        new_state: DataChannelState,
        now_ms: f64,
    ) -> Vec<OutboundChannelPacket> {
        match channel {
            XboxDataChannelKind::Input => self.state.input = new_state,
            XboxDataChannelKind::Control => self.state.control = new_state,
            XboxDataChannelKind::Chat => self.state.chat = new_state,
            XboxDataChannelKind::Message => self.state.message = new_state,
        }

        if new_state != DataChannelState::Open {
            match channel {
                XboxDataChannelKind::Message => {
                    self.state.message_handshake_sent = false;
                    self.state.message_handshake_acked = false;
                    self.handshake_in_flight = false;
                    self.pending_post_handshake.clear();
                    self.post_handshake_in_flight = 0;
                    self.state.control_authorized = false;
                    self.state.input_bootstrapped = false;
                    self.control_bootstrap_in_flight = false;
                    self.input_bootstrap_in_flight = false;
                    self.gamepad_add_due_ms = None;
                }
                XboxDataChannelKind::Control => {
                    self.state.control_authorized = false;
                    self.control_bootstrap_in_flight = false;
                    self.gamepad_add_due_ms = None;
                }
                XboxDataChannelKind::Input => {
                    self.state.input_bootstrapped = false;
                    self.input_bootstrap_in_flight = false;
                }
                XboxDataChannelKind::Chat => {}
            }
            return Vec::new();
        }
        self.poll_startup(now_ms)
    }

    /// 复用 Browser 的 HandshakeAck 门禁与移除后 500ms 添加手柄时序。
    /// 宿主低频 tick 同时接住发送失败重试和延迟添加。
    pub fn poll_startup(&mut self, now_ms: f64) -> Vec<OutboundChannelPacket> {
        let mut out = Vec::new();
        if self.state.message == DataChannelState::Open
            && !self.state.message_handshake_sent
            && !self.handshake_in_flight
        {
            self.handshake_in_flight = true;
            out.push(OutboundChannelPacket {
                channel: XboxDataChannelKind::Message,
                is_binary: false,
                payload: build_xbox_stream_message_handshake_payload().into_bytes(),
            });
        }
        if !self.state.message_handshake_acked {
            return out;
        }
        if self.post_handshake_in_flight > 0 {
            return out;
        }
        if !self.pending_post_handshake.is_empty() {
            if self.state.message == DataChannelState::Open {
                self.post_handshake_in_flight = self.pending_post_handshake.len();
                out.extend(self.pending_post_handshake.iter().cloned());
            }
            return out;
        }
        if self.state.control == DataChannelState::Open
            && !self.state.control_authorized
            && !self.control_bootstrap_in_flight
        {
            self.control_bootstrap_in_flight = true;
            self.gamepad_add_due_ms = None;
            out.push(OutboundChannelPacket {
                channel: XboxDataChannelKind::Control,
                is_binary: false,
                payload: build_xbox_stream_control_authorization_payload().into_bytes(),
            });
            out.push(OutboundChannelPacket {
                channel: XboxDataChannelKind::Control,
                is_binary: false,
                payload: build_xbox_stream_control_gamepad_changed_payload(false).into_bytes(),
            });
            // 起点由实际发送成功的 removed 报文提交。
        }
        if self.state.input == DataChannelState::Open
            && !self.state.input_bootstrapped
            && !self.input_bootstrap_in_flight
        {
            self.input_bootstrap_in_flight = true;
            out.push(OutboundChannelPacket {
                channel: XboxDataChannelKind::Input,
                is_binary: true,
                payload: build_xbox_stream_input_metadata_bootstrap_packet(now_ms, 0),
            });
        }
        if self.state.control == DataChannelState::Open
            && self.state.control_authorized
            && !self.control_bootstrap_in_flight
            && self.gamepad_add_due_ms.is_some_and(|due| now_ms >= due)
        {
            self.gamepad_add_due_ms = None;
            out.push(OutboundChannelPacket {
                channel: XboxDataChannelKind::Control,
                is_binary: false,
                payload: build_xbox_stream_control_gamepad_changed_payload(true).into_bytes(),
            });
        }
        out
    }

    /// 启动门禁只读取已成功发送的事实，避免原生采集线程抢在 bootstrap 前发包。
    pub fn input_ready_for_gamepad_packets(&self) -> bool {
        self.state.message_handshake_acked
            && self.pending_post_handshake.is_empty()
            && self.post_handshake_in_flight == 0
            && self.state.control == DataChannelState::Open
            && self.state.control_authorized
            && !self.control_bootstrap_in_flight
            && self.state.input == DataChannelState::Open
            && self.state.input_bootstrapped
            && !self.input_bootstrap_in_flight
    }

    pub fn record_startup_send_result(
        &mut self,
        packet: &OutboundChannelPacket,
        sent: bool,
        now_ms: f64,
    ) {
        if packet.channel == XboxDataChannelKind::Input && packet.is_binary {
            self.input_bootstrap_in_flight = false;
            self.state.input_bootstrapped = sent && self.state.input == DataChannelState::Open;
            return;
        }
        if packet.channel == XboxDataChannelKind::Message {
            if let Some(index) = self.pending_post_handshake.iter().position(|p| p == packet) {
                self.post_handshake_in_flight = self.post_handshake_in_flight.saturating_sub(1);
                if sent {
                    self.pending_post_handshake.remove(index);
                }
                return;
            }
        }
        let Ok(payload) = serde_json::from_slice::<serde_json::Value>(&packet.payload) else {
            return;
        };
        match packet.channel {
            XboxDataChannelKind::Message if payload["type"] == "Handshake" => {
                self.handshake_in_flight = false;
                self.state.message_handshake_sent =
                    sent && self.state.message == DataChannelState::Open;
            }
            XboxDataChannelKind::Control if payload["message"] == "authorizationRequest" => {
                self.state.control_authorized =
                    sent && self.state.control == DataChannelState::Open;
                if !sent {
                    // 若授权首包失败，立刻释放 in_flight 标记以便后续 tick 重试，避免永久卡死。
                    self.control_bootstrap_in_flight = false;
                    self.gamepad_add_due_ms = None;
                }
            }
            XboxDataChannelKind::Control if payload["message"] == "gamepadChanged" => {
                if payload["wasAdded"] == false {
                    self.control_bootstrap_in_flight = false;
                    if sent && self.state.control_authorized {
                        self.gamepad_add_due_ms = Some(now_ms + 500.0);
                    } else {
                        self.state.control_authorized = false;
                        self.gamepad_add_due_ms = None;
                    }
                } else if !sent && self.state.control == DataChannelState::Open {
                    self.gamepad_add_due_ms = Some(now_ms);
                }
            }
            _ => {}
        }
    }

    /// 处理通道下行消息，同时返回自动补发的出站报文与结构化上行事件。
    pub fn process_channel_message(
        &mut self,
        msg: &DataChannelMessage,
    ) -> (Vec<OutboundChannelPacket>, Option<InboundChannelEvent>) {
        if msg.channel == XboxDataChannelKind::Input && msg.is_binary {
            return (
                Vec::new(),
                Some(InboundChannelEvent::InputBinary(msg.data.clone())),
            );
        }

        if msg.channel == XboxDataChannelKind::Message && !msg.is_binary {
            if let Ok(text) = std::str::from_utf8(&msg.data) {
                if let Some(event) = parse_xbox_stream_message_event(text) {
                    match event {
                        XboxStreamMessageEvent::HandshakeAck => {
                            if !self.state.message_handshake_acked {
                                self.state.message_handshake_acked = true;
                                let out: Vec<_> = build_xbox_stream_post_handshake_payloads(
                                    self.viewport_width,
                                    self.viewport_height,
                                )
                                .into_iter()
                                .map(|payload| OutboundChannelPacket {
                                    channel: XboxDataChannelKind::Message,
                                    is_binary: false,
                                    payload: payload.into_bytes(),
                                })
                                .collect();
                                self.pending_post_handshake = out.clone();
                                self.post_handshake_in_flight = out.len();
                                return (out, None);
                            }
                        }
                        XboxStreamMessageEvent::TitleInfo {
                            title_id_hex,
                            title_id,
                        } => {
                            return (
                                Vec::new(),
                                Some(InboundChannelEvent::TitleInfo {
                                    title_id_hex,
                                    title_id,
                                }),
                            );
                        }
                        XboxStreamMessageEvent::TransactionStart {
                            id,
                            target,
                            content,
                        } => {
                            return (
                                Vec::new(),
                                Some(InboundChannelEvent::TransactionStart {
                                    id,
                                    target,
                                    content,
                                }),
                            );
                        }
                        XboxStreamMessageEvent::GenericMessage { .. } => {}
                    }
                }
            }
        }
        (Vec::new(), None)
    }

    /// 处理通道下行消息（向后兼容接口，仅返回自动补发的出站报文）。
    pub fn on_channel_message(&mut self, msg: &DataChannelMessage) -> Vec<OutboundChannelPacket> {
        self.process_channel_message(msg).0
    }

    /// 视口尺寸变化时生成 `dimensionschanged` 报文。
    pub fn update_viewport(&mut self, width: u32, height: u32) -> Option<OutboundChannelPacket> {
        self.viewport_width = width.max(1);
        self.viewport_height = height.max(1);
        if self.state.message == DataChannelState::Open && self.state.message_handshake_acked {
            Some(OutboundChannelPacket {
                channel: XboxDataChannelKind::Message,
                is_binary: false,
                payload: build_xbox_stream_dimensions_changed_payload(
                    self.viewport_width,
                    self.viewport_height,
                )
                .into_bytes(),
            })
        } else {
            None
        }
    }

    /// 构建控制通道显式关键帧请求报文。
    pub fn build_control_keyframe_request(&self) -> Option<OutboundChannelPacket> {
        if self.state.control == DataChannelState::Open {
            Some(OutboundChannelPacket {
                channel: XboxDataChannelKind::Control,
                is_binary: false,
                payload: build_xbox_stream_control_video_keyframe_requested_payload().into_bytes(),
            })
        } else {
            None
        }
    }

    /// 构建控制通道手柄热插拔通知报文（`gamepadChanged`）。
    pub fn build_gamepad_changed(&self, added: bool) -> Option<OutboundChannelPacket> {
        if self.state.control == DataChannelState::Open {
            Some(OutboundChannelPacket {
                channel: XboxDataChannelKind::Control,
                is_binary: false,
                payload: build_xbox_stream_control_gamepad_changed_payload(added).into_bytes(),
            })
        } else {
            None
        }
    }

    /// 构建 `message` 通道事务完成回执报文（`TransactionComplete`）。
    pub fn build_transaction_complete(
        &self,
        id: &str,
        data: &serde_json::Value,
    ) -> Option<OutboundChannelPacket> {
        if self.state.message == DataChannelState::Open {
            Some(OutboundChannelPacket {
                channel: XboxDataChannelKind::Message,
                is_binary: false,
                payload: build_xbox_stream_message_transaction_complete(id, data).into_bytes(),
            })
        } else {
            None
        }
    }

    /// 构建 `message` 通道虚拟键盘文本输入回执报文。
    pub fn build_text_input_transaction(
        &self,
        id: &str,
        text: &str,
    ) -> Option<OutboundChannelPacket> {
        if self.state.message == DataChannelState::Open {
            Some(OutboundChannelPacket {
                channel: XboxDataChannelKind::Message,
                is_binary: false,
                payload: build_xbox_stream_text_input_transaction(id, text).into_bytes(),
            })
        } else {
            None
        }
    }

    /// 入队一张真实原帧呈现回执，等待随下一个输入包合批发送（28B/帧）。
    pub fn enqueue_frame_feedback(&mut self, metadata: XboxStreamFrameMetadata) {
        if self.pending_feedback.len() >= XBOX_INPUT_MAX_FRAME_METADATA {
            self.pending_feedback.pop_front();
        }
        self.pending_feedback.push_back(metadata);
    }

    /// 将当前待发原帧反馈（淘汰超过 `feedback_max_age_ms` 的陈旧项）附加到 38B 手柄报文上。
    pub fn attach_pending_feedback_to_gamepad_packet(
        &mut self,
        gamepad_packet: &[u8],
        now_ms: f64,
    ) -> Vec<u8> {
        while let Some(front) = self.pending_feedback.front() {
            if now_ms - front.rendered_time_ms > self.feedback_max_age_ms {
                self.pending_feedback.pop_front();
                self.dropped_expired_feedback += 1;
            } else {
                break;
            }
        }
        if self.pending_feedback.is_empty() {
            return gamepad_packet.to_vec();
        }
        if !xbox_streaming_protocol::is_xbox_input_packet(gamepad_packet) {
            return gamepad_packet.to_vec();
        }
        let batch: Vec<XboxStreamFrameMetadata> = self.pending_feedback.drain(..).collect();
        append_xbox_stream_input_frame_metadata(
            gamepad_packet,
            &batch,
            now_ms,
            self.prevent_resolution_drops,
        )
        .unwrap_or_else(|| gamepad_packet.to_vec())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn channel_open_waits_for_message_ack_before_input_and_control_bootstrap() {
        let mut coord = XboxChannelCoordinator::new(1920, 1080, 100, false);
        for channel in [
            XboxDataChannelKind::Input,
            XboxDataChannelKind::Control,
            XboxDataChannelKind::Chat,
        ] {
            assert!(coord
                .on_channel_state(channel, DataChannelState::Open, 10.0)
                .is_empty());
        }
        let handshake =
            coord.on_channel_state(XboxDataChannelKind::Message, DataChannelState::Open, 10.0);
        assert_eq!(handshake.len(), 1);
        assert!(!coord.snapshot().input_bootstrapped);
        assert!(!coord.snapshot().control_authorized);
    }

    #[test]
    fn completes_xbox_four_channel_handshake_sequence() {
        let mut coord = XboxChannelCoordinator::new(2560, 1440, 100, false);

        let msg_open =
            coord.on_channel_state(XboxDataChannelKind::Message, DataChannelState::Open, 10.0);
        assert_eq!(msg_open.len(), 1);
        assert!(String::from_utf8_lossy(&msg_open[0].payload).contains("\"Handshake\""));
        coord.record_startup_send_result(&msg_open[0], true, 10.0);

        let ack = DataChannelMessage {
            channel: XboxDataChannelKind::Message,
            is_binary: false,
            data: br#"{"type":"HandshakeAck","version":"messageV1"}"#.to_vec(),
        };
        let post = coord.on_channel_message(&ack);
        assert_eq!(post.len(), 6);
        assert!(coord.snapshot().message_handshake_acked);
        for packet in &post {
            coord.record_startup_send_result(packet, true, 11.0);
        }

        let ctrl_open =
            coord.on_channel_state(XboxDataChannelKind::Control, DataChannelState::Open, 12.0);
        assert_eq!(ctrl_open.len(), 2);
        assert!(String::from_utf8_lossy(&ctrl_open[1].payload).contains("\"wasAdded\":false"));
        for packet in &ctrl_open {
            coord.record_startup_send_result(packet, true, 12.0);
        }
        assert!(coord.poll_startup(511.0).is_empty());
        let added = coord.poll_startup(512.0);
        assert_eq!(added.len(), 1);
        assert!(String::from_utf8_lossy(&added[0].payload).contains("\"wasAdded\":true"));

        let input_open =
            coord.on_channel_state(XboxDataChannelKind::Input, DataChannelState::Open, 15.0);
        assert_eq!(input_open.len(), 1);
        assert!(input_open[0].is_binary);
        assert_eq!(input_open[0].payload.len(), 15);
    }

    #[test]
    fn ack_after_channels_open_bootstraps_once_and_retries_failed_sends() {
        let mut coord = XboxChannelCoordinator::new(1920, 1080, 100, false);
        for channel in XboxDataChannelKind::ALL {
            for packet in coord.on_channel_state(channel, DataChannelState::Open, 10.0) {
                coord.record_startup_send_result(&packet, true, 10.0);
            }
        }
        let ack = DataChannelMessage {
            channel: XboxDataChannelKind::Message,
            is_binary: false,
            data: br#"{"type":"HandshakeAck"}"#.to_vec(),
        };
        let post = coord.on_channel_message(&ack);
        assert_eq!(post.len(), 6);
        assert!(coord.poll_startup(20.0).is_empty());
        for (index, packet) in post.iter().enumerate() {
            coord.record_startup_send_result(packet, index != 0, 20.0);
        }
        assert!(!coord.input_ready_for_gamepad_packets());
        let post_retry = coord.poll_startup(21.0);
        assert_eq!(post_retry, vec![post[0].clone()]);
        coord.record_startup_send_result(&post_retry[0], true, 21.0);

        let bootstrap = coord.poll_startup(30.0);
        assert_eq!(bootstrap.len(), 3);
        assert!(!coord.snapshot().input_bootstrapped);
        assert!(!coord.snapshot().control_authorized);
        // authorization 失败、removed 成功时仍保持门禁，下一轮完整补发。
        for (index, packet) in bootstrap.iter().enumerate() {
            coord.record_startup_send_result(packet, index == 1, 30.0);
        }
        assert!(!coord.input_ready_for_gamepad_packets());
        let retry = coord.poll_startup(40.0);
        assert_eq!(retry.len(), 3);
        for packet in &retry {
            coord.record_startup_send_result(packet, true, 40.0);
        }
        assert!(coord.input_ready_for_gamepad_packets());
        coord.on_channel_state(XboxDataChannelKind::Chat, DataChannelState::Closed, 50.0);
        assert!(coord.input_ready_for_gamepad_packets());
        assert!(coord.poll_startup(539.0).is_empty());
        let added = coord.poll_startup(540.0);
        assert_eq!(added.len(), 1);
        coord.record_startup_send_result(&added[0], false, 540.0);
        let retry_added = coord.poll_startup(541.0);
        assert_eq!(retry_added, added);
        coord.record_startup_send_result(&retry_added[0], true, 541.0);
        assert!(coord.poll_startup(542.0).is_empty());
        assert!(coord.on_channel_message(&ack).is_empty());
    }

    #[test]
    fn parses_titleinfo_transaction_and_input_binary_events_and_builds_helpers() {
        let mut coord = XboxChannelCoordinator::new(1920, 1080, 100, false);
        assert!(coord.build_gamepad_changed(true).is_none());
        assert!(coord.build_text_input_transaction("tx-1", "hi").is_none());

        coord.on_channel_state(XboxDataChannelKind::Control, DataChannelState::Open, 1.0);
        coord.on_channel_state(XboxDataChannelKind::Message, DataChannelState::Open, 2.0);

        let title_msg = DataChannelMessage {
            channel: XboxDataChannelKind::Message,
            is_binary: false,
            data: br#"{"type":"Message","target":"/streaming/properties/titleinfo","content":"{\"titleid\":\"1b849b2f\"}"}"#.to_vec(),
        };
        let (out, evt) = coord.process_channel_message(&title_msg);
        assert!(out.is_empty());
        assert_eq!(
            evt,
            Some(InboundChannelEvent::TitleInfo {
                title_id_hex: "1b849b2f".to_string(),
                title_id: Some(0x1b84_9b2f),
            })
        );

        let tx_msg = DataChannelMessage {
            channel: XboxDataChannelKind::Message,
            is_binary: false,
            data: br#"{"type":"TransactionStart","id":"tx-9","target":"/streaming/systemUi/messages/ShowVirtualKeyboard","content":"{}"}"#.to_vec(),
        };
        let (out, evt) = coord.process_channel_message(&tx_msg);
        assert!(out.is_empty());
        assert_eq!(
            evt,
            Some(InboundChannelEvent::TransactionStart {
                id: "tx-9".to_string(),
                target: "/streaming/systemUi/messages/ShowVirtualKeyboard".to_string(),
                content: "{}".to_string(),
            })
        );

        let rumble_msg = DataChannelMessage {
            channel: XboxDataChannelKind::Input,
            is_binary: true,
            data: vec![0x80, 0x00, 0x01, 0x02],
        };
        let (out, evt) = coord.process_channel_message(&rumble_msg);
        assert!(out.is_empty());
        assert_eq!(
            evt,
            Some(InboundChannelEvent::InputBinary(vec![
                0x80, 0x00, 0x01, 0x02
            ]))
        );

        let gp_pkt = coord.build_gamepad_changed(false).expect("control open");
        assert_eq!(gp_pkt.channel, XboxDataChannelKind::Control);
        assert!(String::from_utf8_lossy(&gp_pkt.payload).contains("\"wasAdded\":false"));

        let tx_pkt = coord
            .build_transaction_complete("tx-9", &serde_json::json!({ "Result": "Ok" }))
            .expect("message open");
        assert_eq!(tx_pkt.channel, XboxDataChannelKind::Message);
        assert!(String::from_utf8_lossy(&tx_pkt.payload).contains("\"TransactionComplete\""));

        let text_pkt = coord
            .build_text_input_transaction("tx-9", "hello")
            .expect("message open");
        assert!(String::from_utf8_lossy(&text_pkt.payload).contains("hello"));
    }

    #[test]
    fn attaches_fresh_feedback_and_drops_expired_entries() {
        let mut coord = XboxChannelCoordinator::new(1920, 1080, 100, false);
        coord.enqueue_frame_feedback(XboxStreamFrameMetadata {
            server_data_key: 1000,
            arrival_time_ms: 10.0,
            submitted_time_ms: 11.0,
            decoded_time_ms: 14.0,
            rendered_time_ms: 16.0,
        });
        coord.enqueue_frame_feedback(XboxStreamFrameMetadata {
            server_data_key: 2000,
            arrival_time_ms: 200.0,
            submitted_time_ms: 201.0,
            decoded_time_ms: 204.0,
            rendered_time_ms: 206.0,
        });

        let mut gamepad = vec![0u8; 38];
        gamepad[..2].copy_from_slice(&2u16.to_le_bytes());
        gamepad[14] = 1;

        let merged = coord.attach_pending_feedback_to_gamepad_packet(&gamepad, 220.0);
        assert_eq!(coord.dropped_expired_feedback(), 1);
        assert_eq!(merged.len(), 67);
        assert_eq!(&merged[..2], &3u16.to_le_bytes());
    }

    #[test]
    fn authorization_request_send_failure_releases_in_flight_for_retry() {
        let mut coord = XboxChannelCoordinator::new(1920, 1080, 100, false);
        for pkt in coord.on_channel_state(XboxDataChannelKind::Message, DataChannelState::Open, 1.0)
        {
            coord.record_startup_send_result(&pkt, true, 1.0);
        }
        let ack = DataChannelMessage {
            channel: XboxDataChannelKind::Message,
            is_binary: false,
            data: br#"{"type":"HandshakeAck","version":"messageV1","id":"ack-retry"}"#.to_vec(),
        };
        for pkt in coord.on_channel_message(&ack) {
            coord.record_startup_send_result(&pkt, true, 2.0);
        }
        let batch =
            coord.on_channel_state(XboxDataChannelKind::Control, DataChannelState::Open, 3.0);
        assert_eq!(batch.len(), 2);
        // 仅首包 authorizationRequest 发送失败且调用方中止本批次后续发送
        coord.record_startup_send_result(&batch[0], false, 3.0);
        assert!(!coord.snapshot().control_authorized);

        // 下次 poll_startup 必须能重新生成 control 启动批次，不得卡死在 in_flight
        let retry = coord.poll_startup(50.0);
        assert_eq!(retry.len(), 2);
        for pkt in &retry {
            coord.record_startup_send_result(pkt, true, 50.0);
        }
        assert!(coord.snapshot().control_authorized);
    }
}
