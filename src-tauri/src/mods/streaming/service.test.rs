use super::{
    apply_streaming_preferences, build_console_ready_snapshot, build_fallback_progress_snapshot,
    build_smartglass_ready_candidates, build_startup_diagnostic_summary_fallback,
    classify_startup_error_kind_fallback, is_startup_error_retryable_fallback,
    load_hosts_for_console_ready, map_auth_error, map_domain_progress_snapshot,
    parse_audio_bitrate_preference, parse_bitrate_preference, parse_codec_preference,
    parse_runtime_preference, power_on_home_console, startup_error_message_key, SessionFlowError,
    StreamingStartupErrorKind, StreamingStartupPhase,
};
use crate::mods::data::DataHostSummary;
use crate::mods::streaming::types::{
    StreamingConfigSnapshot, StreamingDisplayOptionsValue, StreamingRuntimeLaunchState,
    StreamingSessionPhase, StreamingSessionProgressSnapshot,
};
use serde_json::json;
use xbox_streaming::{
    policy::render::SuperResolutionRenderPreference, BitratePreference, CodecPreference,
    Config as DomainStreamingConfig, RuntimePreference,
    SessionFlowStartupErrorHint as DomainStartupErrorHint,
    SessionFlowStartupErrorKind as DomainStartupErrorKind, SessionPhase as DomainSessionPhase,
    SessionProgressSnapshot as DomainSessionProgressSnapshot,
};
use xbox_webapi::{NetworkErrorKind, WebApiError};

#[tokio::test]
async fn home_console_wake_resolves_command_identity_for_all_target_aliases() {
    let cache = tokio::sync::Mutex::new(None);
    let mut fetch_count = 0;
    let mut command_count = 0;
    for target_id in ["stream-id", "command-id", "device-id"] {
        let accepted = power_on_home_console(
            &cache,
            target_id,
            async || {
                fetch_count += 1;
                Ok(vec![
                    DataHostSummary {
                        id: Some("other-command-id".into()),
                        server_id: Some("other-stream-id".into()),
                        ..Default::default()
                    },
                    DataHostSummary {
                        id: Some("command-id".into()),
                        server_id: Some("stream-id".into()),
                        device_id: Some("device-id".into()),
                        ..Default::default()
                    },
                ])
            },
            async |command_id| {
                assert_eq!(command_id, "command-id");
                command_count += 1;
                Ok(command_count < 3)
            },
        )
        .await
        .unwrap();
        assert_eq!(accepted, command_count < 3);
    }
    assert_eq!(fetch_count, 1);
    assert_eq!(command_count, 3);
}

#[tokio::test]
async fn home_console_wake_accepts_single_identity_and_skips_empty_command_id() {
    for host in [
        DataHostSummary {
            id: Some("console-id".into()),
            ..Default::default()
        },
        DataHostSummary {
            server_id: Some("console-id".into()),
            ..Default::default()
        },
        DataHostSummary {
            device_id: Some("console-id".into()),
            ..Default::default()
        },
        DataHostSummary {
            id: Some(" \n ".into()),
            server_id: Some(" console-id ".into()),
            ..Default::default()
        },
    ] {
        let cache = tokio::sync::Mutex::new(None);
        let accepted = power_on_home_console(
            &cache,
            "console-id",
            async || Ok(vec![host]),
            async |command_id| {
                assert_eq!(command_id, "console-id");
                Ok(true)
            },
        )
        .await
        .unwrap();
        assert!(accepted);
    }
}

#[tokio::test]
async fn home_console_wake_reports_missing_target_before_sending_command() {
    let cache = tokio::sync::Mutex::new(None);
    for target_id in ["unknown-stream-id", " \n "] {
        let error = power_on_home_console(
            &cache,
            target_id,
            async || {
                Ok(vec![DataHostSummary {
                    id: Some("command-id".into()),
                    server_id: Some("stream-id".into()),
                    ..Default::default()
                }])
            },
            async |_| panic!("身份缺失应在发送命令前返回错误"),
        )
        .await
        .unwrap_err();
        let hint = error.startup_hint.unwrap();
        assert_eq!(hint.kind, DomainStartupErrorKind::Target);
        assert!(hint.retryable);
        assert_eq!(hint.diagnostic_summary, "homeCommandIdentityMissing");
    }
}

#[tokio::test]
async fn home_console_wake_preserves_query_and_command_errors() {
    let cache = tokio::sync::Mutex::new(None);
    let error = power_on_home_console(
        &cache,
        "stream-id",
        async || Err(WebApiError::http_with_code(401, "Unauthorized", "raw-response").into()),
        async |_| panic!("主机查询失败应在发送命令前返回错误"),
    )
    .await
    .unwrap_err();
    assert_eq!(error.status, Some(401));
    assert_eq!(
        error.startup_hint.unwrap().kind,
        DomainStartupErrorKind::Auth
    );
    assert!(cache.lock().await.is_none());

    let error = power_on_home_console(
        &cache,
        "stream-id",
        async || {
            Ok(vec![DataHostSummary {
                id: Some("command-id".into()),
                server_id: Some("stream-id".into()),
                ..Default::default()
            }])
        },
        async |command_id| {
            assert_eq!(command_id, "command-id");
            Err(
                WebApiError::http_with_code(400, "WaitingForServerToRegister", "raw-response")
                    .into(),
            )
        },
    )
    .await
    .unwrap_err();
    assert_eq!(error.status, Some(400));
    assert!(error.message.contains("WaitingForServerToRegister"));
}

#[tokio::test]
async fn console_ready_query_preserves_auth_failure_without_caching_it() {
    let cache = tokio::sync::Mutex::new(None);
    let error = load_hosts_for_console_ready(&cache, async || {
        Err(WebApiError::http_with_code(401, "Unauthorized", "raw-response").into())
    })
    .await
    .unwrap_err();

    assert_eq!(error.status, Some(401));
    assert!(error.body.is_none());
    assert!(!error.message.contains("raw-response"));
    let hint = error.startup_hint.unwrap();
    assert_eq!(hint.kind, DomainStartupErrorKind::Auth);
    assert!(!hint.retryable);
    let summary: serde_json::Value = serde_json::from_str(&hint.diagnostic_summary).unwrap();
    assert_eq!(summary["statusCode"], 401);
    assert_eq!(summary["serviceCode"], "Unauthorized");
    assert!(cache.lock().await.is_none());
}

#[tokio::test]
async fn console_ready_query_can_retry_network_failure_and_cache_empty_success() {
    let cache = tokio::sync::Mutex::new(None);
    let error = load_hosts_for_console_ready(&cache, async || {
        Err(WebApiError::network_kind(NetworkErrorKind::Timeout).into())
    })
    .await
    .unwrap_err();

    let hint = error.startup_hint.unwrap();
    assert_eq!(hint.kind, DomainStartupErrorKind::Network);
    assert!(hint.retryable);
    let summary: serde_json::Value = serde_json::from_str(&hint.diagnostic_summary).unwrap();
    assert_eq!(summary["networkErrorKind"], "timeout");
    assert!(cache.lock().await.is_none());

    let hosts = load_hosts_for_console_ready(&cache, async || Ok(Vec::new()))
        .await
        .unwrap();
    assert!(hosts.is_empty());

    let cached = load_hosts_for_console_ready(&cache, async || {
        panic!("成功返回的空列表应命中缓存");
    })
    .await
    .unwrap();
    assert!(cached.is_empty());
}

#[test]
fn context_request_failure_preserves_status_kind_and_safe_diagnostics() {
    use super::context::map_context_data_error;
    use crate::mods::data::DataError;
    use xbox_webapi::{NetworkErrorKind, WebApiError};

    for (source, status, kind, retryable) in [
        (
            WebApiError::http_with_code(500, "InternalError", "secret-response"),
            Some(500),
            DomainStartupErrorKind::Network,
            true,
        ),
        (
            WebApiError::http(403, "secret-response"),
            Some(403),
            DomainStartupErrorKind::Target,
            false,
        ),
        (
            WebApiError::network_kind(NetworkErrorKind::Tls),
            None,
            DomainStartupErrorKind::Network,
            true,
        ),
    ] {
        let error = map_context_data_error(DataError::request(
            source,
            "云游戏查询暂不可用，请重试".into(),
        ));
        assert_eq!(error.message, "云游戏查询暂不可用，请重试");
        assert_eq!(error.status, status);
        assert!(error.body.is_none());
        let hint = error.startup_hint.as_ref().unwrap();
        assert_eq!(hint.kind, kind);
        assert_eq!(hint.retryable, retryable);
        if let Some(status) = status {
            let summary: serde_json::Value =
                serde_json::from_str(&hint.diagnostic_summary).unwrap();
            assert_eq!(summary["statusCode"], status);
        }
        assert!(!serde_json::to_string(&error).unwrap().contains("secret"));
    }
}

#[test]
fn context_eligibility_failure_preserves_the_data_message() {
    use super::context::map_context_data_error;
    use crate::mods::data::DataError;

    let error = map_context_data_error(DataError::from("游玩资格待确认，请刷新后重试"));
    assert_eq!(error.message, "游玩资格待确认，请刷新后重试");
    let hint = error.startup_hint.unwrap();
    assert_eq!(hint.kind, DomainStartupErrorKind::Unknown);
    assert!(hint.retryable);
    assert_eq!(hint.diagnostic_summary, "{\"errorKind\":\"data\"}");
}

#[test]
fn unavailable_streaming_token_maps_to_authentication_failure() {
    for message in [
        "Streaming token is unavailable for home",
        "Streaming error: Streaming error: Streaming token is unavailable for home",
        "Streaming token is unavailable for cloud",
    ] {
        let error = SessionFlowError::message(message);
        let kind =
            classify_startup_error_kind_fallback(&StreamingStartupPhase::ResolvingContext, &error);
        assert_eq!(kind, StreamingStartupErrorKind::Auth);
        assert_eq!(
            startup_error_message_key(&kind),
            "streamPage.errors.authFailed"
        );
        assert!(!is_startup_error_retryable_fallback(&kind, &error));
    }
}

#[test]
fn credential_recovery_failure_uses_the_shared_typed_retry_and_login_policy() {
    use crate::error::AppError;
    use xbox_webapi::{NetworkErrorKind, WebApiError};
    for (error, kind, retryable) in [
        (
            AppError::Auth("refresh expired".into()),
            DomainStartupErrorKind::Auth,
            false,
        ),
        (
            AppError::WebApi(WebApiError::http(401, "rejected")),
            DomainStartupErrorKind::Auth,
            false,
        ),
        (
            AppError::WebApi(WebApiError::http(403, "forbidden")),
            DomainStartupErrorKind::Target,
            false,
        ),
        (
            AppError::WebApi(WebApiError::http(429, "limited")),
            DomainStartupErrorKind::Network,
            true,
        ),
        (
            AppError::WebApi(WebApiError::network_kind(NetworkErrorKind::Timeout)),
            DomainStartupErrorKind::Network,
            true,
        ),
        (
            AppError::WebApi(WebApiError::network_kind(NetworkErrorKind::Tls)),
            DomainStartupErrorKind::Network,
            true,
        ),
        (
            AppError::WebApi(WebApiError::parse("secret-response")),
            DomainStartupErrorKind::Unknown,
            true,
        ),
        (
            AppError::Data("secret-store-error".into()),
            DomainStartupErrorKind::Unknown,
            true,
        ),
    ] {
        let hint = map_auth_error(error).startup_hint.unwrap();
        assert_eq!(hint.kind, kind);
        assert_eq!(hint.retryable, retryable);
        assert!(!hint.diagnostic_summary.contains("secret"));
    }
}

#[test]
fn maps_http_error_with_status_and_body() {
    let error = SessionFlowError::http(503, "HTTP 503: error", Some("body".to_string()));
    assert_eq!(error.status, Some(503));
    assert_eq!(error.body.as_deref(), Some("body"));
}

#[test]
fn apply_streaming_preferences_maps_runtime_and_negotiation_fields() {
    let mut config = DomainStreamingConfig::default();
    let snapshot = StreamingConfigSnapshot {
        resolution: 1080,
        xhome_resolution: 1080,
        preferred_game_language: "en-US".to_string(),
        ipv6: false,
        force_region_ip: String::new(),
        xcloud_region_name: String::new(),
        prevent_resolution_drops: false,
        xhome_bitrate_mode: "Custom".to_string(),
        xhome_bitrate: 35,
        xcloud_bitrate_mode: "Custom".to_string(),
        xcloud_bitrate: 18,
        audio_bitrate_mode: "Custom".to_string(),
        audio_bitrate: 2,
        codec: "video/H264-42e".to_string(),
        polling_rate: 333,
        vibration: false,
        vibration_strength: "enhanced".to_string(),
        stream_runtime_mode: "rust-owned".to_string(),
        power_on: true,
        server_url: "turn:example.test:3478".to_string(),
        server_username: "user".to_string(),
        server_credential: "secret".to_string(),
        xhome_turn_fallback: true,
        enable_audio_control: true,
        video_format: "Zoom".to_string(),
        display_options: StreamingDisplayOptionsValue {
            sharpness: 5,
            saturation: 110,
            contrast: 90,
            brightness: 105,
            debanding: true,
        },
        super_resolution_experimental: true,
        render_compatibility_mode: false,
    };

    apply_streaming_preferences(&mut config, &snapshot);

    assert_eq!(config.negotiation.video_codec, CodecPreference::H264Normal);
    assert_eq!(
        config.negotiation.home_video_bitrate,
        BitratePreference::CustomKbps { kbps: 35_000 }
    );
    assert_eq!(
        config.negotiation.cloud_video_bitrate,
        BitratePreference::CustomKbps { kbps: 18_000 }
    );
    assert_eq!(
        config.negotiation.audio_bitrate,
        BitratePreference::CustomKbps { kbps: 2 }
    );
    assert_eq!(config.input.polling_rate_hz, 333);
    assert!(!config.input.vibration);
    assert!(config.session.power_on);
    assert_eq!(config.runtime.mode, RuntimePreference::RustOwned);
    assert_eq!(config.runtime.home_fallback_turn, true);
    assert!(config.render.enable_audio_control);
    assert_eq!(config.render.video_format.as_deref(), Some("Zoom"));
    assert_eq!(config.render.display_options.sharpness, 5);
    assert!(config.render.display_options.debanding);
    assert_eq!(
        config.render.super_resolution_preference,
        SuperResolutionRenderPreference::Fsr1Experimental
    );
    assert_eq!(
        config.render.pipeline_preference,
        xbox_streaming::PipelineRenderPreference::Webgl2
    );
    let mut video_snapshot = snapshot.clone();
    video_snapshot.render_compatibility_mode = true;
    apply_streaming_preferences(&mut config, &video_snapshot);
    assert_eq!(
        config.render.pipeline_preference,
        xbox_streaming::PipelineRenderPreference::Video
    );
    assert_eq!(
        config.render.super_resolution_preference,
        SuperResolutionRenderPreference::Fsr1Experimental
    );
    assert_eq!(config.render.display_options.sharpness, 5);
    assert!(config.render.display_options.debanding);
    let mut sharpen_snapshot = snapshot.clone();
    sharpen_snapshot.super_resolution_experimental = false;
    apply_streaming_preferences(&mut config, &sharpen_snapshot);
    assert_eq!(
        config.render.pipeline_preference,
        xbox_streaming::PipelineRenderPreference::Webgl2
    );
    assert_eq!(
        config.render.super_resolution_preference,
        SuperResolutionRenderPreference::Off
    );
    assert_eq!(config.render.display_options.sharpness, 5);
    assert_eq!(
        config
            .runtime
            .custom_turn
            .as_ref()
            .map(|turn| turn.url.as_str()),
        Some("turn:example.test:3478")
    );
}

#[test]
fn home_remote_play_not_ready_maps_to_host_remote_play_unavailable() {
    let error = SessionFlowError::message(
            "homeRemotePlayNotReady:targetId=console-1;powerState=On;remoteManagementEnabled=null;consoleStreamingEnabled=null;consoleAddrsCount=0;attempts=3;elapsedMs=8000;hint=hostRemotePlayUnavailable",
        );

    let phase = StreamingStartupPhase::ResolvingContext;
    let kind = classify_startup_error_kind_fallback(&phase, &error);

    assert_eq!(kind, StreamingStartupErrorKind::HostRemotePlayUnavailable);
    assert_eq!(
        startup_error_message_key(&kind),
        "streamPage.errors.hostRemotePlayUnavailable"
    );
    assert!(!is_startup_error_retryable_fallback(&kind, &error));
    assert!(build_startup_diagnostic_summary_fallback(&phase, &error)
        .contains("hint=hostRemotePlayUnavailable"));
}

#[test]
fn host_registration_retry_exhausted_maps_to_host_issue() {
    let error = SessionFlowError {
            message: "homeSessionBoundedRetryExhausted:targetId=console-1;reason=waitingForServerRegistration;retryCount=1;retryLimit=1".to_string(),
            status: None,
            body: Some(
                "Agent : ServerNeverRegistered : Server never registered with service : State WaitingForServerToRegister"
                    .to_string(),
            ),
            startup_hint: None,
        };

    let phase = StreamingStartupPhase::WaitingSessionReady;
    let kind = classify_startup_error_kind_fallback(&phase, &error);

    assert_eq!(
        kind,
        StreamingStartupErrorKind::HostRegistrationRetryExhausted
    );
    assert_eq!(
        startup_error_message_key(&kind),
        "streamPage.errors.hostRegistrationRetryExhausted"
    );
    assert!(!is_startup_error_retryable_fallback(&kind, &error));
    assert!(build_startup_diagnostic_summary_fallback(&phase, &error)
        .contains("hint=hostRegistrationRetryExhausted"));
}

#[test]
fn domain_progress_hint_maps_to_structured_progress_error() {
    let progress = map_domain_progress_snapshot(DomainSessionProgressSnapshot {
            session_id: "session-1".to_string(),
            phase: DomainSessionPhase::Failed,
            runtime_launch_state: xbox_streaming::RuntimeLaunchState::Failed,
            status_text_key: "streamPage.errors.startFailed".to_string(),
            queue_seconds: None,
            queue: None,
            error_code: Some("ServerNeverRegistered".to_string()),
            error_message: Some(
                "homeSessionBoundedRetryExhausted:targetId=console-1;reason=waitingForServerRegistration;retryCount=1;retryLimit=1"
                    .to_string(),
            ),
            error_hint: Some(DomainStartupErrorHint {
                kind: DomainStartupErrorKind::HostRegistrationRetryExhausted,
                retryable: false,
                diagnostic_summary: "targetId=console-1; reason=waitingForServerRegistration; retryCount=1; retryLimit=1; hint=hostRegistrationRetryExhausted".to_string(),
            }),
        });

    assert_eq!(
        progress
            .error
            .as_ref()
            .map(|error| error.error_kind.clone()),
        Some(StreamingStartupErrorKind::HostRegistrationRetryExhausted)
    );
    assert_eq!(
        progress
            .error
            .as_ref()
            .and_then(|error| error.bounded_retry.as_ref())
            .map(|retry| retry.retry_count),
        Some(1)
    );
    assert_eq!(
        progress.runtime_launch_state,
        StreamingRuntimeLaunchState::Failed
    );
}

#[test]
fn fallback_progress_registration_message_maps_structured_error() {
    let progress = build_fallback_progress_snapshot(StreamingSessionProgressSnapshot {
            session_id: "session-1".to_string(),
            phase: StreamingSessionPhase::Failed,
            runtime_launch_state: StreamingRuntimeLaunchState::Failed,
            status_text_key: "streamPage.errors.startFailed".to_string(),
            queue_seconds: None,
            queue: None,
            error_code: Some("ServerNeverRegistered".to_string()),
            error_message: Some(
                "homeSessionBoundedRetryExhausted:targetId=console-1;reason=waitingForServerRegistration;retryCount=1;retryLimit=1"
                    .to_string(),
            ),
            error: None,
        });

    assert_eq!(
        progress
            .error
            .as_ref()
            .map(|error| error.error_kind.clone()),
        Some(StreamingStartupErrorKind::HostRegistrationRetryExhausted)
    );
    assert_eq!(
        progress
            .error
            .as_ref()
            .and_then(|error| error.bounded_retry.as_ref())
            .map(|retry| retry.retry_limit),
        Some(1)
    );
    assert_eq!(
        progress.error.as_ref().map(|error| error.retryable),
        Some(false)
    );
}

#[test]
fn fallback_progress_without_raw_error_keeps_structured_error_empty() {
    let progress = build_fallback_progress_snapshot(StreamingSessionProgressSnapshot {
        session_id: "session-1".to_string(),
        phase: StreamingSessionPhase::WaitingSessionReady,
        runtime_launch_state: StreamingRuntimeLaunchState::Blocked,
        status_text_key: "streamPage.status.waitingSession".to_string(),
        queue_seconds: None,
        queue: None,
        error_code: None,
        error_message: None,
        error: None,
    });

    assert!(progress.error.is_none());
}

#[test]
fn fallback_progress_network_message_maps_retryable_network_error() {
    let progress = build_fallback_progress_snapshot(StreamingSessionProgressSnapshot {
        session_id: "session-1".to_string(),
        phase: StreamingSessionPhase::Recovering,
        runtime_launch_state: StreamingRuntimeLaunchState::Blocked,
        status_text_key: "streamPage.status.reconnecting".to_string(),
        queue_seconds: None,
        queue: None,
        error_code: None,
        error_message: Some("networkLost reconnecting".to_string()),
        error: None,
    });

    assert_eq!(
        progress
            .error
            .as_ref()
            .map(|error| error.error_kind.clone()),
        Some(StreamingStartupErrorKind::Network)
    );
    assert_eq!(
        progress.error.as_ref().map(|error| error.retryable),
        Some(true)
    );
}

#[test]
fn fallback_progress_session_state_timeout_maps_to_session_ready_error() {
    // monitor 在会话一直停在 Provisioning / ReadyToConnect 时会把 player_state 置为 failed，
    // 并携带 `SessionStateTimeout` 码。它不能落到 Runtime 分支，否则用户看到的是
    // 「串流播放器启动失败」，而真实原因在会话层。
    let progress = build_fallback_progress_snapshot(StreamingSessionProgressSnapshot {
        session_id: "session-1".to_string(),
        phase: StreamingSessionPhase::Failed,
        runtime_launch_state: StreamingRuntimeLaunchState::Failed,
        status_text_key: "streamPage.errors.startFailed".to_string(),
        queue_seconds: None,
        queue: None,
        error_code: Some("SessionStateTimeout".to_string()),
        error_message: Some("Streaming session stayed in ReadyToConnect for 90000ms.".to_string()),
        error: None,
    });

    let error = progress.error.expect("state timeout must surface an error");
    assert_eq!(error.error_kind, StreamingStartupErrorKind::SessionReady);
    assert_eq!(
        error.user_message_key,
        "streamPage.errors.sessionReadyFailed"
    );
    assert_eq!(error.retryable, true);
    // 诊断摘要要保留卡住的状态名，方便线上直接判断卡在 ReadyToConnect 还是 Provisioning。
    assert!(error.diagnostic_summary.contains("ReadyToConnect"));
}

#[test]
fn build_console_ready_snapshot_includes_smartglass_ready_hosts() {
    let smartglass = vec![DataHostSummary {
        id: Some("console-1".to_string()),
        power_state: Some("On".to_string()),
        remote_management_enabled: Some(true),
        console_streaming_enabled: Some(true),
        ..Default::default()
    }];
    let smartglass_ready = build_smartglass_ready_candidates(&smartglass);

    let snapshot = build_console_ready_snapshot(&smartglass, &smartglass_ready);

    assert_eq!(snapshot["smartglassCount"], json!(1));
    assert_eq!(snapshot["smartglassReadyCount"], json!(1));
    assert_eq!(
        snapshot["smartglassHosts"][0]["remoteManagementEnabled"],
        json!(true)
    );
    assert_eq!(
        snapshot["smartglassReadyConsoles"][0]["readySource"],
        json!("smartglass")
    );
}

#[test]
fn build_smartglass_ready_candidates_keeps_smartglass_only_host_ready() {
    let smartglass = vec![DataHostSummary {
        id: Some("console-2".to_string()),
        power_state: Some("On".to_string()),
        remote_management_enabled: Some(true),
        console_streaming_enabled: Some(true),
        ..Default::default()
    }];

    let smartglass_ready = build_smartglass_ready_candidates(&smartglass);

    assert_eq!(smartglass_ready.len(), 1);
    assert_eq!(smartglass_ready[0].id.as_deref(), Some("console-2"));
    assert_eq!(smartglass_ready[0].server_id.as_deref(), Some("console-2"));
    assert_eq!(smartglass_ready[0].power_state.as_deref(), Some("On"));
    assert_eq!(smartglass_ready[0].remote_management_enabled, Some(true));
    assert_eq!(
        smartglass_ready[0].ready_source.as_deref(),
        Some("smartglass")
    );
}

#[test]
fn parse_helpers_fall_back_to_auto_when_values_are_empty() {
    assert_eq!(
        parse_bitrate_preference("Auto", 20),
        BitratePreference::Auto
    );
    assert_eq!(
        parse_audio_bitrate_preference("Auto", 24),
        BitratePreference::Auto
    );
    assert_eq!(
        parse_audio_bitrate_preference("Custom", 24),
        BitratePreference::CustomKbps { kbps: 24 }
    );
    assert_eq!(parse_codec_preference(""), CodecPreference::Auto);
    assert_eq!(
        parse_codec_preference("video/H264-64"),
        CodecPreference::H264High
    );
    assert_eq!(
        parse_codec_preference("video/H264-4d"),
        CodecPreference::H264Main
    );
    assert_eq!(
        parse_codec_preference("video/H264-42e"),
        CodecPreference::H264Normal
    );
    assert_eq!(
        parse_codec_preference("video/H264-420"),
        CodecPreference::H264Low
    );
    assert_eq!(parse_runtime_preference(""), RuntimePreference::Auto);
}
