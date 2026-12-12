use serde::Deserialize;
use serde_json::{json, Value};
use tauri::{AppHandle, Manager};

use crate::error::{AppError, AppResult};
use crate::mods::native_rtc::types::*;
use crate::AppState;

#[derive(Debug, Deserialize)]
#[serde(tag = "method", content = "params", rename_all = "camelCase")]
pub enum NativeRtcCommand {
    GetCapabilities,
    StartSession(NativeRtcStartParams),
    CloseSession(#[serde(default)] NativeRtcCloseParams),
    GetSnapshot,
    #[cfg(feature = "pure-native")]
    UpdateDesktopUi(crate::shell::streaming_desktop::DesktopUiFacts),
    UpdateControls(NativeRtcUpdateControlsParams),
    SetMicrophoneEnabled(NativeRtcSetMicParams),
    SendInputPacket(NativeRtcSendInputParams),
    SendGamepadChanged(NativeRtcGamepadChangedParams),
    SendTransaction(NativeRtcSendTransactionParams),
    SendText(NativeRtcSendTextParams),
    ReportRenderedFrame(NativeRtcReportRenderedFrameParams),
    UpdateViewport(NativeRtcUpdateViewportParams),
    RequestKeyframe(#[serde(default)] NativeRtcRequestKeyframeParams),
}

pub async fn handle_rpc(
    method: &str,
    params: Option<Value>,
    app_handle: AppHandle,
) -> AppResult<Value> {
    let state = app_handle.state::<AppState>();
    let service = state.native_rtc.clone();

    let json_cmd = match params {
        Some(p) if !p.is_null() => json!({ "method": method, "params": p }),
        _ => json!({ "method": method }),
    };

    let command: NativeRtcCommand = serde_json::from_value(json_cmd)
        .map_err(|e| AppError::InvalidParams(format!("Invalid nativeRtc command params: {e}")))?;

    match command {
        NativeRtcCommand::GetCapabilities => Ok(serde_json::to_value(service.capabilities())?),
        NativeRtcCommand::StartSession(payload) => {
            Ok(serde_json::to_value(service.start_session(payload).await?)?)
        }
        NativeRtcCommand::CloseSession(payload) => {
            Ok(serde_json::to_value(service.close_session(payload)?)?)
        }
        #[cfg(feature = "pure-native")]
        NativeRtcCommand::UpdateDesktopUi(facts) => {
            let host = app_handle.state::<crate::shell::streaming_desktop::DesktopStreamHost>();
            let overlay = host.update_ui(facts).map_err(AppError::Streaming)?;
            Ok(json!({ "state": overlay }))
        }
        NativeRtcCommand::GetSnapshot => Ok(serde_json::to_value(service.snapshot())?),
        NativeRtcCommand::UpdateControls(payload) => {
            Ok(serde_json::to_value(service.update_controls(payload)?)?)
        }
        NativeRtcCommand::SetMicrophoneEnabled(payload) => Ok(serde_json::to_value(
            service.set_microphone_enabled(payload.enabled)?,
        )?),
        NativeRtcCommand::SendInputPacket(payload) => {
            let accepted = service.send_input_packet(payload)?;
            Ok(json!({ "accepted": accepted }))
        }
        NativeRtcCommand::SendGamepadChanged(payload) => {
            let sent = service.send_gamepad_changed(payload.added)?;
            Ok(json!({ "sent": sent }))
        }
        NativeRtcCommand::SendTransaction(payload) => {
            let sent = service.send_transaction(payload)?;
            Ok(json!({ "sent": sent }))
        }
        NativeRtcCommand::SendText(payload) => {
            let sent = service.send_text(payload)?;
            Ok(json!({ "sent": sent }))
        }
        NativeRtcCommand::ReportRenderedFrame(payload) => {
            service.report_rendered_frame(payload)?;
            Ok(json!({ "recorded": true }))
        }
        NativeRtcCommand::UpdateViewport(payload) => {
            let sent = service.update_viewport(payload)?;
            Ok(json!({ "sent": sent }))
        }
        NativeRtcCommand::RequestKeyframe(payload) => {
            let requested = service.request_keyframe(payload)?;
            Ok(json!({ "requested": requested }))
        }
    }
}
