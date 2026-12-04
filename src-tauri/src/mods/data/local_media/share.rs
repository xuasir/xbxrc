use crate::mods::data::DataError;
use std::path::PathBuf;

#[cfg(target_os = "macos")]
#[path = "share_macos.rs"]
mod platform;
#[cfg(target_os = "windows")]
#[path = "share_windows.rs"]
mod platform;

pub async fn share_file(app: &tauri::AppHandle, path: PathBuf) -> Result<(), DataError> {
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    {
        #[cfg(target_os = "windows")]
        let prepared = platform::prepare(path).await.map_err(DataError::from)?;
        #[cfg(target_os = "macos")]
        let prepared = path;
        let window = app.get_webview_window("main").ok_or("分享窗口暂不可用")?;
        let (sender, receiver) = tokio::sync::oneshot::channel();
        let window_for_share = window.clone();
        window
            .run_on_main_thread(move || {
                let result = platform::show(&window_for_share, &prepared);
                let _ = sender.send(result);
            })
            .map_err(|_| "分享面板启动失败")?;
        receiver
            .await
            .map_err(|_| "分享面板已中断")?
            .map_err(DataError::from)
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        let _ = (app, path);
        Err("当前系统暂未提供文件分享面板，请使用另存为".into())
    }
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
use tauri::Manager;
