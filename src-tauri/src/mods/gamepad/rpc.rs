//! `gamepad` RPC 命名空间：前端瘦适配层与原生手柄运行时的全部控制入口。

use crate::error::{AppError, AppResult};
use crate::shell::state::AppState;
use ohmygamepad::{GamepadPreferences, LogicalPadState, RumbleEffect, RumbleSource};
use serde::Deserialize;
use serde_json::{json, Value};
use tauri::{AppHandle, Manager};

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SetBackgroundParams {
    is_background: Option<bool>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SetStreamReadyParams {
    ready: bool,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SetUiCaptureParams {
    key: String,
    active: bool,
    #[serde(default)]
    exclusive: bool,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SetKeyboardObservationParams {
    key: String,
    active: bool,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SetRawObservationParams {
    enabled: bool,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SelectDeviceParams {
    id: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SetKeyboardStateParams {
    state: LogicalPadState,
    ui_state: Option<LogicalPadState>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SetVirtualStateParams {
    state: LogicalPadState,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SetSystemHomeParams {
    pressed: bool,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SetEnabledParams {
    enabled: bool,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct RumbleParams {
    effect: RumbleEffect,
    source: RumbleSource,
}

fn parse_params<T: for<'de> Deserialize<'de>>(params: Option<Value>) -> AppResult<T> {
    let val = params.ok_or_else(|| AppError::InvalidParams("missing gamepad params".into()))?;
    serde_json::from_value(val)
        .map_err(|err| AppError::InvalidParams(format!("invalid gamepad params: {err}")))
}

pub async fn handle_rpc(
    method: &str,
    params: Option<Value>,
    app_handle: AppHandle,
) -> AppResult<Value> {
    let state = app_handle.state::<AppState>();
    let service = &state.gamepad;

    match method {
        "getSnapshot" => {
            let snap = service.snapshot();
            serde_json::to_value(snap)
                .map_err(|err| AppError::Internal(format!("serialize gamepad snapshot: {err}")))
        }
        "configure" => {
            let prefs: GamepadPreferences = parse_params(params)?;
            service.configure(prefs);
            Ok(Value::Null)
        }
        "syncConfig" => {
            service.sync_preferences_from_config();
            Ok(Value::Null)
        }
        "setBackground" => {
            let p: SetBackgroundParams = parse_params(params)?;
            service.set_background(p.is_background);
            Ok(Value::Null)
        }
        "setStreamReady" => {
            let p: SetStreamReadyParams = parse_params(params)?;
            service.set_stream_ready(p.ready);
            Ok(Value::Null)
        }
        "setUiCapture" => {
            let p: SetUiCaptureParams = parse_params(params)?;
            service.set_ui_capture(p.key, p.active, p.exclusive);
            Ok(Value::Null)
        }
        "setNativeKeyboardEditing" => {
            #[derive(Deserialize)]
            struct Params {
                editing: bool,
            }
            let payload: Params = parse_params(params)?;
            service.set_native_keyboard_editing(payload.editing);
            Ok(Value::Null)
        }
        "setKeyboardObservation" => {
            let p: SetKeyboardObservationParams = parse_params(params)?;
            service.set_keyboard_observation(p.key, p.active);
            Ok(Value::Null)
        }
        "setRawObservation" => {
            let p: SetRawObservationParams = parse_params(params)?;
            service.set_raw_observation(p.enabled);
            Ok(Value::Null)
        }
        "selectDevice" => {
            let p: SelectDeviceParams = parse_params(params)?;
            Ok(json!({ "selected": service.select_device(p.id) }))
        }
        "setKeyboardState" => {
            let p: SetKeyboardStateParams = parse_params(params)?;
            service.set_keyboard_state(p.state, p.ui_state);
            Ok(Value::Null)
        }
        "setVirtualState" => {
            let p: SetVirtualStateParams = parse_params(params)?;
            service.set_virtual_state(p.state);
            Ok(Value::Null)
        }
        "setSystemHome" => {
            let p: SetSystemHomeParams = parse_params(params)?;
            service.set_system_home(p.pressed);
            Ok(Value::Null)
        }
        "rumble" => {
            let p: RumbleParams = parse_params(params)?;
            let result = service.rumble(p.effect, p.source);
            serde_json::to_value(result)
                .map_err(|err| AppError::Internal(format!("serialize rumble result: {err}")))
        }
        "stopRumble" => {
            service.stop_rumble();
            Ok(Value::Null)
        }
        "rescan" => {
            service.rescan();
            Ok(Value::Null)
        }
        "setEnabled" => {
            let p: SetEnabledParams = parse_params(params)?;
            let enabled = service.set_enabled(p.enabled);
            Ok(json!({ "enabled": enabled }))
        }
        "isEnabled" => Ok(json!({ "enabled": service.is_enabled() })),
        _ => Err(AppError::InvalidParams(format!(
            "Unknown gamepad method: {method}"
        ))),
    }
}
