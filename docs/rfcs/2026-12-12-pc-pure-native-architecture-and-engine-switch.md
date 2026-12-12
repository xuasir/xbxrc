# PC 纯原生串流架构串联与双引擎切换设计 RFC

> 说明：复杂任务在执行中的里程碑、状态、决策变更、阻塞项统一记录在本 RFC 内；仅在任务完全完成后再单独产出 Report。本 RFC 承接 `codex/macos-hybrid-present` 上已落地的三大核心能力（`ohmygamepad`、`xbox-native-rtc`、`native_video`），补齐外围协同部件的重设计，并确立**纯浏览器 vs 纯原生双引擎切换**机制。

## Status

- Completion: M1–M5 全部工程落地并通过自动化门禁（含 G1–G12、键盘模拟手柄原生采样）；M6 双端真机与 60s 六维 A/B 验收 planned
- Current State: validation-pending (M1–M5) / planned (M6)
- Owner: 主窗口（单窗口直接执行）
- Branch / Worktree: `native`（M5；M1–M4 源自 `codex/macos-hybrid-present`）
- Last Updated: 2026-12-12
- Confirmed Decisions:
  1. **切换边界**：串流进行中禁止切换引擎，**仅允许在设置页（非串流态）切换**；
  2. **发行隔离**：**正式版（stable）暂时仅构建浏览器模式**（不编入原生媒体/RTC 引擎，强制 `browser`）；**测试版（beta / native-wip）启用 `pure-native` 聚合特性，支持“纯浏览器 / 纯原生”双纯净模式切换**；
  3. **落地分支**：本版本在 `codex/macos-hybrid-present` 上完成，先落地 M1 + M2 底座与三核心进程内直连，再按 M3–M6 递进收口。
- Related Docs:
  - [PC 原生串流顶层规划](2026-12-08-pc-native-streaming-top-level-plan.md)
  - [PC 原生手柄采样与业务能力重设计 RFC](2026-12-11-native-gamepad-redesign.md)
  - [PC 双端原生解码、调度、增强与上屏链路重设计 RFC](2026-12-11-pc-native-video-pipeline-redesign.md)
  - [PC 原生 WebRTC 接收与传输链路 RFC](2026-12-12-pc-native-webrtc-redesign.md)
  - [main / rust 发行隔离 RFC](2026-11-02-main-rust-release-isolation.md)

---

## Background

### 1. 三核心已落地基线（`codex/macos-hybrid-present`）
1. **`native_video`（Phase 0–2）**：平台无关 Rust `core/` + macOS VideoToolbox/Metal + Windows MF/D3D11/DirectComposition + 单 Pass 画质与异步截图 + `set_overlay_visible` 钩子 + `Sessions::submit_encoded_frame` / `PresentReceiptObserver`。
2. **`ohmygamepad` + `mods/gamepad`（M0–M4）**：纯 Rust 零 SDL3、`hidapi` DualSense 扳机/LED、`objc2` macOS、`windows-rs` WGI/XInput/FSE、250 Hz 独立采样线程、10 项配置同步；当前处于混合过渡态（上行经前端 `InputService` 编包，下行震动经前端 `RumbleService` 解析后 RPC 回推）。
3. **`xbox-native-rtc` + `mods/native_rtc`（M0–M4）**：真实预编译 `libwebrtc`（`webrtc-a6e4448`）实链通过、4 条 Xbox DataChannel 骨架、`GuardedAudioDeviceModule`（防蓝牙 HFP）、`video_bridge.rs` 双向直连 `native_video`；尚缺用户配置自动消费、动态 TURN、下行震动回驱、`/titleinfo` 与 `sendTransaction`/`sendText`、进程内监督闭环及前端入口。

### 2. 外围部件必须同步重设计的原因
若仅把三个核心 Rust 化而保留 WebView 主导的外围架构，会出现 5 个结构性问题：
1. **热路径回环**：手柄输入与下行震动绕经 WebView 序列化，抵消 250 Hz 原生采集与低延迟硬解优势；
2. **全屏直显死锁**：macOS `direct-to-display`（~7.7 ms 尾段）与 Windows Independent Flip / VRR 要求纯净游玩态隐藏 WebView；隐藏后浏览器定时器被节流至 ~1 Hz，导致前端驱动的重连、监督、输入和统计停摆；
3. **跨模块时钟偏移**：`native_video` 与 `native_rtc` 分别使用不同起点时钟，桥接层被迫做动态 offset 换算；
4. **进程内能力被迫绕 IPC**：`ConfigService` 无响应式广播、`RuntimeSupervisionState` 靠前端 1 Hz RPC 轮询、`LocalMediaRepository` 截图靠 1440p Base64 JSON 传输；
5. **缺少清晰的双模式隔离**：缺少“纯浏览器 vs 纯原生”二选一开关，难以在测试版做同机同游戏六维 A/B 验收，也难以隔离正式版发行边界。

---

## Goal

1. **纯净双引擎架构（`browser` / `native`）**：测试版通过聚合 Cargo feature `pure-native` 同时内建“纯浏览器”和“纯原生”两套纯净引擎；用户仅可在设置页（非串流态）通过 `streaming_engine` 免重启切换；正式版不启用 `pure-native`，锁定纯浏览器基线。
2. **三核心同进程零序列化闭环**：以统一单调时钟 `MonotonicClock` 为锚，通过 `video_bridge` + `input_bridge` 在 Rust 进程内直连 `xbox-native-rtc`、`native_video`、`ohmygamepad` 与 `xbox-streaming-protocol`，消除热路径 WebView 绕行与非标准手柄双算。
3. **外围部件原生化协同**：依次补齐响应式配置总线（`ConfigService` `watch` revision）、完整 Xbox 线协议单一真源、零 Base64 原生截图直连、`NativeStreamCoordinator` 进程内六维监督与 Trace 分层、四态 `OverlayCoordinator`（全屏 `PureDirect` 直显）及按需系统环境治理。

---

## Architecture & Key Decisions

### 1. 纯浏览器 vs 纯原生双引擎边界
| 维度 | `browser`（纯浏览器模式） | `native`（纯原生模式） |
| --- | --- | --- |
| 发行归属 | 正式版唯一模式；测试版可选基线 | 仅测试版（启用 `pure-native` feature）可选 |
| 切换时机 | 仅设置页（串流中锁定不可切换） | 仅设置页（串流中锁定不可切换） |
| WebRTC / 音频 | 浏览器 `RTCPeerConnection` + `<audio>` | `xbox-native-rtc`（`libwebrtc` + `GuardedAudioDeviceModule`） |
| 视频解码 / 呈现 | 浏览器硬解 + WebGL2 / `<video>` | `native_video`（VT/Metal 或 MF/D3D11 + DirectComposition） |
| 手柄采样 / 业务 | `BrowserGamepadBackend`（停用原生采集，释放硬件句柄） | `OhMyGamepadRuntime`（250 Hz + DualSense/四路震动/FSE） |
| Xbox 协议 / 反馈 | `src/player/protocol/` | `crates/xbox-streaming-protocol` + `input_bridge` + `video_bridge` |
| 监督与 Trace | 前端 1 Hz `DecideRecovery` + `recordBatch` | Rust 进程内直调 `RuntimeSupervisionState` + 直写 `RuntimeTraceRecorder` |
| 全屏直显 | 否 | 解锁 `PureDirect`（隐藏 WebView） |

### 2. 编译特性与能力矩阵契约
- `src-tauri/Cargo.toml` 新增聚合 feature：`pure-native = ["native-gamepad", "native-hybrid", "native-rtc-libwebrtc"]`。
- `RuntimeFeatureCapabilities` 扩展为：
  - `native_media` / `native_video` / `native_gamepad` / `native_rtc` / `pure_native_available`
  - `engine_switch_allowed`（与 `pure_native_available` 对齐：测试版 `true`，正式版 `false`）
  - `requested_engine`（用户配置值 `"native" | "browser"`）
  - `effective_engine`（不可用时强制回落 `"browser"`）
  - `fallback_reason`（回落原因，供设置页与诊断展示）
- 配置键 `streaming_engine`：
  - 默认值：启用 `pure-native` 时默认 `"browser"`（可由测试用户在设置页显式切 `"native"`，零惊吓）；未启用 `pure-native` 时强制归一化为 `"browser"`。
  - 写入护栏：当存在活跃串流会话时，`config.set` 拒绝修改 `streaming_engine`（返回显式业务错误），前后端双层守卫“串流中不允许切换”。

### 3. 外围部件重设计要点
1. **响应式配置总线（`mods/config`）**：`ConfigService` 持有内存归一化快照与 `tokio::sync::watch::Sender<ConfigSnapshot>`（带单调 `revision: u64`）；配置落盘自动广播，原生模块订阅热更新。
2. **完整 Xbox 线协议单一真源（`crates/xbox-streaming-protocol`）**：
   - `input_packet.rs`：完整二进制 Gamepad 38B 编码、28B 原帧反馈合批编码，以及下行震动包解码（Pre-V8 12B / V8 13B / Legacy 10-bit 多条记录）；
   - `message_channel.rs`：`TransactionComplete`、`/streaming/systemUi/messages/sendText`（虚拟键盘文本）、`/titleinfo` 实时游戏 `titleId` 与 SystemUI 事件解析。
3. **零 Base64 本地相册直连（`mods/data/local_media`）**：`LocalMediaRepository::save_png_bytes(bytes, title, xbox_title_id)` 与 `DataService::save_local_screenshot_bytes(...)` 直接接收 Rust 进程内 PNG 字节并落盘，省去 1440p Base64 编解码与 IPC 开销。
4. **统一单调时钟（`mods/streaming/clock.rs`）**：进程内共享 `MonotonicClock`（基于单一起点 `OnceLock<Instant>`，微秒/毫秒单调递增），贯通 `native_video`、`native_rtc`、`video_bridge`、`input_bridge`、`ohmygamepad`，消除跨模块动态 `clock_offset` 估算误差。
5. **`ohmygamepad` ↔ `native_rtc` 进程内双向直连（`mods/native_rtc/input_bridge.rs`）**：
   - `GamepadService` 增加 `set_enabled(bool)`（热启停原生采样线程以支持免重启双引擎切换）及进程内 Sink 槽（`set_stream_frame_sink`、`set_device_presence_sink`、`set_shortcut_sink`）；
   - 上行：`StreamGamepadFrame`（含键盘模拟/虚拟触控/SystemHome 合流结果）→ 按 8 ms 绝对 deadline 合批（数字边沿/neutral 立即发送，模拟轴节流合并）→ 编码 38B 手柄报文 → 经 `NativeRtcService::send_input_packet` 自动附带 `video_bridge` 的 28B 原帧反馈直写 Input DataChannel；
   - 下行：`NativeRtcService` 收到 Input 通道二进制包 → `input_bridge` 调用 `decode_xbox_rumble_packet` → 全零且在 `Stream` 态调用 `GamepadService::stop_rumble()`，非零直驱 `GamepadService::rumble(effect, RumbleSource::Game)`；
   - 动态热插拔：活动手柄连接/断开自动通过 `ControlChannel` 下发 `gamepadChanged(added)`。
6. **`native_rtc` 配置消费、动态 TURN 与消息扩展**：
   - `NativeRtcService` 注入 `ConfigProviderRef`，`start_session` 自动从 `mods::config` 与 `StreamingService` 映射防降档（`prevent_resolution_drops`）、音频通道/音量、视频分辨率/帧率/码率上限及动态 TURN（含 `FallbackTurnProvider`）；
   - 订阅 `ConfigService` 变更总线，运行期热更新 `prevent_resolution_drops`；
   - 扩展 `XboxChannelCoordinator` 与 `NativeRtcService` 支持 `send_text`、`send_transaction`、`send_gamepad_changed` 与下行 `/titleinfo` / SystemUI / Input 二进制分发。

---

## Gap Audit & Alignment Matrix（M3 后审计发现的未收口项与原版对齐清单）

M1–M3 完成后对全链路代码逐项审计，识别出 **12 项尚未收口或未与原浏览器版对齐的缺口**，全部纳入后续里程碑统一治理，避免三核心继续“各自为战”：

| 编号 | 缺口 / 未对齐项 | 当前真实状态与代码位置 | 优先级 | 归属里程碑 |
| --- | --- | --- | --- | --- |
| G1 | **串流内音量调节与静音未真实生效** | `crates/xbox-native-rtc/src/libwebrtc_backend.rs` 中 `set_audio_output()` 仅更新内存字段 `guard.muted / guard.volume`，未调用 C++ 远端音轨或播放增益接口 | P0 | **M3.5** |
| G2 | **截图未走 M1 零 Base64 直写管道** | `src/pages/Stream.vue` 的 `saveScreenshot()` 仍将 `native_video_capture` 的 RGBA 传回 JS → Canvas 编 PNG → Base64 → RPC 回传 Rust，未接通 `DataService::save_local_screenshot_bytes` | P1 | **M3.5** |
| G3 | **前端 `InputController` 缺 `authoritativeFromBackend` 模式** | `src/shared/gamepad/input-controller.ts` 未对 `NativeGamepadBackend` 关闭前端二次映射，非标准手柄在 UI/游戏切态下有双算风险 | P1 | **M3.5** |
| G4 | **`native_video` 帧生成（FG）参数未透传** | macOS Metal 与 Windows D3D11 底层均已实现光流 FG，但 `src/streaming/runtime/native-runtime.ts` 的 `buildNativeVideoConfigFromDisplayState` 未下发 `frameGenerationEnabled / Preset / Resolution` | P1 | **M3.5** |
| G5 | **`/titleinfo` 与 SystemUI 事务未在前端闭环** | `native_rtc` 已推送 `titleInfoChanged` 与 `systemUiTransaction`，但 `NativeRuntime` / `Stream.vue` 未消费（实时游戏 `titleId` 联动相册、系统文本弹窗回写 `sendText`/`sendTransaction`） | P1 | **M3.5** |
| G6 | **恢复与监督层“两张皮”（最核心架构欠债）** | `xbox-native-rtc` 使用简化版 `RtcDiagnosticsTracker`，未接入 `crates/xbox-streaming/src/session/recovery/supervision.rs` 的 `RuntimeSupervisionState` 六维监督与 L0–L3 自动恢复决策 | P0 | **M4** |
| G7 | **麦克风开关仅防 HFP 拦截，未建真实上行音轨** | `crates/xbox-native-rtc/ffi/xbx_rtc_bridge.cpp` 中 `xbx_rtc_session_set_microphone_enabled` 仅切换 `GuardedAudioDeviceModule` 门禁，尚未懒加载创建并 `AddTrack` / `ReplaceTrack` 发送音频 | P0 | **M4** |
| G8 | **原生六维诊断与体验面板字段未与原版对齐** | `StreamExperiencePanel` / `StreamDiagnosticDetails` 仍以 `canToggleBrowserDiagnostics` 偏置浏览器路径，纯原生缺少六维故障域、恢复账本、接收/解码/上屏分段耗时及 GPU/SR/FG 诊断 | P1 | **M4** |
| G9 | **原生 Trace 未纳入分层预算与生命周期 Gate** | 需将 `native_rtc` / `native_video` / `ohmygamepad` 静/动态字段分层控在 4096B 预算内，并接入 `validate-production-trace.mjs` 与 `test_streaming_session_lifecycle_gate.py` | P1 | **M4** |
| G10 | **全屏直显与四态 `OverlayCoordinator` 未落地** | `WKWebView` 当前始终透明叠在 MetalView 上，尚未在无菜单游玩态切换 `PureDirect` 隐藏 WebView 以解锁 macOS `direct-to-display` 与 Windows Independent Flip / VRR | P1 | **M5** |
| G11 | **系统级环境治理仍为旧壳常驻逻辑** | `tauri_plugin_keepawake` 仍在 `shell/mod.rs` 启动即全局常驻而非串流按需开启；缺少休眠/唤醒、网络漫游、电源/温控联动响应 | P2 | **M5** |
| G12 | **原生鼠标键盘（MKB）协议与透传缺失** | `crates/xbox-streaming-protocol/src/input_packet.rs` 与 `input_bridge.rs` 仅覆盖 38B 手柄包，支持 MKB 的游戏尚未打通原生键鼠输入报告 | P2 | **M5** |
| G13 | **Windows 真机 MSVC 链接与 D3D11/MFT 历史回归待核验** | Windows 仅通过 `x86_64-pc-windows-msvc` 交叉编译检查，尚未在真机实测 `libwebrtc` 链接与历史 MFT NV12 plane0 SRV `0x80070057` 故障是否彻底根治 | P0（Win） | **M6** |

---

## Plan（M1–M6 渐进落地）

1. **M1 · 双引擎开关、响应式配置总线与协议/相册底座（已完成）**
   - `src-tauri/Cargo.toml` 新增 `pure-native` 聚合特性；
   - `mods/config` 新增 `streaming_engine` 配置、串流活跃期禁切护栏、扩展 `RuntimeFeatureCapabilities`、`ConfigService` 内存快照 + `watch` 响应式配置总线；
   - `crates/xbox-streaming-protocol` 补齐 `input_packet.rs`（Gamepad 编码 + 3 格式 Rumble 解码）与 `message_channel.rs`（`/titleinfo`、`sendTransaction`、`sendText`）；
   - `mods/data/local_media` 新增 `save_png_bytes` 进程内二进制直写接口。

2. **M2 · 三核心进程内合龙（已完成）**
   - 落地统一 `MonotonicClock` 并改造 `video_bridge.rs` 与 `native_rtc` 会话时钟域；
   - `GamepadService` 补齐 `set_enabled(bool)` 热启停与进程内直连 Sink 槽；
   - 落地 `mods/native_rtc/input_bridge.rs` 实现 `ohmygamepad` ↔ `native_rtc` 双向直连（上行 8ms 绝对 deadline 编码 + 下行震动直驱 + 动态 `gamepadChanged`）；
   - `native_rtc` 接入 `ConfigProviderRef` 自动消费用户设置与 `ConfigBus` 热更新、接入动态 TURN 凭据、补齐 `MessageChannel` `send_text` / `send_transaction` / `/titleinfo` 事件转发，并在 `shell::build_services` 自动装配三核心直连。

3. **M3 · 前端 `NativeRuntime` 接入与设置页双引擎热切换（已完成）**
   - 补齐 `src/shared/rpc/nativeRtc.ts`、`src/shared/events/nativeRtc.ts` 及 `RuntimeFeatureCapabilities` 严格投影（`pure-native` 构建在 `browser` 模式下全部原生标记投影为 `false`）；
   - `src/shared/gamepad/runtime.ts` 新增 `syncGamepadBackendForRuntimeFeatures()` 免重启热切换手柄后端；
   - 设置页落地「串流引擎」（`streaming_engine`）单选开关与中英文 i18n（仅 `engineSwitchAllowed` 时可见，正式版彻底隐藏，保存后立即热切换手柄后端）；
   - 落地零 WebRTC 前端 `src/streaming/runtime/native-runtime.ts` 与 `src/streaming/runtime/runtime-host.ts` 双引擎路由，并新增 `pnpm dev:pure-native` / `pnpm build:pure-native` 脚本（显式关闭旧 `VITE_NATIVE_HYBRID`/`VITE_MAC_HYBRID` 确保纯浏览器完全隔离）。

4. **M3.5 · 实机前高频体验与协议细节收口（已完成 · 覆盖 G1–G5）**
   - **G1 真实音频播放音量与静音**：在 `crates/xbox-native-rtc/ffi/xbx_rtc_bridge.cpp` 新增 `xbx_rtc_session_set_audio_output(muted, volume)`，对已接收远端 `AudioTrackInterface` 实施真实 `set_enabled(!muted)` + `AudioSourceInterface::SetVolume(volume * 10.0)`（并在后续新音轨到达 `OnTrack` 时自动补施当前状态），打通 `LibWebRtcSession::set_audio_output`。
   - **G2 原生截图零 Base64 直写**：新增 Tauri 命令或 `nativeRtc` / `data` 联合命令 `save_native_video_screenshot(epoch, title_name, xbox_title_id)`：在 Rust 侧直接从 `native_video::Sessions` 读取捕获帧 → 进程内 PNG 编码 → 调用 `DataService::save_local_screenshot_bytes()` 落盘，`Stream.vue` 纯原生模式下直接调用该直写路径，彻底消除 Base64 序列化与双倍帧内存。
   - **G3 非标准手柄权威映射防双算**：`InputController` 新增 `authoritativeFromBackend` 标记，`NativeGamepadBackend` 激活时跳过前端 `applyGameControls` 二次轴/键映射，直接信任 `ohmygamepad` 权威输出。
   - **G4 帧生成（FG）参数透传**：在 `NativeRuntime::buildNativeVideoConfigFromDisplayState` 中补齐 `frameGenerationEnabled / frameGenerationPreset / frameGenerationResolution` 透传，并在测试版画质面板对齐开关与预设。
   - **G5 `/titleinfo` 与 SystemUI 事务闭环**：在 `NativeRuntime` 订阅 `titleInfoChanged` 与 `systemUiTransaction`，将实时 `currentTitleId` 透传至 `useStreamExecution`（供截图元数据与状态展示使用），并在收到远端系统输入请求时打通 `rpc.nativeRtc.sendText` / `sendTransaction` 响应闭环。

5. **M4 · `NativeStreamCoordinator` 架构大收口（已完成 · 覆盖 G6–G9）**
   - **G6 消灭恢复监督“两张皮”**：新增 Rust 侧 `src-tauri/src/mods/native_rtc/coordinator.rs`（`NativeStreamCoordinator`），以 250ms 内部监控 + 1Hz 监督节拍将 `native_rtc`（网络/RTP/TWCC/NACK/PLI/ICE）与 `native_video`（解码/提交/上屏/供给/FPS）真实观测事实统一喂入 `crates/xbox-streaming` 的权威 `RuntimeSupervisionState`；删除独立分叉的恢复判断，由统一监督结果闭环执行 L0–L3 动作（冷却门控 PLI、抖动缓冲动态调整、Surface/解码器重建、自动 ICE Restart 与会话重连）。
   - **G7 懒加载麦克风真实上行轨**：保持 `GuardedAudioDeviceModule` 默认零录音初始化（防蓝牙 HFP）；用户点击开麦时，在 C++ 桥接按需创建本地 `AudioTrack` 并通过 `RtpSender::SetTrack` / `ReplaceTrack` 绑定上行语音发送，关麦时立即解绑并 `StopRecording` 释放系统录音会话，返回真实录音状态回执。
   - **G8 原生六维诊断面板对齐**：将 `NativeStreamCoordinator` 输出的统一 `RuntimeSupervisionSnapshot`（含 `recoveryOwnerState`、`recoveryRfcFaultDomain`、`primaryIssueChain`、`videoHealth`、`presentationHealth`）及 `native_video` 分段延迟/超分/帧生成指标投影到 `StreamStats`，放开原生模式下的体验与诊断详情面板（不再受限于 `streamRuntimeMode === 'webrtc-direct'`）。
   - **G9 Trace 分层与自动化 Gate 接入**：按静态启动元信息 + 1Hz 动态增量指标分层写入 `RuntimeTraceRecorder`，确保单条记录与会话总预算严格满足 4096B 规则，并扩展 `validate-production-trace.mjs` 与 `test_streaming_session_lifecycle_gate.py` 覆盖 `native` 引擎路径。

6. **M5 · 桌面系统级体验与输入完备性（工程完成 · 覆盖 G10–G12）**
   - **G10 四态 `OverlayCoordinator` 全屏直显**：落地 `PureDirect ↔ HudOverlay ↔ InteractiveModal ↔ Background` 四态状态机，纯游玩态自动调用 `native_video_overlay(false)` 隐藏 WebView 以解锁 macOS `direct-to-display` 与 Windows Independent Flip / VRR；通过 `ohmygamepad` `shortcut_sink` 与原生全局热键保证任意状态下毫秒级零死锁唤醒菜单。
   - **G11 按需 `keepawake` 与 `SystemEnvironmentMonitor`**：将 `shell/mod.rs` 中的全局 `keepawake` 改为绑定活跃串流会话生命周期（开流启、关流停）；接入系统休眠/唤醒、网络接口漫游（触发快速 ICE Restart）、电源/温控降载（动态调整超分/帧生成档位）。
   - **G12 原生鼠标键盘（MKB）透传**：在 `crates/xbox-streaming-protocol/src/input_packet.rs` 补齐 `ReportTypes::Mouse` 与 `ReportTypes::Keyboard` 二进制编码（与 `InputPacketEncoder.ts` 字节级对齐），当标题支持 MKB 且用户启用键鼠模式时经 `native_rtc` 直发 `input` 通道。

7. **M6 · 双平台真机专项核验与 60s 六维 A/B 验收（planned · 覆盖 G13）**
   - **Windows 专项实机验收（G13）**：在 Windows x64 实机验证 `libwebrtc` MSVC 静态链接、D3D11 + DirectComposition 出画、重点复核历史 MFT NV12 plane0 SRV `0x80070057` 是否彻底消除，以及 WGI / XInput / FSE 掌机热切换。
   - **macOS arm64 + Windows x64 同机 A/B 60s 六维取证**：在测试版同一主机/云游戏下分别用「纯浏览器」与「纯原生」跑满 60s 实流，输出 `runtime-trace` 六维报告（网络健康、恢复链健康、media supply、steady supply、submit/present P50/P95 长尾、帧供给 delta），确认原生模式在延迟、稳定性与资源占用上全面胜出后再评估正式版开放计划。

---

## Validation

- [x] **M1 门禁**：`xbox-streaming-protocol` 输入编码/震动解码/消息协议向量单测全绿；`ConfigService` 响应式总线与串流中禁切 `streaming_engine` 单测全绿；`LocalMediaRepository::save_png_bytes` 单测通过；正式版默认构建锁定 `browser`。
- [x] **M2 门禁**：`input_bridge` + `video_bridge` 端到端联调单测全绿（手柄输入 + 原帧 28B 反馈合批、3 种格式下行震动直驱 `GamepadService`、热插拔 `gamepadChanged`、配置与 TURN 自动映射、`/titleinfo` 与 `sendText`）；`pure-native`、`default`、`--no-default-features` 及 Windows `x86_64-pc-windows-msvc` 交叉编译检查全部通过。
- [x] **M3 门禁**：`pnpm lint`、`pnpm typecheck`、`pnpm test`（156 文件 / 1329 用例，含 `native-runtime.test.ts`、`runtime-host.test.ts` 双引擎路由、`runtime.test.ts` 手柄热切、`setting-validation.test.ts` 引擎可见性）、`pnpm test:navigation-coverage`（237/237，0 violations）全绿；Rust `cargo fmt --check`、`cargo test -p xbxrc --lib`（220/220）、`--features pure-native` `mods::config`（17/17）与 `mods::native_rtc`（5/5）、`--no-default-features --bin xbxrc` 及 `--features pure-native --bin xbxrc` 编译检查全部通过。
- [x] **M3.5 门禁**：音频音量/静音 C++ 桥接与单测（`audio_output_volume_and_mute_apply_through_bridge_and_clamp`）通过；原生截图零 Base64 直写（`native_video_save_screenshot` → `DataProvider::save_local_screenshot_bytes` + `screenshot_tests`）通过；`authoritativeFromBackend` 防二次映射单测（`input-controller.test.ts`）通过；FG 参数透传与 `/titleinfo`/SystemUI 前端闭环（`native-runtime.test.ts`、`runtime-host.test.ts`、`Stream.vue`）全绿。
- [x] **M4 门禁**：`NativeStreamCoordinator` 接入 `xbox_streaming::RuntimeSupervisionState` 联合仿真单测（L0/L1/L2/L3，12/12 `mods::native_rtc`）全绿；懒加载麦克风上行音轨（`local_audio_track_bound`、关麦解绑 + `StopRecording` 防蓝牙 HFP，18/18 `xbox-native-rtc --features libwebrtc`）全绿；原生六维诊断投影与体验/详情面板解锁（`pnpm test` 157 文件/1347 用例、`pnpm typecheck`、`pnpm lint`）全绿；静态/1Hz 动态分层 Trace 4096B 预算与自动化 Gate（`node scripts/validate-production-trace.mjs` 3/3、`tests/runtime-trace` 39/39、`cargo test -p xbxrc --lib --features pure-native` 与默认版型 `221/221`、双版型 `--bin xbxrc` check）全绿。
- [x] **M5 工程门禁**：四态锁存/失焦与菜单唤醒护栏、按需 keepawake/休眠/漫游冷却、MKB 背压/释放单测通过（桌面 3/3）；键盘模拟手柄 Rust 映射与组合吸收/固定 UI/失焦/编辑抑制单测通过（1/1）；协议 15/15，含 main 原始 InputPacketEncoder 生成的 3 组字节级对照向量与 28B 反馈合批；RTC 13/13，含同会话 ICE Restart/信令 restart 去重；前端定向 33/33、lint:fix、typecheck、cargo fmt 与无默认特性编译通过；macOS 原生源编译、Windows SDK C++ 语法检查及原生 Trace 分层预算门禁通过。热键耗时、直显收益与硬件行为由 M6 真机确认。[证据](../../dev-docs/validation/2026-12-12-pc-pure-native-m5/README.md)。
- [ ] **M6 实机门禁**：macOS arm64 与 Windows x64（含掌机与 D3D11/MFT SRV 复核）测试版双模式一键切换与 60s 六维真流 A/B 对照由用户实机验收。

---

## Progress

- [x] M1: 双引擎配置开关、响应式配置总线、协议与相册零 Base64 底座
- [x] M2: 统一单调时钟、`GamepadService` 热启停/直连槽、`input_bridge`、`native_rtc` 配置/TURN/消息收口与 `shell` 装配
- [x] M3: 前端 `NativeRuntime` 接入与设置页双引擎热切换（已具备 macOS 实机双模式测试条件）
- [x] M3.5: 实机前高频体验收口（真实音频音量/静音、零 Base64 截图直写、防手柄双算、FG 参数透传、`/titleinfo` 与 SystemUI 闭环）
- [x] M4: `NativeStreamCoordinator` 架构大收口（统一 `RuntimeSupervisionState` 六维监督、懒加载麦克风上行、原生六维诊断对齐、Trace 分层与 Gate）
- [x] M5: 四态 `OverlayCoordinator` 全屏直显、按需 `keepawake`/系统环境监听与原生 MKB 透传
- [ ] M6: 双平台真机专项核验（含 Windows MSVC & D3D11/MFT 回归）与 60s 六维 A/B 验收

---

## Execution Notes

- Date: 2026-12-12 | Status: M5-engineering-complete / M6-validation-pending
- Update: 在 native 分支完成四态直显、手柄进程内菜单唤醒与原生 Ctrl+Shift+M、按活跃 RTC 会话启停 keepawake、系统休眠/唤醒和网络变更触发同会话 ICE Restart、可恢复 SR/FG 降载，以及原生 MKB 与键盘模拟手柄。macOS 使用 thermalState/低电量事实，Windows 使用 ProcessorInformation.MhzLimit 的系统频率上限与省电事实；纯原生输入由 Rust 映射并持续注入既有 250Hz 采样，前端仅交付编辑焦点。复用原生 Trace 预算入口，保存字节向量和定向冒烟摘要；实机物理上屏与 60s 六维验收保留 M6。[M5 报告](../reports/2026-12-12-pc-pure-native-m5.md)。

- Date: 2026-12-12 | Status: M5-keyboard-aligned
- Update: 按用户补充要求，M5 同时完成键盘模拟手柄的原生采样和 Rust 映射。参考 `rust` 的 `OhMyGamepadKeyboardMapper`、`keyboard_desktop` 与 `macos_keyboard_hid`，沿用按键集合、映射替换、失焦清键、常规上负下正语义；当前实现通过 AppKit 聚焦本地事件与 Windows Raw Input 复用 M5 事件源，支持现有 2–4 键组合吸收和固定 UI 映射，接入现有 `GamepadService` 250Hz 采样。前端只提交文本编辑焦点事实，原生后端权威负责键盘状态；全屏 `PureDirect` 覆盖键盘模拟手柄与 MKB。

- Date: 2026-12-12 | Status: M5-in-progress
- Update: 用户授权实施 M5，按当前 `native` 单引擎分支装配。四态由 Rust `OverlayCoordinator` 统一控制，前端仅提交 HUD/弹窗事实；原生手柄快捷键与 Ctrl+Shift+M 菜单热键先恢复 WebView 再交付事件。`SystemEnvironmentMonitor` 绑定 RTC 活跃会话，消费原生休眠/唤醒、网络配置与电源/温控事实，复用既有 ICE Restart 并按压力限制 SR/FG；MKB 使用同一 `input` 通道，受标题能力、用户启用、窗口聚焦及 UI owner 门控。macOS 使用 AppKit 本地事件与系统通知，Windows 使用 Raw Input、RegisterHotKey 与电源通知；实机上屏/输入体验纳入 M6。

- Date: 2026-12-12 | Status: in-progress
- Update: 基于三核心落地现状与用户确认（仅设置页非串流态可切、正式版锁浏览器、测试版支持浏览器/原生切换、在 `codex/macos-hybrid-present` 实施）定稿 RFC，完成 M1 + M2 + M3 端到端工程落地与全量自动化验证，已就绪供 macOS 实机双模式对比测试。
- Date: 2026-12-12 | Status: audit-updated
- Update: 完成 M3 后全链路代码审计，新增 `Gap Audit & Alignment Matrix`（G1–G13），将真实音量/静音、零 Base64 截图直写、防手柄双算、FG 透传、`/titleinfo`/SystemUI 闭环（M3.5），统一 `RuntimeSupervisionState` 消除监督两张皮、懒加载麦克风、原生六维诊断与 Trace Gate（M4），四态直显、按需 `keepawake` 与原生 MKB（M5），以及 Windows MSVC/D3D11 专项实机验收（M6）全部纳入正式里程碑与门禁。
- Date: 2026-12-12 | Status: validation-pending
- Update: 在 `codex/macos-hybrid-present` 工作树完成 M3.5（G1–G5）与 M4（G6–G9）全部工程落地：打通远端音轨音量/静音、零 Base64 原生 PNG 截图直写、`authoritativeFromBackend` 防手柄二次映射、FG 参数透传、`/titleinfo` 与 SystemUI 文本事务闭环；新增 `NativeStreamCoordinator` 统一接入 `xbox_streaming::RuntimeSupervisionState` 执行 L0–L3 闭环恢复；实现懒加载麦克风真实上行音轨（防蓝牙 HFP）；完成原生六维诊断投影并解锁纯原生体验/详情面板；落地静/动态分层 Trace 4096B 硬预算并扩展 `validate-production-trace.mjs` 与 `test_streaming_session_lifecycle_gate.py`。全量 Rust/TS/Python 自动化验证全绿。
