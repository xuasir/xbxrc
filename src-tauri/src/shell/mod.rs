use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use tauri::{AppHandle, Manager};
use tauri_plugin_keepawake::TauriPluginKeepawakeExt;
use tokio::sync::RwLock;

use crate::error::{AppError, AppResult};
use crate::mods;
use crate::mods::auth::events as auth_events;

pub mod cli;
pub mod rpc;
pub mod state;
#[cfg(feature = "pure-native")]
pub mod streaming_desktop;
pub mod window;

pub use cli::parse_startup_flags;
pub use state::{AppState, StartupFlagsState};
pub use window::build_external_link_patch_script;

#[cfg(target_os = "macos")]
pub use window::handle_macos_window_event;

pub async fn init_services(app: &mut tauri::App) -> AppResult<()> {
    log::info!("Starting application initialization...");

    let startup_flags = load_startup_flags(app).await?;

    let state = build_services(app, startup_flags.clone()).await?;
    state.runtime_trace.record_event(
        "gamepad-shell",
        "initServicesBuilt",
        None,
        serde_json::json!({
            "fullscreen": state.startup_flags.read().await.fullscreen,
        }),
    );

    bind_background_tasks(app.handle(), &state).await?;
    log::info!("Application initialization completed.");

    Ok(())
}

async fn load_startup_flags(app: &tauri::App) -> AppResult<Arc<RwLock<StartupFlagsState>>> {
    let mut flags = parse_startup_flags();
    let app_handle = app.handle();

    let config_service = mods::config::ConfigService::new(app_handle.clone());

    let keys = vec!["fullscreen".to_string(), "background_keepalive".to_string()];

    match config_service.get_by_keys(&keys) {
        Ok(config_values) => {
            let cfg_fullscreen = config_values
                .get("fullscreen")
                .and_then(|value| value.as_bool())
                .unwrap_or_else(|| {
                    log::warn!("Config 'fullscreen' missing or invalid, using default: false");
                    false
                });
            flags.fullscreen = flags.fullscreen || cfg_fullscreen;
        }
        Err(error) => {
            log::warn!("Failed to load startup config values: {}", error);
        }
    }

    Ok(Arc::new(RwLock::new(flags)))
}

async fn build_services(
    app: &mut tauri::App,
    startup_flags: Arc<RwLock<StartupFlagsState>>,
) -> AppResult<AppState> {
    let app_handle = app.handle();
    let is_quitting = Arc::new(AtomicBool::new(false));

    let config_service = Arc::new(mods::config::ConfigService::new(app_handle.clone()));
    let config_provider: mods::config::ConfigProviderRef = config_service.clone();

    let (runtime_trace_mode, runtime_trace_dimensions) = {
        let stored = config_service
            .get_by_keys(&[
                "runtime_trace_mode".to_string(),
                "runtime_trace_dimensions".to_string(),
                "diagnostics_lightweight".to_string(),
            ])
            .ok()
            .unwrap_or_default();
        let stored_mode = stored
            .get("runtime_trace_mode")
            .and_then(|v| v.as_str())
            .map(std::string::ToString::to_string)
            .unwrap_or_else(|| mods::runtime_trace::default_stored_trace_mode());
        let dimensions = if cfg!(debug_assertions) {
            std::env::var("XBX_TRACE_DIMENSIONS")
                .ok()
                .filter(|value| !value.trim().is_empty())
                .or_else(|| {
                    stored
                        .get("runtime_trace_dimensions")
                        .and_then(|value| value.as_str())
                        .map(std::string::ToString::to_string)
                })
        } else {
            None
        };
        (
            mods::runtime_trace::effective_runtime_trace_mode(&stored_mode),
            dimensions,
        )
    };

    // 开发日志随当前源码 checkout 保存；发行版使用运行期应用目录。
    #[cfg(debug_assertions)]
    let app_log_dir = None;
    #[cfg(not(debug_assertions))]
    let app_log_dir = app_handle.path().app_log_dir().ok();
    let trace_root = mods::runtime_trace::resolve_trace_root_dir(app_log_dir);
    mods::runtime_trace::set_trace_root_dir(trace_root);

    let runtime_trace = {
        let build_recorder = |mode: &str, dimensions: Option<&str>| {
            mods::runtime_trace::RuntimeTraceRecorder::new_with_config(mode, dimensions)
        };
        match build_recorder(&runtime_trace_mode, runtime_trace_dimensions.as_deref()) {
            Ok(recorder) => Arc::new(recorder),
            Err(error) => {
                log::warn!(
                    "Runtime trace init failed (mode={runtime_trace_mode}): {error}; fallback to off"
                );
                Arc::new(build_recorder("off", None).map_err(|error| {
                    AppError::Internal(format!("Failed to init runtime trace: {error}"))
                })?)
            }
        }
    };
    runtime_trace.apply_lightweight(
        config_service
            .get_by_keys(&["diagnostics_lightweight".into()])
            .ok()
            .and_then(|config| config["diagnostics_lightweight"].as_bool())
            .unwrap_or(false),
    );
    if let Some(path) = runtime_trace.path() {
        log::info!(
            "Runtime trace recorder initialized at {} (mode={})",
            path.display(),
            runtime_trace.trace_mode()
        );
    } else {
        log::info!(
            "Runtime trace file logging disabled (mode={})",
            runtime_trace.trace_mode()
        );
    }

    if runtime_trace.disk_enabled() {
        runtime_trace.record_state(
            "app",
            "runtimeBuildInfo",
            None,
            serde_json::json!({
                "buildFingerprint": crate::build_info::current_build_fingerprint(),
            }),
        );
    }

    let auth_service = Arc::new(mods::auth::AuthService::new(
        app_handle.clone(),
        config_provider.clone(),
        runtime_trace.clone(),
    ));
    let auth_provider: mods::auth::AuthProviderRef = auth_service.clone();

    let data_service = Arc::new(mods::data::DataService::new(
        app_handle.clone(),
        auth_provider.clone(),
        config_provider.clone(),
        runtime_trace.clone(),
    ));
    let streaming_service = Arc::new(mods::streaming::StreamingService::new(
        app_handle.clone(),
        auth_provider.clone(),
        config_provider.clone(),
        data_service.clone(),
        runtime_trace.clone(),
    ));
    #[cfg(feature = "native-rtc")]
    let native_rtc_service: mods::native_rtc::NativeRtcServiceRef = {
        let service = Arc::new(mods::native_rtc::NativeRtcService::new(
            app_handle.clone(),
            streaming_service.clone(),
            config_provider.clone(),
            runtime_trace.clone(),
        ));
        service.spawn_config_watcher();
        service
    };
    #[cfg(all(feature = "native-rtc", feature = "native-video"))]
    if let Some(video_sessions) = app_handle.try_state::<mods::native_video::Sessions>() {
        mods::native_rtc::attach_native_video_pipeline(&native_rtc_service, &video_sessions);
    }

    let app_state_service: mods::app_state::AppStateProviderRef =
        Arc::new(mods::app_state::AppStateService::new(
            app_handle.clone(),
            auth_provider.clone(),
            startup_flags.clone(),
        ));
    #[cfg(feature = "native-gamepad")]
    let gamepad_service: mods::gamepad::GamepadServiceRef = {
        // 原生手柄随应用启动，UI 与串流共用同一采样底座。
        let initial_enabled = true;
        let service = Arc::new(mods::gamepad::GamepadService::new_with_initial_enabled(
            Some(app_handle.clone()),
            config_provider.clone(),
            runtime_trace.clone(),
            initial_enabled,
        ));
        service.spawn_config_watcher();
        service
    };
    #[cfg(all(feature = "native-rtc", feature = "native-gamepad"))]
    mods::native_rtc::attach_native_gamepad_pipeline(&native_rtc_service, &gamepad_service);
    let updater_service = Arc::new(mods::updater::UpdaterService::new(app_handle.clone()));

    let state = AppState {
        app_state: app_state_service,
        auth: auth_provider,
        config: config_provider,
        data: data_service,
        #[cfg(feature = "native-gamepad")]
        gamepad: gamepad_service,
        streaming: streaming_service,
        #[cfg(feature = "native-rtc")]
        native_rtc: native_rtc_service,
        runtime_trace,
        updater: updater_service,
        startup_flags,
        is_quitting,
    };

    app.manage(state.clone());

    if let Some(main_window) = app_handle.get_webview_window("main") {
        let fullscreen = state.startup_flags.read().await.fullscreen;
        let _ = main_window.set_fullscreen(fullscreen);
    }

    Ok(state)
}

async fn bind_background_tasks(app_handle: &AppHandle, state: &AppState) -> AppResult<()> {
    let auth = state.auth.clone();
    let app_handle_clone = app_handle.clone();
    tauri::async_runtime::spawn(async move {
        // 启动恢复按主机凭据需求检查，Web-only 身份也能续期串流凭据。
        let _ = auth.check_authentication().await;
        let auth_state = auth.get_state();
        if auth_state.is_authenticated {
            let _ = auth_events::emit_session_ready(
                &app_handle_clone,
                &auth_state.provider,
                auth_state.app_level,
            );
        }
    });

    #[cfg(feature = "pure-native")]
    {
        streaming_desktop::DesktopStreamHost::install(app_handle);
        let app = app_handle.clone();
        state
            .gamepad
            .set_shortcut_sink(Some(Arc::new(move |target| {
                app.try_state::<streaming_desktop::DesktopStreamHost>()
                    .is_some_and(|host| {
                        host.wake_menu(if target == ohmygamepad::ShortcutTarget::Diagnostics {
                            "diagnostics"
                        } else {
                            "menu"
                        })
                    })
            })));
    }

    Ok(())
}

pub async fn terminate(app_handle: &AppHandle) {
    log::info!("Starting application termination...");

    let Some(state) = app_handle.try_state::<AppState>() else {
        let _ = app_handle.tauri_plugin_keepawake().stop(app_handle);
        log::warn!("AppState is not available during terminate, skipped runtime shutdown.");
        return;
    };

    if state
        .is_quitting
        .compare_exchange(false, true, Ordering::Relaxed, Ordering::Relaxed)
        .is_err()
    {
        log::info!("Termination already in progress, skipping duplicated request.");
        return;
    }

    state.runtime_trace.record_event(
        "app",
        "terminateRequested",
        None,
        serde_json::json!({
            "source": "shell",
        }),
    );

    #[cfg(feature = "native-rtc")]
    state.native_rtc.shutdown().await;
    #[cfg(feature = "native-gamepad")]
    state.gamepad.shutdown();
    state.streaming.shutdown().await;
    #[cfg(feature = "pure-native")]
    if let Some(host) = app_handle.try_state::<streaming_desktop::DesktopStreamHost>() {
        host.shutdown();
    }

    let _ = app_handle.tauri_plugin_keepawake().stop(app_handle);

    state.runtime_trace.record_event(
        "app",
        "terminateCompleted",
        None,
        serde_json::json!({
            "source": "shell",
        }),
    );

    log::info!("Application termination completed.");
}
