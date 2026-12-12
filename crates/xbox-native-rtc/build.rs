#[cfg(feature = "libwebrtc")]
use std::env;
#[cfg(feature = "libwebrtc")]
use std::fs;
#[cfg(feature = "libwebrtc")]
use std::path::{Path, PathBuf};

fn main() {
    println!("cargo:rerun-if-changed=webrtc-manifest.json");
    println!("cargo:rerun-if-changed=ffi/xbx_rtc_bridge.h");
    println!("cargo:rerun-if-changed=ffi/xbx_rtc_bridge.cpp");
    println!("cargo:rerun-if-changed=ffi/webrtc/field_trials.cc");
    println!("cargo:rerun-if-env-changed=XBX_LIBWEBRTC_DIR");

    #[cfg(feature = "libwebrtc")]
    build_libwebrtc_bridge();
}

#[cfg(feature = "libwebrtc")]
fn build_libwebrtc_bridge() {
    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR"));
    let target_os = env::var("CARGO_CFG_TARGET_OS").expect("CARGO_CFG_TARGET_OS");
    let target_arch = env::var("CARGO_CFG_TARGET_ARCH").expect("CARGO_CFG_TARGET_ARCH");

    let platform_key = match (target_os.as_str(), target_arch.as_str()) {
        ("macos", "aarch64") => "mac-arm64",
        ("windows", "x86_64") => "win-x64",
        (os, arch) => {
            panic!(
                "xbox-native-rtc --features libwebrtc 仅支持 macOS arm64 与 Windows x64，当前目标为 {os}/{arch}"
            );
        }
    };

    let manifest_path = manifest_dir.join("webrtc-manifest.json");
    let manifest_raw = fs::read_to_string(&manifest_path).expect("读取 webrtc-manifest.json 失败");
    let manifest: serde_json::Value =
        serde_json::from_str(&manifest_raw).expect("解析 webrtc-manifest.json 失败");

    let release_tag = manifest["releaseTag"]
        .as_str()
        .expect("manifest 缺少 releaseTag");
    let artifact = &manifest["artifacts"][platform_key];
    let extracted_root = artifact["extractedRoot"]
        .as_str()
        .expect("manifest 缺少 extractedRoot");
    let lib_rel = artifact["libraryRelativePath"]
        .as_str()
        .expect("manifest 缺少 libraryRelativePath");

    let sdk_root = resolve_sdk_root(&manifest_dir, release_tag, platform_key, extracted_root);
    let lib_path = sdk_root.join(lib_rel);
    let include_root = sdk_root.join("include");
    let ninja_path = sdk_root.join("webrtc.ninja");

    if !lib_path.is_file() || !include_root.is_dir() {
        panic!(
            "未找到预编译 libwebrtc SDK（期望库文件: {}）。请先运行 ./scripts/resolve-desktop-libwebrtc.sh {} 或设置 XBX_LIBWEBRTC_DIR。",
            lib_path.display(),
            platform_key
        );
    }

    let mut build = cc::Build::new();
    build
        .cpp(true)
        .file(manifest_dir.join("ffi/xbx_rtc_bridge.cpp"))
        .include(manifest_dir.join("ffi"))
        .include(&include_root)
        .include(include_root.join("third_party/abseil-cpp"))
        .include(include_root.join("third_party/libyuv/include"))
        .include(include_root.join("third_party/perfetto/include"))
        .include(include_root.join("third_party/zlib"));

    // 兼容预编译包中携带的 out-*-release/gen 目录
    if let Ok(entries) = fs::read_dir(&include_root) {
        for entry in entries.flatten() {
            let name = entry.file_name();
            let name_str = name.to_string_lossy();
            if name_str.starts_with("out-") {
                let gen_dir = entry.path().join("gen");
                if gen_dir.is_dir() {
                    build.include(&gen_dir);
                    let perfetto_gen = gen_dir.join("third_party/perfetto");
                    if perfetto_gen.is_dir() {
                        build.include(&perfetto_gen);
                    }
                    let perfetto_cfg = gen_dir.join("third_party/perfetto/build_config");
                    if perfetto_cfg.is_dir() {
                        build.include(&perfetto_cfg);
                    }
                }
            }
        }
    }

    if ninja_path.is_file() {
        apply_ninja_defines(&ninja_path, &mut build);
    } else {
        // 兜底核心宏，避免缺失 webrtc.ninja 时 ABI 不匹配
        build.define("WEBRTC_USE_H264", None);
        build.define("WEBRTC_HAVE_SCTP", None);
        build.define("WEBRTC_INCLUDE_INTERNAL_AUDIO_DEVICE", None);
        if target_os == "macos" {
            build.define("WEBRTC_POSIX", None);
            build.define("WEBRTC_MAC", None);
        } else if target_os == "windows" {
            build.define("WEBRTC_WIN", None);
        }
    }

    if target_os == "macos" {
        build
            .flag("-std=c++20")
            .flag("-fno-exceptions")
            .flag("-Wno-deprecated-declarations")
            .flag("-Wno-unused-parameter")
            .flag("-Wno-nullability-completeness");
        // 与项目 macOS 最低系统版本保持一致；若环境未指定则默认 26.0
        if env::var("MACOSX_DEPLOYMENT_TARGET").is_err() {
            build.flag("-mmacosx-version-min=26.0");
        }
    } else if target_os == "windows" {
        // 固定 Windows SDK 未打包 FieldTrials 实现，补编同版本官方源码。
        build.file(manifest_dir.join("ffi/webrtc/field_trials.cc"));
        // 桥接源码含中文注释和错误消息，固定 UTF-8，避免 MSVC 按本地代码页误解析。
        // 固定预编译 webrtc.lib 使用 /MT，桥接层必须匹配其 C++ 运行库。
        build
            .static_crt(true)
            .flag("/std:c++20")
            .flag("/utf-8")
            .flag("/EHsc")
            .flag("/DNOMINMAX")
            .flag("/DWIN32_LEAN_AND_MEAN")
            .flag("/wd4100")
            .flag("/wd4996");
    }

    build.compile("xbx_rtc_bridge");

    let lib_dir = lib_path
        .parent()
        .expect("libraryRelativePath 必须包含父目录");
    println!("cargo:rustc-link-search=native={}", lib_dir.display());
    println!("cargo:rustc-link-lib=static=webrtc");

    if target_os == "macos" {
        println!("cargo:rustc-link-lib=c++");
        for framework in [
            "Foundation",
            "CoreFoundation",
            "CoreAudio",
            "AudioToolbox",
            "CoreMedia",
            "CoreVideo",
            "VideoToolbox",
            "AVFoundation",
            "Security",
            "SystemConfiguration",
            "ApplicationServices",
            "Metal",
            "QuartzCore",
            "AppKit",
            "IOSurface",
            "IOKit",
            "CoreGraphics",
            "AudioUnit",
        ] {
            println!("cargo:rustc-link-lib=framework={framework}");
        }
    } else if target_os == "windows" {
        for sys_lib in [
            "msdmo",
            "wmcodecdspuuid",
            "dmoguids",
            "crypt32",
            "iphlpapi",
            "ole32",
            "secur32",
            "winmm",
            "ws2_32",
            "strmiids",
            "d3d11",
            "gdi32",
            "dxgi",
            "dwmapi",
            "shcore",
            "avrt",
            "oleaut32",
            "uuid",
            "user32",
            "advapi32",
        ] {
            println!("cargo:rustc-link-lib={sys_lib}");
        }
    }
}

#[cfg(feature = "libwebrtc")]
fn resolve_sdk_root(
    manifest_dir: &Path,
    release_tag: &str,
    platform_key: &str,
    extracted_root: &str,
) -> PathBuf {
    if let Ok(explicit) = env::var("XBX_LIBWEBRTC_DIR") {
        let trimmed = explicit.trim();
        if !trimmed.is_empty() {
            return PathBuf::from(trimmed);
        }
    }

    let workspace_root = manifest_dir
        .parent()
        .and_then(Path::parent)
        .expect("workspace root");
    workspace_root
        .join("target")
        .join("webrtc-prebuilt")
        .join(release_tag)
        .join(platform_key)
        .join(extracted_root)
}

#[cfg(feature = "libwebrtc")]
fn apply_ninja_defines(ninja_path: &Path, build: &mut cc::Build) {
    let Ok(content) = fs::read_to_string(ninja_path) else {
        return;
    };
    let Some(defines_line) = content.lines().find(|line| line.starts_with("defines =")) else {
        return;
    };
    let rest = defines_line.trim_start_matches("defines =").trim();
    for token in rest.split_whitespace() {
        let Some(raw) = token
            .strip_prefix("-D")
            .or_else(|| token.strip_prefix("/D"))
        else {
            continue;
        };
        if raw.contains('\\') || raw.contains('"') {
            continue;
        }
        let (key, value) = match raw.split_once('=') {
            Some((k, v)) => (k, Some(v)),
            None => (raw, None),
        };
        // 仅转发与 WebRTC / Abseil / 平台 ABI 相关的宏，避免污染宿主编译器内置宏
        let should_keep = key.starts_with("WEBRTC_")
            || key.starts_with("RTC_")
            || key.starts_with("ABSL_")
            || key.starts_with("LIBYUV_")
            || matches!(
                key,
                "NDEBUG"
                    | "CHROMIUM"
                    | "NOMINMAX"
                    | "WIN32_LEAN_AND_MEAN"
                    | "__STDC_CONSTANT_MACROS"
                    | "__STDC_FORMAT_MACROS"
            );
        if should_keep {
            build.define(key, value);
        }
    }
}
