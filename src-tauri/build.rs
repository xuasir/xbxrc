use sha2::{Digest, Sha256};
use std::path::PathBuf;
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};

fn main() {
    println!("cargo:rerun-if-changed=.git/HEAD");
    println!("cargo:rerun-if-changed=build.rs");
    emit_build_metadata();
    #[cfg(feature = "native-video")]
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        let sources = [
            "src/mods/native_video/macos/surface_host.m",
            "src/mods/native_video/macos/decoder_vt.m",
            "src/mods/native_video/macos/metal_engine.m",
        ];
        for path in [
            "src/mods/native_video/macos/macos.h",
            "src/mods/native_video/macos/internal.h",
            "src/mods/native_video/macos/shaders/streaming.metal",
        ] {
            println!("cargo:rerun-if-changed={path}");
        }
        let min_os = std::env::var("MACOSX_DEPLOYMENT_TARGET")
            .ok()
            .filter(|v| !v.trim().is_empty())
            .unwrap_or_else(|| "26.0".to_owned());
        let mut build = cc::Build::new();
        for source in sources {
            println!("cargo:rerun-if-changed={source}");
            build.file(source);
        }
        build
            .flag("-fobjc-arc")
            .flag("-fblocks")
            .flag(format!("-mmacosx-version-min={min_os}"))
            .compile("hybrid_video");
        for framework in [
            "AppKit",
            "WebKit",
            "VideoToolbox",
            "CoreMedia",
            "CoreVideo",
            "QuartzCore",
            "Metal",
            "MetalFX",
        ] {
            println!("cargo:rustc-link-lib=framework={framework}");
        }
    }
    #[cfg(feature = "pure-native")]
    {
        let target = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
        if target == "macos" {
            let source = "src/shell/streaming_desktop/macos.m";
            println!("cargo:rerun-if-changed={source}");
            cc::Build::new()
                .file(source)
                .flag("-fobjc-arc")
                .flag("-fblocks")
                .flag("-mmacosx-version-min=26.0")
                .compile("streaming_desktop");
            for framework in ["Carbon", "SystemConfiguration"] {
                println!("cargo:rustc-link-lib=framework={framework}");
            }
        } else if target == "windows" {
            let source = "src/shell/streaming_desktop/windows.cpp";
            println!("cargo:rerun-if-changed={source}");
            cc::Build::new()
                .cpp(true)
                .file(source)
                // 源码含中文注释，固定 UTF-8，避免 MSVC 按本地代码页误解析。
                .flag_if_supported("/utf-8")
                .flag_if_supported("/std:c++17")
                .flag_if_supported("-std=c++17")
                .compile("streaming_desktop");
            for library in ["user32", "iphlpapi", "powrprof", "uuid"] {
                println!("cargo:rustc-link-lib={library}");
            }
        }
    }
    // Windows版本字符串从实际应用版本读取，预览版本与安装包保持一致。
    let config: serde_json::Value =
        serde_json::from_slice(&std::fs::read("tauri.conf.json").expect("app config"))
            .expect("valid app config");
    std::env::set_var(
        "CARGO_PKG_VERSION",
        config["version"].as_str().expect("app version"),
    );
    tauri_build::build();
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        // 供 Windows 库单测按名称复用 Tauri 生成的资源，应用 bin 仍沿用原链接方式。
        println!(
            "cargo:rustc-link-search=native={}",
            std::env::var("OUT_DIR").expect("build output directory")
        );
    }
}

fn emit_build_metadata() {
    let manifest_dir =
        PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").expect("manifest directory"));
    let edition_path = manifest_dir.join("../app-edition.json");
    println!("cargo:rerun-if-changed={}", edition_path.display());
    let edition: serde_json::Value =
        serde_json::from_slice(&std::fs::read(edition_path).expect("app edition manifest"))
            .expect("valid app edition manifest");
    println!(
        "cargo:rustc-env=XBX_BUILD_EDITION={}",
        if cfg!(feature = "native-video") {
            "native-wip"
        } else {
            edition["edition"].as_str().expect("edition")
        }
    );
    let app: serde_json::Value = serde_json::from_slice(
        &std::fs::read(manifest_dir.join("tauri.conf.json")).expect("app config"),
    )
    .expect("valid app config");
    println!(
        "cargo:rustc-env=XBX_APP_IDENTIFIER={}",
        if cfg!(feature = "native-video") {
            "com.xuasir.xbxrc.native-wip"
        } else {
            app["identifier"].as_str().expect("app identifier")
        }
    );
    println!(
        "cargo:rustc-env=XBX_BUILD_SOURCE_SHA256={}",
        source_fingerprint().unwrap_or_else(|| "unknown".to_owned())
    );
    println!(
        "cargo:rustc-env=XBX_BUILD_GIT_COMMIT_SHORT={}",
        git_output(&["rev-parse", "--short", "HEAD"]).unwrap_or_else(|| "unknown".to_string())
    );
    println!(
        "cargo:rustc-env=XBX_BUILD_WORKSPACE_DIRTY={}",
        git_output(&["status", "--porcelain", "--untracked-files=normal"])
            .map(|output| (!output.trim().is_empty()).to_string())
            .unwrap_or_else(|| "false".to_string())
    );
    println!(
        "cargo:rustc-env=XBX_BUILD_TIMESTAMP_UNIX_MS={}",
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|duration| duration.as_millis().to_string())
            .unwrap_or_else(|_| "0".to_string())
    );
    println!(
        "cargo:rustc-env=XBX_BUILD_CARGO_PROFILE={}",
        std::env::var("PROFILE").unwrap_or_else(|_| "unknown".to_string())
    );
}

/// 把未提交及新增源码纳入构建身份，供 fresh trace 对应用户实际测试的源码。
fn source_fingerprint() -> Option<String> {
    let root = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").ok()?)
        .parent()?
        .to_path_buf();
    let inputs = [
        "src",
        "src-tauri/src",
        "src-tauri/build.rs",
        "src-tauri/tauri.conf.json",
        "src-tauri/Cargo.toml",
        "crates",
        "Cargo.toml",
        "app-edition.json",
        ".cargo/config.toml",
        "Cargo.lock",
        "rust-toolchain.toml",
        "package.json",
        "pnpm-lock.yaml",
        "vite.config.ts",
        "tsconfig.json",
        "tsconfig.node.json",
        "tsconfig.app.json",
    ];
    let mut command = Command::new("git");
    command
        .arg("-C")
        .arg(&root)
        .args([
            "ls-files",
            "-z",
            "--cached",
            "--others",
            "--exclude-standard",
            "--",
        ])
        .args(inputs);
    let output = command.output().ok()?;
    if !output.status.success() {
        return None;
    }
    let paths = String::from_utf8(output.stdout).ok()?;
    let mut paths: Vec<_> = paths.split('\0').filter(|path| !path.is_empty()).collect();
    paths.sort_unstable();
    paths.dedup();
    let mut hash = Sha256::new();
    for relative in paths {
        let path = root.join(relative);
        println!("cargo:rerun-if-changed={}", path.display());
        hash.update((relative.len() as u64).to_le_bytes());
        hash.update(relative.as_bytes());
        match std::fs::read(&path) {
            Ok(bytes) => {
                hash.update([1]);
                hash.update((bytes.len() as u64).to_le_bytes());
                hash.update(bytes);
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => hash.update([0]),
            Err(_) => return None,
        }
    }
    // 目录监听覆盖下次构建前新增的源文件。
    for relative in ["src", "src-tauri/src", "crates"] {
        println!("cargo:rerun-if-changed={}", root.join(relative).display());
    }
    Some(format!("{:x}", hash.finalize()))
}

fn git_output(args: &[&str]) -> Option<String> {
    let output = Command::new("git").args(args).output().ok()?;
    if !output.status.success() {
        return None;
    }
    String::from_utf8(output.stdout)
        .ok()
        .map(|value| value.trim().to_string())
}
