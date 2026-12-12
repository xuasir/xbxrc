# PC 双端原生解码、调度、增强与上屏链路重设计 RFC

> 说明：复杂任务在执行中的里程碑、状态、决策变更、阻塞项统一记录在本 RFC 内；仅在任务完全完成后再单独产出 Report。本 RFC 整合 `codex/macos-hybrid-present` 性能评估、macOS 全屏直显（`direct-to-display`）评审结论以及 iOS 端视频链路重设计与固定播放延迟帧生成成果，作为 macOS 与 Windows 双端原生视频底座及高级 GPU 增强能力的统一设计依据。

## Status

- Completion: Phase 0–4 工程完成（macOS / Windows 实机真流验收待验）；Phase 5 planned
- Current State: in-progress
- Owner: 主窗口（单窗口直接执行）
- Last Updated: 2026-12-11
- Related Docs:
  - [PC 浏览器向原生移交评估](../isu/2026-12-11-pc-browser-native-media-handoff.md)
  - [Windows 混合串流原帧验证 RFC](2026-12-11-pc-hybrid-present-av-prototype.md)
  - [PC 原生串流顶层规划](2026-12-08-pc-native-streaming-top-level-plan.md)
  - [iOS Xbox 视频链路重设计 RFC](2026-12-10-ios-xbox-video-pipeline-redesign.md)
  - [iOS 帧生成固定播放延迟 RFC](2026-12-10-ios-frame-generation-fixed-playout.md)
  - [main / rust 发行隔离 RFC](2026-11-02-main-rust-release-isolation.md)

---

## Background

### 1. 已有原型与评审给出的硬事实

1. **macOS 混合原型（`codex/macos-hybrid-present` / `c15b59b3`）验证结果**：
   - `RTCRtpScriptTransform` + 48 字节 16×16 哑 IDR 回写保活（消除 WebKit 自发 PLI）+ Tauri 二进制 IPC + VideoToolbox 硬解（2560×1440 NV12 IOSurface）+ 原生 Metal 直采 NV12 完整打通；浏览器 WebRTC 拥塞控制、Opus 音频、手柄与 Xbox DataChannel 得以保留。
   - **缓冲与提交策略**：1 帧在途会掉到 28–34 FPS，**3 drawable + 2 帧在途** 才能跑满 60.00 FPS；**到帧即提交（Immediate `presentDrawable:`）** 显著优于 `CAMetalDisplayLink` 回调拉取（后者在窗口合成态下延迟飙升至 55–57 ms 并吞掉约 1/3 原帧，前者可用至呈现 P95 为 22–29 ms）；直通模式下按音频锚强行推迟会把提交至呈现 P95 从 22.4 ms 拉长到 32.1 ms。
2. **macOS 窗口合成与全屏直显评审结论**：
   - 只要顶层 `WKWebView` 可见（即使全透明无 HUD），`direct-to-display = No`，必经 WindowServer 合成（尾段 ~20–25 ms），客户端总延迟上限确定为 **~28–30 ms**。
   - **全屏 + `web.hidden = YES`** 可触发 `direct-to-display = Yes`，呈现尾段降至 **~7.7 ms**（客户端总延迟 **~10–14 ms**），无需反转主窗口或拆双窗口。
   - 但在现阶段基于 `main` 的混合架构下，隐藏 `WKWebView` 会立刻触发 `visibilityState = hidden`、`focus = false`、主线程定时器节流至 ~1 Hz 与 `rAF` 停摆，阻断浏览器侧输入与帧派发；只有等接收（原生 WebRTC）与输入（`crates/ohmygamepad`）全面原生化进入 `rust` 线后，才能在全屏纯游玩态开启 `web.hidden = YES` 并保留呼出菜单时瞬间显回同一个 Vue WebView。
3. **iOS 端视频链路重设计与帧生成提供的关键经验**：
   - [iOS 视频链路重设计](2026-12-10-ios-xbox-video-pipeline-redesign.md) 证明必须拆清「解码接入 → 源事实与历史 → 离屏增强与预算 → 短呈现」，**严禁持有 `drawable` 做光流/超分重算**。
   - [iOS 固定播放延迟](2026-12-10-ios-frame-generation-fixed-playout.md) 证明双帧插值存在因果下界 `D_B - arrival_B >= T_content/2 + C_critical + J_guard`，动态偷时间插帧在实机大量被拒；收敛为**关闭 FG 零前瞻直通、开启 FG 显式固定前瞻（1/2/3 目标周期）+ 90 kHz RTP 统一时间轴 + 4 槽有序窗口 + 双向越界重定锚（防原帧饥饿）**。
   - 纯 Metal 单 CommandBuffer / 单 Compute Encoder 轻量双向光流在 Apple M2 Pro 上 540p 实测仅 ~0.38–0.84 ms，且桌面端与掌机端（M 系列 Mac、Z2 Extreme、独显 PC）拥有远超手机端的持续 GPU 算力、异构矩阵/光流硬件单元与显存带宽。

### 2. 当前原型的结构性缺口

当前 `codex/macos-hybrid-present` 仅为 macOS 单端极简原画原型：
- 单槽 `latest-only` 无法保住插帧所需的连续帧对 `(A, B)`；
- 缺少离屏准备池与字节/GPU 预算闭环，无法安全融入去色带、USM/CAS 锐化、空间/时域超分、光流/神经帧生成与原生异步截图；
- 调度逻辑耦合在 Objective-C (`macos.m`)，既无法跨 Windows 对称复用，也未给未来 `rust` 线全原生接收与全屏直显留出无返工接口。

---

## Goal

1. **建立跨平台、零返工的原生视频统一骨架**：一份平台无关的 Rust 调度与治理核心，向上统一承接混合态（WebView Encoded Transform IPC）与终态（`rust` 线原生 WebRTC），向下对称驱动 **macOS（VideoToolbox + Metal）** 与 **Windows（Media Foundation H.264 MFT + D3D11 + DirectComposition）**，**双端零 FFmpeg 依赖**。
2. **兼顾极致低延迟与高级特性融入**：
   - 直通模式守住物理下限（3 buffer / 2 in-flight、到帧即提交、无 SR 时 0 中间纹理单 Pass 融合画质）；
   - 帧生成模式采用固定前瞻双模式调度、计算与送显解耦、原帧优先与双向重定锚，无缝兼容合成态（~24 ms 尾段）与未来全屏直显态（~7.7 ms 尾段）。
3. **预留面向客户端 GPU 的分级高级超分与帧生成扩展体系**：在同一 Render Graph、离屏准备池和成本预算闭环内，支持从解析式/系统原生（FSR1 / MetalFX / 纯 Shader 双向光流）平滑演进到 **Shader-Native 轻量神经超分、运动补偿时域超分（Video-TSR）、硬件光流引擎（DX12 Motion Estimation / NVOFA）、AI 流场 + 全分辨率 Warp 帧生成以及高刷多相位插帧（144–240 Hz）**。
4. **可观测、可对账、可止损**：所有帧从入站到物理上屏逐票据配平，统一 `FPS / Gen FPS / RTT / 帧延迟` 指标口径并满足仓库六维串流验收标准。

---

## Scope

### In Scope
- **前端混合桥接层**：将 `src/player/infra/render/mac-hybrid/` 收敛为跨平台 `src/player/infra/render/native-hybrid/`（Worker 编码帧截流 + 哑 IDR 保活 + 统一命令调用 + 原帧反馈回程 + 指标横条对齐）。
- **Rust 公共原生视频核心**：`src-tauri/src/mods/native_video/`（成熟后可抽入 `crates/`），含 `EncodedVideoIngress`、`SourceDescriptor`、`FrameHistoryWindow`、`UnifiedPresentationScheduler`、`DisplayClockBridge`、`PresentationClock`、`CostWindow`、`MemoryBudget`、`BudgetGovernor`、`RenderPlan` 与 `NativeVideoBackend / SurfaceHost / EnhancementProvider` Trait。
- **macOS 硬件后端**：模块化拆分 `decoder_vt`、`metal_engine`、`surface_host`（补齐 `metal.opaque = YES` 与 `set_overlay_visible` 钩子）及合并后的 MSL 着色器库（画质后处理 + MetalFX/FSR1 + 迁移 iOS 单 CB 双向光流 + 异步截图）。
- **Windows 硬件后端**：三项前置探针验证通过后，对称落地 `decoder_mf`（Media Foundation H.264 MFT + `IMFDXGIDeviceManager`）、`d3d11_engine`（HLSL 同公式画质 + FSR1 + 光流 Compute + 异步截图 + D3D11↔D3D12 共享纹理扩展点）与 `surface_host`（DirectComposition + 透明 WebView2 + `set_overlay_visible` 钩子）。
- **客户端 GPU 高级超分与帧生成扩展架构**：定义 `SuperResolutionProvider` 与 `FrameGenerationProvider` 分级契约、GPU 能力画像与特征共享（金字塔 / 光流 / 遮挡图 / 静态 HUD 掩码）。

### Out of Scope（本 RFC 显式隔离）
- 本轮不在 `main` 混合架构下强制隐藏顶层 WebView（直到 `rust` 线原生 WebRTC 与 `crates/ohmygamepad` 接管输入后再开启 `set_overlay_visible(false)` 解锁直显）。
- 不引入 FFmpeg 动态库依赖、Electron 或第二套平行前端 UI。
- 不改变标准 WebRTC 网络层（TWCC/NACK/PLI/GCC）与 Xbox 服务端原帧反馈 wire 协议语义（仅真实原帧产生 Xbox 反馈）。
- 不在未通过单机微基准与延迟门禁前默认开启重型神经网络模型。

---

## Architecture & Technical Design

### 1. 五阶段解耦架构

```text
[Stage 1 · EncodedVideoIngress (可替换)]
  现阶段: WebView Worker (RTCRtpScriptTransform + 48B 哑IDR保活) → Tauri Binary IPC / SharedBuffer
  终  态: rust 线原生 WebRTC 组帧输出 → 同 Rust Trait 直喂
        │
        ▼
[Stage 2 · Zero-FFmpeg Platform Decoder]
  macOS:   VideoToolbox (RequireHW + RealTime + 独立 CMBlockBuffer) → NV12 CVPixelBuffer/IOSurface
  Windows: Media Foundation H.264 MFT (DXGIDeviceManager + AVLowLatencyMode) → NV12 ID3D11Texture2D
  * 全部解码帧元数据直通 SourceDescriptor（先于入口合并，保留完整 90 kHz RTP 节奏）
        │
        ▼
[Stage 3 · Platform-Agnostic Rust Core (唯一决策者)]
  ├── FrameHistoryWindow:  直通模式 1 槽 latest-only；FG 模式 4 槽按展开 RTP 排序窗口
  ├── SourceDescriptor:    90 kHz RTP 节奏 / 源缺口 / 预留 60 载 30 contentCadence
  ├── DisplayClockBridge:  只读刷新快照 (intervalMs, nextVSync, displayClockEpoch)，零渲染派发
  ├── UnifiedPresentationScheduler: 双模式状态机 / 固定前瞻时间轴 / 票据签发 / 双向越界重定锚
  └── BudgetGovernor:      32 槽 O(1) 成本窗 + 显式字节 Lease + 3s 降档 / 5s 升档治理
        │
        ├── PrepareJob (离屏计算，绝不持有 Drawable / SwapChain)
        ▼
[Stage 4 · Offscreen Enhancement & Compute Stage]
  ├── Shared Feature Pyramid: L0–L3 亮度金字塔 (供切镜、光流、60 载 30 共用)
  ├── FrameGenerationProvider: Tier 1 升级双向光流 / Tier 2 硬件光流 / Tier 3 AI 流场+全分辨率 Warp
  ├── SuperResolutionProvider: Tier 0 FSR1 / Tier 1 MetalFX / Tier 2 Shader-CNN / Tier 3 运动补偿 TSR
  └── 有界私有纹理池 (桌面默认 256 MiB 硬预算 + RAII Lease) → PreparedSurfaceLease
        │
        ├── PresentTicket (有序目标与绝对截止)
        ▼
[Stage 5 · Short Present Stage & SurfaceHost]
  ├── 临近窗口申请 Drawable / SwapChain Backbuffer → 极轻最终绘制(放大后锐化/比例/单次抖动) → 提交
  ├── SurfaceHost: macOS CAMetalLayer(opaque=YES)+WKWebView / Win DirectComposition+WebView2
  │                统一暴露 set_overlay_visible(bool) 承接未来全屏直显
  ├── 双回执独立归还: gpuCompleted & presented → 回流 Scheduler + 仅真实原帧回传 InputCore 反馈
  └── 原生异步截图: 按需单帧零阻塞拷贝至 Staging → 后台编码写入本地相册
```

### 2. 双模式帧调度与低延迟合同

#### 2.1 模式 A：低延迟直通模式（FG 关闭，默认）
- **入口**：严格 `latest-only`，永不排队积压。
- **提交**：**到帧即提交（Immediate Present）**，`3 buffer + 2 帧在途`。
- **零开销画质路径**：色彩矩阵、方向保护去色带、USM/CAS 锐化、画幅比例（Contain/Cover/Stretch）与输出端单次固定抖动合并为 **0 中间纹理单 Pass**，直接从 NV12 写入目标表面。
- **按需超分与超时兜底**：仅 `sourceSize < targetDisplaySize` 时触发离屏 SR；超过原帧硬截止时间时当场回退单 Pass 基础缩放，确保原帧不丢节拍。
- **音频锚角色**：混合态下音频锚仅用于 A/V 偏移诊断，不人为推迟原帧；全原生阶段再接原生音频设备时钟做精确对齐。

#### 2.2 模式 B：帧生成固定前瞻模式（FG 开启）
沿用并强化 iOS [固定播放延迟 RFC](2026-12-10-ios-frame-generation-fixed-playout.md) 经过实机排障验证的模型：
- **入口**：共享容量 `4` 的按展开 90 kHz RTP 排序窗口（当前计算中的 A/B、下一张原帧、1 个突发槽）；满载时保住已交接 A/B，淘汰最旧未交接项，保留最新源帧。
- **固定前瞻档位**：以目标输出周期 `S = 1000 / targetFps` 计，三档预留 `1S / 2S / 3S`（平衡档默认 `2S`：30→60 为 `33.3 ms`，60→120 为 `16.7 ms`）。
- **统一时间轴与任意刷新率适配**：
  - 首帧在当前最早可显示时隙后移 `H = N × S` 定锚；后续原帧按展开 `90 kHz RTP` 推进逻辑时间，中点 `G(A,B)` 取 `(P_A + P_B)/2`（多相位扩展取 `P_A + t·(P_B - P_A)`），经只读 `DisplayClockBridge` 量化到递增物理刷新时隙（保留分数余量，天然适配 60 / 120 / 144 / 165 / 240 Hz 屏幕与 VRR）。
- **计算与送显解耦**：B 到达即可基于 `(A, B)` 开算 `G(A,B)`，无需等待 A 提交；送显严格遵守 `A → G → B` 顺序，单次 G 超期只跳过对应中间时隙，不拖垮 B、不重置时间轴。
- **双向越界重定锚（防原帧饥饿）**：每次接纳源帧检查 RTP 推算目标是否在 `[最早可提交与上一已提交顺序下界, 交付时刻 + 直通成本 + 固定前瞻 + 1 格抖动上界]` 内；越界立即以当前帧重定锚并保留仍可兑现的原帧。
- **呈现相位自校准（兼容合成态 24 ms 与未来直显态 7.7 ms）**：通过真实 `presentedTime - requestedAtTime` 的 8 样本中位数平滑更新 `presentationAdvanceMs`；切换全屏、菜单显隐或显示器时递增 `displayClockEpoch` 触发轻量重定标。

#### 2.3 四代际隔离合同
- `sessionEpoch`（会话重建）、`formatEpoch`（720p↔1080p↔1440p / 色域 / 范围 / 裁剪变化）、`effectEpoch`（画质/超分/FG 开关变化）、`displayClockEpoch`（刷新率/显示器/窗口合成↔直显切换）。
- 分辨率动态切换且 RTP 连续时，仅递增 `formatEpoch` 退役旧帧对与历史纹理，保留 RTP 时间轴与显示相位；首张新格式原帧立刻走基础直通。

### 3. 统一画质处理次序与双端硬件对称性

#### 3.1 统一像素处理次序（消除原帧与生成帧交替闪烁）
- **光流输入原则**：永远直接消费原始解码 NV12 亮度，避开人工锐化与去色带干扰。
- **色彩与锐化原则**：原帧与生成帧共享同一套 YUV→RGB 矩阵与仿射调色（`mat3 + vec3` CPU 预计算）；开启超分时遵循 **`预处理(Crop/色彩/去色带) → 空间/时域超分 → 放大后 USM/CAS 锐化 → 输出端单次固定像素抖动`**，避免二次量化抖动与帧间锐度闪烁。
- **管线专用化**：macOS 使用 Metal Function Constants，Windows 使用按有效配置编译的 HLSL 变体缓存（同步编译 + 有界 LRU），保证关闭某效果即 0 额外分支开销。

#### 3.2 窗口宿主与向 `rust` 线全原生的演进契约
- **统一命令与 Trait**：`native_video_{open, frame, config, overlay, capture, close, clock}`；`SurfaceHost` 统一提供 `resize / set_overlay_visible(bool) / display_clock_snapshot / next_surface / present_receipt`。
- **两阶段演进零重写**：
  - 阶段 1（混合态）：`overlay` 保持可见，WebView 承载输入与 Encoded Transform 截流；
  - 阶段 2（`rust` 线全原生）：接入原生 WebRTC 与 `crates/ohmygamepad`，全屏纯游玩调用 `set_overlay_visible(false)` 解锁 macOS 7.7 ms 直显与 Windows MPO/独立翻转，呼出菜单瞬间设 `true` 并归还 `firstResponder` 给同一个 Vue WebView。

---

## Advanced Client GPU Architecture：充分调用客户端 GPU 的高级超分与帧生成规划

远程游戏串流与本地游戏渲染存在根本区别：**客户端没有游戏引擎提供的深度图（Depth）、逐像素运动矢量（G-Buffer MV）和亚像素抖动（Camera Jitter），仅有经过 H.264/HEVC 有损压缩、且 HUD/UI 已烘焙进像素的 8-bit NV12 视频流**。直接套用游戏级 DLSS/FSR2/MetalFX Temporal 接口不可行，但桌面/掌机 GPU（Apple Silicon M 系列、AMD RDNA 3/3.5 如 Z2 Extreme、NVIDIA RTX、Intel Arc）相比手机拥有 10–100 倍持续算力、高带宽统一内存/显存、FP16/Tensor/WMMA/ANE 矩阵单元以及独立硬件光流/媒体引擎。

为此，本 RFC 在 Stage 4 确立 **可插拔分级 Provider + 跨模块特征共享 + 硬件异步并发** 架构：

### 1. 高级超分分级路线（`SuperResolutionProvider`）

| 档位 | 技术实现 | 目标解决的核心问题 | 适用 GPU 与典型预算 |
| --- | --- | --- | --- |
| **Tier 0 · 解析式兜底** | FSR1 EASU（Metal / D3D11 Compute）+ 放大后 USM/CAS | 零额外权重、全平台兜底 | 全部集显/核显；~0.3–0.6 ms |
| **Tier 1 · 系统原生空间超分** | macOS **`MTLFXSpatialScaler`**；Windows 可选驱动 VSR（过延迟门禁） | 较 FSR1 更干净的边缘重建与极低能耗 | Apple Silicon 首选；~0.4–0.9 ms |
| **Tier 2 · Shader-Native 压缩感知轻量 CNN** | 4–8 层 FP16 轻量化去压缩+超分网络（Compact-FSRCNNX / ArtCNN 思路），直接用 **MSL `simdgroup_matrix` / HLSL `WaveMMA` + Shared Memory 算子融合**写入同队列 Compute Shader | **串流痛点直击**：传统空间超分会把 H.264 宏块、暗部色带与振铃一起放大；压缩感知 CNN 同步去块/去振铃并恢复锐利边缘，且零外部推理框架往返开销 | M 系列 Mac、Z2 Extreme、中端以上独显；目标 **1.5–3.0 ms**（1080p→1440p/4K） |
| **Tier 3 · 运动补偿伪时域超分（Video-TSR）** | **复用帧生成已算出的双向光流 `Flow(t→t-1)` + 遮挡图 + 静态 HUD 掩码**，将上一帧高分辨率历史 `HR(t-1)` 反向 Warp 并经邻域颜色钳制（Variance Clipping）与当前 `LR(t)` 融合 | **串流高阶红利**：从 720p/1080p 低码率云游戏流中跨帧还原亚像素细节（文字/草地/远景线框）并抑制边缘闪烁，复用已有光流几乎不增额外光流开销 | 开启光流分析或中高算力客户端 GPU；额外融合仅 **~0.5–1.0 ms** |

### 2. 高级帧生成分级路线（`FrameGenerationProvider`）

所有档位严格受 Rust 调度器固定前瞻与原帧保护约束，绝不允许为了追求单帧画质破坏时序：

| 档位 | 技术实现 | 相对 iOS 基线的画质与体验飞跃 | 适用 GPU 与典型预算 |
| --- | --- | --- | --- |
| **Tier 1 · 桌面增强型纯 Shader 双向光流** | 在 iOS 单 CB 4 级亮度金字塔上升级：① **Census/梯度特征匹配**（抗光照变化与 H.264 抖动）；② **Edge-Aware 双边流场精化**（消物体边缘果冻效应）；③ **多帧时序静态 HUD 概率图**（跨 3–5 帧锁定血条/准星/小地图/字幕）；④ **前向置信度 Splat / 改进遮挡推理**（压制快速前景双影） | 跨平台像素一致、零模型分发体积，显著压低复杂动作与 HUD 伪影 | 全部桌面/掌机 GPU（720p/1080p 工作尺寸）；~1.0–2.5 ms |
| **Tier 2 · 硬件光流引擎 + Shader 精化合成** | Windows 调用 **DX12 Video Motion Estimation (`ID3D12VideoMotionEstimator`) / NVIDIA NVOFA** 独立硬件块产出稠密流场；macOS 经单帧延迟探针评估 `VTOpticalFlow`；Shader 专注流场双边精化、遮挡孔洞修复与 HUD 保护合成 | 几乎不占 3D/Compute 算力，把 Shader 预算全部留给高阶超分与 120–240 Hz 高刷合成 | 支持硬件光流的 Windows 独显/核显与 Apple Silicon |
| **Tier 3 · AI 流场预测 + 全分辨率原生 Warp** | 极轻量神经网络（RIFE-v4-lite / IFRNet-Small FP16 裁剪版）只在 **540p/720p** 上预测 **双向稠密流场 + 遮挡掩码 + 细微残差图**；随后由纯 Shader 直接在 **1080p/1440p 原始 NV12** 上采样 Warp + 叠加残差 + HUD 掩码。macOS 走 **Metal 4 `MTLTensor` / CoreML ANE 异构分流**；Windows 走 **D3D12 DirectML / Cooperative Vectors** | 规避 iOS 历史上 RIFE 全分辨率推理超预算（49 ms）与糊画问题：既拥有 AI 对非刚体/旋转/粒子/遮挡的理解力，又 100% 保留原始高分辨率锐度 | M Pro/Max、Z2 Extreme（540p 流场）、RTX / RX 独显；目标 **2.0–4.5 ms** |
| **Tier 4 · 高刷多相位插帧（3× / 4×，144–240 Hz）** | 同一对 `(A, B)` 仅算一次高质量双向流场，按分数时隙表连续 Warp 多个相位（如 `t = 0.25 / 0.5 / 0.75`，每次额外 Warp 仅 ~0.3–0.5 ms） | **不增加额外因果前瞻延迟**（B 到达即解锁全部中间相位），将 30 FPS 云/主机游戏推至 90/120 FPS、60 FPS 推至 120/180/240 FPS | 144–240 Hz 高刷屏 + 具备充足呈现/显存带宽的桌面 GPU |

### 3. 把客户端 GPU 吃透的五项系统级工程底座

1. **三引擎硬件并发（Async Compute Overlap）**：媒体解码引擎解码帧 `N+1`、Compute/AI 引擎为 `(N-1, N)` 算光流与超分、图形队列呈现帧 `N-1`，三者仅通过轻量 GPU Fence（`MTLEvent` / `ID3D12Fence`）串联，零 CPU 同步等待。
2. **跨能力特征共享（算一次、用三处）**：
   - `NV12 Y → L0–L3 金字塔` 同时喂给 **L3 切镜检测 + 60 载 30 内容重复检测 + 双向光流**；
   - `双向光流 + 遮挡图 + 静态 HUD 掩码` 同时喂给 **单/多相位帧生成 + Tier 3 时域超分（Video-TSR）**。
3. **Windows D3D11 ↔ D3D12 零拷贝共享纹理桥**：Phase 2 先以纯 D3D11 交付低复杂度高稳定直通/基础画质；Phase 3/4 接入 DirectML、DX12 Video Motion Estimation 与高级 Compute 时，通过 `NT Shared Handle` + `ID3D12Fence` 将 MF MFT 解码出的 `ID3D11Texture2D` 零拷贝引入 D3D12 Compute/AI 队列，算完直接回到 DirectComposition SwapChain，避免推倒重来或 CPU 回读。
4. **启动能力画像与热/功耗闭环治理**：检测 GPU 型号、统一内存/显存、FP16/Tensor/ANE/MetalFX/DX12-ME 支持度，并结合 5–10 帧离屏微基准自动定标推荐档位；运行期结合 `CostWindow` P95、macOS `thermalState` 与 Windows 电源/电池状态自动在 `Tier 3 → Tier 2 → Tier 1 → Source-Only` 平滑降级。
5. **显式显存预算与零泄露回收**：所有私有纹理池、AI 推理张量工作区与历史高分帧统一归属显式字节预算（按设备显存分层：集显/统一内存 256–512 MiB，独显最高 1 GiB），格式切换或内存紧张时由 RAII Lease 确定性回收。

---

## Plan

按“先立骨架保基线 → 双端对称补齐 → 逐级解锁高级 GPU 能力 → 接轨全原生直显”分 6 个阶段推进：

1. **Phase 0 · 跨平台核心骨架与 macOS 标杆重构**
   - 在 `src-tauri/src/mods/native_video/` 落地 `core/`（直通模式调度、代际合同、双回执配平、32 槽成本窗）与 `backend.rs` Trait；前端收敛为 `src/player/infra/render/native-hybrid/`。
   - macOS 拆分 `decoder_vt` / `metal_engine` / `surface_host`，补齐 `metal.opaque = YES` 与 `set_overlay_visible(bool)` 预留钩子；验证全屏/缩放/跨屏 DPI/退出清理零残留。
2. **Phase 1 · macOS 单 Pass 画质增强完全体与异步截图**
   - 接通 `updateRendererConfig` → Function Constants 专用化 NV12 Shader（Contain/Cover/Stretch、仿射调色、方向保护去色带、USM/CAS 锐化、单次固定抖动，0 中间纹理）+ 原生异步截图写入本地相册。
3. **Phase 2 · Windows 三项前置探针与对称底座落地**
   - **前置门禁探针**：① WebView2 截流 + 48B 哑 IDR 回写 `pliDelta === 0`；② MF H.264 MFT 开启 `AVLowLatencyMode` 实现 1440p60 1 进 1 出与动态分辨率无缝重建；③ DirectComposition + 透明 WebView2 在缩放/全屏/高 DPI（125%/150%）下无黑边撕裂且不挡事件。
   - 探针通过后复用同一套 Rust `core/` 落地 `windows/` 后端（同公式 HLSL 单 Pass 画质 + 异步截图 + `set_overlay_visible` 钩子）。
4. **Phase 3 · 离屏准备池与空间超分（Tier 0–1，双端）**
   - 落地有界私有纹理池与字节 Lease；macOS 接入 `MTLFXSpatialScaler`（FSR1 回退），Windows 接入 FSR1 EASU；实现 `预处理→SR→放大后锐化→单次抖动` 与超时回退直通。
5. **Phase 4 · 帧生成固定前瞻与桌面增强光流（Tier 1，双端）**
   - 激活 Rust `UnifiedPresentationScheduler` 固定前瞻模式（4 槽 RTP 窗口 + 90 kHz 时间轴 + 双向越界重定锚 + 只读显示时钟快照 + 相位自校准 + 3s/5s 降级治理）；macOS 迁移并升级 iOS 单 CB 双向光流，Windows 实现等效 HLSL Compute 光流；串流横条接入 `Gen FPS`、`RTT` 与 `帧延迟`。
6. **Phase 5 · 接轨 `rust` 线全原生直显 + 高级 GPU 阶梯（Tier 2–4 & 60 载 30）**
   - 5A（直显与内容重建）：对接 `rust` 线原生 WebRTC + `ohmygamepad`，全屏启用 `set_overlay_visible(false)` 解锁 macOS 7.7 ms 直显与 Windows MPO 独立翻转；同步推进 Xbox 主机 60 载 30 内容节奏检测与 30→60 重建（Shadow → 实验开关）。
   - 5B（客户端 GPU 深度挖掘）：依次攻关并按同机画质/延迟门禁准入——Windows D3D11↔D3D12 共享纹理桥 → Tier 2 压缩感知 Shader-CNN 超分与硬件光流（DX12 ME / NVOFA） → Tier 3 运动补偿时域超分（Video-TSR）与 AI 流场 + 全分辨率 Warp 帧生成（Metal 4 `MTLTensor`/ANE & DirectML）→ Tier 4 144–240 Hz 多相位插帧。

---

## Validation

每阶段必须提供完整六维证据（网络健康、恢复链健康、media supply、steady supply、submit→present P50/P95/P99 长尾、帧供给逐帧 delta 配平）：

- [ ] **Phase 0 门禁**：1440p60 本地回环与 xHome 真流 ≥ 60s，稳态自发 PLI = 0、呈现 ~60 FPS、候选替换率 < 2%，客户端帧龄不劣化于 `c15b59b3` 基线；Rust 核心调度/代际/乱序回执单测全绿。
- [ ] **Phase 1 门禁**：色彩/去色带/USM/CAS/抖动像素对照与 PC WebGL / iOS Metal 等价；无 SR 保持 0 中间纹理单 Pass，1440p60 GPU 增量 ≤ 1 ms；连续截图零掉帧、零内存增长。
- [ ] **Phase 2 门禁**：Windows 3 项前置探针全部留证通过；Windows 1440p60 xHome 60s 零 CPU 回读、无撕裂黑边、高 DPI 与全屏切换正常，双端指标对齐。
- [ ] **Phase 3 门禁**：720p/1080p→1440p/4K 超分耗时与显存峰值受控在预算内；720p↔1080p↔1440p 动态切换无黑屏、无纹理泄露；模拟 SR 超期能单帧无感回退直通。
- [ ] **Phase 4 门禁**：30→60 与 60→120 离线调度用例全绿（覆盖 RTP 回绕、450 ms 交付抖动/停顿双向重定锚、切镜、强制降级与退出交还）；实机稳定供帧下原帧呈现率 ≥ 源帧率 98%、无原帧饥饿、关闭 FG 1–2 帧平滑恢复直通。
- [ ] **Phase 5 门禁**：全屏纯游玩 `direct-to-display = Yes`（macOS 呈现尾段 ~7.7 ms，总延迟 ~10–14 ms），呼出/关闭菜单不丢输入与焦点；每个高级 GPU Tier（Tier 2–4）须以同源同机客观画质（PSNR/SSIM/VMAF 或盲测伪影检查）+ GPU 耗时 + 持续功耗对照达门后方可默认开放。

---

## Risks

1. **Windows MF H.264 MFT 驱动级隐式缓冲风险**：不同显卡驱动（AMD/NVIDIA/Intel）在 `AVLowLatencyMode` 下可能仍存在 1–2 帧内部重排缓存；通过 Phase 2 前置探针第一时间实测验证，不达标则评估 DXVA2/D3D11 Video Decoder 直接解码作为替代方案。
2. **macOS `presentDrawable:atTime:` 在合成态与直显态的相位跳变**：WindowServer 合成（~24 ms）与全屏直显（~7.7 ms）提前量相差约 16 ms；通过 `displayClockEpoch` 切换 + `PresentationClock` 快速重定标吸收，并用 trace 验证切菜单瞬间的过渡抖动。
3. **高级神经网络/时域超分带来的伪影与功耗退化**：视频流无 G-Buffer，AI 超分/插帧容易在快速镜头、细密文字和半透明 UI 处引入鬼影或触发掌机热降频；强制执行“AI 仅预测低分辨率流场/掩码 + 原分辨率 Warp + 多帧静态 HUD 保护 + 热/成本自动退级”，宁可跳过单帧也不糊画或饿死原帧。
4. **D3D11 ↔ D3D12 跨 API 同步开销**：Windows 端若同步粒度不当可能引入隐式管线冲刷；Phase 5B 接入前需以 GPUView / PresentMon 单独量测跨句柄同步净开销，确保总收益显著为正。
## Progress

- [x] Phase 0: 跨平台核心骨架与 macOS 标杆重构（落地于 `codex/macos-hybrid-present`）
- [x] Phase 1: macOS 单 Pass 画质增强完全体与异步截图（落地于 `codex/macos-hybrid-present`；12 变体真机 Metal GPU 冒烟通过）
- [x] Phase 2: Windows 三项前置探针脚手架与零 FFmpeg 对称底座落地（`x86_64-pc-windows-msvc` 类型检查 0 错 0 告警；Windows 实机探针与 60s 真流待验）
- [x] Phase 3: 离屏准备池与空间超分（Tier 0–1；落地于 `codex/macos-hybrid-present`，含 PSO 无锁/异步预热修复与 Apple M2 Pro MetalFX/FSR1 真机 GPU 冒烟通过）
- [x] Phase 4: 帧生成固定前瞻与桌面增强光流（Tier 1；落地于 `codex/macos-hybrid-present`，含 Rust 固定前瞻/治理核心、macOS Metal 8 Kernel + RGBA16F 对称管线、Windows D3D11 HLSL 对称移植与前端分离统计/串流横条）
- [ ] Phase 5: 接轨 `rust` 线全原生直显、60 载 30 与高级 GPU 阶梯（Tier 2–4）

---

## Execution Notes

- Date: 2026-12-11 | Status: in-progress
- Update: 按用户确认在 `codex/macos-hybrid-present` 完成 Phase 0–2 工程落地：抽离平台无关 Rust `native_video/core/`（执行计划、90 kHz 源节奏、只读刷新时钟、呈现提前量校准、32 槽 O(1) 成本窗、RAII 显存租约、1/4 槽双模式入口、统一调度器）、重构 macOS 后端（`decoder_vt` / `surface_host` 含 `opaque = YES` 与 `set_overlay_visible` / `metal_engine` 单 Pass Function Constants 画质与离屏异步截图）、收敛前端 `native-hybrid/` 并接通实时画质与截图到相册、对称落地 Windows 零 FFmpeg 后端（MF H.264 MFT + D3D11 + DirectComposition + 等效 HLSL）与三项前置探针脚手架。
- Verification: Rust 223/223 通过（含 `native_video::core` 7 项）、默认非 hybrid 构建通过、Apple Silicon 真机 Metal 12 变体 PSO 编译与 NV12 截图冒烟通过、`present-smoke --receipt-order` 通过、`x86_64-pc-windows-msvc` 隔离类型检查 0 错 0 告警、前端 8 文件定向 Vitest + `eslint --fix` + `vue-tsc --noEmit` 全绿。
- Risk/Blocker: macOS 1440p60 xHome 60 秒真流、窗口缩放/跨 DPI 与截图相册体验，以及 Windows 主机实机 MSVC 编译与 Probe 1–3 待实机验收。
- Date: 2026-12-11 | Status: in-progress
- Update: 在 `codex/macos-hybrid-present` 修复切画质冷编译 PSO 持锁导致的 `compressedQueueFull`（`MacOsBackend` 拆分为 `RwLock + decode_lock`，`metal_engine.m` 改为锁外编译 + `psoWarmQueue` 后台预热 + `lastLivePipeline` 无停顿过渡），并衔接完成 Phase 3 双端空间超分：macOS 落地 `XbxSrPool`（256 MiB 显存硬预算、动态分辨率/关闭即回收）与双 CB 离屏 `MTLFXSpatialScaler`（自动回退 `xbx_fsr1_easu`）及放大后 USM/CAS 锐化/单次抖动、CPU/GPU 超期回退直通；Windows 对称落地 `D3d11Engine` 离屏 `RGBA16F` 池与 HLSL `xbx_fsr1_easu` CS 5.0；前端 `native-hybrid` 接通超分 `auto` 下发与实际后端/显存占用回传。
- Verification: Rust 225/225（`native_video::core` 9/9）与默认非 hybrid `cargo check` 全绿；`x86_64-pc-windows-msvc` 隔离类型检查 0 错 0 告警；Apple M2 Pro 真机 GPU 冒烟通过（720p→1440p MetalFX 2.521 ms / FSR1 2.528 ms，1080p→4K MetalFX 5.572 ms / FSR1 5.102 ms）；`engine_harness` 并发切 8 个冷画质变体时 `offer:` 最大耗时 0.016 ms 且预算收紧/释放零残留；前端 5 文件 46/46 Vitest + `eslint --fix` + `vue-tsc --noEmit` 全绿。
- Risk/Blocker: macOS 720p/1080p→1440p/4K xHome 实机真流切画质/动态切分辨率验收，以及 Windows 实机 MSVC 编译与 Probe 1–3 / FSR1 真流待验。
- Date: 2026-12-12 | Status: in-progress
- Update: 在 `codex/macos-hybrid-present` 完成 Phase 4 工程落地：Rust `core/frame_generation.rs` 与 `core/scheduler.rs` 实现 30→60 / 60→120 固定前瞻时间轴（90 kHz RTP 展开、1/2/3 周期档位、双向越界重定锚）、4 槽 RTP 有序窗口切换、3s 降档 / 5s 升档 `BudgetGovernor` 与原帧/生成帧回执分离（FFI ABI 锁定 `PresentReceipt = 128 B`、`ShaderRenderParams = 120 B`）；macOS 后端落地 `XbxFgPool`（与 `XbxSrPool` 共享 256 MiB 预算）、单 CB 8 Kernel Tier 1 双向光流与 `RGBA16F` 对称画质/MetalFX/FSR1 呈现；Windows 后端在 `windows/shaders/streaming.hlsl`、`d3d11_engine.rs`、`windows/mod.rs` 对称移植 8 个 CS 5.0 光流 Kernel、2 个 RGBA16F Pixel Shader、双缓冲非阻塞 GPU Timestamp/切镜统计回读与固定前瞻调度；前端 `native-hybrid`、`PlaybackService`、`StatsService` 与 `StreamExperiencePanel` 完成配置透传、生成帧严格隔离于 Xbox 反馈与原帧 FPS，并在横条按需展示 `Gen FPS`、`RTT` 与 `帧延迟`。
- Verification: Rust 全量 `cargo test --features native-hybrid` 228/228 通过（含 `native_video::core` 12/12）、默认非 hybrid `cargo check` 通过；Apple M2 Pro 运行时 Metal 编译冒烟 9 Compute PSO + 5 Render PSO 全部通过；Windows D3D11 API 逐项核对 `windows-0.61.3` 源码签名；前端 `vue-tsc --noEmit` 0 错、`eslint` 0 错 0 告警、Vitest 95 文件 930/930 通过。
- Risk/Blocker: macOS 30→60 / 60→120 实机真流（含动态切镜、开/关 FG 平滑恢复直通、联动 MetalFX/FSR1）与 Windows 主机实机 MSVC 编译及 D3D11 光流真流待实机验收。
- Date: 2026-12-12 | Status: in-progress
- Update: 补齐 Phase 4 用户可见配置全链路与全路径串流横条指标：Rust 配置中心（`defaults.rs` / `config_policy.rs` / `grouping.rs`）新增持久化键 `frame_generation_enabled`、`frame_generation_preset`（`lowLatency` / `balanced` / `smooth`）与 `frame_generation_resolution`（`auto` / `540p` / `720p` / `1080p`）；前端 `render-controls.ts`、`domain-definition.ts`、`setting-page-schema.ts`、`SettingDisplayOptionsSheet.vue` 与中英文文案在「设置 → 串流体验 → 渲染与画面」及「串流内画质菜单」统一暴露帧生成开关、前瞻档位与光流工作分辨率并支持热切换/恢复默认；双引擎运行时（`runtime-host.ts` / `browser-runtime.ts` / `native-runtime.ts`）均接通配置下发，并在 `native-runtime.ts` 与 `StatsService.ts` / `stream-panel-view-models.ts` 补齐原帧/生成帧分离统计与全路径 `Gen FPS` / `帧延迟` 横条显示。
- Verification: Rust `cargo test --features native-hybrid` 233/233 通过、默认非 hybrid `cargo check` 通过；前端 `vue-tsc --noEmit` 0 错、`eslint` 0 错 0 告警、全量 Vitest 156 文件 1334/1334 通过。
- Risk/Blocker: 同上，实机真流（macOS / Windows）待用户实测验收。
