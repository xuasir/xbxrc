use std::path::PathBuf;

/// 目录按构建类型分流；开发版的 production profile 仍写当前源码 checkout。
pub fn resolve_trace_root_dir(app_log_dir: Option<PathBuf>) -> PathBuf {
    #[cfg(debug_assertions)]
    {
        let _ = app_log_dir;
        // 源码路径仅编入开发构建，工作树各自持有 runtime-logs。
        std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .expect("src-tauri manifest directory has a project parent")
            .join("runtime-logs")
    }
    #[cfg(not(debug_assertions))]
    {
        app_log_dir
            .map(|dir| dir.join("runtime-logs"))
            .unwrap_or_else(|| std::env::temp_dir().join("xbxrc").join("runtime-logs"))
    }
}

#[cfg(test)]
#[path = "trace_path_policy.test.rs"]
mod tests;
