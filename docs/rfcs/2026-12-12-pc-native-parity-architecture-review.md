# PC 原生 Rust 化：浏览器能力对齐与顶层架构审查 RFC

> 复杂任务的审查结论、里程碑、决策和阻塞统一记录在本 RFC；整改全部完成并通过约定验收后产出 Report。本轮交付审查文档，工程整改处于 planned。

## Status

- Completion: 审查稿已形成；工程整改 planned，双端行为验收 pending。
- Current State: planned / review-ready。
- Owner: 主窗口，单窗口直接执行。
- Last Updated: 2026-12-12（Asia/Shanghai）。
- Task ID: `2026-12-12-pc-native-parity-architecture-review`。
- Target Branch / Worktree: `codex/macos-hybrid-present` / `/Users/guo.xu/.codex/worktrees/macos-hybrid-present/xbxrc`。
- Review Baseline: HEAD `bd09e4dc`，含工作树中的原生 RTC、手柄、视频、前端与诊断待提交修改。
- Browser Baseline: `main` / `origin/main` 的 `b374d765`；已被当前原生 HEAD 吸收。
- Authorization: 用户已要求形成审查 RFC；工程整改按 task-run 在执行范围确认后启动。
- Evidence: [本轮审查与最小验证](../../dev-docs/validation/2026-12-12-pc-native-parity-architecture-review/README.md)。

## Background

当前原生工作区已完成三核心进程内装配与双引擎入口：`ohmygamepad` 负责设备采集与输入业务，`xbox-native-rtc` / `mods/native_rtc` 负责 libwebrtc 与 Xbox 通道，`native_video` 负责平台硬解、增强、调度与呈现。公共认证、Xbox API、SessionFlow、信令、配置、相册与 trace writer 继续复用。

当前进度应表述为：**核心热路径原生化已落地，浏览器功能覆盖较广，行为等价、真实监督、原生生命周期和发行闭环继续收口。** “接口接通”“模拟测试通过”“平台实流通过”分别记账。

12 月 12 日整合 RFC 的 M1–M4 是该文档内的工程里程碑；12 月 8 日顶层规划中的基本能力、恢复、显示模式与交付门按各自验收证据判断。旧规划中的 SDL3 / 聚合模块命名与后来确认的三核心方案需统一，保留已确认的零 SDL3 原生手柄路线。

### Related Docs

- [PC 原生串流顶层规划](2026-12-08-pc-native-streaming-top-level-plan.md)
- [纯原生架构与双引擎整合](2026-12-12-pc-pure-native-architecture-and-engine-switch.md)
- [原生手柄重设计](2026-12-11-native-gamepad-redesign.md)
- [双端原生视频重设计](2026-12-11-pc-native-video-pipeline-redesign.md)
- [原生 WebRTC 重设计](2026-12-12-pc-native-webrtc-redesign.md)
- [发行隔离](2026-11-02-main-rust-release-isolation.md)
- [main 同步证据](../../dev-docs/validation/2026-12-12-sync-main-native-worktree/README.md)
- [Windows 混合实流](../../dev-docs/validation/2026-12-12-windows-hybrid-performance/README.md)
- [原生全输入审计](../../dev-docs/validation/2026-12-12-stream-menu-input-handoff/all-input-audit.md)
- [Gen FPS 修复证据](../../dev-docs/validation/2026-12-12-native-gen-fps-zero/README.md)

## Goal

1. 以当前 Browser 交付行为为基线，建立逐功能消费者、执行路径、证据和剩余缺口清单。
2. 明确公共 SessionFlow、libwebrtc、native_video、原生输入、Vue UI 与窗口宿主的唯一权威。
3. 修正监督事实、恢复执行与完成回执，使决策可由真实 trace 复盘。
4. 补齐设置消费、重连状态恢复、四态直显与系统治理的实施顺序和完成门。
5. 统一开发分支、编译特性、包身份、更新源与发行验证合同。

## Scope

### In Scope

- `crates/xbox-native-rtc/`：FFI stats、SDP/ICE 策略、通道与 SDK 控制。
- `crates/ohmygamepad/`：采样时钟、命令队列、输入归属和原生快捷入口。
- `src-tauri/src/mods/native_rtc/`：配置消费、监督、输入/视频桥接、恢复执行。
- `src-tauri/src/mods/native_video/`：真实计数、呈现资格、局部重建与 surface 合同。
- `src-tauri/src/mods/config/`、`src-tauri/src/shell/`、公共 streaming/data/trace/updater：装配与生命周期。
- `src/streaming/`、`src/shared/gamepad/`、串流与设置页：公共运行时合同、状态恢复、能力投影。
- 现有发行脚本、edition manifest、Tauri 配置和 docs 里程碑：原生交付闭环。

### Boundaries

- 固定 Tauri + Vue 3 + TypeScript + Rust；单窗口直接执行。
- UI 与几何导航保持 Vue，公共协议、认证、信令与系统责任保持 Rust。
- 网络传输继续使用已锁定 libwebrtc；反馈与恢复策略遵循标准 WebRTC 和公共领域合同。
- macOS 26.0+ arm64、Windows x64 是本轮平台范围。
- main 开发构建暂停状态保持；本审查涉及原生开发与发行合同。
- 本轮文档范围为审查和整改设计；运行时实现、合并、发版、长测按后续任务阶段执行。

## Review Method & Evidence Levels

| 标记 | 含义 | 完成资格 |
| --- | --- | --- |
| 复用 | 已沿用公共页面、服务或领域合同 | 接入点核对与必要平台回归 |
| 接通 | 配置/命令/事件具备端到端实现 | 定向测试加真实行为验收 |
| 部分 | 有实现，但消费者、行为或状态恢复覆盖不足 | 缺口逐项关闭 |
| 待落地 | 规划存在，核心控制或执行尚待实现 | 工程与行为双门 |
| 源码确认 | 当前代码明确呈现事实 | 可登记整改，实流影响量另行取证 |
| 待复现 | 审查揭示因果路径，实际用户场景待验证 | 定向复现/失效注入或实流证据 |
| 待实机 | 代码/自动化已有，平台运行资格待证明 | 用户手动实机验收 |

优先级：P0 阻断恢复、事实可信度或直显前置闭环；P1 功能/配置/状态对齐；P2 平台扩展与交付治理。优先级用于安排整改，运行中故障严重度由实测证据决定。

## Browser Capability Alignment Matrix

### A. 公共业务、会话与协商

| ID | Browser 交付能力 | 原生当前状态 | 剩余事项 / 证据 |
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
| B10 | 自定义 TURN | URL/用户名/凭据接通 | 空凭据、失败和回退原因投影待验 |
| B11 | 动态 TURN、直连优先回退 | Home 可启动前取得 TURN；SDK 可选 relay | F09：会话 TURN 透传与直连耗尽后重试闭环 |
| B12 | IPv6 / 候选偏好 | 公共请求沿用配置，原生 ICE 采用 SDK 策略 | 配置偏好、候选过滤、relay选择的行为对照 |

### B. Xbox 协议与输入

| ID | Browser 交付能力 | 原生当前状态 | 剩余事项 / 证据 |
| --- | --- | --- | --- |
| B13 | input/control/chat/message 四通道 | 名称、协议、ordered、握手与启动引导接通 | ACK、关闭、重绑、背压与远端兼容待实流 |
| B14 | Gamepad 报文、Metadata、下行震动 | Rust 编码/合批/解析与进程内回驱 | 原帧反馈资格与时序见 F03/F05/F06 |
| B15 | 多设备选择、重扫、热插拔 | 原生服务与 NativeBackend 接通 | Windows WGI/XInput/FSE、macOS 与重复设备矩阵待验 |
| B16 | 映射、背键、组合键、死区、反转 | Rust 权威映射与公共配置接通 | raw录入、UI/stream切态和末值交付待验 |
| B17 | 菜单组合键、捕获、松键屏障 | 原生 UI/game 状态与公共几何导航接通 | 近期已修组合键透出与停止清理；受控实流待验 |
| B18 | Xbox 短按/长按 | Rust 合流、序列与持续发送已修 | F11：释放定时与隐藏 WebView 后入口 |
| B19 | 键盘模拟手柄 | DOM 键盘事件 → Rust 合流 → 原生发送 | F11：聚焦窗口原生采集、失焦/隐藏释放 |
| B20 | 四路震动、强度、通道、delay/duration/repeat | Rust 调度器与平台驱动接通 | 实机四通道、重复时序与停振待验 |
| B21 | DualSense 扳机/LED | 原生新增增强能力 | DualSense/Edge/DS4 USB/蓝牙硬件待验 |
| B22 | Mouse/Keyboard wire 与应用入口 | Browser 编码器已有报告类型；应用主路径以手柄为主；原生报告待移植 | 分别登记协议移植与共同应用能力补齐；沿 M5 |

### C. 媒体、界面与系统

| ID | Browser 交付能力 | 原生当前状态 | 剩余事项 / 证据 |
| --- | --- | --- | --- |
| B23 | H.264 硬解、动态尺寸、比例/拉伸/裁切 | 双端 VT/Metal、MF/D3D11 接通 | codec/尺寸切换、多屏/DPI与呈现资格待验 |
| B24 | 颜色、USM/CAS、去色带 | Metal/HLSL 消费现有配置 | 同源像素、范围、纹理同步与成本对照 |
| B25 | 空间超分、兼容渲染选择 | MetalFX/FSR1 已实现；兼容选项只形成部分门禁 | F12：效果屏蔽、输出尺寸、回退与错误投影 |
| B26 | 帧生成设置与显示指标 | 双端光流、固定前瞻与治理已实现 | 有效原/生成呈现、收益、失败与资源退役待实机 |
| B27 | 音量、静音、音频开关 | 真实音轨/增益控制已接通 | 设备切换、蓝牙音质与失败回执待验 |
| B28 | 麦克风 | 懒加载轨、sender绑定与关麦释放接通 | F10：重连意图恢复；权限/远端语音/设备路由待验 |
| B29 | 文本、SystemUI、titleId | MessageChannel 与页面闭环接通 | 事务取消、重复/迟到事件与远端兼容待验 |
| B30 | 截图、相册保存 | Rust PNG直写接通；兼容捕获仍回Canvas | F13：统一产物、尺寸/颜色/包含层与失败合同 |
| B31 | 超分对比图导出 | 复用截图回读与临时画质切换流程 | F12/F13：原生状态判断与失败恢复待验 |
| B32 | 菜单、快捷区、全屏、几何导航 | 复用 Vue UI 与 Tauri窗口 | 普通覆盖态可用；F11/F14：四态直显与原生唤回 |
| B33 | 自动恢复、重试渲染 | 原生监督决策接入，执行范围较窄 | F01/F02/F04：局部重建、ICE重启与闭环 |
| B34 | 体验与诊断面板、整次日志ZIP | 原生面板开放、公共writer复用 | F03–F06/F12：真实指标、预算和gate资格 |
| B35 | 后台、睡眠、网络漫游、热插拔显示器 | 平台底座与现有应用策略存在 | F14：系统环境、按需keepawake与恢复范围 |
| B36 | 安装、更新、分支/包隔离 | 本地脚本、NativeWip身份覆写与更新源存在 | F15：edition、feature、CI与发行分支统一 |

以上每行分别记录消费者接通、行为等价和实机资格；整体完成率在清单门禁全部明确后统计。

## Top-Level Architecture Audit

### 当前数据流

```mermaid
flowchart TD
    UI[Vue 页面 / useStreamExecution / RuntimeHost]
    FLOW[公共 Rust SessionFlow / 信令]
    RTC[NativeRtcService + libwebrtc]
    VIDEO[native_video 硬解 / 增强 / 调度 / 呈现]
    PAD[ohmygamepad 原生采样 / 映射]
    SUP[NativeStreamCoordinator]
    UI -->|启动 / 重连 / 关闭 / 布局| RTC
    UI --> FLOW
    RTC -->|公共信令| FLOW
    RTC -->|编码帧直连| VIDEO
    VIDEO -->|原帧呈现反馈| RTC
    PAD -->|输入直连| RTC
    RTC -->|震动回驱| PAD
    RTC --> SUP
    VIDEO --> SUP
    SUP -->|L3 事件| UI
```

| ID | 顶层责任 | 实际落地 | 完成门 |
| --- | --- | --- | --- |
| A01 | 公共业务/会话唯一权威 | 认证、API、SessionFlow、信令复用 | 保持公共服务与scope边界 |
| A02 | 三核心进程内连接 | input_bridge / video_bridge / shell装配完成 | 消费真实计数与有效回执，热路径免WebView序列化 |
| A03 | Browser/Native双引擎 | feature、配置、能力投影与禁切护栏完成 | 默认版/测试版的采样与依赖隔离 |
| A04 | 响应式配置总线 | watch/revision完成，部分消费者覆盖不足 | B05–B12/B25–B28逐项核验 |
| A05 | 统一单调时钟 | 统一服务已新增；视频平台时钟、手柄SystemTime与动态offset并存 | 时钟来源/scope/精度固定，deadline共用 |
| A06 | 原生监督权威 | RuntimeSupervisionState接入 | 真实事实→决策→执行→完成→效果闭环 |
| A07 | 原生生命周期 | Vue编排启动/重连/关闭与部分定时 | 原生负责隐藏WebView期间的控制存活 |
| A08 | 单窗口融合 | 原生视频+透明WebView覆盖态接通 | 几何、焦点、DPI、点击穿透与回退 |
| A09 | 四态OverlayCoordinator | 平台hidden接口具备；状态机待落地 | PureDirect/HudOverlay/InteractiveModal/Background与原生唤回 |
| A10 | 系统环境治理 | keepawake按应用壳常驻 | 串流按需启停、睡眠/漫游/电源/温控闭环 |
| A11 | 公共RuntimePort/Stats/Capture合同 | 仍引用DOM连接态、Browser Stats与Canvas | 语义枚举、平台无关统计与CapturedFrameArtifact |
| A12 | 原生发行闭环 | 本地构建可用，发行manifest与feature待统一 | 分支/edition/身份/更新源/依赖/产物证据一致 |

### 权威与执行原则

- SessionFlow 继续负责 create/state/token/SDP/ICE/keepalive/close 的公共业务合同。
- libwebrtc 负责标准传输、接收、反馈与抖动缓冲；原生宿主提供明确的 SDK 控制入口。
- native_video 提供真实 decode/submit/GPU/present事实与局部surface/renderer恢复。
- ohmygamepad 负责输入合流、映射、归属、neutral与震动，几何导航意图继续由 Vue 消费。
- NativeStreamCoordinator 负责公共监督仲裁；执行器按动作ID、scope和代次回灌真实完成与效果。
- Overlay/系统宿主负责可见性、焦点、显示配置及隐藏WebView期间的菜单唤回。
- 原帧/生成帧分别记账；Xbox反馈仅消费有资格的真实原帧。

## Findings & Remediation Contracts

### F01 · P0 · 显示局部恢复执行覆盖不足（源码确认）

[执行器](../../src-tauri/src/mods/native_rtc/service.rs) 的 `RebuildDisplayPipeline` 当前发送关键帧请求并记录日志；[原生runtime](../../src/streaming/runtime/native-runtime.ts) 的 `retryRendering` 也请求关键帧。surface/renderer/decoder局部重建应成为明确执行动作。

- 影响：显示管线故障的恢复范围较窄，网络/接收健康时仍需本地恢复能力。
- 整改：native_video按session/render/surface代次提供局部重建与明确结果，保持公共会话作用域。
- 门禁：失效注入使旧surface终止，新代次恢复原帧呈现，完成结果与trace可对账。

### F02 · P0 · 完成回执在真实执行前生成（源码确认）

[协调器](../../src-tauri/src/mods/native_rtc/coordinator.rs) 在生成显示动作时登记 `acknowledged`，音频缓冲动作在 SDK执行前登记 `applied`；执行结果需要回灌。

- 整改：分离requested/accepted/applied/failed/completed；动作ID、scope、代次与执行结果绑定。
- 门禁：成功、失败、超时、迟到与重复回执各有确定状态；执行失败保留可重试资格。

### F03 · P0 · 监督事实包含代理计数与固定状态（源码确认）

[服务监督入口](../../src-tauri/src/mods/native_rtc/service.rs) 固定 `visible:true`、`is_closing:false`；[协调器](../../src-tauri/src/mods/native_rtc/coordinator.rs) 以SDK占位解码/编码帧交付的最大值作为解码量，呈现混入生成帧，short/long窗口使用默认值。display observation将解码当提交、呈现当GPU完成，并统一称drawablePresented。

- 整改：网络接收、编码AU、硬解完成、原帧提交、GPU完成、有效原帧呈现、生成呈现分别投影；visibility/closing/surface readiness沿真实宿主状态。
- 门禁：收帧但硬解失败、原帧断供但生成活跃、后台/关闭、提交成功但呈现失败均得到正确故障域。
- 六维覆盖：网络、恢复链、media supply、steady supply、submit/present尾延、帧供给delta。

### F04 · P0 · L3与ICE Restart依赖前端控制（源码确认）

Rust发出reconnectRequested，由TS stop→launch；[libwebrtc_backend](../../crates/xbox-native-rtc/src/libwebrtc_backend.rs) 的create_offer使用 `_ice_restart`，自动信令restart为false。

- 整改：在现有公共会话/原生服务内落实真实ICE restart与重连执行仲裁，UI消费状态。
- 门禁：隐藏WebView、断网恢复、短断链、失败终态、预算耗尽与并发重连有确定结果；唯一动作owner。

### F05 · P0 · SDK stats与延迟口径失真（源码确认）

[FFI](../../crates/xbox-native-rtc/ffi/xbx_rtc_bridge.cpp) 与 [Rust映射](../../crates/xbox-native-rtc/src/libwebrtc_backend.rs) 的audio bytes、concealed samples、total samples、playout delay固定为零，selected pair ID为占位字符串。C++已计算平均video jitter-buffer delay，协调器再次除以代理emitted count；音频监督把RTP jitter用作buffer时长。

- 整改：传递真实值与supported/available标志；累积值和差分均值分别命名；selected pair真实ID/类型与scope可追踪。
- 门禁：已知stats向量在FFI→Rust→监督→UI保持单位与语义一致；缺测保持unknown资格。

### F06 · P0 · 恢复锚点/稳定窗与反馈时序资格偏宽（源码确认，实流影响待复现）

[诊断账本](../../crates/xbox-native-rtc/src/diagnostics.rs) 在编码关键帧入口置cleanAnchorCommitted；DisplayStable以回执时间跨度推进，断供窗撤销资格需完善。[视频桥](../../src-tauri/src/mods/native_rtc/video_bridge.rs) 用当前平台时钟减组帧跨度重建首包到达，跨度上限250ms。

- 整改：锚点绑定硬解/呈现/参考链可见事实；连续新原帧稳定窗独立记账；保留真实PacketInfos与时钟换算资格。
- 门禁：IDR硬解失败、长断供后恢复、乱序/迟到回执、生成帧与真实原帧反馈分别判断；所有近似值附来源和精度。

### F07 · P1 · 音频码率设置消费者缺口（源码确认）

[Browser SessionService](../../src/player/app/session/SessionService.ts) 改写音频码率；[原生配置映射](../../src-tauri/src/mods/native_rtc/service.rs) 当前主要消费视频码率、codec、TURN和防降档。

- 整改：音频Custom/Auto策略映射至原生SDP/SDK合同，明确生效时间与回退原因。
- 门禁：相同设置的Offer向量对照及真实协商/接收音频证据。

### F08 · P1 · 分辨率/FPS与协商约束联动不足（源码确认）

[公共会话](../../src/player/app/session/SessionService.ts)分辨率请求已复用，[原生配置映射](../../src-tauri/src/mods/native_rtc/service.rs)的max-fs/max-fr接口具备，配置映射仍需消费请求档位；Browser对实际Offer与ICE restart有尺寸约束。

- 整改：以公共请求计划为真源映射720/1080/1440等支持档位与FPS、码率关系。
- 门禁：请求值、Offer/Answer、真实源尺寸分别留证；防降档反馈与网络自适应分别记账。

### F09 · P1 · TURN及ICE候选行为部分对齐（源码确认，等价性待验证）

原生Home可启动前解析TURN，SDK可选relay；[NativeRuntime](../../src/streaming/runtime/native-runtime.ts)启动仅传session/channel/viewport，公共launch spec的TURN未统一透传。[RuntimeHost](../../src/streaming/runtime/runtime-host.ts)在native时跳过Browser的direct-first retry。

- 整改：明确SDK候选选择与应用层直连耗尽追加TURN的责任；Cloud/Home会话TURN、自定义TURN、凭据续期、非法候选与IPv6偏好统一消费。
- 门禁：direct、relay、凭据过期、直连耗尽和配置不支持均有实际路径与失败原因。

### F10 · P1 · 重连后的麦克风与画质意图恢复（源码确认，行为待复现）

[NativeRuntime](../../src/streaming/runtime/native-runtime.ts) requestReconnect使用lastLaunchSpec；applyDisplayState只更新currentConfig。新会话默认关麦，当前启动路径恢复音量，麦克风意图需补齐。

- 整改：重连装配读取最新已确认意图，画质/音量/麦克风分别按revision与权限状态恢复。
- 门禁：运行中修改画质并开麦后重连，最新值与真实状态一致；取消/关麦操作可覆盖迟到恢复。

### F11 · P1 · 隐藏WebView期间的输入与菜单控制（源码确认）

[原生runtime](../../src/streaming/runtime/native-runtime.ts)的Home释放仍由TS setTimeout控制，键盘模拟手柄仍由DOM采集；原生快捷sink具备，四态菜单唤回尚待装配。

- 整改：聚焦窗口原生键盘事件、Home持按deadline和原生菜单唤回与公共输入路由连接。
- 门禁：PureDirect下短/长按、组合键唤回、键盘末值/松键、失焦/退出neutral与所有capture释放。
- 输入命令队列容量、合并和单一绝对deadline按实际压力证据复核。

### F12 · P1 · 渲染选择、能力与UI统计合同部分对齐（源码确认）

[NativeRuntime](../../src/streaming/runtime/native-runtime.ts)仍固定Metal标签、输出尺寸等于源尺寸；P95被填入mean/P99；兼容渲染选择主要屏蔽FG，SR/基础效果语义需统一，配置失败多由catch吸收。

- 整改：真实backend、源/输出尺寸、分段统计与效果状态投影；请求/实际/生效时间/回退原因明确；错误进入既有operation反馈。
- 门禁：Windows D3D11与macOS Metal分别识别，SR开关/失败/动态尺寸可见，兼容模式有固定行为合同。

### F13 · P1 · Capture与跨运行时合同继续解耦（源码确认）

[RuntimePort](../../src/streaming/runtime/runtime-contract.ts) 仍引用DOM连接态、Browser StreamStats和HTMLCanvasElement；Rust PNG直写已接通，超分对比图保留Canvas兼容路径。

- 整改：语义连接枚举、公共Stats与CapturedFrameArtifact（尺寸、scope、时刻、颜色、包含层、资源引用）在现有RuntimePort演进；定义对比导出支持范围。
- 门禁：截图保存/失败/取消/原生回读/对比导出按同一产物合同验证。

### F14 · P1 · 四态直显与系统治理待落地（规划缺口）

[平台宿主](../../src-tauri/src/shell/)的set_overlay_visible可隐藏WebView；PureDirect/HudOverlay/InteractiveModal/Background协调器、按需keepawake和系统环境监听待实现。

- 整改：沿现有单窗口宿主实现状态转换、显示配置/焦点ack、休眠/唤醒/漫游/温控与局部恢复。
- 门禁：无死锁唤回、输入释放、原生控制存活、窗口/DPI/多屏正确；direct-to-display/Independent Flip/VRR分别取得系统实际观测。

### F15 · P2 · Edition/feature与发行来源合同待统一（源码确认）

app-edition当前Browser，[Cargo](../../src-tauri/Cargo.toml)默认native-gamepad；[NativeWip policy](../../scripts/release-edition.mjs)仍列native-media。Browser源码边界检查发现ohmygamepad；本地hybrid身份覆写与更新源已具备。

- 整改：保持既有main/rust/release分支隔离，统一pure-native构建、默认依赖、manifest、产物身份、签名/更新与CI门。
- 门禁：Browser/default/NativeWip构建的能力与身份一致；原生分支来源与安装/更新证据闭合。
- 本轮结论限定当前原生开发checkout；main仓库自身的发行结论沿main验收。

### F16 · P1 · 跨域时钟与反馈scope仍需统一（源码确认）

统一MonotonicClock已新增；[native_video](../../src-tauri/src/mods/native_video/)采用平台clock，[ohmygamepad](../../crates/ohmygamepad/src/runtime.rs)采用SystemTime，RTC与视频桥仍用动态offset。

- 整改：定义wall/monotonic/media/display时钟转换及scope；采样/deadline用单调时钟，实际反馈保留合法时间轴。
- 门禁：系统时间调整、重连、RTP回绕、长停顿和旧回执各有确定换算与接纳资格。

### F17 · P2 · 状态文档与验证覆盖需要按实际能力收口（审查结论）

整合RFC的工程完成描述包含尚待补齐的执行与观察；模拟测试可验证决策/事件，真实SDK、显示与设备行为由相应证据证明。

- 整改：将复用/接通/行为等价/实机通过分列，统一旧顶层规划与三核心方案的里程碑映射。
- 门禁：每个关闭项包含实现位置、针对性验证、实际资格、风险与保留待验项。

## Plan

| 阶段 | 内容 | 前置依赖 | 完成门 |
| --- | --- | --- | --- |
| R0 审查基线冻结 | 形成本RFC、能力矩阵、源码证据与台账；记录main已同步 | 用户本轮要求 | 本轮文档最小冒烟 |
| R1 真实事实与时间轴 | F03/F05/F06/F16：真实计数、延迟、锚点、时钟与scope | R0范围确认 | 真实/缺测向量与失效场景，六维输入可对账 |
| R2 恢复执行闭环 | F01/F02/F04/F10：局部重建、真实完成、原生重连与最新意图 | R1 | 决策→执行→结果→效果trace闭环 |
| R3 Browser行为对齐 | F07/F08/F09/F12/F13：配置、协商、TURN、渲染/统计与Capture | R1；恢复场景依R2 | B矩阵消费者/行为逐项关闭 |
| R4 原生控制与四态系统 | F11/F14：键盘/Home/菜单唤回、Overlay、keepawake/环境 | R2/R3控制与合同 | 隐藏WebView期间输入/恢复/菜单存活 |
| R5 双端能力验收 | macOS arm64与Windows x64 Cloud/Home；原画、SR、FG分开取证 | R1–R4相应能力 | 功能矩阵与60s六维A/B，物理显示/AV单列 |
| R6 发行与文档收口 | F15/F17：分支、edition、feature、身份/更新/产物与Report | R5基础能力门 | NativeWip交付闭环；高级功能按各自门开放 |

每阶段按责任边界单窗口直接执行；范围稳定后进行工程确认，验证采用覆盖实际因果的最小集合。

## Validation

### 本轮文档验收

- [x] RFC状态、目标、边界、功能矩阵、架构、问题、里程碑、风险、验证齐全。
- [x] 相对文档/源码链接可解析，任务台账ID及RFC链接唯一。
- [x] main为当前原生HEAD祖先；同步已完成事项明确记录。
- [x] 本轮文档diff检查通过；既有业务源码与开发产物保留。
- [x] 测试摘要归档；一次性脚本/临时目录清理结果记账。

### 后续工程最小门

- [ ] Rust变更完成cargo fmt；前端变更完成pnpm lint:fix，类型检查按影响范围执行。
- [ ] SDK stats、原生计数、缺测、单位与时钟向量保持语义。
- [ ] 恢复成功/失败/超时/取消/迟到完成的状态闭环。
- [ ] 重连后麦克风、音量、画质与配置revision恢复。
- [ ] 双引擎纯净装配与串流中禁切，热切采样/句柄与captures清理。
- [ ] Overlay四态、Home/键盘/菜单、失焦/关闭与系统环境恢复。

### 双端实机门

- [ ] macOS arm64、Windows x64各执行xHome/xCloud基本功能：首帧、音频、手柄、文本、截图、菜单、取消/退出。
- [ ] 同机同场景Browser/Native各60s，分别输出网络健康、恢复链、media supply、steady supply、submit/present长尾、帧供给delta。
- [ ] 原画/SR/FG分开取证；生成FPS与原帧反馈分别记账，AV/输入/资源/功耗按特性评估。
- [ ] Windows SDK链接、NV12/MFT/D3D11回归与FSE；macOS Metal/输入/蓝牙路由。
- [ ] 物理呈现与AV采用系统显示关联或同源光声证据，软件回执附观测资格。
- [ ] 基础交付质量满足后沿既有手动约定执行2h/8h长测。

## Risks

- SDK占位解码与真实硬解事实混用会影响恢复故障域；R1优先修正。
- 生命周期仍由前端编排，四态隐藏WebView需要R2/R4控制存活前置条件。
- 恢复完成回执提前生成会消耗错误状态机资格；真实执行结果作为唯一完成权威。
- FG固定前瞻、原帧供给与音频播放需共同取证；原画基础质量与高级效果分别设门。
- 多时钟域、平台软件回执与实际物理呈现的边界需固定来源/scope/精度。
- 当前工作树含其他任务的开发修改；所有后续操作按文件责任边界保留已有工作。
- 发行manifest与默认特性尚待统一；本地dev可运行与可发行产物分别记账。

## Progress

- [x] R0a: Browser功能与顶层架构源码审查完成。
- [x] R0b: main最新公共修复已由既有同步任务吸收，审查更新到bd09e4dc。
- [x] R0c: 审查RFC、整改问题F01–F17、B01–B36与A01–A12形成。
- [x] R0d: 本轮文档最小验证与证据归档。
- [ ] R1–R4: 工程整改，planned。
- [ ] R5: 双端行为与六维实机验收，pending。
- [ ] R6: 原生发行与最终Report，planned。

## Execution Notes

- Date: 2026-12-12 | Status: review-ready / planned
- Update: 主窗口按用户要求形成审查RFC，记录源码确认、待复现与待实机三类证据；工程整改处于后续阶段。
- Decision: 保留三核心、公共SessionFlow、几何导航与单窗口边界；以真实事实和恢复执行闭环作为后续前置阶段。
- Baseline: bd09e4dc已吸收main b374d765；公共认证地区修复从待同步更新为已同步。
- Validation: 本轮仅执行文档/链接/基线/diff最小验证，摘要归档到配套证据目录。
- Temporary Artifacts: 一次性代码通过heredoc执行，临时脚本与构建产物为零；原有日志、共享缓存和运行中开发数据保留。
