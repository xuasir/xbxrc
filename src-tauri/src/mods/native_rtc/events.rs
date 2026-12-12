use crate::mods::native_rtc::types::NativeRtcHostEvent;
use tauri::AppHandle;

pub const NATIVE_RTC_EVENT_CHANNEL: &str = "xbxrc:native-rtc:event";

pub fn emit_native_rtc_event(
    app_handle: &AppHandle,
    payload: &NativeRtcHostEvent,
) -> Result<(), String> {
    crate::event_bridge::emit(app_handle, NATIVE_RTC_EVENT_CHANNEL, payload)
}
