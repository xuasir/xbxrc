# PC 原生侧全链路审查结论与剩余待改方案

> **历史审查快照**：本文的已完成 RTC 修复与 32 项候选整改已融合至[统一整改 RFC](../rfcs/2026-12-12-pc-native-parity-architecture-review.md)。后续实施、进度与验收以融合 RFC 为入口；下文保留来源工作区、原编号与原测试记录。当前开发位置为 native 主目录，来源缺陷的当前状态在 RFC 的 M0 逐项对账。

- **日期**：2026-12-12
- **来源审查会话**：`7a30143c-3ad4-4250-81b0-510263ba98f9`
- **目标代码库**：`/Users/guo.xu/.codex/worktrees/macos-hybrid-present/xbxrc`（分支 `codex/macos-hybrid-present`，保留既有未提交改动）
- **当前状态**：已完成 5 个原生子系统的端到端静态审查与运行日志对照；**阶段 1（`crates/xbox-native-rtc`）已完成主修复并通过 20/20 单元测试**；**阶段 2–5 共 30 项剩余待改项（8 × P0, 18 × P1, 4 × P2），另附 2 项阶段 1 边界复核项（1 × P1, 1 × P2），合计 32 项尚未落代码**，本文档作为后续分批实施与验收的完整依据。

---

## 一、全局进度与严重度总览

| 阶段 | 子系统范围 | 当前状态 | 剩余待改项统计 |
| --- | --- | --- | --- |
| 阶段 1 | `crates/xbox-native-rtc`（C++ libwebrtc FFI + Rust 后端 + 通道状态机） | **已完成主修复（20/20 单测通过）** | 2 项边界复核项（P1/P2） |
| 阶段 2 | `src-tauri/src/mods/native_rtc`（原生串流宿主、信令、输入/视频桥接、监督协调器） | **待实施** | 9 项（2 × P0, 6 × P1, 1 × P2） |
| 阶段 3 | `src-tauri/src/mods/native_video`（Core 调度/帧生成、macOS VT/Metal、Windows MF/D3D11） | **待实施** | 11 项（4 × P0, 6 × P1, 1 × P2） |
| 阶段 4 | `crates/ohmygamepad` + `src-tauri/src/mods/gamepad`（原生手柄驱动与输入路由） | **待实施** | 2 项（1 × P1, 1 × P2） |
| 阶段 5 | `src/streaming/runtime/native-runtime.ts` + `src-tauri/src/{lib.rs,shell/mod.rs}`（前端运行时与 Tauri 壳层） | **待实施** | 8 项（2 × P0, 5 × P1, 1 × P2） |

> **严重度定义**：
> - **P0（阻断/崩溃/死锁/编译失败/连接泄漏）**：实机大概率触发崩溃、UAF、死锁、编译失败、假断连或僵尸连接泄漏，必须优先修复。
> - **P1（核心功能退化/数据失真/竞态）**：会导致画面降质、帧生成/超分失效、按键丢失、配置错乱或并发脏读，需在本轮全部收口。
> - **P2（边界一致性/观测完整性）**：特定边界下的状态机悬挂、无效参数下发或 UI 同步滞后，随所属阶段一并清理。

---

## 二、已完成基线：阶段 1（`crates/xbox-native-rtc`）

### 2.1 已落代码并验证通过的修复项

涉及文件（位于 `codex/macos-hybrid-present` worktree）：
- `crates/xbox-native-rtc/ffi/xbx_rtc_bridge.h`
- `crates/xbox-native-rtc/ffi/xbx_rtc_bridge.cpp`
- `crates/xbox-native-rtc/src/libwebrtc_backend.rs`
- `crates/xbox-native-rtc/src/channels.rs`
- `crates/xbox-native-rtc/src/backend.rs`
- `crates/xbox-native-rtc/src/types.rs`

已完成修复摘要：
1. **消除 C++/Rust 跨语言重入与 AB-BA 死锁**：
   - `xbx_rtc_bridge.cpp`：`RegisterChannelLocked` 重构为 `RegisterChannel`，释放 `dc_mu` 后再触发 Rust 回调；`OnTrack` 移出锁外调用 libwebrtc API；修正 `xbx_rtc_session_destroy` 清理顺序。
   - `libwebrtc_backend.rs`：`LibWebRtcSession.inner` 从 `Mutex` 重构为 `RwLock`（常规 FFI 操作持读锁，仅 `close`/`Drop` 持写锁）；修复 `collect_stats` 中 `audio_output` 锁作用域导致的自死锁。
2. **补齐 ICE Restart 与音频输出控制**：
   - `xbx_rtc_session_create_offer` 透传 `ice_restart` 到 `PeerConnectionInterface::RTCOfferAnswerOptions::ice_restart`。
   - 新增 `xbx_rtc_session_set_audio_output(session, muted, volume)`，在会话初始化与运行期调整音量/静音时真实下发至远端 `AudioTrackInterface::SetVolume`。
   - `XbxAudioGuardState` 与 `AudioPlayoutTelemetry` 新增 `local_audio_track_bound` 遥测字段。
3. **修复抖动缓冲延迟长期累计均值失真**：
   - `xbx_rtc_session_get_stats` 改为按相邻两次采样的 `(jitter_buffer_delay, jitter_buffer_emitted_count)` 增量计算瞬时均值，无增量时回退累计均值。
4. **统一视频入队时钟域**：
   - `libwebrtc_backend.rs` 的 `cb_video_frame` 统一将 `decoder_ingress_ms` 写入为会话单调时钟 `ctx.elapsed_ms()`，消除与 `record_decoder_error` / `record_original_frame_presented` 跨时钟域导致 `last_recovery_duration_ms` 异常的问题。
5. **修复 Xbox 四通道握手发送失败卡死**：
   - `channels.rs` 的 `record_startup_send_result` 在 `authorizationRequest` 或 `post_handshake` 发送失败时正确释放 `in_flight` 标记，允许后续事件/定时重试。
6. **回归测试通过**：`cargo test -p xbox-native-rtc --features libwebrtc` 共 20 个单元测试全部通过（0.19s），新增死锁重入、ICE restart、音量/静音夹紧、通道启动失败重试等用例。

### 2.2 阶段 1 需后续复核的 2 个边界项（暂未改动）

#### [R1-1][P1] `EncodedBridgeVideoDecoder::Decode` 返回 `WEBRTC_VIDEO_CODEC_ERROR` 的丢帧边界
- **位置**：`crates/xbox-native-rtc/ffi/xbx_rtc_bridge.cpp:598-621`
- **现状与风险**：当 `keyframe_requested` 置位且过冷却期后，收到非关键帧时 `Decode()` 直接返回 `WEBRTC_VIDEO_CODEC_ERROR` 且丢弃该帧。libwebrtc 的 `VideoReceiveStream2` 收到错误后会进入 `keyframe_required_` 状态，主动丢弃后续所有 delta 帧直到真正的 IDR 到来。若 PLI 误触发（如假停滞）或短时丢包，可能把原本还能继续渲染的画面直接卡死到下一个 IDR。
- **建议核查与改法**：
  1. 配合阶段 2 修复假停滞触发源（R2-1），并复核 `request_keyframe` 调用语义：区分“**硬解真实损坏必须等待 IDR**”（走 `WEBRTC_VIDEO_CODEC_ERROR`）与“**软性刷新/控制面请求关键帧**”（仅走 `control` 通道 `videoKeyframeRequested`，不强行污染 `VideoReceiveStream2` 状态）。
  2. 若已返回错误后在冷却期后仍未等到 IDR，需确认上层 L1/L2 重试周期能再次触发有效 PLI，避免因 `keyframe_requested` 已被清零且无新一轮请求而永久黑屏。

#### [R1-2][P2] 麦克风开关与音频 Transceiver 方向 / ADM 线程同步复核
- **位置**：`crates/xbox-native-rtc/ffi/xbx_rtc_bridge.cpp`（`GuardedAudioDeviceModule::SetMicrophoneEnabled`、`xbx_rtc_session_set_microphone_enabled`、`xbx_rtc_session_get_audio_guard_state`）
- **现状与风险**：
  1. 若初始 Offer/Answer 协商音频方向为 `recvonly`，运行期动态启用麦克风并修改 transceiver 方向/绑定本地 track 后，未触发 SDP 重协商可能导致远端仍按 `recvonly` 忽略上行音频；需确认默认是否始终协商 `sendrecv` 或明确重协商契约。
  2. `SetMicrophoneEnabled(false)` 后再次 `SetMicrophoneEnabled(true)`，需在真机确认 `AudioTransport` 能否重新 `InitRecording` + `StartRecording` 并正常采集上行语音。
  3. `xbx_rtc_session_get_audio_guard_state` 直接读取 ADM 状态而未切回 worker 线程，在 CoreAudio/WASAPI ADM 上存在潜在并发访问风险，建议改为读取原子快照或在 worker 线程读取。

---

## 三、阶段 2 待改清单：子系统 2（`src-tauri/src/mods/native_rtc`）

### [R2-1][P0] 监督循环硬编码 `visible: true`，导致窗口后台/最小化触发假停滞与假断连
- **位置**：`src-tauri/src/mods/native_rtc/service.rs:750-758`
- **根因**：`spawn_diagnostics_task` 调用 `diag_ctx.coordinator.lock().evaluate(&CoordinatorTickInput { visible: true, ... })`，写死了 `visible: true`。
- **实机影响**：当用户最小化、隐藏或切走窗口导致 macOS `CAMetalLayer`/Windows DComp 停止呈现回执时，权威监督器仍认为窗口可见，持续累计呈现停滞时间，进而误触发 L2 `RebuildDisplayPipeline` 和 L3 `TriggerReconnect`，甚至把正常串流踢断。
- **修复方案**：
  1. 在 `NativeRtcRuntimeState`（`runtime_state.rs`）中新增 `window_visible: AtomicBool`（默认 `true`），在 `NativeRtcService` 暴露 `set_window_visible(&self, visible: bool)`。
  2. `service.rs:752` 改为读取 `state_ref.window_visible.load(Ordering::Acquire)`，同时将 `is_closing` 绑定到会话关闭原子标志（避免关闭竞态期间再触发恢复动作）。
  3. 在阶段 5（R5-8）通过 Tauri 窗口事件与前端 `visibilitychange` 同步可见性状态。
- **回归测试**：在 `service.test.rs` / `coordinator.rs` 新增测试：窗口不可见期间即使停止送入呈现回执，也不会触发 L2/L3 恢复动作；恢复可见后正常恢复监督。

### [R2-2][P0] L2 动作 `RebuildDisplayPipeline` 未真正重建显示/解码管线
- **位置**：`src-tauri/src/mods/native_rtc/service.rs:1318-1342`
- **根因**：`execute_coordinator_action` 处理 `NativeRecoveryAction::RebuildDisplayPipeline` 时，仅发送了 `control` 通道关键帧请求和 `notify_video_decoder_error()`（实质与 L1 `RequestKeyframe` 几乎无异），并未通知 `native_video` 或前端重置解码器/重建 Metal/D3D11 Surface，导致 `render_epoch` 从未递增。
- **实机影响**：当 VideoToolbox/MF 解码器卡死或 Metal/DComp swapchain 进入异常态时，L2 恢复名存实亡，始终原地空转直到升级为 L3 全量断线重连。
- **修复方案**：
  1. 在 `NativeRtcRuntimeState` 定义轻量回调/trait（如 `VideoPipelineRecoveryHook::rebuild_display_pipeline(reason)`），在 `video_bridge.rs` 的 `attach_native_video_pipeline` 中接入 `native_video::Sessions`，支持重置硬解会话并推进 `render_epoch` / 重建显示层（或向前端发 `DisplayPipelineRebuildRequested` 事件协同重建，并在 `native_video` 侧提供无黑闪的 decoder/surface 软重建入口）。
  2. 同步把实际执行结果回填 `coordinator` 的 `display_recovery` 完成回执（`completed` / `failed`），确保权威状态机能感知真实重建结果。
- **回归测试**：注入 mock `VideoPipelineRecoveryHook`，验证 L2 触发时真实调用了管线重建回调且 `render_epoch` 推进。

### [R2-3][P1] `spawn_ice_signaling_tasks` 的 Trickle ICE 上报/轮询存在丢候选、不重试、重连失效问题
- **位置**：`src-tauri/src/mods/native_rtc/service.rs:622-707`
- **根因**：
  1. **上报丢候选**（631–656 行）：`pending_local_ice.lock().drain(..)` 一次性取出后，若 `submit_ice` 失败仅打印 `log::warn!`，这批候选永久丢失，不会退回队列重试。
  2. **轮询固定 120 次（30 秒）且早退后无重启**（666–701 行）：
     - 若连接在 30 秒内一直未完成，轮询循环静默退出。
     - 若 `!res.configuration_pending && connection_state == Connected` 提前 `break`，后续一旦发生网络切换/ICE `Disconnected` 或 ICE Restart，不会再拉取远端新候选。
     - 未在 `Connected` 后降低轮询频率或转为按需唤醒，在 `configuration_pending == true` 时每 250ms 持续打满 30 秒信令请求。
- **修复方案**：
  1. 本地候选上报失败时保留并放回队首（带有限重试次数与指数退避，如 200ms → 500ms → 1s，上限 5 次，避免无限堆积）。
  2. 远端 ICE 轮询改为由状态驱动：
     - 建连阶段每 250ms 轮询；达到 `Connected` 且 `!configuration_pending` 时进入挂起等待（监听 `ice_poll_wake: Notify`），而非永久退出任务。
     - 当 `ConnectionStateChanged(Disconnected | Failed)` 或触发 ICE Restart 时，唤醒轮询任务（必要时携带 `restart: true`）拉取新候选；仅在 `stop_notify` 时退出。
     - 连续错误时执行退避，避免狂打服务端。
- **回归测试**：在 `service.test.rs` 模拟首次 `submit_ice` 失败后重传成功；模拟 `Connected` 后进入 `Disconnected` 能重新触发 `poll_ice`。

### [R2-4][P1] `apply_streaming_config_defaults` 与 `resolve_session_config` 忽略无鉴权的纯 STUN 服务器
- **位置**：`src-tauri/src/mods/native_rtc/service.rs:162-172`、`303-317`
- **根因**：第 162–166 行要求 `server_url`、`server_username`、`server_credential` **三者同时非空** 才加入 `config.ice_servers`。当用户只配置了 `stun:...`（STUN 本身不需要用户名密码）时会被直接丢弃。
- **修复方案**：
  1. `apply_streaming_config_defaults` 改为：只要 `normalize_non_empty(&sc.server_url)` 非空就构造 `IceServerConfig`；若 URL 以 `turn:`/`turns:` 开头再附带/校验可选的 `username`/`credential`，`stun:`/`stuns:` 允许 `username: None, credential: None`。
  2. `resolve_session_config` 中 `has_custom_turn` 仅判断是否存在自定义 `turn:`/`turns:` 服务器（且含凭据），避免纯 STUN 配置错误地屏蔽 `xhome_turn_fallback` 或反过来被丢弃。
- **回归测试**：单测覆盖纯 `stun:` URL 正确进入 `config.ice_servers`，且不影响 `xhome_turn_fallback` 逻辑。

### [R2-5][P1] `UpstreamCoalescer` 跨会话未重置且发送被拒/失败时错误推进状态，导致按键边沿丢失
- **位置**：`src-tauri/src/mods/native_rtc/input_bridge.rs:28-59`、`134-159`
- **根因**：
  1. **状态提前提交导致丢键**（49–58 行 + 148–158 行）：`next_sequence_if_due` 在真正调用 `service.send_input_packet(...)` **之前** 就把 `self.last_digital_mask = digital_mask` 和 `self.sequence += 1` 写死了。若此时通道未就绪或超出 `input_high_watermark_bytes` 返回 `Ok(false)` 或 `Err(...)`，该次按键按下/松开边沿已被认为“已发送”，后续 8ms 内同状态帧不再触发边沿刷新，极端情况下松键事件丢失导致游戏内“粘键”。
  2. **跨会话未重置**（134 行）：`coalescer` 绑定在全局长生命周期闭包中，切换/重连新会话后 `sequence`、`has_sent_any`、`last_sent_at_ms`、`last_digital_mask` 均未清零，新会话首包可能被 8ms 节流丢弃且序列号不从 1 开始。
- **修复方案**：
  1. 将 `UpstreamCoalescer` 拆分为 `peek_if_due(session_id, frame, sample_clock_ms) -> Option<PendingInputPacket>` 与 `commit_sent(session_id, seq, digital_mask, sample_clock_ms)`：
     - 检测到 `session_id` 变化（或会话切换）时自动重置 `sequence = 0`、`has_sent_any = false`、`last_digital_mask = 0`、`last_sent_at_ms = 0.0`。
     - 仅当 `service.send_input_packet(...)` 返回 `Ok(true)` 时才调用 `commit_sent`；返回 `Ok(false)` 或 `Err` 时不更新 `last_digital_mask` 与 `sequence`，确保下一采样周期立即重发最新按键状态与复位帧。
  2. 额外暴露 `current_session_id_and_elapsed_ms()` 供 `input_bridge` 原子获取当前会话 ID 与时间戳。
- **回归测试**：在 `input_bridge.rs` 新增单测：
  - 通道未就绪/水位线拒发时 `last_digital_mask` 与 `sequence` 不推进，通道恢复后首帧立刻送出；
  - 模拟切换新 `session_id`，验证 `sequence` 重置为 1 且不误节流。

### [R2-6][P1] 无手柄输入时 28B 视频渲染反馈饥饿过期，触发服务端降码率/降分辨率
- **位置**：`src-tauri/src/mods/native_rtc/service.rs:975-1035`、`src-tauri/src/mods/native_rtc/input_bridge.rs:134-159`、`src-tauri/src/mods/native_rtc/video_bridge.rs:134-195`
- **根因**：当前 28B 渲染帧元数据通过 `report_rendered_frame` 入队到 `channels.enqueue_frame_feedback(...)`，但**仅在** `send_input_packet` 被调用时才随手柄报文合批发出（`attach_pending_feedback_to_gamepad_packet`）。当处于以下任一场景时，`send_input_packet` 长时间不会被调用：
  - 用户只使用键盘/鼠标或暂时放下手柄看播片（无手柄设备或手柄休眠）；
  - 串流菜单打开导致 `ohmygamepad` 将 `InputOwner` 切到 `Ui`；
  - `GamepadService` 被关闭或未启用 `native-gamepad` feature。
  结果是反馈队列里的帧反馈在 `feedback_max_age_ms` 后不断过期丢弃，Xbox 服务端收不到客户端渲染反馈，误判客户端卡顿/积压，持续压低码率与分辨率。
- **修复方案**：
  1. 在 `xbox-native-rtc/src/channels.rs`（或复用现有 input 帧打包协议）提供“纯帧反馈包（0 个手柄报告 + N 个未过期 28B 帧反馈，带递增输入序列号与 `rtc_now_ms`）”的构建方法，例如 `build_standalone_feedback_packet(seq, now_ms)`。
  2. 在 `service.rs` 中（两种触发协同）：
     - 在 `report_rendered_frame` 入队后，若距上次 `input` 通道发送已超过阈值（如 32–50ms）且 `input_ready_for_gamepad_packets()` 且未触及高水位，立即冲刷一次纯帧反馈包；
     - 或在 `spawn_diagnostics_task` / 独立轻量定时脉冲（例如 33ms/50ms，仅在队列非空且超过空闲阈值时触发）兜底冲刷，避免有手柄输入时产生多余小包，无手柄输入时稳定按 ~20–30Hz 上报渲染反馈。
  3. 确保纯帧反馈包与手柄合批包共用同一个单调递增序列号源（放在 `ActiveNativeRtcSession` 内管理，顺带彻底解决跨会话重置问题）。
- **回归测试**：在 `service.test.rs` 新增单测：无任何手柄输入调用 `send_input_packet` 时，持续调用 `report_rendered_frame` 仍能按时从 `Input` 通道发出有效反馈包，且 `dropped_expired_feedback` 为 0。

### [R2-7][P1] `coordinator.rs` 对已是毫秒均值的 `video_jitter_buffer_delay_ms` 执行二次除法
- **位置**：`src-tauri/src/mods/native_rtc/coordinator.rs:299-307`
- **根因**：
  ```rust
  let jitter_buffer_ms = if stats.video_jitter_buffer_emitted_count > 0 {
      Some(stats.video_jitter_buffer_delay_ms / stats.video_jitter_buffer_emitted_count as f64)
  } ...
  ```
  但 `xbox-native-rtc`（`xbx_rtc_bridge.cpp` 的 `xbx_rtc_session_get_stats`）写入的 `stats.video_jitter_buffer_delay_ms` **本身已经是换算后的毫秒平均值**（单位 ms，范围通常 5–80ms），而不是累计总秒数/总毫秒数！`coordinator.rs` 又除以了累计发射帧数 `video_jitter_buffer_emitted_count`（串流 10 秒即 600 帧，10 分钟即 36000 帧），导致 `jitter_buffer_ms` 被缩小成 `0.001ms`，所有基于抖动缓冲延迟的拥塞/恢复判定完全失效。
- **修复方案**：
  1. 直接使用 `stats.video_jitter_buffer_delay_ms`（当其 `is_finite() && > 0.0` 时，即 `Some(stats.video_jitter_buffer_delay_ms)`），删除错误的二次除法。
  2. 同步核查 `audio_jitter_buffer_delay_ms` 在 `build_audio_observation` 中是否也存在类似误除，确保音视频单位口径完全一致（均以 `xbx_rtc_bridge` 输出的增量均值 ms 为准）。
- **回归测试**：在 `coordinator.rs` 单测中构造 `video_jitter_buffer_emitted_count = 3600`、`video_jitter_buffer_delay_ms = 42.5`，断言传入监督样本的 `jitter_buffer_ms == Some(42.5)`。

### [R2-8][P1] `coordinator.rs` 将生成帧计数混入 `frames_presented`，污染呈现帧率与显示比率监测
- **位置**：`src-tauri/src/mods/native_rtc/coordinator.rs:174-180`、`309-322`、`430-450`
- **根因**：
  ```rust
  let frames_presented = input.health.frames_presented.max(
      input.video_pipeline.as_ref().map_or(0, |v| {
          v.fg_original_presented_count + v.fg_generated_presented_count
      })
  );
  ```
  当开启 30→60 或 60→120 帧生成时，`fg_original_presented_count + fg_generated_presented_count` 约为 `frames_received` / `frames_decoded` 的 2 倍！
  - `RuntimeMediaCounters` 与 `RuntimeDisplayObservation` 中 `submitted` 使用 `frames_decoded`（原帧数），而 `displayed`/`gpu_completed` 却用了“原帧+生成帧”总数，导致 `displayed > submitted`、显示比例突破 200%，掩盖真实原帧丢帧/卡顿。
- **修复方案**：
  1. `frames_presented`（用于权威监督器 `RuntimeMediaCounters` 与 `RuntimeDisplayObservation`）**只取原帧呈现数**：`input.health.frames_presented.max(input.video_pipeline.as_ref().map_or(0, |v| v.fg_original_presented_count))`。
  2. 生成帧呈现数继续作为独立诊断字段在 `video_pipeline.fg_generated_presented_count` 中透出，不污染原帧接收→解码→呈现守恒链。
  3. 同步核查 `build_display_observation` 中 `surface_ready`/`active` 是否应结合 `pipeline.is_some()` 反映真实状态（避免视频管线未打开时伪报 `active: true, surface_ready: true`）。
- **回归测试**：在 `coordinator.rs` 单测中设置 `fg_original_presented_count = 30`、`fg_generated_presented_count = 30`、`frames_decoded = 30`，断言 `present_fps` 与 `displayed` 基于原帧 `30` 计算，不被生成帧翻倍。

### [R2-9][P2] 音频抖动目标值未变时漏发 `pending_audio_completion`，导致监督状态机悬挂
- **位置**：`src-tauri/src/mods/native_rtc/coordinator.rs:593-620`
- **根因**：当权威监督器 `xbox-streaming` 下发 `audio_action`（带唯一 `action.id`）时，仅在 `if target_ms != self.active_audio_jitter_min_ms` 分支内设置 `self.pending_audio_completion = Some(...)`。如果本次下发的目标值恰好等于当前已生效的 `active_audio_jitter_min_ms`，则不会回传 completion，导致 `xbox-streaming` 内部的 `AudioBufferState` 一直等待该 `id` 的回执而卡住后续调优。
- **修复方案**：
  - 无论 `target_ms` 是否与当前缓存一致，只要收到 `audio_action`，都必须生成 `self.pending_audio_completion`（已一致时可标记 `result: "applied"` 或 `"noop"`，与 `xbox-streaming` 契约对齐）；仅在值确实发生变化时才向 `actions` 推入 `NativeRecoveryAction::SetAudioJitterMinDelayMs` 以避免冗余 FFI 调用。
- **回归测试**：在 `coordinator.rs` 补充单测：连续收到同目标值的 `audio_action` 时仍能产出 `pending_audio_completion`。

---

## 四、阶段 3 待改清单：子系统 3（`src-tauri/src/mods/native_video`）

### [R3-1][P0] Windows 后端引用已删除常量 `DEFAULT_SR_BUDGET_BYTES`，导致 Windows 构建编译失败
- **位置**：`src-tauri/src/mods/native_video/windows/mod.rs:17`、`230`
- **根因**：`native_video/types.rs` 已将默认纹理预算常量统一迁移至 `crate::mods::native_video::core::budget::DEFAULT_DESKTOP_TEXTURE_BUDGET_BYTES`（`types.rs:412`），但 `windows/mod.rs` 仍从 `types` 导入并使用旧名 `DEFAULT_SR_BUDGET_BYTES`。
- **修复方案**：
  - 将 `windows/mod.rs:17` 改为导入 `crate::mods::native_video::core::budget::DEFAULT_DESKTOP_TEXTURE_BUDGET_BYTES`（或在 `types.rs` 中 `pub use` 统一出口并在 `windows/mod.rs` 同步更新第 230 行引用）。
  - 顺带核查 `windows/` 全目录中是否存在其他与 `core/` 或 `types.rs` 重构后不同步的符号或预算字段（含 `d3d11_engine.rs`、`decoder_mf.rs`、`surface_host.rs`）。
- **回归测试**：在 macOS 上可通过静态 grep 核验跨平台导出符号一致性，并确保 `#[cfg(target_os = "windows")]` 引用的公共类型/常量全部存在。

### [R3-2][P0] macOS `decoder_vt.m` 存在 `decoder`/`format` 并发 UAF 竞态，且 `xbx_mac_close` 未销毁 `VTDecompressionSession`
- **位置**：
  - `src-tauri/src/mods/native_video/macos/decoder_vt.m:6-53`、`55-134`
  - `src-tauri/src/mods/native_video/macos/surface_host.m:312-345`
- **根因**：
  1. `decoder` 和 `format` 成员变量无任何互斥锁保护；`decodeAccessUnit` 在 RTC 视频接收线程运行，而 `xbx_mac_close` 在 Tauri/关闭线程置 `p.stopped = YES` 后**完全没有销毁 `decoder` 与 `format`**（仅在 `dealloc` 中释放），若此时仍有并发解码或在 `dealloc` 前触发配置切换，存在竞态、显存/硬件解码会话长期泄漏，甚至悬垂回调访问已释放资源。
  2. `decodeAccessUnit` 尾部（128–132 行）：一旦单帧出现任意 `status || outputStatus`（包括短暂的坏包/丢包），立即 `VTDecompressionSessionInvalidate` + 置 `decoder = NULL`，但未清空 `self.sps`/`self.pps` 以外的依赖状态，且下次若非关键帧到来只能一路报 `kVTInvalidSessionErr`。
- **修复方案**：
  1. 为 `XbxMacSession` 增加独立的 `decoderLock`（或串行 `decodeQueue`），包裹 `configureSPS:pps:`、`decodeAccessUnit:` 及关闭时的 `invalidateDecoderLocked`，保证解码与销毁严格互斥，绝不与 `renderQueue` 交叉持锁。
  2. 在 `xbx_mac_close` 中设置 `self.stopped = YES` 后，立即在 `decoderLock` 内同步执行 `VTDecompressionSessionWaitForAsynchronousFrames`（如适用）+ `VTDecompressionSessionInvalidate(decoder)` + `CFRelease(decoder)` + `CFRelease(format)` 并置空，避免依赖不确定的 `dealloc` 时机。
  3. 区分不可恢复错误（如 `kVTInvalidSessionErr` / `kVTVideoDecoderMalfunctionErr` 需要重建解码器）与偶发单帧错误（如 `kVTVideoDecoderBadDataErr` / 丢帧，可仅向上返回错误触发 PLI，不必在非致命错误时盲目销毁整个硬解会话）。
- **回归测试**：补充 macOS 侧并发 decode + close 压力测试，验证反复开关会话无崩溃、无 VT 会话泄漏。

### [R3-3][P0] macOS `decoder_vt.m` 收到无内联 SPS/PPS 的 IDR 帧时误判坏数据并破坏现有解码器
- **位置**：`src-tauri/src/mods/native_video/macos/decoder_vt.m:79-87`
- **根因**：
  ```objc
  if (key) {
      if (!idr || !sps || !pps) return kVTVideoDecoderBadDataErr;
      OSStatus status = [self configureSPS:sps pps:pps];
      if (status) return status;
  }
  ```
  部分 H.264 流或关键帧重传场景中，IDR 帧可能不再重复携带与此前相同的 SPS/PPS，或者 `decoder` 与 `format` 已经有效配置完成。此时第 80 行因为 `!sps || !pps` 直接返回 `kVTVideoDecoderBadDataErr`，导致合法关键帧被拒，并向上游反馈为硬件解码失败，引发无效 PLI 风暴。
- **修复方案**：
  - 当 `key != 0` 时：
    - 若本次携带了 `sps && pps`，调用 `[self configureSPS:sps pps:pps]`；
    - 若未携带 `sps` 或 `pps`，但**当前 `decoder != NULL && format != NULL` 且 `idr == YES`**，则复用既有解码器直接解码，不再报错！
    - 仅当 `decoder == NULL` 且缺少 `sps`/`pps` 时，才返回 `kVTVideoDecoderBadDataErr` 请求包含参数集的完整关键帧。
- **回归测试**：构造“首帧带 SPS+PPS+IDR → 后续仅含 IDR（无 SPS/PPS）”序列测试，验证第二帧可正常硬解输出而非返回错误。

### [R3-4][P0] macOS `surface_host.m` `objc_setAssociatedObject` 强引用环与旧会话清理覆盖新会话
- **位置**：`src-tauri/src/mods/native_video/macos/surface_host.m:260-296`、`312-345`
- **根因**：
  1. 第 279 行使用 `objc_setAssociatedObject(web, &kSurfaceOwnerKey, p, OBJC_ASSOCIATION_RETAIN_NONATOMIC)` 让 `WKWebView` 强持有 `XbxMacSession *p`，而 `p` 自身又持有 `web` / `surface` 相关引用，形成强引用环或延迟释放。
  2. 当快速连续执行“关闭旧会话 → 打开新会话”时，旧会话的 `xbx_mac_close` 若异步派发主线程清理 `associatedObject` 或恢复 `web.drawsBackground` / `underPageBackgroundColor`，可能把**新会话**刚绑定的 `kSurfaceOwnerKey` 与透明背景属性给覆盖还原，导致新会话视频层被 WebView 不透明背景遮挡黑屏，同时旧 `XbxMacSession` 及 `textureCache` 泄漏。
  3. 异常退出路径（270–277 行）需确认此前已分配的 `textureCache` 是否在 `dealloc` 中正确释放（若 `CVMetalTextureCacheCreate` 成功后再在属性设置处抛异常，必须保证零泄漏）。
- **修复方案**：
  1. `kSurfaceOwnerKey` 改为仅在当前仍是该会话（`objc_getAssociatedObject(web, &kSurfaceOwnerKey) == p`）时才清除关联对象并恢复 `oldDraws` / `oldColor`；新会话 `open` 时若检测到 `previous != nil`，先安全摘除 `previous.surface` 且继承其保存的原始 `oldDraws`/`oldColor`。
  2. 使用弱引用/显式解绑机制打破 `WKWebView ↔ XbxMacSession` 强引用环（在 `xbx_mac_close` 的主线程清理块中校验身份后显式 `objc_setAssociatedObject(web, &kSurfaceOwnerKey, nil, ...)` 并置 `p.web = nil`）。
  3. 核查 `XbxMacSession dealloc` 确保 `textureCache`、`lastDecodedPixel`、`decoder`、`format`、`releaseContext` 均被幂等释放且不重复释放。
- **回归测试**：快速连续 `open -> close -> open` 验证新会话背景透明正常、无旧层残留、无内存/显存泄漏。

### [R3-5][P1] macOS `metal_engine.m` 预算为 `0` 时误回退为默认满额预算，绕过总纹理预算上限
- **位置**：`src-tauri/src/mods/native_video/macos/metal_engine.m:152`、`229`、`372`、`1331-1339`、`1593-1600`、`1652-1660`
- **根因**：
  - 在调用侧（1332 行、1594 行、1653 行）：
    ```objc
    uint64_t srBudget = totalBudget > self.fgPool.allocatedBytes ? (totalBudget - self.fgPool.allocatedBytes) : 0;
    ```
    当 `fgPool`（或 `srPool`）已占满总预算时，算出来的剩余预算 `srBudget` / `fgBudget` 为 **`0`**！
  - 但在池分配函数内部（229 行 `XbxSrPool::ensureForDevice:...budgetBytes:` 和 372 行 `XbxFgPool::ensureForDevice:...budgetBytes:`）：
    ```objc
    uint64_t budget = budgetBytes > 0 ? budgetBytes : kXbxDefaultSrBudgetBytes;
    ```
    把 `0` 错误解释为“未传预算”，反向回退成完整的 `kXbxDefaultSrBudgetBytes`（满额）！导致 SR + FG 实际总显存分配突破预算上限近 2 倍。
- **修复方案**：
  1. 在 `ensureForDevice:...budgetBytes:` 中，**明确将 `budgetBytes == 0` 视为无可用预算，直接释放/拒绝分配并返回 `NO`**（不回退默认值）。
  2. 仅在顶层入口读取外部配置 `params->sr_budget_bytes` 时做默认值兜底（`totalBudget = params->sr_budget_bytes > 0 ? params->sr_budget_bytes : kXbxDefaultSrBudgetBytes`），下传给子池的 `srBudget`/`fgBudget` 严格按硬上限执行。
  3. 同步核查 `windows/d3d11_engine.rs` 是否存在同款 `budget == 0` 回退默认值的问题，保持双端一致。
- **回归测试**：构造紧凑总预算场景（总预算仅够一个池），验证第二池收到 `0` 剩余预算时拒绝分配，总 `allocated_texture_bytes <= texture_budget_bytes`。

### [R3-6][P1] macOS `metal_engine.m` `addPresentedHandler` 与 `addCompletedHandler` / `_inFlight` 顺序与排空隐患
- **位置**：`src-tauri/src/mods/native_video/macos/metal_engine.m:822-865`、`1419-1436`、`1769-1783`
- **根因**：
  1. Metal 的 `[drawable addPresentedHandler:]` 和 `[buffer addCompletedHandler:]` 回调线程及先后顺序并不固定（尤其在窗口最小化/drawable 被丢弃或 `presentDrawable:atTime:` 超时取消时，`presentedTime` 可能为 0 或 `addPresentedHandler` 延迟/不按预期顺序触发）。
  2. 当前 `drainReadyLocked` 仅以队首 `first.gpuCompleted && (fact.status || fact.presented > 0)` 为出队条件：若队首帧因某种原因 `addPresentedHandler` 极晚返回或被系统跳过，整个 `_inFlight` 队列会被永久堵死（达到 `kXbxMaxFramesInFlight` 上限后，755 行 `_inFlight.count >= maxFlight` 永远为真，渲染彻底停摆！）。
  3. 同时在 `presentRgbaTexture`（1419 行）与 `render`（1473 行）中，注册 handler 的顺序与 `status` 判定需确保异常态（`MTLCommandBufferStatusError` 或 `presentedTime <= 0`）都能稳定推进并清理 `_inFlight`。
- **修复方案**：
  1. 在 `presentDrawable` 提交前先统一规范 handler 语义，为 `_inFlight` 中的元素增加 `presentedCallbackFired` 标志与超时兜底（如当 `gpuCompleted == YES` 且超过合理窗口如 250ms 仍未收到 `presentedHandler`，标记降级状态并强制出队，防止 `_inFlight` 死锁堵死渲染队列）。
  2. 当 `buffer` 出现 `MTLCommandBufferStatusError`（`status = -204`）时，确保即使 `addPresentedHandler` 未触发也能立刻被 `drainReadyLocked` 清理并唤醒 `scheduleLocked`。
- **回归测试**：模拟异常/超时呈现回调场景，确认 `_inFlight` 不会永久占满阻塞后续帧。

### [R3-7][P1] macOS `metal_engine.m` `CVMetalTextureCacheRef` 跨 `renderQueue` 与 `captureQueue` 无同步并发访问
- **位置**：`src-tauri/src/mods/native_video/macos/metal_engine.m:883-886`、`1062-1065`、`1807-1841`
- **根因**：
  - `renderQueue` 上的实时呈现（`encodeNv12PassToTarget`、`dispatchFgSingleCbFrom`）与 `captureQueue` 上的实时截图（`captureLatestFrame` 第 1834 行调用 `encodeNv12PassToTarget`）**共享同一个 `self->textureCache`（`CVMetalTextureCacheRef`）**，且无任何锁保护。
  - Apple CoreVideo 文档明确要求 `CVMetalTextureCacheRef` 非线程安全，跨队列并发调用 `CVMetalTextureCacheCreateTextureFromImage` / `CVMetalTextureCacheFlush` 会引发偶发崩溃或渲染花屏。
- **修复方案**：
  - 为 `captureQueue` 创建独立的 `CVMetalTextureCacheRef captureTextureCache`（或在 `encodeNv12PassToTarget` 增加 `textureCache:` 参数，渲染传 `self->textureCache`，截图传 `self->captureTextureCache`；退出时在 `dealloc` 一并释放），实现零锁争用且彻底消除并发 UB。
- **回归测试**：在串流高帧率渲染的同时高频触发 `native_video_capture`，确认无崩溃、无花屏且截图正常。

### [R3-8][P1] macOS `metal_engine.m` 单例 `sceneCutBuffer` 与单字段 `fgLastGpuMs` 在多帧 in-flight 时存在读写竞态
- **位置**：`src-tauri/src/mods/native_video/macos/metal_engine.m:429`、`1086-1255`、`1411`
- **根因**：
  1. `self.fgPool.sceneCutBuffer` 全会话只有一个 `MTLStorageModeShared` 缓冲区：GPU 还在执行帧 N 的光流/场景切换统计（或回调尚未读完 `statsBuf.contents`），CPU 侧帧 N+1 已经提交 `[blit fillBuffer:self.fgPool.sceneCutBuffer ... value:0]` 把它清零覆写！
  2. `self.fgLastGpuMs` 是单一属性：第 1411 行在 `presentRgbaTexture` 编码当下读取的实际上是**上一帧（甚至竞争态下的任意帧）**的 `fgLastGpuMs`，而非当前生成帧对应的真实光流 GPU 耗时，导致 `scheduler.rs` 的 FG 预算治理器拿到错位数据。
- **修复方案**：
  1. 将 `sceneCutBuffer` 改为与 `interpTextures` 一致的双槽环形数组（`sceneCutBuffers[slotIdx]`），按槽位索引与 `interpSlot` 严格绑定，避免前一帧读取未完成时被下一帧清零。
  2. 将光流 `fgCmd` 的 GPU 耗时关联到当前生成帧的上下文对象（如共享引用 `XbxFgMetricsToken` 或在 `fgCmd` 完成后写入对应 `genCandidate` 的 `fg_gpu_ms` 字段；`genCandidate` 在 `drainReadyLocked` 出队前保证已拿到本次光流真实耗时），消除跨帧错位读取。
- **回归测试**：验证 60→120 多帧 in-flight 并发时，场景切换检测与 `fg_gpu_ms` 上报值准确且无竞态告警。

### [R3-9][P1] `core/source_descriptor.rs` 源帧率从 60fps 降至 30fps 时被永久误判为 `source_gap`，无法重学习帧率
- **位置**：`src-tauri/src/mods/native_video/core/source_descriptor.rs:80-98`
- **根因**：
  ```rust
  let delta_ms = (ticks as f64) / 90.0;
  let expected_ms = self.estimated_fps.map(|fps| 1000.0 / fps);
  let source_gap = expected_ms.is_some_and(|exp| delta_ms > exp * 1.75);
  if source_gap {
      self.source_gap_count += 1;
  } else if (4.0..=100.0).contains(&delta_ms) {
      self.deltas_ms[self.cursor] = delta_ms;
      ...
      self.recompute();
  }
  ```
  当源视频从 60fps（`expected_ms = 16.67ms`）切换到 30fps 游戏（`delta_ms = 33.33ms`）时，`33.33 > 16.67 * 1.75 (29.17)`，**每一帧都被判成 `source_gap`**，导致：
  - `deltas_ms` 滚动窗口永远不再更新；
  - `estimated_fps` 永久锁死在 `60.0`、`cadence` 永久锁死在 `Fps60`；
  - `source_gap_count` 每秒狂涨 30 次；
  - 在 60Hz 显示器上 `30→60` 帧生成永远无法激活！
- **修复方案**：
  - 在 `SourceDescriptor` 中增加连续大间隔计数器 `consecutive_gap_deltas: [f64; 4]` / `consecutive_gap_count: usize`：
    - 偶发 1–2 帧 `delta_ms > exp * 1.75` 仍视为真实 `source_gap`（保持抗丢帧抖动能力）；
    - 若连续 N 帧（如 3–4 帧）的 `delta_ms` 落在合理帧间隔区间（如 `4.0..=100.0ms`）且彼此方差很小（例如相对偏差 `< 25%`），判定为**源帧率模式真实降档切换**，立即清空旧滚动窗口并灌入这批新样本调用 `recompute()`，平滑收敛至新帧率（如 30fps）。
    - 一旦出现正常范围内的帧，重置 `consecutive_gap_count = 0`。
- **回归测试**：在 `native_video/core/tests.rs` 新增单测：
  - 60fps 稳定 10 帧后切为 30fps 连续 6 帧，断言 `cadence` 收敛为 `TransportCadence::Fps30`、`estimated_fps ≈ 30.0`，且 `source_gap_count` 不再无限递增；
  - 60fps 中偶发单次 33ms 丢帧仍识别为 `source_gap` 而不误切为 30fps。

### [R3-10][P1] `native_video/mod.rs` 在 `with_webview` 回调中持锁调用 `MacOsBackend::open` 存在主线程死锁/重入隐患
- **位置**：`src-tauri/src/mods/native_video/mod.rs:298-339`
- **根因**：`window.with_webview` 闭包在 macOS 主线程运行，其内部先获取了 `let mut active = state.inner.active.lock();`，并在持锁状态下调用 `macos::MacOsBackend::open(...)` 和 `backend.update_render_params(...)`。一旦 `open` 内部初始化 DisplayLink、视图布局回调或同步触发任何尝试读/锁 `Sessions.inner.active` 的路径（或与外部正等待 `rx.await` 的线程竞争同一锁），就会触发主线程死锁或阻塞 UI。
- **修复方案**：
  1. 先短锁校验当前 `epoch` 是否仍有效，**立即释放 `state.inner.active` 锁**；
  2. 在**无锁**状态下调用 `MacOsBackend::open(...)` 与 `update_render_params(...)`；
  3. 再次短锁校验 `epoch` 是否仍匹配：匹配则写入 `*slot = Some(...)`；若期间已被新会话取代或关闭，则释放锁后立即 `drop(backend)` 销毁刚创建的孤儿后端（避免泄漏且不持锁销毁）。
- **回归测试**：核验快速连续 `open` / `close` 竞态下旧 `epoch` 后端能被安全丢弃且无死锁。

### [R3-11][P2] `scheduler.rs` 的 `effective_shader_params` 未结合解析后的 `FrameGenerationMode::Off`
- **位置**：`src-tauri/src/mods/native_video/core/scheduler.rs:143-157`、`577-630`
- **根因**：`effective_shader_params` 仅检查了 `self.render_config.frame_generation_enabled`（用户开关），未检查当前实际解析后的 `self.fg_mode`（例如 60Hz 显示器 + 60fps 源时 `fg_mode == FrameGenerationMode::Off`，或者处于强制降级态）。因此仍会把 `params.fg_enabled = 1` 下发给底层 Metal/D3D11 后端，触发不必要的 FG 队列路径、前帧缓存保留甚至预热开销。
- **修复方案**：
  1. 区分“用户意图开启（`render_config.frame_generation_enabled`）”与“运行时实际可执行（`self.fg_mode != FrameGenerationMode::Off && !self.fg_governor.is_degraded()`）”。
  2. 当 `fg_mode == FrameGenerationMode::Off` 时，`effective_shader_params` 应将下发给渲染后端的 `params.fg_enabled = 0`（或确保在 `fg_mode` 状态翻转时置位 `self.params_dirty = true` 并刷新后端参数），确保后端真正回到零开销直通模式；同时诊断面板仍可通过 `render_config.frame_generation_enabled` 与 `fg_mode` 区分“用户开启但当前条件不满足”。
- **回归测试**：在 `native_video/core/tests.rs` 补充 60Hz 屏 + 60fps 源开启 FG 时的测试，断言下发后端的 `effective_shader_params().fg_enabled == 0`；源切换为 30fps 后 `params_dirty` 置位且 `fg_enabled == 1`。

---

## 五、阶段 4 待改清单：子系统 4（原生手柄与输入链路）

### [R4-1][P1] macOS `MacosGcDriver::controller_id` 将动态数组下标 `index` 编入设备 ID，多手柄拔插时引发 ID 漂移
- **位置**：`crates/ohmygamepad/src/driver/macos.rs:78-85`、`242-260`
- **根因**：
  ```rust
  let ptr = controller as *const GCController as usize;
  format!("macos-gc:{ptr:x}:{index}:{category}:{vendor}")
  ```
  `GCController::controllers()` 返回当前在线手柄数组。当同时连接手柄 A（`index = 0`）和手柄 B（`index = 1`），拔掉手柄 A 后，手柄 B 的 `index` 会从 `1` 变成 `0`！即使其对象地址 `ptr` 完全未变，生成的 `device_id` 也变了。
- **实机影响**：`ohmygamepad` 会误判手柄 B 发生了一次“断开 + 新设备接入”，清空手柄 B 的所有按键状态、触发 `ResetReason::DeviceChanged` 复位帧并中断正在进行的震动与输入焦点。
- **修复方案**：
  - 移除 `controller_id` 中的 `:{index}`，直接使用 `format!("macos-gc:{ptr:x}:{category}:{vendor}")`（`GCController` 实例指针在同一次连接生命周期内天然唯一；如未来有持久化需求可结合系统 `productCategory` + 句柄唯一性，绝不混入易变的数组下标）。
- **回归测试**：在 `crates/ohmygamepad` 补充设备 ID 稳定性单测，确保同一设备在不同数组索引下生成完全一致的 ID。

### [R4-2][P2] 所有权切换（`Stream` ↔ `Ui` / `Blocked`）与 `input_bridge` 复位/反馈协同核验
- **位置**：`crates/ohmygamepad/src/business/mod.rs:945-995`、`src-tauri/src/mods/native_rtc/input_bridge.rs`
- **现状与风险**：
  - 当 `owner` 从 `Stream` 切到 `Ui`（打开串流菜单）时，`business/mod.rs:986-995` 会发出最后一帧中性复位帧（`reset_reason: Some(OwnerChanged)`），随后在 `Ui` 态不再产出 `StreamGamepadFrame`。
  - 需要与 R2-5（复位帧遇水位线拒发时不可丢失）和 R2-6（切到 `Ui` 后无 `StreamGamepadFrame` 期间 28B 视频帧反馈仍能定时冲刷）形成端到端闭环：
    1. 切入菜单瞬间的中性复位帧若首次因通道水位线被拒，必须能在下次重试中发出去（防止游戏内角色一直向某个方向奔跑/卡键）；
    2. 停留在菜单期间画面仍在播放，28B 渲染帧反馈仍需稳定送达服务端。
- **回归测试**：补充端到端联调单测：按住方向键切入 `Ui` 菜单 → 即使首包被拒仍能发出中性复位帧 → 菜单停留期间持续收到原帧呈现回执仍能发出 28B 反馈。

---

## 六、阶段 5 待改清单：子系统 5（前端原生运行时与 Tauri 壳层）

### [R5-1][P0] `native-runtime.ts` 的 `requestReconnect` 复用已失效旧 `spec.sessionId` 且绕过外层重连协调器
- **位置**：`src/streaming/runtime/native-runtime.ts:452-474`、`585-597`
- **根因**：
  1. 收到后端 `reconnectRequested` 事件时（466 行），直接内部调用 `requestReconnect(reconnectReason)`，绕过了外层 `runtime-host.ts` / `useStreamExecution.ts` 的重连协调器（导致外层状态机不知道正在重连、无法重新向 Xbox 申请新的串流会话与新 `sessionId`，也无法统计重试次数或取消操作）。
  2. `requestReconnect`（589–596 行）直接拿旧的 `lastLaunchSpec` 先 `stop()`（关闭旧服务端/原生会话）再 `launch(spec)`，用同一个已关闭/失效的 `spec.sessionId` 重新走 `startSession` + `exchangeOffer`，在 Xbox 信令服务端大概率直接失败。
  3. `reconnectInFlight` 在 465 行置位、471 行 `.finally` 复原，但若期间用户主动触发 `stop()` 或手动重连，与内部 `requestReconnect` 的 `await stop()` / `await launch()` 交叉执行，容易产生 `generation` 错乱或把已停止的会话又拉起。
- **修复方案**：
  1. 核对 `runtime-host.ts` 与 `browser-runtime.ts` 的重连事件契约：当收到原生侧 `reconnectRequested` 时，改为通过标准 runtime 事件向上上报（如 `emit({ type: 'reconnectRequested', reason: reconnectReason })` 或交给 `useStreamExecution` 统一创建新 `ConnectionRecoveryOperation` 并重新协商会话），不再在 `native-runtime.ts` 内部私自用旧 `spec.sessionId` 重跑 `launch(spec)`。
  2. 若确需支持同会话底层 ICE Restart，应走原生 `ice_restart` 专用 RPC 而非 `stop + launch(oldSessionId)`；全量会话重连必须由外层重新申请或明确传入新会话规格。
  3. 保护 `reconnectInFlight` 与 `generation` 守卫：一旦 `stop()` 外部调用使 `generation` 递增，进行中的重连流程必须立即中止且不得覆盖新状态。
- **回归测试**：在 `src/streaming/runtime/native-runtime.test.ts` 新增单测：
  - 模拟 `reconnectRequested` 事件，验证上报给外层协调器或受 `operation.signal` 控制，不会静默使用已作废的旧会话强行重启；
  - 模拟重连进行中调用外部 `stop()`，验证不会复活旧会话。

### [R5-2][P1] `native-runtime.ts` `launch()` 异步竞态与异常清理路径会污染新世代状态
- **位置**：`src/streaming/runtime/native-runtime.ts:360-426`、`550-558`
- **根因**：
  - `launch()` 在 `await native_video_open`（417 行）和 `await nativeRtcRpc.startSession`（后续 `try` 块内）之间存在多个异步挂起点。
  - 若旧 `launch(token = 1)` 在 `startSession` 失败进入 `catch (error)`（550–558 行），而此时外部已经发起了新 `launch(token = 2)`：旧 `launch` 的 `catch` 块**没有校验 `if (token === generation)`**，就直接把共享的 `nativeVideoOpened = false`、`videoEpoch = 0`、`activeSessionId = null`、`clearTimersAndListeners()`、`deps.setStreamReady(false)` 全部清空，直接把正在运行的新会话（`token = 2`）给砸毁！
- **修复方案**：
  1. 在 `catch (error)` 中：
     - 始终关闭本次失败的 `nextEpoch`（`await closeVideoSurface(nextEpoch)`）和本次可能已建起的 `spec.sessionId`（仅针对本世代资源）；
     - **仅当 `token === generation` 时**，才重置共享状态（`clearTimersAndListeners()`、`nativeVideoOpened`、`videoEpoch`、`activeSessionId`、`setStreamReady(false)`）。
  2. 在 `launch()` 每个 `await` 恢复后均校验 `if (token !== generation || operation?.signal.aborted)`，并在提前返回前确保释放本世代已打开的 `nextEpoch` 与 RTC 会话。
- **回归测试**：在 `native-runtime.test.ts` 编写竞态测试：`launch #1` 挂起后触发 `launch #2`，随后让 `launch #1` reject，断言 `launch #2` 的 `activeSessionId`、`videoEpoch` 与监听器完好无损。

### [R5-3][P1] `native-runtime.ts` 初始化阶段误传 `superResolutionOverride`，覆盖用户超分偏好
- **位置**：`src/streaming/runtime/native-runtime.ts:87-106`、`394-404`、`599-611`
- **根因**：
  - 第 394–404 行调用：
    ```ts
    const initialConfig = buildNativeVideoConfigFromDisplayState(
      {
        ...,
        render: spec.render,
        superResolutionExperimental: spec.clientExperimentalSuperResolution,
      },
      spec.clientExperimentalSuperResolution, // <-- 误作为 superResolutionOverride 传入
    )
    ```
  - 第 90 行 `const srEnabled = superResolutionOverride ?? resolveSuperResolutionUserIntent(...)` 导致一旦 `spec.clientExperimentalSuperResolution` 为 `true`（哪怕用户在画面设置中把 `render.superResolutionPreference` 设为 `'off'`），启动时仍强制开启超分！而随后第一次调用 `applyDisplayState(state)`（第 600 行不传 override）又会把它关掉，造成启动态与运行态行为打架。
- **修复方案**：
  - 移除第 403 行多余的 `spec.clientExperimentalSuperResolution` 第二参数，统一由 `resolveSuperResolutionUserIntent({ superResolutionPreference: state.render.superResolutionPreference, displaySuperResolutionExperimental: state.superResolutionExperimental })` 决定 `srEnabled`，保证 `launch()` 与 `applyDisplayState()` 语义 100% 一致。
- **回归测试**：在 `native-runtime.test.ts` 新增单测：`clientExperimentalSuperResolution = true` 且 `render.superResolutionPreference = 'off'` 时，`native_video_open` 收到的 `superResolutionEnabled` 必须为 `false`。

### [R5-4][P1] `native-runtime.ts` 的 `setMicrophoneEnabled` 缺少会话世代守卫与错误兜底
- **位置**：`src/streaming/runtime/native-runtime.ts:624-639`
- **根因**：
  1. `await deps.nativeRtcRpc.setMicrophoneEnabled({ enabled })` 异步返回后，未检查 `generation` 与 `activeSessionId` 是否已变更/关闭；若在等待期间会话已关闭或切换到新会话，仍会覆写 `lastSnapshot` 并向外发送 `microphoneStateChanged` 事件，污染 UI 或新会话状态。
  2. 当 RPC 失败抛出异常时，缺少对 UI 状态的明确回滚或一致返回语义（需结合调用方 `useStreamExecution.ts` 确认失败时是否应同步回写当前真实状态）。
- **修复方案**：
  - 在进入 `setMicrophoneEnabled` 时记录 `const token = generation; const sessionId = activeSessionId;`；
  - `await` 返回后校验 `if (token !== generation || activeSessionId !== sessionId) return false;` 再更新 `lastSnapshot` 和 `emit({ type: 'microphoneStateChanged', ... })`。
  - 若 RPC 异常，保持不误发成功态事件（并视外层契约抛出或记录 trace）。
- **回归测试**：在 `native-runtime.test.ts` 模拟 `setMicrophoneEnabled` 挂起期间执行 `stop()`，断言完成后不触发 `microphoneStateChanged` 事件。

### [R5-5][P2] `healthSnapshot` 带来的 `srActive` 变更未同步广播 `renderStateChanged`
- **位置**：`src/streaming/runtime/native-runtime.ts:435-451`、`804-808`
- **根因**：`getDiagnosticsSnapshot()`（804 行）综合 `lastPresent?.srActive` 与 `vp.srActiveBackend` 计算 `srActive`，但收到 `healthSnapshot` 更新 `lastSnapshot`（435–451 行）时，如果 `srActive` 发生翻转（例如超分因显存预算或 PSO 预热完成在运行期动态启停），未检查并广播 `renderStateChanged`，导致前端控制栏/HUD 展示的 `superResolutionActive` 滞后甚至不刷新。
- **修复方案**：
  - 在 `native-runtime.ts` 维护 `lastEmittedSrActive: boolean`，在 `handlePresentReceipt`、`healthSnapshot` 和 `applyDisplayState` 中统一计算有效 `srActive`，只要相对上次广播发生变化（且 `currentConfig != null`）即发送 `renderStateChanged`。
- **回归测试**：在 `native-runtime.test.ts` 验证 `healthSnapshot` 携带 `videoPipeline.srActiveBackend = 'metal-fx'` 后自动派发 `renderStateChanged`（`superResolutionActive: true`）。

### [R5-6][P0] Tauri `on_page_load` 页面刷新/重载时未关闭活跃 `native_rtc` 会话，导致僵尸连接泄漏
- **位置**：`src-tauri/src/lib.rs:188-196`
- **根因**：
  ```rust
  .on_page_load(|webview, _payload| {
      #[cfg(feature = "native-hybrid")]
      if webview.label() == "main"
          && matches!(_payload.event(), tauri::webview::PageLoadEvent::Started)
      {
          webview.state::<mods::native_video::Sessions>().reset();
      }
      ...
  })
  ```
  当 WebView 发生刷新（开发态热重载、Cmd+R 或异常导航重载）时，只重置了 `native_video::Sessions`，**完全没有关闭 `state.native_rtc` 的活跃会话**！
- **实机影响**：页面刷新后，后台旧的 `libwebrtc` PeerConnection 仍在继续收帧、推流、跑 250ms 诊断循环和 ICE 轮询，持续占用网络、CPU 与远端 Xbox 会话名额；用户再次进入串流时还会和僵尸会话抢占音频设备或冲突。
- **修复方案**：
  - 在 `PageLoadEvent::Started` 分支中（`#[cfg(feature = "native-rtc")]`）同步检查 `webview.app_handle().try_state::<AppState>()`，调用 `let _ = state.native_rtc.close_session(NativeRtcCloseParams { session_id: None });`（且顺序上建议先关 `native_rtc` 截断帧输入，再 `native_video::Sessions::reset()`，避免卸载视频层瞬间仍有帧回调撞入）。
- **回归测试**：核查 `native_rtc::close_session` 幂等性（无活跃会话时零开销直接返回 `Ok`），确认不会阻塞 `on_page_load`。

### [R5-7][P1] 应用退出 `shell::terminate` 未显式关闭 `native_video::Sessions`
- **位置**：`src-tauri/src/shell/mod.rs:287-325`
- **根因**：`terminate()` 按顺序关闭了 `state.native_rtc.shutdown().await`、`state.gamepad.shutdown()`、`state.streaming.shutdown().await`，唯独漏掉了 `app_handle.try_state::<mods::native_video::Sessions>()` 的 `reset()`。
- **实机影响**：退出时 Metal/CAMetalLayer DisplayLink、VideoToolbox 解码会话或 Windows D3D11/DirectComposition 窗口子层未在退出流程中优雅停止，可能触发 macOS 退出阶段回调竞争或资源告警。
- **修复方案**：
  - 在 `shell::terminate` 中，紧跟 `state.native_rtc.shutdown().await` 之后（确保视频源已停止投递），增加：
    ```rust
    #[cfg(feature = "native-hybrid")]
    if let Some(video_sessions) = app_handle.try_state::<mods::native_video::Sessions>() {
        video_sessions.reset();
    }
    ```
- **回归测试**：确认退出链路中 `native_rtc` 先停、`native_video` 后停、`gamepad` 与 `streaming` 依次停，无死锁、无空指针解引用。

### [R5-8][P1] 窗口可见性/最小化事件未同步至 `native_rtc`，无法支撑 R2-1 闭环
- **位置**：`src-tauri/src/lib.rs:197-208`
- **根因**：`on_window_event` 目前只转发了 `WindowEvent::Focused` 给 `state.gamepad`，未把窗口最小化/隐藏/恢复等可见性信号同步给 `state.native_rtc`。
- **修复方案**：
  1. 在 `src-tauri/src/lib.rs` 的 `on_window_event` 中，对 `main` 窗口监听可见性相关事件（如结合 `window.is_minimized()` / `window.is_visible()` 以及 macOS `WindowEvent::Occluded(occluded)` 如有提供，更新 `state.native_rtc.set_window_visible(...)`）。
  2. 同时在 `native_rtc` 暴露轻量 RPC（如 `native_rtc_set_visibility`）或由前端 `native-runtime.ts` 监听 `document.visibilitychange` 同步调用，与原生窗口事件双重兜底，确保 macOS/Windows 下最小化、隐藏、锁屏、全屏切换都能准确更新 `visible`。
- **回归测试**：在 `native-runtime.test.ts` 与 `native_rtc/service.test.rs` 覆盖 `visibilitychange` / `set_window_visible(false -> true)` 全路径。

---

## 七、建议实施顺序与验证门禁

### 7.1 分批次落地计划

建议严格按依赖关系分 4 个独立批次在 `/Users/guo.xu/.codex/worktrees/macos-hybrid-present/xbxrc` 中实施，每批完成后立即跑对应测试，确认全绿再推进下一批：

1. **批次 A（阶段 2：`src-tauri/src/mods/native_rtc`）**
   - 优先顺序：R2-1（可见性）→ R2-7（jitter 二次除法）→ R2-8（原帧呈现计数）→ R2-5（input coalescer）→ R2-6（28B 空闲帧反馈冲刷）→ R2-3（ICE 重试与唤醒）→ R2-4（纯 STUN）→ R2-2（L2 显示重建闭环）→ R2-9（audio completion）。
   - 局部验证：`cargo test --manifest-path src-tauri/Cargo.toml --features pure-native mods::native_rtc`
2. **批次 B（阶段 3：`src-tauri/src/mods/native_video`）**
   - 优先顺序：R3-1（Windows 常量修复）→ R3-2 & R3-3（macOS VT 锁与无内联 SPS/PPS 的 IDR）→ R3-4（`surface_host.m` 关联对象与生命周期）→ R3-5（0 预算回退漏洞）→ R3-7（独立截图 `CVMetalTextureCacheRef`）→ R3-8（双槽 `sceneCutBuffer` 与帧绑定 `fg_gpu_ms`）→ R3-6（`_inFlight` 排空兜底）→ R3-9（源帧率降档重学习）→ R3-10（`with_webview` 锁拆分）→ R3-11（`effective_shader_params` 绑定 `fg_mode`）。
   - 局部验证：`cargo test --manifest-path src-tauri/Cargo.toml --features pure-native mods::native_video`
3. **批次 C（阶段 4：`crates/ohmygamepad`）**
   - 优先顺序：R4-1（macOS 手柄 ID 去 `index`）→ R4-2（联调验证复位帧与反馈不饿死）。
   - 局部验证：`cargo test -p ohmygamepad`
4. **批次 D（阶段 5：前端 `native-runtime.ts` + Tauri 壳层 `lib.rs` / `shell/mod.rs` + 阶段 1 边界复核）**
   - 优先顺序：R5-6（`on_page_load` 关 `native_rtc`）→ R5-7（`terminate` 关 `native_video`）→ R5-8（窗口可见性同步）→ R5-1（重连协调）→ R5-2（`launch` 世代守卫）→ R5-3（超分偏好一致）→ R5-4（麦克风世代守卫）→ R5-5（`srActive` 事件同步）→ 复核 R1-1 & R1-2。
   - 局部验证：Vitest（`native-runtime.test.ts`、`native-backend.test.ts`）+ `vue-tsc --noEmit` + `pnpm lint:fix`。

### 7.2 最终全量验收门禁

所有批次完成后，在 `/Users/guo.xu/.codex/worktrees/macos-hybrid-present/xbxrc` 执行以下全量检查并留存摘要：

- **Rust 格式化与编译/测试**：
  - `cargo fmt --check`
  - `cargo test -p xbox-native-rtc --features libwebrtc`
  - `cargo test -p ohmygamepad`
  - `cargo test -p xbox-streaming-protocol`
  - `cargo test --manifest-path src-tauri/Cargo.toml --features pure-native`
- **前端代码规范、类型与测试**：
  - `pnpm lint:fix`
  - `pnpm exec vue-tsc --noEmit`
  - `pnpm test -- src/streaming/runtime/native-runtime.test.ts src/shared/gamepad/native-backend.test.ts src/shared/gamepad/input-controller.test.ts`
- **工作区整洁度检查**：
  - `git diff --check`
  - 确认无遗留临时文件、保留既有未提交改动且无无关回归。
- **实机手工验收重点（交付给用户最终验收）**：
  - 长时间串流 + 窗口最小化/切后台 1 分钟后恢复（核验不触发 L2/L3 假重连）；
  - 无手柄/打开串流菜单停留 30 秒以上（核验 28B 反馈持续上报、不降分辨率）；
  - 60fps 菜单切入 30fps 游戏且开启帧生成（核验 `SourceDescriptor` 重学习为 30fps 并激活 `30→60`）；
  - 串流过程中高频截图 + 开关超分/帧生成 + 刷新 WebView（核验无花屏/无崩溃/无僵尸连接）；
  - 多手柄热插拔（先插 A、B 后拔 A，核验 B 不发生状态抖动或中断）。
