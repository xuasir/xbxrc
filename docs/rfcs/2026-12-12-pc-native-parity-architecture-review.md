# PC 原生能力对齐、架构与全链路整改融合 RFC

> 本 RFC 统一能力矩阵、架构责任、已完成基线与后续整改合同。来源报告保留审查快照，后续进度和关闭证据集中回写本 RFC；工程全部完成后形成最终 Report。

## Status

- Completion: 两份来源文档已融合，并完成第二轮全链路源码级深度审查与设计细化；已完成工程沿来源证据继承，并行工作区改动（`streaming_desktop` / 协议扩展）已纳入对账与加固合同，双端实机验收 pending。
- Current State: in-progress（设计细化完成，进入 M0 基线对账与 M1–M6 分阶段实施）；用户已授权全部工程实施。
- Owner: 主窗口，单窗口直接执行。
- Last Updated: 2026-12-12（Asia/Shanghai）。
- Task ID: `2026-12-12-pc-native-parity-architecture-review`；文档融合任务 `2026-12-12-pc-native-rfc-consolidation`。
- Current Branch / Checkout: `native` / `/Users/guo.xu/Documents/code/games/xbxrc`，本轮文档基线 `6c3ff78a`（含工作区并行改动快照）。
- Source Review Baseline: `codex/macos-hybrid-present` / HEAD `bd09e4dc`，包含当时工作树修改；旧 worktree 路径作为历史来源保留。
- Browser Reference: `main` / `origin/main` 的 `b374d765`，原审查记录已由 native 历史吸收。
- Authorization: 用户明确要求“直接全部实施”；主窗口按融合方案、合理性校准与本轮细化合同完成 M0–M6 工程及最小自动验收，实机/长测沿既有约定。
- Evidence: [审查与本轮融合验收](../../dev-docs/validation/2026-12-12-pc-native-parity-architecture-review/README.md)。

## Background & Source Reconciliation

原生三核心为 `ohmygamepad`、`xbox-native-rtc` / `mods/native_rtc` 与 `native_video`。公共认证、Xbox API、SessionFlow、信令、配置、相册与 trace writer 继续复用；Vue 负责 UI、几何导航与意图投影。

本次融合以原架构 RFC 的 B01–B36、A01–A12、F01–F17 为主干，纳入[全链路审查报告](../reports/2026-12-12-pc-native-audit-remaining-fixes.md)的已完成 RTC 修复与 R1-1–R5-8 共 32 项候选整改。平台安全问题汇总为 F18；F 是责任与验收合同，R 是具体问题，数量按各自维度统计。

### 来源与状态裁决

| 事项 | 来源记录 | 融合后的处理 |
| --- | --- | --- |
| 架构与能力审查 | bd09e4dc；17 个 F、36 个 B、12 个 A；工程 planned | 保留问题语义与能力参照，具体缺陷关联 R 编号 |
| RTC 底座修复 | 报告记录阶段 1 主修复完成，20/20 单元测试通过 | 继承为来源已完成基线；实施前核对 native 当前源码与证据 |
| ICE Restart | 原 RFC 记录 SDK 参数消费缺口；报告记录参数已透传 | SDK 参数已完成（来源记录）；宿主信令、候选任务与执行仲裁继续进入 F04/R2-3/R5-1 |
| 视频 jitter-buffer delay | 原 RFC 记录均值口径失真；报告记录 FFI 改为相邻采样差分均值 | FFI 差分均值已完成（来源记录）；协调器二次除法进入 F05/R2-7 |
| 音量/静音与通道启动 | 报告记录真实音轨控制、失败后 in-flight 释放已完成 | 保留已完成基线；设备路由、麦克风和重连意图继续分项验收 |
| 开发与发行位置 | 两份来源均指向旧 codex worktree 与双引擎阶段 | 继承[原生迁移成果](2026-12-12-native-only-development.md)；主目录 native、默认 pure-native、target/native 与现有 Native WIP 身份 |
| 32 项剩余问题 | 报告的 30 项待改 + 2 项边界复核 | 保留原编号与严重度；M0 按当前源码逐项判定已吸收/待修/待复现/待实机 |
| 验证方式 | 报告按子系统批次全量验收；RFC 按跨层合同验收 | 合并为依赖阶段、阶段定向冒烟与最终关联验收；实机和长测按既有约定执行 |

本轮证据范围为文档整合与当前开发约定核对。源报告中的测试成绩和缺陷定位保留原工作区资格；当前代码关闭状态在后续 M0 对账时更新。

### 当前源码合理性复核（2026-12-12）

总体方向成立，真实事实、恢复执行、反馈存活与生命周期是优先整改主线。当前 `native` / `6c3ff78a` 的定向源码复核及本机 SDK 合同核对见[合理性复核证据](../../dev-docs/validation/2026-12-12-pc-native-parity-architecture-review/reasonableness-review.md)。源报告 P0/P1/P2 继续保留来源资格，当前工程严重度依据下表和 M0 对账更新。

| 项目 | 当前证据与裁决 | 执行调整 |
| --- | --- | --- |
| R2-2/R2-7/R2-8/F02 | L2 只有关键帧请求；毫秒均值再除 emitted；生成呈现混入原帧；完成在真实执行前生成 | 保持高优先，真实执行/计数/回执一起闭合 |
| R2-3/R2-5/R2-6/R3-1/R3-3/R3-5/R3-9/R5-2/R5-6 | 源码确认候选丢失、输入提前提交、反馈依赖输入、失效 Windows 常量、IDR 参数集限制、零预算回退、节拍锁定、旧 catch 清新状态与重载漏关 RTC | 按确定因果实施；用户体感、远端降档和平台故障影响量单独取证 |
| R3-2 | MacOsBackend 已有 decode_lock 与 session RwLock；VT flags=0 按 SDK 合同同步完成，close 等待在途 FFI | 原“并发 UAF”定性转为待证实；保留单帧错误策略与确定退役评估，锁方案复用已有边界 |
| R3-4 | p.web 已是 weak；close 已校验 associated owner == p；背景继承已实现 | 原“强引用环/旧清理覆盖新 owner”定性转为待复现，优先核对剩余异步资源退役 |
| R5-1 | native_rtc close 只关闭本地 Peer；Xbox SessionFlow close 是独立接口 | 同 sessionId 重协商合法性按服务端合同判断；统一恢复 owner、restart/重建范围、取消和代次是确定整改目标 |
| R3-7 | 本机 CVMetalTextureCache 头文件提供 API，线程安全论据需进一步来源证明 | 独立 cache 作为所有权/隔离方案；跨队列 UB 作为待证实风险 |
| R3-8/R3-11 | FG 成本跨帧身份缺口成立；有效模式与用户意图分列有价值 | 资源租约覆盖全部在途 GPU 与 CPU 消费，生产生成与恢复探测分别设资格 |
| 32 项总量与高级能力 | 总量来自来源候选；四态、原生键盘、VRR 等包含能力建设 | M0 更新当前成立问题与严重度；基础缺陷修复与高级能力分门交付 |

本次源码复核直接覆盖网络候选、恢复闭环、media supply、steady supply、submit/present 排空与原/生成帧供给 delta；实际延迟、物理呈现与远端码率效果沿双端实机门判断。

### 并行工作区改动纳管与缺陷校准（`streaming_desktop` / 协议扩展）

当前工作区已并行落地 `src-tauri/src/shell/streaming_desktop/*`（四态 `OverlayCoordinator`、`SystemEnvironmentMonitor`、`MkbInput`、`macos.m`/`windows.cpp`）、`xbox-streaming-protocol` MKB 报文、`native_rtc/service.rs` 的 `request_environment_restart` / `active.input_sequence` 与 `native_video/mod.rs` 的 `set_environment_constrained`。经逐文件源码审查，该并行基线方向与 A09/A10/B22 一致，但存在以下 **6 项必须纳入本 RFC 整改闭环的硬缺陷（P-1–P-6）**，禁止未加固即宣告对应能力关闭：

| ID | 归属 F / R / M | 源码实锤缺陷 | 纳管与加固要求 |
| --- | --- | --- | --- |
| P-1 | F04 / R2-3 / R5-1 / M2 | `service.rs::request_environment_restart` 绕过 `NativeStreamCoordinator` 与前端 `connectionRecovery` operation；未唤醒/切换远端 ICE 轮询任务（且现有 `submit_ice`/`poll_ice` 固定 `restart: false`）；未与 L3 互斥、无超时/取消与回执回灌 | 统一并入 Tier 3A 同会话 ICE Restart：由系统环境事件上报协调器仲裁生成 `action_id`，复用统一 ICE Restart 执行器并切换候选任务 `restart=true` 与 `ice_restart_epoch` |
| P-2 | F14 / A09 / M5 | `DesktopStreamHost::install` 在异步 `with_webview` 的 `native.start()` 返回 `Ok(())` 时提前置 `wake_armed = true`（即使 `xbx_desktop_start` 返回 NULL 也会误入 PureDirect）；macOS `RegisterEventHotKey` 与 Windows `RegisterHotKey` 为系统级全局热键，非串流/非前台会吞掉其它应用的 `Ctrl+Shift+M`；双端 8ms（125Hz）定时器常驻，无串流时仍持续抢锁调 `apply()` | `wake_armed` 仅在底层注册成功回调后置位；快捷键改按“活跃串流前台/PureDirect 按需启用”或事件放行语义，避免全局吞键；8ms 定时器仅在活跃串流且 MKB 捕获开启期间运行，空闲零唤醒 |
| P-3 | F14 / F18 / M1 & M5 | `DesktopStreamHost::apply` 持 `DesktopStreamHost.state` 锁期间跨模块调用 `native_video::Sessions`、`keepawake`、`gamepad.set_ui_capture`、`native.set_capture` 与 `native_rtc.send_input_packet`；`macos.m::xbx_desktop_stop` 非主线程 `dispatch_sync(main_queue)` 存在死锁风险，`native_events.rs::stop` 释放 `context` 需与已排队异步回调严格同步 | `apply()` 改为“短锁计算状态转移计划 → 锁外执行跨模块副作用”；`stop()` 先置原子 `stopped` 屏障并确保所有异步回调/observer 退出后再释放 `context`，避免非主线程 `dispatch_sync` 与持锁交叉 |
| P-4 | F06 / F11 / R2-5 / R2-6 / M3 | `service.rs::send_input_packet` 在底层发送成功前即 `fetch_add` 递增 `active.input_sequence`，且 `channels.rs:488` 在发送前 `drain(..)` 反馈队列（发送失败即丢失该批 28B 反馈且序列空跳）；`input_bridge.rs` 仍保留独立 `UpstreamCoalescer.sequence` | 与 R2-5/R2-6 合并为唯一会话序列源 + 两阶段事务提交（`peek → build → send → commit`），移除 `UpstreamCoalescer` 私有序列号，仅 `Ok(())` 提交序列、反馈出队与末值状态 |
| P-5 | F03 / F12 / F14 / R3-11 / R5-5 / R5-8 / M1 & M4 & M5 | `OverlayCoordinator::state()` 仅以 `focused` 判定 `Background`（多屏切副屏仍可见视频时误判），未接入 `is_minimized` / `is_visible` / 遮挡事实；`native_video::set_environment_constrained` 直接覆盖 `super_resolution_enabled`/`frame_generation_enabled`，未写入意图/有效模式分离模型 | M1 先将窗口可见性/最小化/遮挡与焦点分离接入 `RuntimeState` 与 `OverlayCoordinator`；M4 将环境约束纳入有效模式与 `inactiveReason` 投影，保留用户意图不漂移 |
| P-6 | F14 / F18 / R5-7 / M1 | `shell/mod.rs::terminate` 已关 `native_rtc` / `gamepad` / `streaming` / `DesktopStreamHost`，但仍缺少显式退役 `native_video::Sessions`，且 `DesktopStreamHost` 停输入捕获应在 RTC/video 关闭之前 | 按确定顺序收尾：`DesktopStreamHost` 停捕获 → `native_rtc.shutdown()` 截断帧输入 → `native_video::Sessions::reset()` 退役平台渲染/解码 → `gamepad.shutdown()` → `streaming.shutdown()` → `DesktopStreamHost.shutdown()` → `keepawake.stop()` |
### Related Docs

- [PC 原生串流顶层规划](2026-12-08-pc-native-streaming-top-level-plan.md)
- [纯原生架构与双引擎历史整合](2026-12-12-pc-pure-native-architecture-and-engine-switch.md)
- [原生手柄重设计](2026-12-11-native-gamepad-redesign.md)
- [双端原生视频重设计](2026-12-11-pc-native-video-pipeline-redesign.md)
- [原生 WebRTC 重设计](2026-12-12-pc-native-webrtc-redesign.md)
- [当前开发与发行约定](../../dev-docs/desktop-editions.md)
- [Windows 混合实流](../../dev-docs/validation/2026-12-12-windows-hybrid-performance/README.md)
- [原生全输入审计](../../dev-docs/validation/2026-12-12-stream-menu-input-handoff/all-input-audit.md)
- [Gen FPS 修复证据](../../dev-docs/validation/2026-12-12-native-gen-fps-zero/README.md)

## Goal

1. 将 Browser 交付能力、原生架构责任与具体缺陷关联为可追溯的整改合同。
2. 优先补齐真实事实、平台资源安全、恢复执行及完成回执，保证六维表现可由 trace 复盘。
3. 闭合输入成功提交、neutral、独立帧反馈、ICE 存活与代次清理。
4. 统一设置消费、最新意图恢复、渲染/Capture、四态直显与系统环境治理。
5. 沿当前 native 开发线完成双端验收及既有 Native WIP 发行闭环。

## Scope

- `crates/xbox-native-rtc/`：C ABI、libwebrtc stats、SDP/ICE、四通道、反馈与恢复诊断。
- `crates/ohmygamepad/`、`src-tauri/src/mods/gamepad/`：采样、设备 ID、归属、neutral、震动与原生快捷入口。
- `src-tauri/src/mods/native_rtc/`：配置、信令任务、监督、输入/视频桥、恢复与会话生命周期。
- `src-tauri/src/mods/native_video/`：Core 调度、VT/Metal、MF/D3D11、资源预算、回调、Capture 与局部重建。
- `src/streaming/`、`src/shared/gamepad/`、设置与串流页：现有 runtime 合同、配置意图、状态与错误投影。
- `src-tauri/src/lib.rs`、`src-tauri/src/shell/`、公共 streaming/config/trace/updater 与发行脚本：窗口、重载/退出、系统环境和交付。

### Boundaries

- 固定 Tauri + Vue 3 + TypeScript + Rust，主窗口单窗口直接执行。
- Native RTC、原生视频与 Native GamepadBackend 沿现有三核心和 bridge 演进，公共协议与领域合同保持复用。
- 网络层沿已锁定 libwebrtc 与标准 TWCC、NACK、PLI/FIR、REMB/GCC、ICE/TURN；策略差异明确目标、风险与 trace gate。
- receive 侧事实、ReferenceChain、RecoveryLedger、cleanAnchorCommitted 与 DisplayStable 共同闭合恢复；decode 后调度保持低延迟目标。
- macOS 26.0+ arm64 与 Windows x64；原画、SR、FG 与物理显示资格分开验收。
- native 默认 `pure-native`，构建目录 `target/native`；包身份 `xbxrc Native WIP` / `com.xuasir.xbxrc.native-wip`，更新源 `native-wip`。
- `release/native-wip` 来源为 `origin/native`；main / release/test / stable tag 沿 Browser 独立发行约定，main 开发构建保持暂停。
- 本 RFC 为当前统一架构与整改执行合同；运行时实施、测试验证、发行与长测按 M0–M6 依赖分阶段推进并逐项留证。

## Evidence Levels & Priority

| 标记 | 含义 | 关闭资格 |
| --- | --- | --- |
| 来源已完成 | 来源报告明确记录实现与测试 | 当前源码对账，保留原验证作用域 |
| 复用 / 接通 | 公共能力复用或命令/事件端到端连接 | 消费者核对与对应行为证据 |
| 部分 / 待落地 | 消费、执行、状态恢复或完整机制待补齐 | 工程与行为门逐项关闭 |
| 源码确认 | 来源快照明确呈现实现事实 | 当前基线复核后登记整改 |
| 待复现 / 待实机 | 因果路径或平台行为仍需证据 | 定向失效注入或用户实机验收 |

**严重度与工程优先级分列**：R 的 P0/P1/P2 保留源报告故障分类；F 的 P0/P1/P2 表示跨层整改顺序。源报告严重度总计 **32 项：8 P0、19 P1、5 P2**，其中阶段 2–5 为 **30 项：8 P0、18 P1、4 P2**，阶段 1 边界复核为 **2 项：1 P1、1 P2**。当前剩余总量以 M0 对账结果更新。

## Completed RTC Baseline

以下条目继承源报告阶段 1，涉及 `ffi/xbx_rtc_bridge.{h,cpp}`、`src/libwebrtc_backend.rs`、`src/channels.rs`、`src/backend.rs` 与 `src/types.rs`。

| 已完成项 | 实现与原验证 | 继续保留的边界 |
| --- | --- | --- |
| C++/Rust 重入与锁序 | RegisterChannel 在 dc_mu 锁外回调；OnTrack 锁外调用 SDK；销毁顺序调整；Rust inner 改 RwLock；collect_stats 缩短 audio_output 锁作用域 | 宿主/VT/surface 锁与代次安全沿 R3/R5 复核 |
| ICE Restart 参数 | ice_restart 透传至 RTCOfferAnswerOptions | 宿主 restart 信令、候选唤醒及同会话/新会话边界沿 F04 |
| 真实音量/静音 | set_audio_output 下发远端 AudioTrack SetVolume；初始化和运行期消费；local_audio_track_bound 遥测 | 麦克风协商、ADM、权限与重连意图沿 R1-2/F10 |
| jitter-buffer 延迟 | 相邻采样 delay/emitted_count 增量计算毫秒均值；无增量回退累计均值 | 协调器直接消费均值与缺测资格沿 R2-7/F05 |
| decoder ingress 时钟 | cb_video_frame 写入会话单调 elapsed_ms，与恢复诊断同域 | 平台/采样/反馈时钟与 PacketInfos 沿 F06/F16 |
| 四通道启动失败重试 | authorizationRequest / post_handshake 失败释放 in_flight | 输入提交、水位线、neutral 和反馈存活沿 R2-5/R2-6/R4-2 |
| 来源单元测试 | cargo test -p xbox-native-rtc --features libwebrtc：20/20，通过耗时 0.19s | 当前构建与实流沿后续最小门验收 |

## Browser Capability Alignment Matrix

### A. 公共业务、会话与协商

| ID | Browser 交付能力 | 来源审查状态 | 剩余事项 / 证据 |
| --- | --- | --- | --- |
| B01 | 登录、续期、资料、Cloud 访问 | 复用公共 Rust 认证与 API | main 修复已同步；设备与凭据切换回归待验 |
| B02 | 游戏库、搜索、详情、主机列表 | 复用现有 Vue / Rust 应用层 | 原生启动前后页面流程待回归 |
| B03 | 主机发现、唤醒、关机 | 复用公共业务服务与页面动作 | Home 连接、关机退出联动待实机 |
| B04 | 排队、create/ready、取消、keepalive、close | 公共 SessionFlow 复用，Vue 继续编排启动与退出 | scope、取消、快速重启和资源归零待验 |
| B05 | 地区/语言、Cloud/Home 分辨率请求 | 公共请求层消费配置 | 原生 SDP 的尺寸/FPS约束需补齐 |
| B06 | H.264 编码档位 | 原生配置映射为 profile 优先级 | 真实 Offer/Answer 与双端 codec 回执待验 |
| B07 | 视频自定义码率 | 原生 Offer 注入视频 b=AS | Browser 的启动码率/尺寸关联策略逐项对照 |
| B08 | 音频自定义码率 | 设置保留，原生消费缺口 | F07：补音频 SDP 码率消费者与向量验证 |
| B09 | 防分辨率降档 | 28B 反馈调整、配置热更新已接通 | F08：请求档位与协商约束联动 |
| B10 | 自定义 STUN/TURN | URL/用户名/凭据接通 | R2-4：纯 STUN 与 TURN 鉴权分别消费；失败和回退原因待验 |
| B11 | 动态 TURN、直连优先回退 | Home 可启动前取得 TURN；SDK 可选 relay | F09：会话 TURN 透传与直连耗尽后重试闭环 |
| B12 | IPv6 / 候选偏好 | 公共请求沿用配置，原生 ICE 采用 SDK 策略 | 配置偏好、候选过滤、relay选择的行为对照 |

### B. Xbox 协议与输入

| ID | Browser 交付能力 | 来源审查状态 | 剩余事项 / 证据 |
| --- | --- | --- | --- |
| B13 | input/control/chat/message 四通道 | 名称、协议、ordered、握手与启动引导接通 | ACK、关闭、重绑、背压与远端兼容待实流 |
| B14 | Gamepad 报文、Metadata、下行震动 | Rust 编码/合批/解析与进程内回驱 | 原帧资格与时序见 F03/F05/F06；R2-5/R2-6：成功提交与空闲冲刷 |
| B15 | 多设备选择、重扫、热插拔 | 原生服务与 NativeBackend 接通 | R4-1：稳定设备 ID；Windows WGI/XInput/FSE、macOS 与重复设备矩阵待验 |
| B16 | 映射、背键、组合键、死区、反转 | Rust 权威映射与公共配置接通 | raw录入、UI/stream切态和末值交付待验 |
| B17 | 菜单组合键、捕获、松键屏障 | 原生 UI/game 状态与公共几何导航接通 | 近期已修组合键透出与停止清理；受控实流待验 |
| B18 | Xbox 短按/长按 | Rust 合流、序列与持续发送已修 | F11：释放定时与隐藏 WebView 后入口 |
| B19 | 键盘模拟手柄 | DOM 键盘事件 → Rust 合流 → 原生发送 | F11：聚焦窗口原生采集、失焦/隐藏释放 |
| B20 | 四路震动、强度、通道、delay/duration/repeat | Rust 调度器与平台驱动接通 | 实机四通道、重复时序与停振待验 |
| B21 | DualSense 扳机/LED | 原生新增增强能力 | DualSense/Edge/DS4 USB/蓝牙硬件待验 |
| B22 | Mouse/Keyboard wire 与应用入口 | Browser 编码器已有报告类型；应用主路径以手柄为主；原生报告待移植 | 分别登记协议移植与共同应用能力补齐；沿 M5 |

### C. 媒体、界面与系统

| ID | Browser 交付能力 | 来源审查状态 | 剩余事项 / 证据 |
| --- | --- | --- | --- |
| B23 | H.264 硬解、动态尺寸、比例/拉伸/裁切 | 双端 VT/Metal、MF/D3D11 接通 | R3-1–R3-4/R3-10：构建、VT 参数集与生命周期；尺寸/DPI/呈现待验 |
| B24 | 颜色、USM/CAS、去色带 | Metal/HLSL 消费现有配置 | 同源像素、范围、纹理同步与成本对照 |
| B25 | 空间超分、兼容渲染选择 | MetalFX/FSR1 已实现；兼容选项只形成部分门禁 | F12：效果屏蔽、输出尺寸、回退与错误投影 |
| B26 | 帧生成设置与显示指标 | 双端光流、固定前瞻与治理已实现 | R3-5–R3-9/R3-11：预算、回调、成本、降帧率与实际模式；收益待实机 |
| B27 | 音量、静音、音频开关 | 真实音轨/增益控制已接通 | 设备切换、蓝牙音质与失败回执待验 |
| B28 | 麦克风 | 懒加载轨、sender绑定与关麦释放接通 | F10/R1-2/R5-4：意图、协商、ADM 与世代守卫；远端语音待验 |
| B29 | 文本、SystemUI、titleId | MessageChannel 与页面闭环接通 | 事务取消、重复/迟到事件与远端兼容待验 |
| B30 | 截图、相册保存 | Rust PNG直写接通；兼容捕获仍回Canvas | F13：统一产物、尺寸/颜色/包含层与失败合同 |
| B31 | 超分对比图导出 | 复用截图回读与临时画质切换流程 | F12/F13：原生状态判断与失败恢复待验 |
| B32 | 菜单、快捷区、全屏、几何导航 | 复用 Vue UI 与 Tauri窗口 | 普通覆盖态可用；F11/F14/R4-2：四态直显、原生唤回与 neutral/反馈闭环 |
| B33 | 自动恢复、重试渲染 | 原生监督决策接入，执行范围较窄 | F01/F02/F04：局部重建、宿主 ICE 重启与新会话重连闭环 |
| B34 | 体验与诊断面板、整次日志ZIP | 原生面板开放、公共writer复用 | F03–F06/F12：真实指标、预算和gate资格 |
| B35 | 后台、睡眠、网络漫游、热插拔显示器 | 平台底座与现有应用策略存在 | F14/R2-1/R5-6–R5-8：可见性、重载/退出、keepawake 与环境恢复 |
| B36 | 安装、更新、分支/包隔离 | 来源快照已有本地脚本与 NativeWip 更新源 | F15：复用当前 native 迁移成果，验收签名/安装/更新产物 |

B01–B36 保留 Browser 交付能力作为行为参照。每行的接通状态来自原审查快照，native 迁移后的消费者资格在 M0 对账；协议移植、共同应用能力和平台增强分别验收。

## Top-Level Architecture Audit

### 目标数据流与唯一权威

```mermaid
flowchart TD
    UI[Vue UI / 几何导航 / 状态投影]
    FLOW[公共 Rust SessionFlow / 认证与信令]
    RTC[NativeRtcService + libwebrtc]
    VIDEO[native_video 硬解 / 增强 / 呈现]
    PAD[ohmygamepad 采样 / 映射 / 输入归属]
    HOST[原生窗口 / Overlay / 系统环境]
    SUP[NativeStreamCoordinator / 公共监督]
    UI -->|配置意图 / 用户命令| RTC
    UI -->|公共业务| FLOW
    RTC <-->|SDP / ICE / 会话生命周期| FLOW
    RTC -->|编码帧| VIDEO
    VIDEO -->|有效原帧呈现与 28B 反馈| RTC
    PAD -->|输入与 neutral| RTC
    RTC -->|震动| PAD
    HOST -->|可见性 / 焦点 / 显示代次| SUP
    RTC -->|接收与网络事实| SUP
    VIDEO -->|硬解 / submit / GPU / present 事实| SUP
    SUP -->|动作 ID / scope / 代次| RTC
    SUP -->|局部重建| VIDEO
    RTC -->|执行结果与状态| SUP
    VIDEO -->|执行结果与效果| SUP
    SUP -->|状态与菜单意图| UI
```

| ID | 顶层责任 | 来源审查 / 当前继承状态 | 融合后完成门 |
| --- | --- | --- | --- |
| A01 | 公共业务/会话唯一权威 | 认证、API、SessionFlow、信令复用 | 保持公共服务与scope边界 |
| A02 | 三核心进程内连接 | input_bridge / video_bridge / shell装配完成 | 消费真实计数与有效回执，热路径免WebView序列化 |
| A03 | Native 唯一装配 | 当前 native 迁移已统一默认 pure-native | 原生构建/依赖/身份一致；Browser 沿 main 独立参照 |
| A04 | 响应式配置总线 | watch/revision完成，部分消费者覆盖不足 | B05–B12/B25–B28逐项核验 |
| A05 | 统一单调时钟 | 统一服务已新增；视频平台时钟、手柄SystemTime与动态offset并存 | 时钟来源/scope/精度固定，deadline共用 |
| A06 | 原生监督权威 | RuntimeSupervisionState接入 | 真实事实→决策→执行→完成→效果闭环 |
| A07 | 原生生命周期 | 来源快照包含 Vue 编排与定时 | R5-1/R5-2/R5-6/R5-7：唯一恢复 owner、代次清理与原生控制存活 |
| A08 | 单窗口融合 | 原生视频+透明WebView覆盖态接通 | 几何、焦点、DPI、点击穿透与回退 |
| A09 | 四态OverlayCoordinator | 平台hidden与`streaming_desktop`初版已落工作区；需校准热键/假就绪/可见性分离（P-2/P-3/P-5） | PureDirect/HudOverlay/InteractiveModal/Background、按需热键与原生唤回 |
| A10 | 系统环境治理 | `streaming_desktop`已落按需keepawake与环境监听初版；需消除125Hz常驻轮询与锁内副作用并接入统一恢复（P-1/P-2/P-3/P-5） | 串流按需启停、睡眠/漫游/电源/温控与统一仲裁闭环 |
| A11 | 公共RuntimePort/Stats/Capture合同 | 仍引用DOM连接态、Browser Stats与Canvas | 语义枚举、平台无关统计与CapturedFrameArtifact |
| A12 | 原生发行闭环 | native 迁移已统一分支、pure-native、身份与更新源 | release/native-wip 来源、签名、安装、更新与双端产物证据一致 |

### 权威与执行原则

- SessionFlow 继续负责 create/state/token/SDP/ICE/keepalive/close 的公共业务合同。
- libwebrtc 负责标准传输、接收、反馈与抖动缓冲；原生宿主提供明确的 SDK 控制入口。
- native_video 提供真实 decode/submit/GPU/present事实与局部surface/renderer恢复。
- ohmygamepad 负责输入合流、映射、归属、neutral与震动，几何导航意图继续由 Vue 消费。
- NativeStreamCoordinator 负责公共监督仲裁；执行器按动作 ID、scope 和代次回灌真实完成与效果。ICE Restart 使用当前会话；全量重连通过公共 SessionFlow 创建新会话。
- Overlay/系统宿主负责可见性、焦点、显示配置及隐藏WebView期间的菜单唤回。
- 原帧/生成帧分别记账；Xbox反馈仅消费有资格的真实原帧。

### 融合后的跨层合同

- **事实与窗口合同**：receive、编码 AU、真实硬解完成、原帧 submit、GPU 完成、有效原帧 present 与生成帧 present 严格分列；缺测携带 `supported/available/source`。`NativeVideoDiagnosticsSummary` 扩展分列原帧/生成帧计数、时间戳、P95/P99、`drawable_acquire_age_ms`、`inflight_age_ms`、`pipeline_active` 与 `surface_ready`；协调器以 250ms 采集环形窗聚合 `short`/`long` `RuntimeObservationWindow`，急性触发仅在错误或状态首次跃迁时边沿评估，避免 4x 加速状态机。
- **时间与隔离合同**：以 `src-tauri/src/mods/streaming/clock.rs` 为进程统一单调时钟基准；`ohmygamepad::runtime` 迁出 `SystemTime::now()`，`native_video::clock_ms()` 对齐同一单调原点，消除 `video_bridge` 动态 `clock_offset` 估算漂移；`PacketArrivalCache` 按 `(session_epoch, ssrc, rtp)` 绑定并随会话切换清空；`pressHome` 释放 deadline 下沉至 Rust 单调时钟；wall clock 仅用于日志展示。
- **恢复分级与唯一仲裁合同**：动作全生命周期遵循 `requested → accepted → applied/failed → completed → effect`，所有 `NativeRecoveryAction` 携带 `action_id`/`scope`/`generation/epoch`，协调器禁止预写完成态、仅按真实执行回执或超时闭合。
  - **L2 显示局部重建分层**：L2A（Decoder reset，仅重建 VT/MF 解码器，保留 surface 不闪黑屏）与 L2B（Renderer/Surface rebuild，推进 `render_epoch` 并退役旧资源）；`retryRendering` 与 L2 共用带 `render_epoch` 校验的互斥执行入口。
  - **L3 唯一恢复分级**：Tier 3A（同会话 ICE Restart，Rust 侧 100% 自治，受协调器 `action_id` 仲裁，复用完整 SDP 约束并递增 `ice_restart_epoch` 唤醒 `restart=true` 候选任务，覆盖短断链/休眠唤醒/网络漫游，消除 `request_environment_restart` 旁路）；Tier 3B（新建 Xbox 会话，仅在 Tier 3A 失败、服务端会话失效或预算耗尽时升级，PureDirect 先解除 WebView 隐藏进入 `HudOverlay`/`InteractiveModal`，由 `runtime-host` 唯一 `connectionRecovery` operation 驱动，消除 `native-runtime.ts` 私自重连）。
- **两阶段输入与反馈合同**：会话内唯一 `active.input_sequence` 序列源（移除 `UpstreamCoalescer` 私有序列号）；手柄/MKB 与 28B 反馈执行 `peek → build → send → commit`，仅底层 `send_data_channel` 返回 `Ok(())` 才提交序列号递增、出队对应反馈与更新末值状态；支持 `report_type = 1` 纯 Metadata 报告在无手柄/菜单停留时独立冲刷；neutral 保留重试资格。
- **锁序与资源退役合同**：严格遵守单向锁序 `Sessions.active（短锁）→ SessionHandle.effects/scheduler → Backend 锁 → ObjC/Win32 平台锁`，禁止反向持锁或持锁执行跨模块调用与平台销毁；`DesktopStreamHost::apply` 采用“短锁计算状态转移计划 → 锁外执行副作用”；重载与退出按“停捕获 → 关 RTC 截断帧输入 → 退役 video decoder/render/surface → 关 gamepad/streaming/desktop host → 停 keepawake”顺序幂等执行。
- **意图与状态投影合同**：`userIntent`（请求值 + revision）、`effectiveMode`（实际生效状态）、`probeState`（恢复探测资格）与 `inactiveReason`（如 `source-matches-display`、`thermal-constrained`、`power-saver`、`budget-exceeded`、`governor-source-only`）分列；重连读取最新确认意图，UI 消费真实回执。

## Findings & Unified Remediation Contracts

F01–F17 保留原架构审查编号，F18 汇总报告新增的平台安全主题。下列合同与下一节 R 清单共同构成执行范围。

### F01 · P0 · 真实显示局部恢复

- 关联：R2-2；平台安全前置 R3-2/R3-4/R3-10。
- 合同：`native_video` 按 `session/render/surface` 代次提供分层局部重建：L2A（Decoder reset，仅退役并重建 VT/MF decoder，保留 surface）与 L2B（Renderer/Surface rebuild，推进 `render_epoch` 并重建渲染管线与 surface 绑定）；`NativeRtcService` 的 L2 与 `runtime.retryRendering()` 共用同一带 `render_epoch` 与并发互斥校验的执行入口，完成后请求关键帧恢复画面。
- 完成门：注入硬解故障（L2A）与呈现停滞（L2B）后旧资源确定退役，新 `render_epoch` 推进并恢复原帧；并发调用去重，公共会话作用域和完成回执可对账。

### F02 · P0 · 动作执行与完成回执

- 关联：R2-2/R2-9；关联 P-1。
- 合同：`NativeRecoveryAction`（含 L2 `RebuildDisplayPipeline`、L1 `SetAudioJitterMinDelayMs`/`SetVideoJitterMinDelayMs`、L3 `TriggerReconnect`/`IceRestart`）统一携带 `action_id`、`scope` 与 `peer_generation/render_epoch`；协调器提供 `report_display_recovery_result` / `report_audio_buffer_result` / `report_connection_recovery_result` 回灌接口，禁止在 `derive_recovery_actions` 内预写 `acknowledged`/`applied`；`decision.local_stall` 与 `display_recovery` 合并去重并分配唯一 `action_id`；`connection_recovery_requested` 按 L3 真实终态重置并回灌 `connection_recovery_action_completed`。同值音频动作确认实际状态后回传 `noop/applied`。
- 完成门：成功、失败、超时、同值、迟到和重复回执具有确定结果；失败动作释放 in-flight 并保留合理重试资格；L3 恢复成功后可再次接受后续有效恢复请求。

### F03 · P0 · 真实监督事实

- 关联：R2-1/R2-8/R5-8；呈现回调 R3-6；关联 P-5。
- 合同：receive、编码交付、真实硬解完成、原帧 submit、GPU 完成、原帧 present 与生成帧 present 分列（禁止 `frames_decoded` 混用 `frames_delivered_to_decoder`，禁止 `submitted`/`gpu_completed` 复用代理量）；扩展 `NativeVideoDiagnosticsSummary` 提供完整原帧计数字段、时间戳、P95/P99、in-flight/drawable age 与 `pipeline_active`/`surface_ready`；协调器以 250ms 环形采样聚合真实 `short`/`long` `RuntimeObservationWindow`；`acute_trigger` 限为错误或状态首次跃迁边沿触发，持续断链回归 1Hz 节拍；`visible`/`is_closing` 消费原生窗口与会话真实状态。
- 完成门：硬解失败、原帧断供且生成活跃、后台/关闭、submit 成功且 present 失败均归属正确故障域；持续断链不出现 4x 采样加速；六维输入可核对。

### F04 · P0 · ICE Restart 与全量重连唯一执行

- 关联：R2-3/R5-1/R5-2；关联 P-1。
- 合同：继承已完成 SDK `ice_restart` 参数，建立统一两级 L3 恢复仲裁：
  1. **Tier 3A（同会话 ICE Restart）**：由 Rust `NativeStreamCoordinator` 唯一授权并由 `NativeRtcService` 自治执行（涵盖短断链、系统唤醒、网络漫游，取代旁路 `request_environment_restart`），执行 `create_offer(true) → apply_offer_sdp_policy → set_local_offer → exchange_offer(restart=true) → set_remote_answer`，递增 `ice_restart_epoch` 并唤醒本地提交/远端轮询任务以 `restart=true` 恢复候选，设 6–8s 有界完成期限并回灌协调器；
  2. **Tier 3B（新建 Xbox 会话）**：仅在 Tier 3A 失败、服务端会话失效或预算耗尽时由协调器发 `ReconnectRequested(action_id, reason, requires_new_session)`；PureDirect 状态下先解除 WebView 隐藏进入 `HudOverlay`/`InteractiveModal`，经 `runtime-host` 唯一 `connectionRecovery.run` operation 执行，删除 `native-runtime.ts` 内部私自调用 `requestReconnect` 路径。
- 完成门：短断链、休眠唤醒、网络漫游、候选重试、PureDirect 隐藏 WebView、预算耗尽、主动停止与并发重连均保持唯一 owner 与确定终态。

### F05 · P0 · SDK stats、单位与缺测资格

- 关联：R2-7/R2-8。
- 合同：补齐 `xbx_rtc_bridge.{h,cpp}` 缺失的真实采集字段：`audio_bytes_received`、`audio_concealed_samples`、`audio_total_samples_received`、`video_jitter_buffer_emitted_count`、`audio_jitter_buffer_emitted_count`、`selected_candidate_pair_id`、`selected_candidate_pair_type`（direct/relay）及可用性标志。修正 FFI 差分均值语义：`d_emitted > 0` 输出当前窗口均值 `window_mean_ms`，`d_emitted == 0` 标为缺测/stale（不得用全会话累计均值冒充当前窗）；协调器直接消费毫秒均值（删除再除 `emitted_count`）；`audio_observation.buffer_ms` 改消费 `audio_jitter_buffer_delay_ms` 而非 RTP `audio_jitter_ms`；`concealed_ratio` 在 `audio_total_delta == 0` 时返回 `None` 而不回退累计比值。
- 完成门：已知向量在 FFI→Rust→监督→UI 保持单位、scope 和统计窗口；流暂停/断供时延迟与隐蔽率不出现虚假旧均值，缺测保持 unknown。

### F06 · P0 · 恢复锚点、稳定供给与反馈时序

- 关联：R1-1/R2-6/R2-8；R3-8 的逐帧成本；关联 P-4。
- 合同：`cleanAnchorCommitted` 绑定参考链与真实硬解/呈现资格，`DisplayStable` 绑定连续新原帧；断供撤销稳定资格。明确拆分控制面软刷新（仅 `videoKeyframeRequested`，不触发 `WEBRTC_VIDEO_CODEC_ERROR`）与硬损坏恢复（真硬解失败/参考链断裂才触发冷却门控 PLI）。保留真实 `PacketInfos`，按 `(session_epoch, ssrc, rtp)` 绑定到达缓存，近似换算标明来源/精度。
- 完成门：IDR 硬解失败、长断供、乱序/迟到回执、生成帧与原帧反馈分别判定；软刷新不冻结可解 delta 帧，硬损坏可按预算完成 IDR 恢复。

### F07 · P1 · 音频码率设置消费者

- 关联能力：B08；与 R1-2 共用音频协商证据。
- 合同：`crates/xbox-native-rtc/src/sdp.rs` 已具备 `set_media_bitrate_as(sdp, media, kbps)`，扩展 `SdpAndFeedbackControl` 增加 `max_audio_bitrate_kbps` 并在 `native_rtc/service.rs::apply_streaming_config_defaults` 将 `audio_bitrate_mode`/`audio_bitrate`（Auto/Custom）映射至音频段 `b=AS:` / Opus `maxaveragebitrate`（对齐 Browser 参照），记录生效时间、实际值与回退原因。
- 完成门：相同设置的 Offer 向量与真实协商/音频接收证据一致，ICE Restart 复用同一约束。

### F08 · P1 · 请求分辨率、FPS 与协商约束

- 关联能力：B05/B07/B09。
- 合同：`sdp.rs` 已具备 `apply_h264_fmtp_constraints(sdp, max_fs, max_fps)`，在 `service.rs::apply_streaming_config_defaults` 将公共请求计划的目标分辨率/FPS（Cloud/Home 区分）转换为 `max_frame_size_macroblocks` 与 `max_frame_rate` 喂入 `SdpAndFeedbackControl`，并与自定义视频码率及防降档反馈策略联动留证。
- 完成门：请求值、Offer/Answer、真实源尺寸与 FPS 可关联，ICE Restart 沿同一约束消费。

### F09 · P1 · STUN/TURN 与候选策略对齐

- 关联：R2-3/R2-4，能力 B10–B12。
- 合同：自定义 STUN（允许空凭据）、鉴权 TURN、Cloud/Home 会话 TURN、凭据续期与 IPv6 偏好统一进入当前原生配置；SDK 候选选择与应用层直连耗尽后回退责任明确。
- 完成门：direct、relay、无凭据 STUN、凭据过期、非法候选、直连耗尽及配置不支持有确定路径和原因。

### F10 · P1 · 最新意图与麦克风恢复

- 关联：R1-2/R5-1/R5-2/R5-3/R5-4。
- 合同：新会话读取最新确认的画质、音量、麦克风意图与 revision；明确音频 transceiver 协商方向合同（首选初始 `audio_sendrecv=true` 配合 `GuardedAudioDeviceModule` 关麦禁录实现零重协商开麦；若实流要求初始 `recvonly` 则走受 `session_id/generation` 守卫且与 F04 互斥的 SDP 重协商）；权限、ADM 实际状态与异步回执受 `session/generation` 守卫。
- 完成门：运行中修改设置并开麦后重连，实际状态与最新意图一致；同会话开→关→开、取消/关麦与迟到回执顺序确定。

### F11 · P1 · 原生输入、菜单唤回与释放

- 关联：R2-5/R2-6/R4-1/R4-2；关联 P-4。
- 合同：会话内唯一 `active.input_sequence` 与两阶段提交（仅 `Ok(())` 提交序列号、末值与反馈出队）；`ohmygamepad` 采样时钟与 `pressHome` 释放 deadline 统一迁至单调时钟（消除前端 `setTimeout` 在隐藏 WebView 下的节流卡键）；稳定设备 ID、neutral 重试、聚焦窗口键盘/MKB 捕获释放与原生菜单 sink 接入公共路由。
- 完成门：PureDirect 短/长按 Home、菜单组合键、热插拔、失焦/退出、capture 释放与通道背压均有端到端结果；菜单停留时 28B 反馈保持存活。

### F12 · P1 · 渲染选择、有效模式与 UI 统计

- 关联：R3-5/R3-8/R3-9/R3-11/R5-3/R5-5；关联 P-5。
- 合同：真实 Metal/D3D11 backend、源/输出尺寸、分段 mean/P95/P99 与 SR/FG 实际状态投影；兼容渲染、双端总量硬预算、`userIntent` / `effectiveMode` / `probeState` / `inactiveReason`（含温控与省电约束）分列固定。
- 完成门：双端 backend、动态尺寸、SR 开关/失败、FG 模式切换/环境降级和逐帧 GPU 成本均准确；配置错误进入现有 operation 反馈。

### F13 · P1 · 公共 runtime 与 Capture 产物

- 关联：R3-7；能力 B30/B31。
- 合同：在现有 RuntimePort 演进语义连接枚举、公共 Stats 与 `CapturedFrameArtifact`，携带尺寸、scope、时刻、颜色、包含层、资源引用；截图回读与对比导出定义支持范围和恢复路径。
- 完成门：保存、失败、取消、原生回读与对比导出遵循同一合同；资源由所属队列和代次退役。

### F14 · P1 · 四态直显与系统环境

- 关联：R2-1/R4-2/R5-6/R5-7/R5-8；关联 P-1/P-2/P-3/P-5/P-6。
- 合同：基于工作区现有 `streaming_desktop` 加固四态 `PureDirect/HudOverlay/InteractiveModal/Background` 与系统环境协同：分离窗口可见性/最小化/遮挡与焦点事实；`wake_armed` 仅在底层注册确认后置位，热键按活跃串流按需生效不全局吞键，8ms 定时器仅在活跃 MKB 捕获期运行；`DesktopStreamHost::apply` 严格锁外执行副作用；休眠唤醒/网络漫游并入 F04 Tier 3A 唯一仲裁；按需 keepawake 与温控/省电联动纳入状态投影。
- 完成门：隐藏 WebView 时输入/恢复/菜单存活且非串流零热键干扰/零空转定时器；多屏/DPI/焦点与最小化准确；direct-to-display、Independent Flip、VRR 按系统实际观测分别授权。

### F15 · P2 · 当前 Native WIP 交付合同

- 继承：native 迁移任务已记录分支、默认 `pure-native`、旧 Browser 清理、包身份与通道统一。
- 合同：沿当前 `desktop-editions` 核验 `release/native-wip` 来源、SDK 指纹、features、manifest、签名和更新；Browser 参照沿 `main` 独立构建。
- 完成门：双端 edition/identifier/version/source/hash 一致，安装与更新证据闭合；默认开发构建暂停约定保持。

### F16 · P1 · 跨域时钟与反馈 scope

- 关联：R2-5/R3-8；继承已完成 `decoder_ingress` 时钟修复。
- 合同：以 `mods/streaming/clock.rs` 为进程单调时钟权威；`ohmygamepad::runtime::now_epoch_ms()` 迁出 `SystemTime::now()`，`native_video::clock_ms()` 对齐同一单调轴，消除 `video_bridge` 每帧动态 `clock_offset` 估算；`PacketArrivalCache` 按 `(session_epoch, ssrc, rtp)` 隔离；`pressHome` 定时下沉 Rust 单调 deadline；RTP/media/display 转换标明来源与精度。
- 完成门：系统时间回拨/前跳、重连、SSRC 变更、RTP 回绕、长停顿与旧回执均有确定接纳和换算结果。

### F17 · P2 · 进度、证据与旧里程碑对账

- 合同：来源已完成、消费者接通、行为等价、实机通过分别记账；旧 M1–M4/顶层规划/报告阶段映射到本 RFC 的 M0–M6，并行工作区 `streaming_desktop` / 协议扩展按 P-1–P-6 纳入 M0–M5 对账，保留最新三核心与零 SDL3 手柄路线。
- 完成门：每项包含当前实现、定向验证、实际资格、风险和保留待验；32 个 R 与 6 个 P 逐项对账，源报告保留为历史证据。

### F18 · P0 · 平台解码、呈现与资源安全

- 关联：R3-1–R3-11、R5-6/R5-7；关联 P-3/P-6；跨 F01/F03/F12/F13 共享验收。
- 合同：双端公共预算符号一致；严格执行单向锁序；VT 区分致命会话错误与单帧坏数据，decode/configure/close 串行化且确定退役；SPS/PPS 缓存、半边参数集与 IDR 消费正确；surface 身份/epoch 隔离；双端总量硬预算（消除 0 预算回默认/跳检查）、Metal in-flight 有界排空、独立截图纹理缓存与逐帧 FG 租约槽位有确定所有权；`streaming_desktop` 停止排空无 UAF/死锁。
- 完成门：Windows 目标构建、macOS 快速 open/close、并发截图、缺失/失败回调、紧预算、60→30fps 切换与退出链路均通过对应最小验证，资源退役证据明确。

## Detailed Backlog & Traceability

下面保留源报告编号和定位。行号属于源审查快照，当前实现以 M0 定位结果为准；每项的 F 关联与 M 阶段是融合后执行入口。

| 来源阶段 | 子系统 | 源报告状态 | 候选项数 |
| --- | --- | --- | --- |
| 阶段 1 | xbox-native-rtc | 主修复完成；边界待复核 | 2（1 P1 / 1 P2） |
| 阶段 2 | mods/native_rtc | 待改 | 9（2 P0 / 6 P1 / 1 P2） |
| 阶段 3 | mods/native_video | 待改 | 11（4 P0 / 6 P1 / 1 P2） |
| 阶段 4 | ohmygamepad / mods/gamepad | 待改/联调 | 2（1 P1 / 1 P2） |
| 阶段 5 | native-runtime / Tauri shell | 待改 | 8（2 P0 / 5 P1 / 1 P2） |

### R1-1 · P1 · 软刷新与硬解损坏的关键帧恢复语义

- 关联与阶段：F04/F06；M2。来源定位：`crates/xbox-native-rtc/ffi/xbx_rtc_bridge.cpp:598–621`；`src-tauri/src/mods/native_rtc/service.rs:1333–1340`。
- 因果：`service.rs::execute_coordinator_action` 处理 `RequestKeyframe` 时同时发送控制面请求并无条件调用 `notify_video_decoder_error()`，导致 `EncodedBridgeVideoDecoder::Decode` 对非关键帧返回 `WEBRTC_VIDEO_CODEC_ERROR`，使 `VideoReceiveStream2` 丢弃后续 delta 帧并等待 IDR，软性刷新会放大冻结。
- 整改：严格拆分两条语义——(1) **控制面软刷新**：仅发 `control` 通道 `videoKeyframeRequested`，绝不调用 `notify_video_decoder_error()`，保留可解 delta 帧继续播放；(2) **硬损坏恢复**：仅当 `native_video` 上报真实硬解失败或 `ReferenceChain` 进入 `AwaitingRecoveryIdr` 时才触发 `notify_video_decoder_error()`（按冷却门控返回 `WEBRTC_VIDEO_CODEC_ERROR` 发 RTCP PLI）。不可见/后台（`!visible`）时抑制无效 PLI，恢复可见后补发单次恢复请求；冷却后仍保留有效 PLI 重试与预算。
- 最小门：软刷新期间 delta 帧持续输出不冻结；硬损坏路径触发冷却 PLI 并在 IDR 到达后退出 `AwaitingRecoveryIdr`；IDR 延迟到达与持续缺失按预算重试。

### R1-2 · P2 · 麦克风协商方向与 ADM 线程资格

- 关联与阶段：F07/F10；M5。来源定位：`crates/xbox-native-rtc/ffi/xbx_rtc_bridge.cpp:1725–1846`（`GuardedAudioDeviceModule / set_microphone_enabled / get_audio_guard_state`）。
- 因果：`set_microphone_enabled(true)` 仅修改本地 `transceiver->SetDirectionWithError(kSendRecv)` 并 `SetTrack`，在 Unified Plan 下若初始协商为 `recvonly`，不经 SDP 重协商远端不会接收上行语音；`get_audio_guard_state` 已改用 `worker_thread->BlockingCall`，但销毁期或持 `mic_mu` 时存在跨线程阻塞/锁序风险。
- 整改：固定方向方案决策——**首选方案**在初始化时核验 `xbx_rtc_session_add_recv_transceivers(..., audio_sendrecv=true)` 与 `GuardedAudioDeviceModule` 关麦禁录组合（保持蓝牙 A2DP 且运行期 `SetTrack` 零重协商生效）；若实流确认服务端要求初始 `recvonly`，则首次开麦走受 `session_id/generation` 守卫且与 F04 互斥的 SDP 重协商。二次开麦显式按 `InitRecording → StartRecording` 幂等恢复；`get_audio_guard_state` 改读原子状态快照，消除销毁期 `BlockingCall` 死锁隐患。
- 最小门：同会话开→关→开、重连后开麦、权限拒绝、销毁期并发读状态与远端收音分项验证；蓝牙 A2DP 在未开麦期间不降级为 HFP。

### R2-1 · P0 · 可见性与 closing 进入真实监督

- 关联与阶段：F03/F14；M1（关联 P-5）。来源定位：`src-tauri/src/mods/native_rtc/service.rs:765–770；runtime_state.rs`。
- 因果：`service.rs` 固定传入 `visible: true` / `is_closing: false`，会将后台停止呈现、最小化或主动关闭竞态误判为显示停滞并触发无效 L2/L3。
- 整改：`NativeRtcRuntimeState` 维护原子窗口呈现可见性（`window_visible && !minimized && !occluded`，PureDirect 隐藏 WebView 时保持原生视频 `visible=true`）与 `ActiveNativeRtcSession.is_closing`（在 `close_session`/重载/退出入口第一时间置 `true`）；监督 tick 读取原子快照；R5-8 同阶段接入原生宿主事件。
- 最小门：不可见/最小化/关闭期间停止回执不触发 L2/L3，恢复可见后立即恢复正常判定；PureDirect 隐藏 WebView 期间维持真实监督资格。

### R2-2 · P0 · L2 真实重建与 render_epoch 回执

- 关联与阶段：F01/F02；M2。来源定位：`src-tauri/src/mods/native_rtc/service.rs:1408–1435；coordinator.rs:520–558；video_bridge.rs`。
- 因果：`RebuildDisplayPipeline` 当前仅发关键帧请求，缺少实际 decoder/renderer/surface 局部重建；`NativeRecoveryAction` 缺少 `action_id`/`epoch`，协调器在 `derive_recovery_actions` 内预写 `acknowledged`，且 `local_stall` 分支无完成回执追踪。
- 整改：在 `video_bridge` / `native_video::Sessions` 装配分层恢复 hook（L2A Decoder reset / L2B Renderer+Surface rebuild）并与 `runtime.retryRendering()` 共用并发互斥入口；`NativeRecoveryAction::RebuildDisplayPipeline` 携带 `action_id`、`level`（L2A/L2B）与 `expected_render_epoch`，合并去重 `display_recovery` 与 `local_stall`；协调器新增 `report_display_recovery_result` 回灌真实 `completed/failed` 与新 `render_epoch`，仅在真实执行完成后发关键帧。
- 最小门：mock hook 验证调用、并发去重、新 `render_epoch` 推进与失败重试资格；局部失效注入验证旧资源退役与新原帧恢复。

### R2-3 · P1 · Trickle ICE 的队列、重试与唤醒

- 关联与阶段：F04/F09；M2（关联 P-1）。来源定位：`src-tauri/src/mods/native_rtc/service.rs:637–722`。
- 因果：本地候选 `drain(..)` 后上报失败会永久丢候选；远端固定 120 次轮询且 `Connected` 后直接退出，后续断链或 ICE Restart 时缺少远端候选轮询任务；`submit_ice`/`poll_ice` 均固定传 `restart: false`，与 Tier 3A 重启脱节。
- 整改：本地候选携带 `ice_restart_epoch`，上报前 `peek` 批次、成功后出队，失败保留队首并有限退避（候选 200/500/1000ms、上限 5 次）；`ice_restart_epoch` 推进时清空旧代次未发候选并切换 `submit_ice(..., restart: epoch > 0)`；远端轮询任务按状态机运行（建连/Restart 活跃轮询 → `Connected && !configuration_pending` 后挂起等待 `Notify` → `Disconnected/Failed/Restart` 唤醒并按代次传 `restart` → `stop_notify` 退出）。
- 最小门：首次上报失败后重传成功；`Connected → Disconnected / ICE Restart` 重新唤醒 poll 且 `restart` 标志与代次一致；旧代次、关闭和退避耗尽有确定终态。

### R2-4 · P1 · 无凭据 STUN 与 TURN 回退分别消费

- 关联与阶段：F09；M3。来源定位：`src-tauri/src/mods/native_rtc/service.rs:162–172、303–317`。
- 因果：URL/username/credential 同时非空的条件丢弃合法纯 STUN，并可能干扰 Home TURN fallback。
- 整改：按 URL scheme 解析；`stun:`/`stuns:` 允许空凭据，`turn:`/`turns:` 按鉴权合同校验；`has_custom_turn` 精确消费有效自定义 TURN，不因配置了纯 STUN 而屏蔽 Home TURN 回退。
- 最小门：纯 STUN、鉴权 TURN、非法 URL 与 `xhome_turn_fallback` 向量分别验证。

### R2-5 · P1 · 输入成功提交、会话序列与末值重试

- 关联与阶段：F11/F16；M3（关联 P-4）。来源定位：`src-tauri/src/mods/native_rtc/input_bridge.rs:28–59、134–159；service.rs:1019–1063`。
- 因果：`UpstreamCoalescer` 在发送前推进 `digital_mask/sequence` 且跨会话残留状态；并行改动虽在 `service.rs` 新增 `active.input_sequence`，但仍在底层发送成功前自增，且与 `UpstreamCoalescer.sequence` 并存双序列源。
- 整改：移除 `UpstreamCoalescer` 私有序列号，统一使用 `ActiveNativeRtcSession.input_sequence` 作为手柄/MKB/纯反馈包的唯一序列源；`peek_if_due` 与 `commit_sent` 分离，仅当 `send_input_packet` 返回 `Ok(true)` 时提交序列号递增、更新 `last_digital_mask`/`last_sent_at_ms` 与清空待重发 neutral；`session_id` 变化立即重置节流器；采样时钟统一使用单调时钟，原子读取 `(session_id, elapsed_ms)`。
- 最小门：未就绪/高水位/发送失败后序列号不空跳、下一采样重发最新按键边沿；新 session 首包序列从 1 起算；与 R4-2 联验 neutral 必达。

### R2-6 · P1 · 28B 原帧反馈独立冲刷

- 关联与阶段：F06/F11；M3（关联 P-4）。来源定位：`src-tauri/src/mods/native_rtc/service.rs:995–1063；input_bridge.rs:134–159；video_bridge.rs:134–186；crates/xbox-native-rtc/src/channels.rs:469–496；crates/xbox-streaming-protocol/src/frame_feedback.rs`。
- 因果：反馈仅随手柄/MKB 输入包合批发送，无手柄或菜单归属 Ui 时容易过期；且 `channels.rs:488` 在发送前执行 `pending_feedback.drain(..)`，一旦底层 DataChannel 发送失败即永久丢失该批反馈。
- 整改：在 `xbox-streaming-protocol` 新增纯 Metadata 编码器 `encode_xbox_frame_metadata_only_packet`（`report_type = 1u16`，14B header + 1B count + `count * 28B`，复用会话唯一序列源）；`channels.rs` 改为两阶段提交（`peek_pending_feedback` 淘汰超龄项并构造报文 → 发送 `Ok(())` 后再 `commit_pending_feedback(count)` 出队）；会话内增加空闲冲刷调度（当队列非空且距上次输入包超过候选阈值 32–50ms、通道就绪且低于水位线时独立发送纯反馈包）。
- 最小门：发送失败时不丢有效反馈、重试成功后再出队；无手柄与菜单停留超过 30s 场景在可发送窗口内 `dropped_expired_feedback == 0`；实流验证服务端对 `report_type = 1` 接受度。

### R2-7 · P1 · 协调器直接消费 jitter-buffer 毫秒均值与音频统计口径

- 关联与阶段：F05；M1。来源定位：`src-tauri/src/mods/native_rtc/coordinator.rs:254–263、299–307、474；crates/xbox-native-rtc/ffi/xbx_rtc_bridge.cpp:1877–1951`。
- 因果：FFI 已输出毫秒差分均值，协调器 299–307 行再除 `emitted_count` 将视频缓冲延迟严重缩小；FFI 在 `d_emitted == 0` 时静默回退全会话累计均值冒充当前窗；`coordinator.rs:474` 将 RTP `audio_jitter_ms` 误当作 `audio_observation.buffer_ms`，且 `audio_total_delta == 0` 时回退历史累计隐蔽率；FFI 仍未填充 `audio_bytes_received`、`audio_concealed_samples`、`audio_total_samples_received`、`*_emitted_count`、`selected_candidate_pair_id/type`。
- 整改：补齐 FFI 缺失字段及 `available` 标志；FFI 明确区分 `window_mean_ms`（仅 `d_emitted > 0` 有效）与 `cumulative_mean_ms`；协调器直接消费有效 `video_jitter_buffer_delay_ms`，`audio_observation.buffer_ms` 改消费 `audio_jitter_buffer_delay_ms`，`concealed_ratio` 在 `audio_total_delta == 0` 时保持 `None`。
- 最小门：`emitted_count=3600、delay=42.5` 时样本保持 `42.5ms`；`d_emitted=0` 停顿窗与无音频新样本窗均输出缺测/unknown；RTP jitter 与 jitter-buffer delay 单元测试分列断言。

### R2-8 · P1 · 原帧守恒链、滑动窗与生成帧独立记账

- 关联与阶段：F03/F05/F06；M1。来源定位：`src-tauri/src/mods/native_rtc/coordinator.rs:168–224、309–322、373–374、416–451`。
- 因果：`frames_decoded` 混用 `frames_delivered_to_decoder`（编码投递量冒充硬解完成量）；生成帧混入 `frames_presented` 与 `displayed`；`submitted`/`gpu_completed` 使用解码/呈现代理量；`short`/`long` `RuntimeObservationWindow` 恒为空默认值；`acute_trigger` 在持续 `Disconnected`/`Failed` 期间每 250ms 触发完整监督，导致状态机 4x 加速；`active`/`surface_ready` 硬编码 `true`。
- 整改：扩展 `NativeVideoDiagnosticsSummary` 独立上报原帧 `decoded/submitted/gpu_completed/presented` 计数、时间戳、P95/P99、`drawable_acquire_age_ms`、`inflight_age_ms`、`pipeline_active`、`surface_ready` 与生成帧计数；协调器严格按原帧守恒链填充 `RuntimeMediaCounters` 与 `RuntimeDisplayObservation`；新增 250ms 环形窗聚合 `short`（约 2–3s）与 `long`（约 8–10s）窗口；`acute_trigger` 改为错误或断链首跃迁边沿触发，持续态回归 1Hz。
- 最小门：30 原帧 + 30 生成帧按 30 原帧呈现记账；编码投递增长但硬解为 0 时正确归属 `decode` 故障域；持续 `Disconnected` 5 秒仅产生约 5–6 次监督评估；`short`/`long` 窗口覆盖率与计数非零可对账。

### R2-9 · P2 · 同值音频动作的完成回执

- 关联与阶段：F02；M2。来源定位：`src-tauri/src/mods/native_rtc/coordinator.rs:593–620；service.rs:1354–1380`。
- 因果：`target_ms == active_audio_jitter_min_ms` 时未生成 `pending_audio_completion`；值变更时又在 `derive_recovery_actions` 中提前写入 `applied`，掩盖 SDK 执行失败。
- 整改：每个 `audio_action.id` 统一登记并闭合结果：同值且 SDK 既有实际值已确认时回传 `noop/applied`；值变更时通过携带 `action_id` 的动作下发，待 `set_jitter_buffer_min_delay_ms` 真实返回后由 `report_audio_buffer_result` 回灌 `applied`/`failed`，超时独立闭合且不覆盖已确认目标值。
- 最小门：连续同目标且不同 `action_id` 均收到完成；SDK 返回失败/超时/重复迟到回执时状态机行为确定且保留重试资格。

### R3-1 · P0 · Windows 公共预算符号一致

- 关联与阶段：F15/F18；M1。来源定位：`src-tauri/src/mods/native_video/windows/mod.rs:17、230；core/budget.rs；types.rs`。
- 因果：旧 DEFAULT_SR_BUDGET_BYTES 引用与公共预算常量迁移不同步，来源审查登记 Windows 编译阻断。
- 整改：统一 DEFAULT_DESKTOP_TEXTURE_BUDGET_BYTES 的导入与出口，核对 Windows 引用的公共类型/预算字段。
- 最小门：Windows 目标编译检查覆盖真实 cfg 分支；macOS 静态符号核对作为补充证据。

### R3-2 · P0 · VT 错误分类、锁序与确定退役

- 关联与阶段：F01/F18；M1。来源定位：`src-tauri/src/mods/native_video/macos/decoder_vt.m:6–134；surface_host.m:312–345；macos/mod.rs`。
- 因果：当前 Rust `decode_lock` 已串行化解码，`session` RwLock 使 `close` 等待同步 VT FFI（`decodeFlags=0`）；原“并发 UAF”定性已校准为待证实。但已实锤 `decoder_vt.m:128–132` 对任意单帧错误（含 `kVTVideoDecoderBadDataErr` / `kVTDecodeInfo_FrameDropped`）均立即 `VTDecompressionSessionInvalidate` 并置空 `decoder`，过度破坏健康会话；且资源退役主要延迟至 `dealloc`。
- 整改：复用现有 Rust `decode_lock` / `session` 锁并固定单向锁序（`Sessions.active` → `SessionHandle` → `MacOsBackend` → ObjC `@synchronized`）；区分错误级别——致命会话错误（`kVTInvalidSessionErr`、`kVTVideoDecoderMalfunctionErr`、`kVTVideoDecoderUnsupportedDataFormatErr`、`kVTVideoDecoderNotAvailableNowErr`）执行 invalidate/置空并触发 L2A 重建，单帧坏数据/丢帧（`kVTVideoDecoderBadDataErr`、`kVTDecodeInfo_FrameDropped`）保留会话并上报单帧解码失败供上层冷却 PLI；`close` 路径显式执行幂等 invalidate/release/置空，不依赖 `dealloc` 时机。
- 最小门：decode 与 close 竞争、重复关闭、单帧坏数据（不销毁会话）与致命会话错误（确定重建）各一次定向验证；VT 会话与异步 GPU 回调退役可对账。

### R3-3 · P0 · IDR 复用已配置 SPS/PPS 与半边参数集边界

- 关联与阶段：F06/F18；M1。来源定位：`src-tauri/src/mods/native_video/macos/decoder_vt.m:79–87`。
- 因果：`if (key) { if (!idr || !sps || !pps) return kVTVideoDecoderBadDataErr; }` 要求每个 IDR 都内联 SPS+PPS，会拒绝复用已缓存参数集的合法关键帧，且未处理仅含单边 SPS 或 PPS 的参数更新。
- 整改：固定四分支规则——(a) 同时携带 `SPS+PPS`（无论是否 keyframe）→ 调用 `configureSPS:pps:`；(b) 真实 `IDR` 无内联参数集但已有有效 `decoder+format` → 直接复用缓存解码；(c) 真实 `IDR` 且尚无有效 `decoder` → 返回可区分错误以触发完整参数集+关键帧请求；(d) 仅含单边 `SPS` 或 `PPS` → 暂存半边待配对，不破坏既有有效 `decoder`。
- 最小门：`SPS+PPS+IDR → 仅 IDR` 成功输出；首次缺参数返回缺配置错误；尺寸切换（新 SPS/PPS）、半边参数集与坏参数分别返回确定结果。

### R3-4 · P0 · surface 关联对象、背景与新旧会话隔离

- 关联与阶段：F01/F18；M1。来源定位：`src-tauri/src/mods/native_video/macos/surface_host.m:260–296、312–345；internal.h:162`。
- 因果：当前 `p.web` 已是 `weak`，`close` 已验证 `associated owner == p`，原始背景继承也已实现。原“强引用环/旧 owner 覆盖”定性已校准为待复现，继续核对其它强持有（block/timer/observer）及异步退役路径。
- 整改：清理验证 owner 身份与代次；`open` 摘除旧 surface 并继承原始背景；显式解绑 `web`/`session`；`textureCache`、`pixel`、`decoder`、`format`、`releaseContext` 在 `close` 路径幂等退役并确保与异步回调解耦。
- 最小门：快速 `open → close → open` 保留新 owner/透明背景；异常初始化与重复关闭资源释放明确。

### R3-5 · P1 · 双端总纹理预算与零剩余预算硬上限

- 关联与阶段：F12/F18；M4。来源定位：`src-tauri/src/mods/native_video/macos/metal_engine.m:152、229、372、1331–1339、1593–1600、1652–1660；src-tauri/src/mods/native_video/windows/d3d11_engine.rs:524、1072–1075、1512–1515`。
- 因果：双端存在对称的“0 预算漏洞”——macOS `metal_engine.m` 将子池传入的 `budgetBytes == 0` 替换为 `kXbxDefaultSrBudgetBytes`（满额回退）；Windows `d3d11_engine.rs:524` 使用 `if budget_bytes > 0 && needed > budget_bytes` 将剩余预算 0 当作“无上限”跳过校验，导致 SR+FG 分配可突破总预算。
- 整改：总预算默认值仅在顶层解析一次（确保 `total_budget_bytes > 0`）；向下传给 SR/FG 子池的 `remaining_budget_bytes` 采用严格硬上限语义（`0` 即剩余 0 字节，直接拒绝新增分配并记录 `budget-exceeded` 原因，绝不回退默认或跳过检查）；淘汰中的旧池在 GPU 引用完全释放前继续计入 `allocated_texture_bytes`。
- 最小门：双端单元测试覆盖“总预算仅够一个池 → 第二池收到 0 剩余预算被拒绝”，全过程满足 `allocated_texture_bytes <= texture_budget_bytes`。

### R3-6 · P1 · Metal 呈现回调与 in-flight 有界排空

- 关联与阶段：F03/F18；M4。来源定位：`src-tauri/src/mods/native_video/macos/metal_engine.m:822–867、1419–1436、1769–1783；internal.h:71–79`。
- 因果：`XbxCandidate` 仅记录 `gpuCompleted`，`drainReadyLocked` 在 `!fact.status && fact.presented <= 0` 时直接 `break`，当 `addPresentedHandler` 乱序、返回 `presentedTime == 0` 或缺失回调时，队首会永久卡死 `_inFlight`（`kXbxMaxFramesInFlight = 2`）并阻塞后续呈现。
- 整改：为 `XbxCandidate` 增加 `presentedCallbackFired`、`presentDeadlineMs`（自 `gpuCompleted` 起算，候选 250ms）与 `retiredReason`；出队条件改为 `gpuCompleted && (fact.status != 0 || presentedCallbackFired || now >= presentDeadlineMs)`；超时兜底由定时唤醒或后续提交触发排空；超时或 `presentedTime == 0` 退役的帧写入非零失败/缺测 `status`，严禁送入 Xbox 28B 正常呈现反馈。
- 最小门：乱序、零 `presentedTime`、GPU error、缺失呈现回调 4 种故障注入均可排空并恢复后续提交；超时退役帧不计入 `fg_original_presented_count` 与 28B 反馈。

### R3-7 · P1 · 实时渲染与截图纹理缓存所有权

- 关联与阶段：F13/F18；M4。来源定位：`src-tauri/src/mods/native_video/macos/metal_engine.m:883–886、1062–1065、1807–1841`。
- 因果：`renderQueue`/`captureQueue` 共用 `textureCache`，本机 `CVMetalTextureCache.h` 未提供跨线程安全承诺，跨队列创建纹理与 flush 的所有权边界不清。
- 整改：截图路径使用独立 `captureTextureCache`，编码入口显式传入所属缓存，关闭时按各自队列和代次串行 flush/释放；若存在跨队列访问点必须写明单向锁序与成本。
- 最小门：高帧率渲染同时连续截图，核对产物完整性、资源退役与回调无异常；线程安全声明以实际 API/工具证据为准。

### R3-8 · P1 · FG 槽位资源租约与逐帧 GPU 成本

- 关联与阶段：F06/F12/F16/F18；M4。来源定位：`src-tauri/src/mods/native_video/macos/metal_engine.m:429、1086–1255、1411`。
- 因果：单 `sceneCutBuffer` 会被后帧 blit 清零覆写，单字段 `fgLastGpuMs` 在多帧 in-flight 时使 `fg_gpu_ms` 跨帧错位并污染 governor 治理判断。
- 整改：为每个在途 FG 任务分配独立 `XbxFgFlightSlot`（槽位数覆盖实际在途上限，至少 `kXbxMaxFramesInFlight + 1`），绑定独立 `sceneCutBuffer`、`interpTexture` 与 `fgMetricsToken`；租约覆盖 GPU `completedHandler` 及 CPU 读取 `sceneCutBuffer` 统计直至对应呈现候选退役；本帧 FG 完成回调只写本帧 `fgMetricsToken`，生成帧出队回执读取自身绑定 token 的真实 `fg_gpu_ms` 与 `fg_scene_cut`。
- 最小门：60→120 多帧 in-flight 下的场景切换与 GPU 成本按 frame ID 一一对应，槽位租借/归还与退役零泄漏可核对。

### R3-9 · P1 · 源 60→30fps 的节拍重学习与断供保护

- 关联与阶段：F12/F18；M4。来源定位：`src-tauri/src/mods/native_video/core/source_descriptor.rs:80–98`。
- 因果：源从 60fps 切到 30fps 后，`33.33ms` 持续超过旧 `16.67 * 1.75 = 29.17ms` gap 阈值，被反复判为 `source_gap` 而不进入 8 样本窗，源模式锁死 `Fps60` 阻碍 30→60 FG。
- 整改：新增候选节拍缓冲 `pending_cadence_deltas`——当连续出现 `N` 个（候选 3–4 个）落在 `4.0..=100.0ms` 内、大于当前 `expected_ms * 1.75` 且彼此相对中位数偏差 `<= 25%` 的稳定间隔时，触发重基线并灌入 8 样本窗重算 `cadence`；孤立单次长间隔、抖动大于 25% 或超 100ms 停顿保持 `source_gap` 并清空候选缓冲，保护真实断供识别。
- 最小门：稳定 60fps 后连续 30fps 收敛 `Fps30`；单次 33ms 保持 `source_gap`；真实长停顿与高抖动丢帧不误触发重基线。

### R3-10 · P1 · with_webview 平台 open 与效应更新的锁边界

- 关联与阶段：F01/F18；M1（关联 P-3）。来源定位：`src-tauri/src/mods/native_video/mod.rs:124–146、353–385`。
- 因果：`native_video_open` 在 `with_webview` 主线程闭包内持 `Sessions.active` 锁调用 `MacOsBackend::open` 与 `update_render_params`；并行改动新增的 `SessionHandle::apply_effects` 亦持 `effects` 锁调用 `scheduler` 与 `backend.update_render_params`。
- 整改：`native_video_open` 改为“短锁校验 epoch → 锁外执行平台 open/初始 params → 短锁复核 epoch 并发布”，若 epoch 已过期则在锁外销毁本次创建的后端；`SessionHandle::apply_effects` 改为“短锁读取 `(config, constrained)` 计算 params → 锁外调用 `backend.update_render_params`”，全链路遵守单向锁序。
- 最小门：快速 `open/close` 与新旧 epoch 竞争保留当前后端；`update_config` / `set_environment_constrained` 与呈现回调并发无锁序交叉，静态对账无持锁平台调用。

### R3-11 · P2 · 有效 FG 模式、环境约束与探测资格一致

- 关联与阶段：F12/F18；M4（关联 P-5）。来源定位：`src-tauri/src/mods/native_video/core/scheduler.rs:143–157、577–630；native_video/mod.rs:132–146`。
- 因果：shader 参数仅消费用户开关，当 `fg_mode == Off` 或降级时仍可能启用底层 FG；并行改动 `set_environment_constrained` 直接覆盖 `render_config` 中的 `super_resolution_enabled`/`frame_generation_enabled`，导致用户意图与环境约束混淆。
- 整改：分列 `userIntent`（配置开关/档位）、`effectiveMode`（受源帧率、显示器刷新率、governor 与 `environment_constrained` 共同裁决）、`probeState`（`SourceOnly` 降级后受控恢复探测/预热资格）与 `inactiveReason`；后端生产生成资格严格消费 `effectiveMode`，模式或约束翻转置 `params_dirty` 并广播状态变更。
- 最小门：60Hz/60fps 时有效 FG 关闭、源切 30fps 时刷新参数；温控/省电触发约束时 `effectiveMode` 降为关闭且保留 `userIntent` 与 `inactiveReason`，解除约束后自动恢复。

### R4-1 · P1 · macOS 设备连接内稳定 ID

- 关联与阶段：F11；M3。来源定位：`crates/ohmygamepad/src/driver/macos.rs:78–85、242–260`。
- 因果：动态 controllers 数组 index 进入 ID，拔掉 A 会让仍连接的 B 被误判设备切换。
- 整改：ID 使用连接生命周期稳定句柄/身份；列表下标用于展示排序，持久化映射单独定义。
- 最小门：A/B 接入后拔 A，B 的 ID、按键归属与震动保持；同设备不同列表 index 的 ID 一致。

### R4-2 · P2 · 归属切换的 neutral 与反馈端到端交付

- 关联与阶段：F11/F14；M3。来源定位：`crates/ohmygamepad/src/business/mod.rs:945–995；src-tauri/src/mods/native_rtc/input_bridge.rs`。
- 因果：Stream→Ui/Blocked 后停止 StreamGamepadFrame，最后 neutral 拒发与菜单停留反馈需要跨层存活。
- 整改：owner 切换保留 neutral 待发送资格并与 R2-5 重试结合；Ui/Blocked 期间由 R2-6 独立冲刷有效帧反馈。
- 最小门：按住方向→切菜单→首 neutral 被拒→恢复后送达；菜单超过 30s 持续有效反馈并记录 input owner。

### R5-1 · P0 · 重连统一 operation 与 Tier 3A/3B 分级

- 关联与阶段：F04/F10；M2（关联 P-1）。来源定位：`src/streaming/runtime/native-runtime.ts:455–477、588–600；src-tauri/src/mods/native_rtc/service.rs:1068–1125`。
- 因果：`native-runtime.ts` 在 `reconnectRequested` 回调中私自调用 `requestReconnect → stop → launch(lastLaunchSpec)`，绕过 `runtime-host.ts` 的唯一 `connectionRecovery.run` operation；并行改动新增的 `service.rs::request_environment_restart` 又另起一条绕过协调器与候选唤醒的旁路；同时 `native_rtc close` 仅关闭本地 Peer，同一 Xbox `sessionId` 是否可重协商须与新建 Xbox 会话明确边界。
- 整改：建立 F04 唯一两级 L3 仲裁——(1) **Tier 3A（同会话 ICE Restart）**：由协调器统一授权（涵盖短断链/休眠唤醒/网络漫游，吸收并替换 `request_environment_restart`），在 Rust 侧完成 `create_offer(true) → exchange_offer(restart=true) → set_remote_answer` 并推进 `ice_restart_epoch` 唤醒候选任务；(2) **Tier 3B（新建 Xbox 会话）**：Tier 3A 失败、服务端返回会话失效或预算耗尽时，PureDirect 先解除 WebView 隐藏并由 `native-runtime.ts` 上抛事件至 `runtime-host.ts` 的唯一 `connectionRecovery.run` operation 获取新规格重连；全程受 `action_id`/`generation`/`AbortSignal` 守卫。
- 最小门：短断链/环境事件走 Tier 3A 唯一入口；升级 Tier 3B 时统一进入 `connectionRecovery.run`；PureDirect 下升级重连不因 WebView 挂起卡死；重连期间主动 stop 有确定取消终态与资源归零。

### R5-2 · P1 · launch 异步代次与失败清理隔离

- 关联与阶段：F04/F10；M2。来源定位：`src/streaming/runtime/native-runtime.ts:362–430、527–562`。
- 因果：旧 `launch` 在 `startSession` 失败后进入 `catch`（553–561 行）未校验 `token === generation`，可直接清空新代次的 `nativeVideoOpened`/`videoEpoch`/`activeSessionId` 与监听器。
- 整改：每个 `await` 恢复点及 `catch` 块均先校验 `token === generation` 与 `operation?.signal.aborted`；失败或取消仅释放本次 `nextEpoch`/`spec.sessionId` 对应资源，共享字段与监听器修改必须命中当前 `token`。
- 最小门：`launch #1` 挂起 → `launch #2` 成功 → `#1` reject，`#2` 的 surface/session/监听器与 `streamReady` 完好保留；取消旧流程资源确定退役。

### R5-3 · P1 · 启动与热更新共用超分用户意图

- 关联与阶段：F10/F12；M4。来源定位：`src/streaming/runtime/native-runtime.ts:87–106、397–407、602–614`。
- 因果：`spec.clientExperimentalSuperResolution` 作为 `superResolutionOverride` 传入，会覆盖显式 `off` 并使启动与热更新状态分歧。
- 整改：统一 `resolveSuperResolutionUserIntent`，由 `preference` 与能力/实验配置共同决定请求；临时 override 仅按明确对比导出合同生效，启动/热更新/重连读取同一最新意图。
- 最小门：`experimental=true` 且 `preference=off` 时 open 请求关闭 SR；热更新与重连消费同一最新意图。

### R5-4 · P1 · 麦克风异步回执世代与失败反馈

- 关联与阶段：F10；M2。来源定位：`src/streaming/runtime/native-runtime.ts:627–642`。
- 因果：`setMicrophoneEnabled` 的异步 RPC 迟到返回后未校验 `generation`/`activeSessionId`，可能污染新会话 `lastSnapshot` 与事件；RPC 失败时实际状态与 UI 意图缺少统一错误投影。
- 整改：调用前捕获 `(token, sessionId)`，返回后严格校验归属，过时回执按 scope 静默丢弃；异常时投影真实状态及 operation 错误，成功事件仅依据真实 `audioPlayout` 回执发送。
- 最小门：开麦挂起期间 stop/新 launch 后旧回执被拒收；RPC reject 产生确定失败提示与真实关麦状态。

### R5-5 · P2 · SR 实际状态变化统一广播

- 关联与阶段：F12；M4（关联 P-5）。来源定位：`src/streaming/runtime/native-runtime.ts:438–454、804–808`。
- 因果：`healthSnapshot` 的 `srActiveBackend` 或环境约束变化翻转时仅更新诊断读取，HUD `renderStateChanged` 仍沿旧值。
- 整改：`present`、`healthSnapshot`、`applyDisplayState` 共用有效 SR/FG 状态计算与变更去重广播（包含 `inactiveReason`），限定当前 `token`/`sessionId`。
- 最小门：`health` 从 `Off → metal-fx → Off` 及环境约束开关时事件与实际状态一致，重复快照不引发冗余广播。

### R5-6 · P0 · 页面重载的 RTC→video 清理

- 关联与阶段：F14/F18；M1。来源定位：`src-tauri/src/lib.rs:188–196`（`on_page_load`）。
- 因果：`PageLoadEvent::Started` 仅 `reset` 视频时，旧 Peer/诊断/ICE 任务与 `DesktopStreamHost` 会话态可能继续占用网络、热键捕获与设备。
- 整改：主 WebView 重载先停 `DesktopStreamHost` 捕获并关闭其活跃会话，再将 `native_rtc` 置 `is_closing` 并关闭截断帧输入，最后 `reset` `native_video`；全程幂等，主线程回调遵守非阻塞异步/锁边界。
- 最小门：活跃串流重载和无会话重载后，会话/后台任务/捕获/视频资源全部归零；重载后新会话使用新 scope 正常启动。

### R5-7 · P1 · 退出链路明确退役 native_video 与顺序收尾

- 关联与阶段：F14/F18；M1（关联 P-6）。来源定位：`src-tauri/src/shell/mod.rs:293–342`（`terminate`）。
- 因果：`terminate` 已关闭 RTC/gamepad/streaming/`DesktopStreamHost`，但仍缺少显式退役 `native_video::Sessions`，且应在截断 RTC 帧输入前先释放输入捕获、截断后再退役视频资源。
- 整改：固定退出顺序：(1) `DesktopStreamHost` 停输入捕获与会话态 → (2) `native_rtc.shutdown().await` 截断帧输入 → (3) `native_video::Sessions::reset()` 退役 VT/Metal/D3D11/DComp → (4) `gamepad.shutdown()` → (5) `streaming.shutdown().await` → (6) `DesktopStreamHost.shutdown()` → (7) `keepawake.stop()`；重复调用幂等。
- 最小门：退出顺序、重复 `terminate`、进行中的平台回调具有确定收尾且无死锁/UAF；资源退役摘要归档。

### R5-8 · P1 · 宿主窗口可见性同步与四态语义分离

- 关联与阶段：F03/F14；M1（关联 P-5）。来源定位：`src-tauri/src/lib.rs:197–224`（`on_window_event`）；`src-tauri/src/shell/streaming_desktop/overlay_policy.rs`；`src/streaming/runtime/native-runtime.ts`。
- 因果：当前 `WindowEvent::Focused` 只投影手柄与 `OverlayCoordinator.focused`，未接入最小化/隐藏/平台遮挡事实，导致“多屏失焦但窗口仍可见”与“真正最小化/遮挡不可见”混为一谈，且未同步至 RTC 监督的 `visible`。
- 整改：分离三个独立概念——(a) **窗口呈现可见性**（原生 `is_visible && !is_minimized && !occluded && !sleeping`，喂入 RTC 监督 `visible`）；(b) **窗口输入焦点**（`focused`，控制 MKB/手柄前台捕获与 `InteractiveModal`/多屏背景交互）；(c) **Overlay 可见性**（`PureDirect` 隐藏 WebView 时保持原生视频呈现可见为 `true`）。前端 `visibilitychange` 仅作补充观测。
- 最小门：最小化/隐藏/恢复、多屏切副屏（失焦但可见）、锁屏、全屏与 PureDirect 转换分别验证 `visible`/`focused`/`overlay`/`closing` 及 L2/L3 判断。

## Plan & Dependency Mapping

文档融合与细化为 D0，工程阶段为 M0–M6；源报告的 R1/R2 等前缀表示原审查候选编号，P-1–P-6 表示并行工作区改动（`streaming_desktop` / 协议扩展）的纳管加固项。

| 阶段 | 范围与主归属问题 | 前置依赖 | 完成门 |
| --- | --- | --- | --- |
| D0 文档融合与细化 | 来源裁决、B/A/F/R 映射、并行改动 P-1–P-6 纳管、锁序/分级/字段合同细化 | 本轮审查要求 | 文档结构/链接/编号/状态/diff 校验通过 |
| M0 当前基线对账 | 32 项 R 与 6 项 P 逐项定位，继承 RTC 修复与 native 迁移成果；F15/F17 | 工程阶段范围登记 | 每项标记已吸收/待修/待加固/待复现/待实机及当前路径，更新实际剩余数量 |
| M1 平台安全与事实前置 | R2-1/R2-7/R2-8；R3-1/R3-2/R3-3/R3-4/R3-10；R5-6/R5-7/R5-8；P-3（锁序/停止边界）/P-5（可见性分离）/P-6；F03/F05/F16（时钟基线）/F18 | M0 | Windows cfg 编译、VT 错误分类/surface 代次、重载/退出顺序、窗口可见性分离、FFI 缺测与 `short`/`long` 真实计数最小门 |
| M2 恢复与信令执行闭环 | R1-1；R2-2/R2-3/R2-9；R5-1/R5-2/R5-4；P-1；F01/F02/F04/F06/F10 | M1 的事实/资源与时钟合同 | L1 软/硬拆分、L2A/L2B 局部重建、Tier 3A 同会话 ICE Restart / Tier 3B 新会话唯一仲裁、动作回执与取消/迟到闭环 |
| M3 输入、反馈与配置对齐 | R2-4/R2-5/R2-6；R4-1/R4-2；P-4；F07/F08/F09/F11/F16（手柄单调时钟与 Home deadline） | M1；重连行为依 M2 | 唯一序列源与两阶段提交、neutral 重试、`report_type=1` 纯反馈包独立冲刷、稳定设备 ID 与 SDP/STUN/TURN 消费者 |
| M4 渲染、成本与 Capture | R3-5/R3-6/R3-7/R3-8/R3-9/R3-11；R5-3/R5-5；P-5（环境约束状态模型）；F12/F13/F18 | M1；反馈/恢复依 M2/M3 | 双端零预算硬上限、Metal in-flight 有界排空、独立截图缓存、FG 租约槽位与逐帧成本、60→30、有效 FG/环境约束与 Capture 合同 |
| M5 原生控制与系统治理 | R1-2；P-2/P-3（热键/定时器/副作用锁外化）；F10/F11/F14；B18/B19/B22/B28/B32/B35 | M2 的原生控制存活、M3 输入与 M4 状态合同 | 麦克风方向/ADM 原子快照、按需热键与空闲零定时器、Home/键盘/MKB/菜单唤回、Overlay 四态与系统环境 |
| M6 双端验收与交付 | B01–B36、A01–A12；F15/F17；最终 Report | M1–M5 对应能力门 | 双端 Cloud/Home、六维 A/B、Native WIP 产物/签名/安装/更新与证据收口 |

32 个 R 与 6 个 P 在表中各有明确主实施阶段，跨层 F 按所列依赖共同验收。M0 确认为已吸收的条目直接继承证据；同一阶段按影响边界实施，优先处理当前仍成立的 P0 与阻塞级 P 项。

### 来源计划的融合调整

- 原报告批次 A（native_rtc）拆入 M1 事实/统计、M2 恢复/信令、M3 输入/反馈/配置，L2 依平台资源安全执行。
- 原报告批次 B（native_video）拆入 M1 构建/VT/surface/锁边界与 M4 渲染资源/FG/Capture。
- 原报告批次 C（gamepad）合入 M3，与单调时钟、两阶段提交、neutral 和独立反馈共用端到端门。
- 原报告批次 D（runtime/shell）提前将重载/退出/可见性接入 M1，恢复代次进入 M2，画质状态进入 M4，麦克风与 `streaming_desktop` 热键/定时器加固进入 M5。
- 工作区并行改动 `streaming_desktop` 与协议扩展不再另起平行计划，按 P-1–P-6 分别汇入 M1/M2/M3/M4/M5 的对应合同门。
- 原架构计划 R0–R6 分别由 D0/M0、M1 事实、M2 恢复、M3/M4 行为、M5 原生控制、M6 双端及交付承接。

## Validation

### 本轮文档最小验收

- [x] 两份来源内容、RTC 已完成修复、32 项 R、6 项并行纳管 P、18 个 F、36 个 B、12 个 A 全部映射。
- [x] ICE Restart/均值修复、当前 native 位置、迁移成果与并行工作区改动在来源裁决和纳管表中分别记账。
- [x] R 严重度与 F 工程优先级分列，工程候选、并行加固项与文档完成状态分列。
- [x] 相对链接、任务 ID、阶段归属、Markdown 格式与 diff 校验通过。
- [x] 本轮临时脚本文件、构建、截图和导出产物为零，已有证据与开发缓存保留。

### 工程阶段的最小自动门

| 变更范围 | 最小验证 |
| --- | --- |
| xbox-streaming-protocol | 定向执行 `cargo test -p xbox-streaming-protocol`，覆盖 `report_type=1` 纯帧反馈包、手柄/MKB 复合包与非法输入向量 |
| xbox-native-rtc FFI/通道 | 定向执行 `cargo test -p xbox-native-rtc --features libwebrtc`，覆盖两阶段反馈出队、软/硬关键帧语义、FFI stats 缺测/差分均值与 ADM 原子快照 |
| native_rtc / native_video | 按受影响模块执行 `cargo test --manifest-path src-tauri/Cargo.toml --features pure-native mods::native_rtc` 或 `mods::native_video` |
| streaming_desktop / shell | 定向执行 `cargo test --manifest-path src-tauri/Cargo.toml --features pure-native shell::streaming_desktop`，并静态核查 `apply()` 无锁内跨模块调用、非串流零 125Hz 定时器、热键不全局吞键及退出顺序 |
| ohmygamepad | 执行相关设备/归属/单调时钟用例，使用 `cargo test -p ohmygamepad` 覆盖 crate 边界 |
| native runtime / UI | 定向 Vitest（`native-runtime`、`runtime-host`、`connection-recovery`、`native-backend` 等实际受影响文件），前端完成 `pnpm lint:fix` 与相关类型检查 |
| Rust / 平台桥 | Rust 完成 `cargo fmt`；目标 cfg 分支执行实际平台编译（含 Windows `DEFAULT_DESKTOP_TEXTURE_BUDGET_BYTES` 与零预算校验），VT/Metal/D3D11 定向验证覆盖错误分类/生命周期/in-flight 排空 |
| 跨层恢复/反馈 | 使用已知 stats 向量和失效注入，验证 `action_id`、scope、代次、唯一序列、单调时间轴、`short`/`long` 窗与六维事实 |
| 最终关联检查 | `git diff --check`、当前 Native WIP pipeline 校验与必要应用构建；复用本轮阶段已通过结果 |

源码变更按影响范围验证；检查通过后进入下一阶段。新增修改、失败或未解决风险触发对应补验，全仓测试按实际跨模块影响选择。

### 双端用户实机门

- [ ] macOS arm64 / Windows x64 各执行 xHome/xCloud：首帧、音频、手柄、文本、截图、菜单、取消/退出与重连。
- [ ] 最小化/后台 1 分钟再恢复，及多屏切副屏（失焦但窗口仍可见）各验证一次，检查可见性资格与 L2/L3 动作；PureDirect 菜单唤回及非串流态 `Ctrl+Shift+M` 不截获其它应用按独立场景验收。
- [ ] 无手柄或菜单停留超过 30 秒，检查 `report_type=1` 28B 纯反馈包、neutral 和源档位；序列与远端接纳可追溯。
- [ ] 60fps 菜单切 30fps 游戏，检查 source cadence 重学习与 30→60 FG；原帧/生成呈现、逐帧 GPU 成本与收益分别记录。
- [ ] 高频截图、SR/FG 开关、温控/低电量约束切换、页面重载与快速重启，检查 VT/纹理/surface 退役、当前代次与资源归零。
- [ ] 多手柄 A/B 拔 A 保持 B 稳定；Windows WGI/XInput/FSE、macOS/蓝牙、四路震动及支持的 PS 硬件能力分别验收。
- [ ] 麦克风开→关→开、重连、设备/蓝牙路由（未开麦保持 A2DP）与远端收音；AV 与物理呈现采用系统关联或同源光声证据。
- [ ] 同机同场景 Browser（main 独立构建）/Native 各 60s，输出网络健康、恢复链、media supply、steady supply、submit/present 长尾与帧供给 delta，使用 runtime trace gate、midsegment report、receive feedback report 留证。
- [ ] 原画、SR、FG、功耗与高级显示特性按各自资格取证；基本交付通过后按既有手动约定执行 2h/8h 长测。
- [ ] release/native-wip 双端产物、身份/版本/source/hash、签名、安装与更新验证闭合。

## Risks & Open Decisions

- 源快照与当前 native 代码（含并行 `streaming_desktop` 与协议改动）存在演进，32 项 R 与 6 项 P 在 M0 固定实际状态，避免重复修复、旧定位误用或并行改动遗留隐患。
- SDK 代理解码、真实硬解、GPU 完成和物理呈现各有独立资格，FFI 缺失字段与 `d_emitted == 0` 缺测语义直接决定恢复判断准确性。
- VT close、主线程宿主、`DesktopStreamHost::apply` 和异步回调涉及跨层锁序与代次，必须先确立单向锁序和资源退役安全，再连接局部重建。
- Tier 3A（同会话 ICE Restart）与 Tier 3B（新建 Xbox 会话）共用唯一仲裁：若实流中服务端拒绝某类场景的同会话 ICE Restart，立即记录错误码并在有界尝试后确定升级 Tier 3B；PureDirect 升级 Tier 3B 时主动退出隐藏态以防 WebView 节流。
- 纯反馈包（`report_type = 1`）的远端 Xbox 服务端兼容性需在 M3/实流中尽早实测确认；若个别服务端版本拒绝纯 Metadata 报告，记录确切抓包证据后再评估显式兜底编码，禁止无证据伪造手柄按键。
- 麦克风协商方向需在实流中确认 Xbox 服务端对“初始 `audio_sendrecv=true` + 关麦零上行 RTP + `GuardedADM` 禁录”的接受度；若不可行则切换至受 `session_id/generation` 守卫的运行期重协商方案。
- 32–50ms 冲刷、250ms 呈现兜底、6–8s ICE Restart 超时、3–4 样本 / 25% 节拍重学习阈值均为候选值，收敛依据为实测延迟、供给与资源证据。
- Frame Generation 前瞻、逐帧 GPU 成本、源节拍、环境温控/省电约束和音频播放共同影响体验，原画基本门与高级能力门分别开放。
- 原生窗口呈现可见性、输入焦点、Overlay 状态、WebView 可见性四者分别定义，PureDirect 的真实视频供给继续由 native 监督。
- 原有日志、源码修改、共享 SDK/构建缓存与其他任务证据按当前责任边界保留；本轮临时产物逐轮记录和清理。

## Progress

- [x] D0：融合来源、完成基线、B01–B36/A01–A12/F01–F18 与 32 项 R、计划和验证门。
- [x] D0（二次深度审查细化）：逐模块核对当前源码与并行工作区改动，补齐 P-1–P-6 纳管表、单向锁序、L2A/L2B 与 Tier 3A/3B 恢复分层、两阶段提交、FFI 缺测与 `short`/`long` 窗口合同、双端零预算漏洞及统一单调时钟方案。
- [x] 继承事项：源报告 RTC 阶段 1 主修复与 20/20 测试；当前 native 迁移成果按各自原证据记录。
- [x] D0：文档冒烟、证据归档与临时产物收口。
- [ ] M0：当前源码（含并行工作区）与全部 32 项 R + 6 项 P 逐项对账，更新实际剩余数量。
- [ ] M1–M5：当前成立问题的工程整改、并行改动加固及新增合同实施，planned。
- [ ] M6：双端实机、交付与最终 Report，pending。

## Execution Notes

- Date: 2026-12-12 | Status: document-consolidated / deep-reviewed / ready-for-M0-reconciliation。
- Update: 主窗口融合能力/架构审查与全链路剩余问题报告，保留原 F/R 编号及来源测试资格；补 F18 平台安全合同。
- Decision: 现有 RFC 为后续统一入口，源报告作为历史审查记录；当前开发沿 native 主目录、pure-native、三核心与公共 SessionFlow。
- Reconciliation: SDK ICE Restart 参数、FFI jitter 均值与音轨控制继承来源已完成；宿主执行、协调器消费、32 项候选与并行改动 P-1–P-6 的关闭状态分项对账。
- Validation: 本轮文档融合与二次审查细化均完成结构/链接/编号/状态/diff 校验；原 smoke-summary.json 与 rfc-merge-smoke.json 保留对应快照资格。
- Temporary Artifacts: Python 通过 heredoc 执行；临时脚本文件、构建、截图、日志导出均为零，已有证据与共享缓存保留。
- Reasonableness Review: 当前 native 源码确认核心问题；R3-2/R3-4/R3-7 与 R5-1 的定性按证据校准，FG 租约与探测方案补齐；业务源码保持本轮复核基线。
- Deep Review & Refinement (2026-12-12): 逐文件核查 `streaming_desktop/*`、`native_rtc/{coordinator,service,input_bridge,video_bridge}`、`xbox-native-rtc/{channels,sdp,ffi/xbx_rtc_bridge}`、`native_video/{mod,macos/*,windows/*,core/*}`、`ohmygamepad` 与 `native-runtime.ts`/`connection-recovery.ts`，新增并行工作区 6 项硬缺陷纳管（P-1–P-6），明确 L2A/L2B 与 Tier 3A/3B 恢复分层、单向锁序、两阶段输入/反馈提交、纯 Metadata 包 `report_type=1`、FFI 缺失字段与 `d_emitted==0` 缺测语义、`short`/`long` 窗口与急性触发边沿化、双端零预算对称漏洞、VT 错误分类与统一单调时钟合同；未改动任何业务源码。

### 工程实施轮次 R1

- 2026-12-12：全部实施授权已收到，当前 native 主目录执行。保护已有协议、窗口/环境和宿主并行改动，按本 RFC 的 M0–M6 与 P-1–P-6 加固合同复用当前三核心、公共合同与 Native WIP 发行约定。
- 临时目录：`/private/tmp/xbxrc-pc-native-parity-20261212-r1`；最终摘要与基线归档至配套 `implementation/` 证据目录，完成后清理本轮日志与一次性产物。
