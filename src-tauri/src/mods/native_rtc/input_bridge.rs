//! `ohmygamepad` ↔ `native_rtc` 进程内零 IPC 双向直连桥接层
//! （需同时启用 `native-rtc` 与 `native-gamepad`）。
//!
//! 职责：
//! 1. 上行：消费 `GamepadService` 的 `StreamGamepadFrame`，按 8 ms（125 Hz）合并模拟轴变化，
//!    并在数字按键边沿变化或中性复位帧时立即刷新，编码为 38 字节标准 Xbox 二进制输入包后直投
//!    `NativeRtcService::send_input_packet`（自动合批附带来自 `video_bridge` 的 28B 原帧反馈）；
//! 2. 下行：消费 `NativeRtcService` 的 `InputBinarySink` 下行二进制报文，经
//!    `decode_xbox_rumble_packet` 兼容 Pre-V8 / V8 / Legacy 三种协议并驱动 `GamepadService` 四路震动；
//! 3. 热插拔：监听 `GamepadService` 活动设备上线/离线，自动通过 `control` 通道上报 `gamepadChanged`。

use std::sync::{Arc, Weak};

use ohmygamepad::{InputOwner, LogicalPadState, RumbleEffect, RumbleSource, StreamGamepadFrame};
use parking_lot::Mutex;
use xbox_native_rtc::{
    decode_xbox_rumble_packet, encode_xbox_gamepad_input_packet, XboxGamepadInputFrame,
};

use crate::mods::gamepad::GamepadServiceRef;
use crate::mods::native_rtc::service::NativeRtcServiceRef;
use crate::mods::native_rtc::types::{InputBinarySink, NativeRtcSendInputParams};
use crate::mods::streaming::clock;

/// 模拟摇杆/扳机变化合并节流间隔（ms），与前端 125 Hz 契约一致。
const ANALOG_COALESCE_INTERVAL_MS: f64 = 8.0;

#[derive(Default)]
struct UpstreamCoalescer {
    sequence: u32,
    last_sent_at_ms: f64,
    last_digital_mask: u32,
    has_sent_any: bool,
}

impl UpstreamCoalescer {
    /// 判断本帧是否应立即发送，若应发送则分配递增序列号。
    fn next_sequence_if_due(
        &mut self,
        frame: &StreamGamepadFrame,
        sample_clock_ms: f64,
    ) -> Option<u32> {
        let digital_mask = frame.state.buttons.digital_mask();
        let digital_changed = !self.has_sent_any || digital_mask != self.last_digital_mask;
        let is_reset = frame.reset_reason.is_some();
        let interval_elapsed = !self.has_sent_any
            || (sample_clock_ms - self.last_sent_at_ms) >= ANALOG_COALESCE_INTERVAL_MS;

        if !digital_changed && !is_reset && !interval_elapsed {
            return None;
        }

        self.sequence = self.sequence.wrapping_add(1);
        self.last_sent_at_ms = sample_clock_ms;
        self.last_digital_mask = digital_mask;
        self.has_sent_any = true;
        Some(self.sequence)
    }
}

fn logical_pad_to_xbox_frame(state: &LogicalPadState) -> XboxGamepadInputFrame {
    let b = &state.buttons;
    XboxGamepadInputFrame {
        gamepad_index: 0,
        home: b.home > 0.5,
        menu: b.menu > 0.5,
        view: b.view > 0.5,
        south: b.south > 0.5,
        east: b.east > 0.5,
        west: b.west > 0.5,
        north: b.north > 0.5,
        dpad_up: b.dpad_up > 0.5,
        dpad_down: b.dpad_down > 0.5,
        dpad_left: b.dpad_left > 0.5,
        dpad_right: b.dpad_right > 0.5,
        l1: b.l1 > 0.5,
        r1: b.r1 > 0.5,
        l3: b.l3 > 0.5,
        r3: b.r3 > 0.5,
        left_stick_x: state.left_stick.x,
        left_stick_y: state.left_stick.y,
        right_stick_x: state.right_stick.x,
        right_stick_y: state.right_stick.y,
        left_trigger: state.left_trigger.max(b.l2),
        right_trigger: state.right_trigger.max(b.r2),
    }
}

struct NativeGamepadRumbleSink {
    gamepad: Weak<crate::mods::gamepad::GamepadService>,
}

impl InputBinarySink for NativeGamepadRumbleSink {
    fn on_input_binary(&self, _session_id: &str, payload: &[u8]) {
        let Some(effects) = decode_xbox_rumble_packet(payload) else {
            return;
        };
        if effects.is_empty() {
            return;
        }
        let Some(gamepad) = self.gamepad.upgrade() else {
            return;
        };
        for effect in effects {
            if effect.is_zero() {
                // 仅在当前归属串流时执行停振，避免影响非串流态 UI 触觉。
                if gamepad.current_owner() == InputOwner::Stream {
                    gamepad.stop_rumble();
                }
                continue;
            }
            let native_effect = RumbleEffect {
                start_delay_ms: effect.start_delay_ms,
                duration_ms: effect.duration_ms,
                strong_magnitude: effect.strong_magnitude,
                weak_magnitude: effect.weak_magnitude,
                left_trigger: effect.left_trigger,
                right_trigger: effect.right_trigger,
                repeat: effect.repeat,
            };
            let _ = gamepad.rumble(native_effect, RumbleSource::Game);
        }
    }
}

/// 将 `NativeRtcService` 与 `GamepadService` 双向直连。
///
/// 双向均持有 `Weak` 引用，确保退出时无循环引用泄漏。
pub fn attach_native_gamepad_pipeline(
    native_rtc: &NativeRtcServiceRef,
    gamepad: &GamepadServiceRef,
) {
    // 1. 上行：ohmygamepad StreamGamepadFrame → 38B Xbox Input → NativeRtcService
    let coalescer = Arc::new(Mutex::new(UpstreamCoalescer::default()));
    let rtc_for_frames = Arc::downgrade(native_rtc);
    gamepad.set_stream_frame_sink(Some(Arc::new(move |frame: &StreamGamepadFrame| {
        let Some(service) = rtc_for_frames.upgrade() else {
            return;
        };
        let Some(rtc_now_ms) = service.current_session_elapsed_ms() else {
            return;
        };
        let sample_clock_ms = if frame.sampled_at_ms > 0 {
            frame.sampled_at_ms as f64
        } else {
            clock::monotonic_now_ms()
        };
        let Some(seq) = coalescer
            .lock()
            .next_sequence_if_due(frame, sample_clock_ms)
        else {
            return;
        };
        let xbox_frame = logical_pad_to_xbox_frame(&frame.state);
        let packet = encode_xbox_gamepad_input_packet(seq, rtc_now_ms, &xbox_frame);
        let _ = service.send_input_packet(NativeRtcSendInputParams {
            payload: packet.to_vec(),
        });
    })));

    // 2. 下行：NativeRtcService InputBinarySink → decode_xbox_rumble_packet → GamepadService
    let rumble_sink = Arc::new(NativeGamepadRumbleSink {
        gamepad: Arc::downgrade(gamepad),
    });
    native_rtc.set_input_binary_sink(rumble_sink);

    // 3. 热插拔：GamepadService 活动设备状态翻转 → Control 通道 gamepadChanged
    let rtc_for_presence = Arc::downgrade(native_rtc);
    gamepad.set_device_presence_sink(Some(Arc::new(move |added: bool| {
        if let Some(service) = rtc_for_presence.upgrade() {
            let _ = service.send_gamepad_changed(added);
        }
    })));
}

#[cfg(test)]
mod tests {
    use super::*;
    use async_trait::async_trait;
    use ohmygamepad::{
        LogicalButtonsState, LogicalStick, NativeInputSnapshot, ResetReason, StreamGamepadFrame,
    };
    use serde_json::{json, Map, Value};
    use xbox_native_rtc::{
        DataChannelMessage, DataChannelState, MockRtcBackend, RtcEvent, XboxDataChannelKind,
    };

    use crate::error::{AppError, AppResult};
    use crate::mods::config::ConfigProvider;
    use crate::mods::gamepad::GamepadService;
    use crate::mods::native_rtc::service::NativeRtcService;
    use crate::mods::native_rtc::types::{
        NativeRtcRenderedFrameMetadata, NativeRtcReportRenderedFrameParams, NativeRtcStartParams,
    };
    use crate::mods::runtime_trace::RuntimeTraceRecorder;
    use crate::mods::streaming::{
        StreamingAnswerPayload, StreamingCancelStartupParams, StreamingCancelStartupResult,
        StreamingCloseSessionParams, StreamingCloseSessionResult, StreamingConfigSnapshot,
        StreamingDecideRecoveryParams, StreamingDecideRecoveryResult, StreamingDisplayOptionsValue,
        StreamingExchangeOfferParams, StreamingExchangeOfferResult,
        StreamingGetSessionProgressParams, StreamingListActiveSessionsParams,
        StreamingListActiveSessionsResult, StreamingPollIceParams, StreamingPollIceResult,
        StreamingProvider, StreamingSessionProgressSnapshot, StreamingStartSessionParams,
        StreamingStartSessionResult, StreamingSubmitIceParams, StreamingSubmitIceResult,
    };

    struct DummyConfigProvider;

    impl ConfigProvider for DummyConfigProvider {
        fn get_force_region_ip(&self) -> String {
            String::new()
        }
        fn get_streaming_config(&self) -> StreamingConfigSnapshot {
            StreamingConfigSnapshot {
                resolution: 720,
                xhome_resolution: 1080,
                preferred_game_language: "en-US".to_string(),
                ipv6: false,
                force_region_ip: String::new(),
                xcloud_region_name: String::new(),
                prevent_resolution_drops: false,
                xhome_bitrate_mode: "Auto".to_string(),
                xhome_bitrate: 20,
                xcloud_bitrate_mode: "Auto".to_string(),
                xcloud_bitrate: 20,
                audio_bitrate_mode: "Auto".to_string(),
                audio_bitrate: 20,
                codec: String::new(),
                polling_rate: 250,
                vibration: true,
                vibration_strength: "realistic".to_string(),
                stream_runtime_mode: "auto".to_string(),
                power_on: false,
                server_url: String::new(),
                server_username: String::new(),
                server_credential: String::new(),
                xhome_turn_fallback: false,
                enable_audio_control: false,
                video_format: String::new(),
                display_options: StreamingDisplayOptionsValue {
                    sharpness: 0,
                    saturation: 100,
                    contrast: 100,
                    brightness: 100,
                    debanding: false,
                },
                super_resolution_experimental: false,
                render_compatibility_mode: false,
            }
        }
        fn get_by_keys(&self, _keys: &[String]) -> Result<Value, String> {
            Ok(json!({}))
        }
        fn set_by_patch(&self, _patch: &Map<String, Value>) -> Result<Value, String> {
            Ok(json!({}))
        }
        fn get_groups(&self) -> Result<Value, String> {
            Ok(json!({}))
        }
    }

    struct DummyStreamingProvider;

    #[async_trait]
    impl StreamingProvider for DummyStreamingProvider {
        async fn start_session(
            &self,
            _params: StreamingStartSessionParams,
        ) -> AppResult<StreamingStartSessionResult> {
            Err(AppError::Internal("unused".to_string()))
        }
        async fn cancel_startup(
            &self,
            _params: StreamingCancelStartupParams,
        ) -> AppResult<StreamingCancelStartupResult> {
            Err(AppError::Internal("unused".to_string()))
        }
        async fn get_session_progress(
            &self,
            _params: StreamingGetSessionProgressParams,
        ) -> AppResult<Option<StreamingSessionProgressSnapshot>> {
            Ok(None)
        }
        async fn close_session(
            &self,
            _params: StreamingCloseSessionParams,
        ) -> AppResult<StreamingCloseSessionResult> {
            Ok(StreamingCloseSessionResult { closed: true })
        }
        async fn send_keepalive(&self, _session_id: String) -> AppResult<bool> {
            Ok(true)
        }
        async fn exchange_offer(
            &self,
            _params: StreamingExchangeOfferParams,
        ) -> AppResult<StreamingExchangeOfferResult> {
            Ok(StreamingExchangeOfferResult {
                answer: StreamingAnswerPayload {
                    sdp: "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n".to_string(),
                    message_type: Some("answer".to_string()),
                },
            })
        }
        async fn submit_ice(
            &self,
            _params: StreamingSubmitIceParams,
        ) -> AppResult<StreamingSubmitIceResult> {
            Ok(StreamingSubmitIceResult { accepted: true })
        }
        async fn poll_ice(
            &self,
            _params: StreamingPollIceParams,
        ) -> AppResult<StreamingPollIceResult> {
            Ok(StreamingPollIceResult {
                candidates: Vec::new(),
                configuration_pending: false,
            })
        }
        async fn list_active_sessions(
            &self,
            _params: StreamingListActiveSessionsParams,
        ) -> AppResult<StreamingListActiveSessionsResult> {
            Ok(StreamingListActiveSessionsResult {
                sessions: Vec::new(),
            })
        }
        async fn decide_recovery(
            &self,
            _params: StreamingDecideRecoveryParams,
        ) -> AppResult<StreamingDecideRecoveryResult> {
            Err(AppError::Internal("unused".to_string()))
        }
        async fn shutdown(&self) {}
    }

    #[tokio::test]
    async fn bridges_upstream_gamepad_with_feedback_coalescing_rumble_and_hotplug() {
        let trace = Arc::new(RuntimeTraceRecorder::new_with_config("off", None).unwrap());
        let config = Arc::new(DummyConfigProvider);
        let streaming = Arc::new(DummyStreamingProvider);
        let backend = Arc::new(MockRtcBackend::new());

        let native_rtc: NativeRtcServiceRef = Arc::new(NativeRtcService::with_backend(
            Arc::clone(&backend) as Arc<dyn xbox_native_rtc::NativeRtcBackend>,
            streaming,
            config.clone(),
            trace.clone(),
        ));
        // 使用 initial_enabled = false 避免单测依赖物理 HID 设备
        let gamepad: GamepadServiceRef = Arc::new(GamepadService::new_with_initial_enabled(
            None, config, trace, false,
        ));
        attach_native_gamepad_pipeline(&native_rtc, &gamepad);

        native_rtc
            .start_session(NativeRtcStartParams {
                session_id: "input-bridge-1".to_string(),
                channel: Some("xhome".to_string()),
                viewport_width: 1920,
                viewport_height: 1080,
                auto_signal: false,
                remote_answer_sdp: None,
                config: None,
            })
            .await
            .expect("start_session");

        backend.emit_event_for_latest(RtcEvent::DataChannelStateChanged {
            channel: XboxDataChannelKind::Control,
            state: DataChannelState::Open,
        });
        backend.emit_event_for_latest(RtcEvent::DataChannelStateChanged {
            channel: XboxDataChannelKind::Input,
            state: DataChannelState::Open,
        });

        backend.emit_event_for_latest(RtcEvent::DataChannelStateChanged {
            channel: XboxDataChannelKind::Message,
            state: DataChannelState::Open,
        });
        backend.emit_event_for_latest(RtcEvent::DataChannelMessage(DataChannelMessage {
            channel: XboxDataChannelKind::Message,
            is_binary: false,
            data: br#"{"type":"HandshakeAck","version":"messageV1"}"#.to_vec(),
        }));

        // 1. 排入 1 条原帧反馈，再推送首帧手柄输入：应合批为 38 + 1 + 28 = 67B
        native_rtc
            .report_rendered_frame(NativeRtcReportRenderedFrameParams {
                metadata: NativeRtcRenderedFrameMetadata {
                    server_data_key: 90_000,
                    arrival_time_ms: 0.1,
                    submitted_time_ms: 0.2,
                    decoded_time_ms: 0.3,
                    rendered_time_ms: 0.4,
                },
            })
            .expect("report_rendered_frame");

        let mut source = ohmygamepad::NativeInputController::new();
        let device = ohmygamepad::InputDeviceInfo {
            id: "source-1".to_string(),
            standard: true,
            ..Default::default()
        };
        source.ingest_hardware_snapshot(
            vec![device.clone()],
            vec![ohmygamepad::DeviceSample {
                device_id: device.id.clone(),
                state: LogicalPadState::neutral(),
                raw: None,
            }],
            90,
        );
        source.set_stream_ready(true, 95);
        let mut submit_sample = |state, at| {
            let effects = source.ingest_hardware_snapshot(
                vec![device.clone()],
                vec![ohmygamepad::DeviceSample {
                    device_id: device.id.clone(),
                    state,
                    raw: None,
                }],
                at,
            );
            gamepad.dispatch_stream_frame_for_test(effects.stream_frame.expect("采样应交付串流帧"));
        };
        let before = backend.latest_sent_messages().len();
        submit_sample(
            LogicalPadState {
                buttons: LogicalButtonsState {
                    south: 1.0,
                    ..Default::default()
                },
                left_stick: LogicalStick { x: 0.5, y: -1.0 },
                right_stick: LogicalStick::default(),
                left_trigger: 0.5,
                right_trigger: 0.0,
            },
            100,
        );

        let msgs = backend.latest_sent_messages();
        assert_eq!(msgs.len(), before + 1);
        let (ch, is_bin, payload) = msgs.last().unwrap();
        assert_eq!(*ch, XboxDataChannelKind::Input);
        assert!(*is_bin);
        assert_eq!(payload.len(), 67);
        assert_eq!(&payload[0..2], &3u16.to_le_bytes()); // Gamepad (2) | FrameMetadata (1)

        // 2. 4ms 后仅模拟摇杆微调（数字键未变）：应被 8ms 合并窗口节流
        let before_coalesce = backend.latest_sent_messages().len();
        let held = LogicalPadState {
            buttons: LogicalButtonsState {
                south: 1.0,
                ..Default::default()
            },
            left_stick: LogicalStick { x: 0.6, y: -1.0 },
            ..Default::default()
        };
        submit_sample(held, 104);
        assert_eq!(backend.latest_sent_messages().len(), before_coalesce);
        // 8ms 时同值采样把最后一次模拟轴变化送入通道；同时保持 south 持键。
        submit_sample(held, 108);
        assert_eq!(backend.latest_sent_messages().len(), before_coalesce + 1);
        let flushed = backend.latest_sent_messages();
        let (_, _, packet) = flushed.last().unwrap();
        assert_eq!(packet.len(), 38);
        assert_eq!(
            u16::from_le_bytes(packet[16..18].try_into().unwrap()) & 16,
            16
        );
        assert!(
            i16::from_le_bytes(packet[18..20].try_into().unwrap())
                > i16::from_le_bytes(payload[47..49].try_into().unwrap())
        );

        // 3. 再过 1ms 数字键边沿变化（松开 south）：必须立即刷新，不被 8ms 节流
        gamepad.dispatch_stream_frame_for_test(StreamGamepadFrame {
            state: LogicalPadState {
                buttons: LogicalButtonsState::default(),
                left_stick: LogicalStick { x: 0.6, y: -1.0 },
                ..Default::default()
            },
            sequence: 3,
            sampled_at_ms: 109,
            reset_reason: None,
        });
        assert_eq!(backend.latest_sent_messages().len(), before_coalesce + 2);

        // 4. 2ms 后携带 reset_reason 的中性帧：也必须立即刷新
        let before_reset = backend.latest_sent_messages().len();
        gamepad.dispatch_stream_frame_for_test(StreamGamepadFrame {
            state: LogicalPadState::neutral(),
            sequence: 4,
            sampled_at_ms: 111,
            reset_reason: Some(ResetReason::OwnerChanged),
        });
        assert_eq!(backend.latest_sent_messages().len(), before_reset + 1);

        // 5. 10ms 后纯模拟轴变化：超过 8ms 窗口应放行
        let before_analog = backend.latest_sent_messages().len();
        gamepad.dispatch_stream_frame_for_test(StreamGamepadFrame {
            state: LogicalPadState {
                right_stick: LogicalStick { x: -0.25, y: 0.5 },
                ..Default::default()
            },
            sequence: 5,
            sampled_at_ms: 121,
            reset_reason: None,
        });
        assert_eq!(backend.latest_sent_messages().len(), before_analog + 1);

        // 6. 下行三种格式震动报文（Pre-V8 12B / V8 13B / Legacy 14B + 零震动停振）：安全消费不 panic
        let pre_v8 = vec![128, 0, 0, 0, 80, 60, 40, 20, 25, 0, 0, 0];
        let v8 = vec![128, 0, 0, 0, 0, 80, 60, 40, 20, 25, 0, 0, 0];
        let mut legacy = vec![0u8; 14];
        legacy[0..2].copy_from_slice(&128u16.to_le_bytes());
        legacy[2..4].copy_from_slice(&512u16.to_le_bytes());
        legacy[8..10].copy_from_slice(&200u16.to_le_bytes());
        let zero_v8 = vec![128, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];

        for packet in [pre_v8, v8, legacy, zero_v8] {
            backend.emit_event_for_latest(RtcEvent::DataChannelMessage(DataChannelMessage {
                channel: XboxDataChannelKind::Input,
                is_binary: true,
                data: packet,
            }));
        }

        // 7. 设备上线/离线热插拔 → 自动通过 Control 通道发出 gamepadChanged
        let before_hotplug = backend.latest_sent_messages().len();
        gamepad.dispatch_snapshot_for_test(NativeInputSnapshot {
            active_device_id: Some("pad-1".to_string()),
            ..Default::default()
        });
        gamepad.dispatch_snapshot_for_test(NativeInputSnapshot {
            active_device_id: None,
            ..Default::default()
        });
        let after_hotplug = backend.latest_sent_messages();
        assert_eq!(after_hotplug.len(), before_hotplug + 2);
        let (ch1, _, p1) = &after_hotplug[before_hotplug];
        let (ch2, _, p2) = &after_hotplug[before_hotplug + 1];
        assert_eq!(*ch1, XboxDataChannelKind::Control);
        assert_eq!(*ch2, XboxDataChannelKind::Control);
        assert!(String::from_utf8_lossy(p1).contains("\"wasAdded\":true"));
        assert!(String::from_utf8_lossy(p2).contains("\"wasAdded\":false"));

        // 8. 菜单 Home 与常规输入共用同一编码序列；持按样本保持 Home，松开即时复位。
        let dispatch = |effects: ohmygamepad::StepEffects| {
            gamepad
                .dispatch_stream_frame_for_test(effects.stream_frame.expect("Home 应产生串流帧"));
        };
        dispatch(source.set_ui_capture("stream:menu".to_string(), true, false, 130));
        dispatch(source.set_system_home(true, 131));
        let home_start = backend.latest_sent_messages();
        let first_home = &home_start.last().unwrap().2;
        let first_sequence = u32::from_le_bytes(first_home[2..6].try_into().unwrap());
        assert_eq!(
            u16::from_le_bytes(first_home[16..18].try_into().unwrap()),
            2
        );
        dispatch(source.ingest_hardware_snapshot(Vec::new(), Vec::new(), 139));
        let held = backend.latest_sent_messages();
        let held_packet = &held.last().unwrap().2;
        assert_eq!(
            u16::from_le_bytes(held_packet[16..18].try_into().unwrap()),
            2
        );
        assert!(u32::from_le_bytes(held_packet[2..6].try_into().unwrap()) > first_sequence);
        dispatch(source.set_system_home(false, 281));
        let release = backend.latest_sent_messages();
        assert_eq!(
            u16::from_le_bytes(release.last().unwrap().2[16..18].try_into().unwrap()),
            0
        );
        dispatch(source.set_system_home(true, 300));
        dispatch(source.ingest_hardware_snapshot(Vec::new(), Vec::new(), 1299));
        assert_eq!(
            u16::from_le_bytes(
                backend.latest_sent_messages().last().unwrap().2[16..18]
                    .try_into()
                    .unwrap()
            ),
            2
        );
        dispatch(source.set_system_home(false, 1300));
        assert_eq!(
            u16::from_le_bytes(
                backend.latest_sent_messages().last().unwrap().2[16..18]
                    .try_into()
                    .unwrap()
            ),
            0
        );

        native_rtc.shutdown().await;
    }
}
