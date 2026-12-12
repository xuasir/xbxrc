# PC 原生 WebRTC 接收与传输链路重设计 RFC

> 说明：复杂任务在执行中的里程碑、状态、决策变更、阻塞项统一记录在本 RFC 内；仅在任务完全完成后再单独产出 Report。本 RFC 与 [PC 双端原生视频链路重设计 RFC](2026-12-11-pc-native-video-pipeline-redesign.md) 及 [PC 原生手柄重设计 RFC](2026-12-11-native-gamepad-redesign.md) 共同构成 PC 全原生串流的三驾马车设计基线。

## Status

- Completion: M0–M4 工程已全量落地并通过本机自动化验证（实机 xHome/xCloud 真流取证与 Windows MSVC 实机链接待验收）
- Current State: validation-pending
- Owner: 主窗口（单窗口直接执行）
- Last Updated: 2026-12-12
- Related Docs:
  - [PC 原生串流顶层规划 RFC](2026-12-08-pc-native-streaming-top-level-plan.md)
  - [PC 双端原生视频链路重设计 RFC](2026-12-11-pc-native-video-pipeline-redesign.md)
  - [PC 原生手柄重设计 RFC](2026-12-11-native-gamepad-redesign.md)
  - [Rust/WebRTC 成熟接收闭环重评估 RFC](2026-05-19-rust-webrtc-library-reassessment.md)
  - [iOS WebRTC 预编译二进制供应链 RFC](2026-07-17-ios-webrtc-binary-supply-chain.md)
  - [main / rust 发行隔离 RFC](2026-11-02-main-rust-release-isolation.md)

---

## Background

1. **旧 `rust` 分支（`xbxengine` + `rtc 0.9.0`）的工程教训**：
   - 依赖底层 sans-io 原语自建了完整的接收状态机（RTX 重注、packet buffer、NACK 策略与维护、PLI/FIR 仲裁、H.264 bootstrap、ReferenceChain、RecoveryLedger、BWE 策略等），维护面庞大，在弱网与异常场景下反复被 `IDR 缺失 / continuation-only / feedback target pending` 打穿。
2. **当前 PC 原生化基础设施已完成关键拼图**：
   - 原生视频链路（`native_video`）已落地双端零 FFmpeg 硬解（macOS VideoToolbox / Windows Media Foundation H.264 MFT）与原生呈现/增强核心，对外仅需组好帧的 H.264 访问单元（`EncodedAccessUnit` + `PresentReceipt`）。
   - 原生手柄链路（`native-gamepad`）已定稿零 SDL3 原生采集与 Rust 业务控制器，对外仅需直连原生 DataChannel。
   - 现有 `crates/xbox-streaming` 与 `crates/xbox-streaming-protocol` 已收口 Xbox 会话建连、SDP/ICE 交换、Keepalive、4 条 DataChannel 协议及 28B 逐帧反馈 wire 编码。
3. **本轮用户明确决策**：
   - **主线选型**：采用 **`libwebrtc` 预编译静态库 + 自持极薄 C ABI（透传型 `VideoDecoder` 直喂 `native_video`）** 作为唯一首版保底主线，同时用 Rust `NativeRtcBackend` Trait 预留未来扩展口。
   - **可控切入点策略**：完整搭建 6 个可控切入点的契约、开关与观测挂点，**首版默认参数严格保持 `libwebrtc` 标准默认保底行为**，待端到端拉通并取得真实 trace 后再逐项细调。
   - **交付方式**：先落 RFC，随即完整实现并完成实机回环与双端检查。

---

## Goal

1. **快速拉起、强保底**：以固定版本预编译桌面 `libwebrtc`（macOS `arm64` + Windows `x64`）承载完整标准 WebRTC 底层（ICE/TURN、DTLS/SRTP、SCTP、RTX、NACK、Adaptive Jitter Buffer、TWCC/GCC、Opus NetEQ），严禁重写底层接收状态机。
2. **零重复解码直连 `native_video`**：通过极薄 C++ `EncodedBridgeVideoDecoder` 透传完整 H.264 帧与精确包级到达事实，免去在 `libwebrtc` 内部重写或维护第二套平台硬解器，与 `native_video` 零返工对接。
3. **预置 6 个可控切入点（默认保守保底，可按实测细调）**：
   1. **编码帧出口边界**（`EncodedBridgeVideoDecoder` + `PacketInfos` 首尾包到达时间 + 解码失败反向触发标准 PLI）；
   2. **Jitter Buffer 延迟目标与 FieldTrials 策略面**（默认空/标准值，可动态调节 `SetJitterBufferMinimumDelay` 与官方 FieldTrials）；
   3. **SDP 协商控制与 Xbox 28B 逐帧反馈/防降档策略**（统一 Rust `SdpPolicy` + 单调时钟 `serverDataKey` 反馈）；
   4. **原生 4 通道 DataChannel 高优直通**（`input/control/message/chat` 握手、优先级与 `buffered_amount` 背压观测，支持直连 `native_gamepad` 与解锁全屏直显）；
   5. **可控音频模块（`GuardedAudioDeviceModule`）**（默认关麦绝不初始化物理录音设备以防蓝牙 HFP 降质，支持按需开麦、读取 `PlayoutDelay` 与静音/音量控制）；
   6. **只读观测与六维诊断投影**（将旧 `rust` 的 `ReferenceChain`、`RecoveryLedger`、`DisplayStable` 降维为只读观测，直连 `runtime_trace`）。
4. **保持发行隔离与构建轻量化**：
   - `crates/xbox-native-rtc` 默认构建为纯 Rust 契约/协议/Mock 后端，离线秒编且双端可测；
   - 启用 `--features libwebrtc` 自动校验预编译 manifest 并静态链接真实 `libwebrtc`；
   - `src-tauri` 通过可选 `--features native-rtc` 装配 `mods/native_rtc`，不破坏 `main` Browser 稳定版的体积、依赖和离线构建链。

---

## Scope

### In Scope
- **预编译二进制供应链**：
  - `crates/xbox-native-rtc/webrtc-manifest.json`（固定 `livekit/rust-sdks` release `webrtc-a6e4448` 的 `mac-arm64` 与 `win-x64` 资产 URL、精确 SHA-256、编译宏与许可信息）；
  - `scripts/resolve-desktop-libwebrtc.sh`（开发/CI 共用下载、缓存与 SHA-256 校验脚本）。
- **核心 crate `crates/xbox-native-rtc/`**：
  - `types.rs`：跨后端 DTO、`EncodedVideoFrame`、`VideoPacketTiming`、`RtcStatsSnapshot`、`AudioPlayoutTelemetry`、`NativeRtcError`；
  - `controls.rs`：6 个可控切入点配置结构体 `RtcControlConfig`（`Default` 严格保持 `libwebrtc` 标准保守行为）及校验；
  - `sdp.rs`：纯 Rust Xbox `SdpPolicy`（H.264 profile 优先级、码率上限、`max-fs/max-mbps`、Stereo Opus、非法 ICE 过滤）；
  - `channels.rs`：基于 `crates/xbox-streaming-protocol` 的 4 通道状态机、握手编排、输入优先级与背压观测、28B `serverDataKey` 逐帧反馈打包；
  - `diagnostics.rs`：统一单调时钟、只读 `ReferenceChainObservation` / `RecoveryLedgerSummary` / `DisplayStable` 与六维健康快照；
  - `backend.rs`：`NativeRtcBackend` / `NativeRtcSession` Trait 与离线 `MockRtcBackend`；
  - `ffi/xbx_rtc_bridge.h` + `ffi/xbx_rtc_bridge.cpp` + `build.rs` + `libwebrtc_backend.rs`：极薄 C ABI `libwebrtc` 实现（含 `EncodedBridgeVideoDecoder`、`GuardedAudioDeviceModule`、FieldTrials、Jitter 目标控制、DataChannel、Stats 与双端回环测试探针）。
- **Tauri 宿主集成 `src-tauri/src/mods/native_rtc/`**：
  - 按 `dev-docs/rust-mod-organization.md` 拆分 `mod.rs`、`types.rs`、`runtime_state.rs`、`service.rs`、`rpc.rs`、`events.rs`；
  - 编排 `SessionFlowService`（信令/SDP/ICE 交换）+ `xbox-native-rtc` 会话生命周期 + `EncodedVideoSink` 对接点（对齐 `native_video` 帧契约）+ `runtime_trace` 摘要写入；
  - 通过 `src-tauri` 可选 feature `native-rtc` 装配，不污染默认 Browser 构建。

### Out of Scope
- 不在本地维护 Chromium/libwebrtc 源码编译环境；
- 不在本轮强制修改 `main` 默认 Browser 串流默认入口或发版配置；
- 不在本轮提前开启激进 FieldTrials、自定义 BWE 覆写或破坏标准 WebRTC 拥塞控制的实验策略（待实机真流采集 trace 后另轮细调）；
- 不修改 `iosapp/` Swift 侧实现。

---

## Architecture & Technical Design

### 1. 分层与唯一权威

```text
Tauri / Vue (低频命令与状态)
  └─ src-tauri/src/mods/native_rtc (宿主编排、会话代次、RPC/事件、runtime_trace)
       ├─ crates/xbox-streaming (唯一信令/Keepalive/重连权威)
       ├─ crates/xbox-streaming-protocol (4 通道 & 28B 帧反馈线协议)
       └─ crates/xbox-native-rtc (控制面、SDP 策略、6 切入点配置、只读诊断、Trait)
            └─ C ABI Bridge (ffi/xbx_rtc_bridge.cpp)
                 └─ libwebrtc 预编译核心 (唯一传输/RTX/NACK/Jitter/GCC/SCTP/NetEQ 权威)
                      ├─ EncodedBridgeVideoDecoder ──► EncodedVideoSink ──► native_video (硬解/调度/上屏)
                      ├─ GuardedAudioDeviceModule  ──► WASAPI / CoreAudio (关麦不启录音)
                      └─ usrsctp DataChannels      ──► Xbox 4 通道 / native_gamepad
```

### 2. 预编译供应链契约（固定 `webrtc-a6e4448`）

| 平台 | 资产 | SHA-256 | C++ 运行库 / 关键 GN 开关 |
| --- | --- | --- | --- |
| macOS `arm64` | `webrtc-mac-arm64-release.zip` | `60a360bf5789ba95d3291b5f6686c4356cf64592f4bd41373ee59c6f45044546` | 系统 `libc++` (`use_custom_libcxx=false`)、`rtc_use_h264=true`、`rtc_include_internal_audio_device=true`、`-std=c++20` |
| Windows `x64` | `webrtc-win-x64-release.zip` | `464c2aff2ff84f78e08c205a21cff82ef093a2532cf0bd800bb34347a0f0360c` | MSVC `/std:c++20 /EHsc`、静态 `webrtc.lib`、`rtc_use_h264=true` |

解析顺序：`XBX_WEBRTC_DIR` 环境变量 → 仓库本地缓存 `target/webrtc-prebuilt/webrtc-a6e4448/<platform>/`（可由 `scripts/resolve-desktop-libwebrtc.sh` 校验并填充）。

### 3. 6 个可控切入点及首版默认策略

| # | 切入点 | 接口与实现位置 | 首版默认值（保守保底） | 后续可细调项 |
| --- | --- | --- | --- | --- |
| 1 | 编码帧出口边界 | `EncodedBridgeVideoDecoder::Decode()` 透传 `EncodedImage` + `PacketInfos` 首尾包时间 | `DecoderAckMode::LightweightPlaceholder`（立即回调极轻 `2x2` I420 占位帧保持 `libwebrtc` 内部统计与定时健康）；硬解错误反压冷却 `500 ms` | 异步真实硬解回执模式、参考链断裂阈值 |
| 2 | Jitter 目标 & FieldTrials | `RtpReceiver::SetJitterBufferMinimumDelay()` + `webrtc::FieldTrials::Create()` | `video_jitter_min_delay_ms = None`、`audio_jitter_min_delay_ms = None`、`field_trials = ""`（100% 沿用标准默认） | 0ms 游戏直通、帧生成前瞻联动、`WebRTC-ZeroPlayoutDelay` |
| 3 | SDP 协商 & 帧反馈 | `SdpPolicy` + `XboxFrameFeedbackQueue` | H.264 优先、不强制覆写码率、保留 Stereo Opus、`prevent_resolution_drops = false` | 码率上下限、`max-fs/max-mbps`、防降档策略 |
| 4 | DataChannel 高优直通 | `XboxChannelBridge` + `buffered_amount` 背压 | 4 通道全开（`input/control/message/chat`），高水位告警 `64 KiB`，保留严格优先发送序列 | 输入发送预算与背压降采样策略 |
| 5 | 可控音频模块 | `GuardedAudioDeviceModule` 包装系统 ADM | `microphone_enabled = false`（**默认关麦不初始化物理录音，防蓝牙 HFP 降质**）、`disable_audio_processing = true`、`audio_mode = SystemDevice`（测试可切 `Dummy`） | 音频设备热切换、A/V 偏差护栏 |
| 6 | 只读观测与六维投影 | `RtcDiagnosticsTracker` + `GetStats()` | 250 ms/1 Hz 聚合，`ReferenceChain`/`RecoveryLedger`/`DisplayStable` 只读不干预底层 | 告警门限与自动恢复分级联动 |

---

## Plan

1. **M0 · 供应链固化与文档登记**：
   - 固化 `webrtc-manifest.json` 与 `scripts/resolve-desktop-libwebrtc.sh`，登记 `docs/project-task.md`。
2. **M1 · 纯 Rust 核心 crate（`crates/xbox-native-rtc`）**：
   - 完成 `types`、`controls`、`sdp`、`channels`、`diagnostics`、`backend`（含 `MockRtcBackend`）及完整单元测试。
3. **M2 · `libwebrtc` 薄 C ABI 桥与 6 切入点落地**：
   - 实现 `ffi/xbx_rtc_bridge.h` / `ffi/xbx_rtc_bridge.cpp`、`build.rs`、`libwebrtc_backend.rs`；
   - 实现 `EncodedBridgeVideoDecoder`、`GuardedAudioDeviceModule`、FieldTrials、Jitter 目标、4 通道 DataChannel 与 `GetStats`。
4. **M3 · Apple Silicon 真 `libwebrtc` 双端回环验证**：
   - 在本机真实链接 `libwebrtc.a`，执行双 `PeerConnection` 完整回环（ICE/DTLS/SRTP + H.264 帧透传 + `PacketInfos` 核对 + 4 条 Xbox DataChannel 握手与反馈 + `GetStats` + `GuardedAudioDeviceModule` 关麦防录音验证 + 多代次启停零泄漏）。
5. **M4 · Tauri 宿主接入与双端门禁**：
   - 落地 `src-tauri/src/mods/native_rtc/`（`native-rtc` feature 装配）并保持默认 Browser 构建零回归；
   - 执行 `cargo fmt`、Rust 全量测试、Windows `x86_64-pc-windows-msvc` 交叉 `cargo check`、记录验证证据与收尾清理。

---

## Validation

- [x] `crates/xbox-native-rtc` 默认（离线无二进制）单元测试全绿（10/10：SDP 策略、4 通道协议与握手、28B 反馈、6 切入点默认契约、只读诊断投影、Mock 会话状态机）。
- [x] `crates/xbox-native-rtc --features libwebrtc` 在 macOS arm64 编译链接通过，真 `libwebrtc` 双 Peer 回环与专项测试全绿（14/14，连续 3 轮复跑稳定 ~0.16s）：
  - [x] H.264 编码帧透传完整到达，`rtp_timestamp` / `is_keyframe` / 负载字节 100% 匹配，且 `PacketInfos` 暴露有效首包/尾包单调时间；
  - [x] 4 条 Xbox DataChannel 全部 Open 并完成 `message` 握手、`control` 鉴权、`input` 二进制与 28B Metadata 发送；
  - [x] `SetJitterBufferMinimumDelay` 与 `GetStats` 返回有效非零入站媒体/网络指标；
  - [x] `GuardedAudioDeviceModule` 关麦态绝不触发物理录音初始化，动态开/关麦状态切换正常；
  - [x] 连续多代次建立/关闭会话无崩溃、无悬挂回调。
- [x] `src-tauri` 默认构建（`--lib` / `--bin xbxrc`）、`--features native-rtc` 与 `--features native-rtc-libwebrtc` 构建及定向测试全部通过（零新增编译警告）。
- [x] `x86_64-pc-windows-msvc` 交叉类型检查通过（验证 Windows Rust 路径无编译/类型错误）。
- [x] `cargo fmt --check` 与 `git diff --check` 通过；临时验证目录已清理。
- [ ] 实机 xHome / xCloud 真实串流 60 秒六维取证与 6 切入点细调（留待真机运行验收）。

---

## Risks

1. **透传 `VideoDecoder` 与 `libwebrtc` 内部时钟/统计耦合**：若完全不调用 `DecodedImageCallback`，`libwebrtc` 的 `frames_decoded` 统计与抖动估计可能停滞。首版默认在 `Decode()` 后回调极轻 `1x1` I420 占位帧（保留 `async_ack` 选项供后续切换），并在 M3 实机回环中实证 `GetStats` 与 NACK/PLI 行为。
2. **Windows 实机 MSVC 链接验证**：本机为 Apple Silicon macOS，Windows 侧通过 `x86_64-pc-windows-msvc` Rust 类型检查与 `webrtc.ninja` 宏对齐保障语法和链接配置正确，最终 MSVC 实机链接需在 Windows 主机复验。
3. **发行隔离保护**：`libwebrtc.a` 体积大（解压后 ~687 MB），绝不纳入 git，且不引入 `main` 默认 Browser 构建链；通过 Cargo feature `libwebrtc` / `native-rtc` 与独立缓存目录严格隔离。

---

## Progress

- [x] M0: 预编译源调研与双端 SHA-256 校验摘要固化
- [x] M1: `crates/xbox-native-rtc` 纯 Rust 核心与单元测试
- [x] M2: `libwebrtc` 薄 C ABI 桥（6 个可控切入点 + 保守默认）
- [x] M3: Apple Silicon 真 `libwebrtc` 双 Peer 回环验证
- [x] M4: `src-tauri/src/mods/native_rtc` 宿主集成、双端检查与收口

---

## Execution Notes

- Date: 2026-12-12 | Status: validation-pending
- Update: 完成 M0–M4 全量工程落地与自动化验证，详细交付与验收证据见 [完成报告](../reports/2026-12-12-pc-native-webrtc-redesign.md)。关键实现记录：
  - 预编译 `libwebrtc.a` (`webrtc-a6e4448`) 省略了 `webrtc::CreateBuiltinVideoEncoderFactory()`，生产模式改为 `NullVideoEncoderFactory`（客户端只接收视频），测试回环使用内置 `LoopbackH264VideoEncoderFactory`（保留 `frame.rtp_timestamp()` 并禁用 QualityScaler）。
  - 透传占位帧使用 `2x2` I420 以满足 `libwebrtc` 偶数采样约束。
  - `src-tauri` 采用双级 feature 隔离：`default = []` 保持 Browser 构建完全无侵入，`native-rtc` 启用宿主集成与 `MockRtcBackend` 离线测试，`native-rtc-libwebrtc` 启用真实预编译 `libwebrtc` 静态链接。
