use super::*;

#[test]
#[cfg(debug_assertions)]
fn debug_trace_root_uses_current_checkout() {
    let expected = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .unwrap()
        .join("runtime-logs");
    assert_eq!(resolve_trace_root_dir(None), expected);
    assert!(expected.is_absolute());
}

#[test]
#[cfg(debug_assertions)]
fn debug_trace_root_keeps_checkout_when_app_log_directory_is_available() {
    let app_logs = std::env::temp_dir().join("installed-app-logs");
    assert_eq!(
        resolve_trace_root_dir(Some(app_logs)),
        resolve_trace_root_dir(None)
    );
}

#[test]
#[cfg(not(debug_assertions))]
fn release_trace_root_uses_runtime_app_log_directory() {
    let app_logs = std::env::temp_dir().join("installed-app-logs");
    assert_eq!(
        resolve_trace_root_dir(Some(app_logs.clone())),
        app_logs.join("runtime-logs")
    );
}

#[test]
#[cfg(not(debug_assertions))]
fn release_trace_root_falls_back_to_runtime_temporary_directory() {
    assert_eq!(
        resolve_trace_root_dir(None),
        std::env::temp_dir().join("xbxrc").join("runtime-logs")
    );
}
