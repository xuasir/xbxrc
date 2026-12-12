# PC 原生 WebRTC 接收与传输链路重设计落地报告

2026-12-12 · 本轮按 [RFC](../rfcs/2026-12-12-pc-native-webrtc-redesign.md) 完成 PC 原生 WebRTC 接收与传输链路（`crates/xbox-native-rtc` 与 `src-tauri/src/mods/native_rtc`）的 M0–M4 全量工程落地与本机自动化验证。全链路以固定预编译桌面 `libwebrtc` 保底传输与抗弱网能力，通过极薄 C ABI 透传型 `VideoDecoder` 直接向 `native_video` 输出完整 H.264 编码帧与 `PacketInfos`，保留全部 6 处可控切入点并严格维持默认保守策略，同时对 `main` 默认 Browser 构建保持零侵入隔离。

## 交付清单

### 1. 预编译 `libwebrtc` 供应链固化（M0）
- 清单与解析脚本：`crates/xbox-native-rtc/webrtc-manifest.json`、`scripts/resolve-desktop-libwebrtc.sh`。
- 锁定 `livekit/rust-sdks` 发布版 `webrtc-a6e4448`（仅覆盖 macOS `arm64` 与 Windows `x64`）：
  - `webrtc-mac-arm64-release.zip` SHA-256：`60a360bf5789ba95d3291b5f6686c4356cf64592f4bd41373ee59c6f45044546`
  - `webrtc-win-x64-release.zip` SHA-256：`464c2aff2ff84f78e08c205a21cff82ef093a2532cf0bd800bb34347a0f0360c`
- 预编译二进制解压在 `target/webrtc-prebuilt/webrtc-a6e4448/`（被 `.gitignore` 忽略，不入库）。

### 2. 纯 Rust 领域核心与 6 处可控切入点（M1）
- 新增独立 crate `crates/xbox-native-rtc/`：
  - `types.rs`：Annex-B ↔ AVCC H.264 帧契约、`VideoPacketTiming`（首尾包 RTP 接收单调时间与组帧跨度）、DataChannel 与统计快照结构。
  - `controls.rs`：6 处可控切入点配置、校验（含 FieldTrials 语法检查）与默认保守契约：
    1. 编码帧出口边界：`DecoderAckMode::LightweightPlaceholder`（`2x2` I420 占位帧）+ `500 ms` 硬解失败 PLI 反压冷却。
    2. Jitter 目标与 FieldTrials：`video_jitter_min_delay_ms = None`、`audio_jitter_min_delay_ms = None`、`field_trials = ""`。
    3. SDP 策略与帧反馈：H.264 Profile 优先、不覆写码率、保留 Stereo Opus、`prevent_resolution_drops = false`。
    4. 4 条 Xbox DataChannel 协议编排（`input/control/chat/message`，复用 `xbox-streaming-protocol`）：`64 KiB` 背压高水位告警、`100 ms` 元数据过期淘汰。
    5. 可控音频模块：`microphone_enabled = false`（默认阻断录音初始化防蓝牙 HFP 降质）、`disable_audio_processing = true`、`AudioDeviceMode::SystemGuarded`。
    6. 只读六维观测与恢复账本：`250 ms` 采样、`2000 ms` `DisplayStable` 稳定窗，只读不主动干预传输层。
  - `sdp.rs`、`channels.rs`、`diagnostics.rs`、`backend.rs`：`NativeRtcBackend` / `NativeRtcSession` Trait 边界与可离线测试的 `MockRtcBackend`。

### 3. 极薄 C ABI 桥接层与 Apple Silicon 真回环（M2–M3）
- 实现 `crates/xbox-native-rtc/ffi/xbx_rtc_bridge.{h,cpp}`、`crates/xbox-native-rtc/build.rs` 与 `crates/xbox-native-rtc/src/libwebrtc_backend.rs`。
- 关键工程适配：
  - `EncodedBridgeVideoDecoder` 直接从 `libwebrtc` 提取完整 H.264 码流、`rtp_timestamp`、`is_keyframe` 及 `PacketInfos` 首尾包接收时间，回调零拷贝切片，并以轻量 `2x2` I420 占位帧维持 `libwebrtc` 内部统计与定时链路健康；收到下游解码错误时按冷却节流返回 `WEBRTC_VIDEO_CODEC_ERROR` 触发标准 PLI/FIR。
  - 预编译 `libwebrtc.a` 未包含 `webrtc::CreateBuiltinVideoEncoderFactory()`，客户端接收侧使用 `NullVideoEncoderFactory`，测试回环内置 `LoopbackH264VideoEncoderFactory`（保留 `frame.rtp_timestamp()` 并禁用 `QualityScaler` 避免初始低码率丢帧）。
  - `GuardedAudioDeviceModule` 在关麦态拦截 `InitRecording()` / `StartRecording()` 并提供 `RecordingActive()` 状态读回，支持动态安全开关麦与测试 `Dummy` 模式。
  - 支持环境变量 `XBX_RTC_LOG_LEVEL`（`verbose`/`info`/`warning`/`error`）按需开启底层 WebRTC 日志，默认静默。

### 4. Tauri 宿主接入与发行隔离（M4）
- 在 `src-tauri/src/mods/native_rtc/` 落地完整模块（`mod.rs`、`types.rs`、`events.rs`、`runtime_state.rs`、`service.rs`、`rpc.rs`、`service.test.rs`），遵循 `dev-docs/rust-mod-organization.md`。
- 通过 `src-tauri/Cargo.toml` 实现双级 feature 隔离：
  - 默认 `default = []`：不引入 `xbox-native-rtc`，Browser 主线构建完全零影响。
  - `native-rtc`：启用宿主模块、`"nativeRtc"` RPC 命名空间、Offer/ICE 信令桥接、`EncodedVideoSink` 零拷贝回调、`runtime_trace` 埋点与优雅关闭，默认使用 `MockRtcBackend` 便于离线回归。
  - `native-rtc-libwebrtc`：启用真实预编译 `libwebrtc` 静态链接的 `LibWebRtcBackend`。

### 5. `native_rtc` ↔ `native_video` 双向直连（`codex/macos-hybrid-present`）
- 在 `src-tauri/src/mods/native_video/mod.rs` 为 `Sessions` 扩展无锁外回调的只读回执观察者（`PresentReceiptObserver`）与编码帧投递入口（`submit_encoded_frame`，返回 `Submitted` / `NoActiveSession` / `DecodeFailed`）。
- 新增 `src-tauri/src/mods/native_rtc/video_bridge.rs` 并在 `shell::build_services` 中当 `native-rtc` 与 `native-hybrid` 同时启用时自动挂载：
  - **下行硬解**：Annex-B H.264 帧转为 4 字节大端 AVCC 直喂 `native_video::Sessions`；窗口未开时返回 `NoActiveSession` 不误发 PLI，仅真实硬解失败时经切入点 #1 触发冷却节流 PLI；
  - **上行 28B 反馈**：监听 `PresentReceipt`，严格过滤生成中间帧（`frame_kind != 0`）与未呈现帧，将真实原帧的 `arrival <= submitted(decode_start) <= decoded <= rendered` 平滑换算至 `native_rtc` 会话单调时钟域并自动合批到下一条手柄输入包。
- 附加验证（`codex/macos-hybrid-present`）：
  - `cargo test -p xbxrc --features "mac-hybrid,native-rtc" --lib mods::native_rtc`：2/2 通过（含 `video_bridge` 双向联调）
  - `cargo test -p xbxrc --features "mac-hybrid,native-rtc" --lib mods::native_video`：12/12 通过（零回归）
  - `cargo test -p xbxrc --features "mac-hybrid,native-rtc-libwebrtc" --lib mods::native_rtc` & `--bin xbxrc`：3/3 通过，主二进制链接通过

## 自动化验证记录

| 检查项 | 命令摘要 | 结果 |
| --- | --- | --- |
| 代码格式 | `cargo fmt -p xbox-native-rtc -p xbxrc -- --check` | 通过（0 差异） |
| 预编译包校验 | `./scripts/resolve-desktop-libwebrtc.sh --verify-only` | 通过（SHA-256 匹配） |
| `xbox-native-rtc` 离线单测 | `cargo test -p xbox-native-rtc` | 10/10 通过（0.00s） |
| Apple Silicon `libwebrtc` 实链测试 | `cargo test -p xbox-native-rtc --features libwebrtc` | 14/14 通过（~0.16s，含双 Peer H.264 + `PacketInfos` + 4 通道 + Guarded ADM + FieldTrials + 多代次启停） |
| `xbxrc` 默认 Browser 构建隔离 | `cargo check -p xbxrc --lib` & `--bin xbxrc` | 通过（零新增警告） |
| `xbxrc` 宿主集成测试（Mock） | `cargo test -p xbxrc --features native-rtc --lib mods::native_rtc` & `--bin xbxrc` | 1/1 通过，二进制检查通过（零新增警告） |
| `xbxrc` 宿主集成测试（真 `libwebrtc`） | `cargo test -p xbxrc --features native-rtc-libwebrtc --lib mods::native_rtc` & `--bin xbxrc` | 2/2 通过，二进制检查通过（零新增警告） |
| Windows x64 交叉类型检查 | `cargo check -p xbox-native-rtc --target x86_64-pc-windows-msvc` | 通过（0 错误） |

## 剩余待实机验收项

1. **真实 xHome / xCloud 串流 60 秒实测**：合入 `native_video`（`codex/macos-hybrid-present`）后在 macOS / Windows 实机跑通真流，基于 runtime trace 六维证据对 6 处切入点（如 Jitter 最小延迟、`prevent_resolution_drops`、FieldTrials 与异步硬解回执）进行有数据支撑的细调。
2. **Windows 主机 MSVC 实机链接复验**：当前已在 macOS 完成 `x86_64-pc-windows-msvc` Rust 类型检查与 `webrtc.ninja` 编译宏对齐；Windows 真机 `cl.exe` + `webrtc.lib` 静态链接需在 Windows 主机执行一次 `--features libwebrtc` 与 `--features native-rtc-libwebrtc` 实测确认。
