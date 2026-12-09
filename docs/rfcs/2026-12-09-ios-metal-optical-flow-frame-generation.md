# iOS 纯 Metal 轻量光流插帧与高分辨率解耦架构 RFC

> 说明：复杂任务在执行中的里程碑、状态、决策变更、阻塞项统一记录在本 RFC 内；仅在任务完全完成后再单独产出 Report。

## Status

- Completion: 工程已完成（真机待验）
- Current State: completed
- Owner: main-window / iOS Streaming
- Last Updated: 2026-12-09

## Background

- 前期 iOS 帧生成先后验证了 RIFE Metal（`.balanced`）与 Metal 4 原生 `MTL4FXFrameInterpolator` 两条路线，真机实测均暴露出根本性算力与带宽瓶颈：
  - RIFE Metal（iPad8,6，720p30→60）：单帧处理 P95/P99 达 **49.26 / 64.03 ms**，581 次尝试呈现 0。
  - `MTL4FXFrameInterpolator`（iPhone18,2，720p30→60）：即使配合自研光流与平面深度，原生黑盒单帧 P95/P99 仍达 **11.37 / 13.72 ms**（M2 Pro 桌面 GPU 单次亦需 **6.80 ms**），叠加自研暴力块匹配光流（3.27 ms）、NV12→BGRA→Luma 往返、强制全帧 1080p MetalFX 空间超分以及严苛的 cadence/单槽串行调度，稳定段总帧率仅约 **37.59 FPS**，距离 1080p 插帧与 60→120 FPS 差距巨大。
- 用户明确要求：
  1. 全面转向**高分辨率原帧直通 + 可调低分辨率中间帧**的纯 Metal 轻量光流插帧架构，**不需要向下兼容**旧后端（RIFE Metal / Metal 4 FrameInterpolator）与旧偏好字段。
  2. 保证**超分（MetalFX Spatial Scaler）、帧生成、锐化、去色带（含固定抖动）与色彩调节**能够同步稳定运行。
  3. 支持 **720p / 1080p / 1440p** 全档位高分辨率源帧输入，覆盖 **30→60 FPS** 与 **60→120 FPS**（ProMotion 120Hz 屏幕）。

## Goal

1. **替换重型插帧核心**：彻底移除 `RifeMetal` SPM 依赖/11 MB 权重与 `MTL4FXFrameInterpolator` 路径，落地单一的**纯 Metal 轻量光流 + 双向 NV12 直接 Warp/遮挡融合**插帧引擎，将 720p 中间帧纯 GPU 处理耗时压至 **2–3 ms** 量级（540p 目标 **1.5–2 ms**），消除 `history prime` 翻倍惩罚与 Metal 4 专属硬件限制。
2. **解耦原帧与中间帧分辨率**：取消 `1280×720` 输入与 `30 FPS` 硬锁。原帧以 720p / 1080p / 1440p 原始分辨率进入呈现管线；中间帧按用户可调档位（`540p` / `720p（推荐）` / `1080p`，受源分辨率封顶不反向放大）独立生成，高分原帧与较低分中间帧自然共存。
3. **画质增强全量同步兼容**：取消“开插帧强制锁死 1080p 超分”的耦合。超分、帧生成、锐化、去色带、色彩调节五个能力全部独立开关并可同步开启，且原帧与中间帧采用一致的色彩/锐化/去色带语义与独立双槽超分器缓存（避免因尺寸交替每帧重建 `MTLFXSpatialScaler`）。
4. **打通高刷调度与低开销流水线**：支持 30→60 与 60→120 自动识别与有界时间轴呈现，放宽网络微抖动 cadence 容忍，解除呈现侧单在途阻塞与 `framebufferOnly = false` 带宽损耗。

## Scope

- In scope:
  - **依赖与旧实现清理（不向下兼容）**：
    - 移除 `RifeMetal` SwiftPM 依赖、`iosapp/XBXRC/Resources/ThirdParty/RifeMetal/`、`StreamingRifeFrameProcessor.swift`、`StreamingMetal4FrameProcessor.swift`、`StreamingFrameMotionEstimator.swift`（由新轻量引擎替代）。
    - 移除设置中的 `MobileFrameInterpolationBackend`（MetalFX / RIFE 切换项），新增独立的中间帧分辨率设置（`540p` / `720p` / `1080p`）。
  - **纯 Metal 轻量光流插帧引擎（`StreamingOpticalFlowFrameProcessor.swift` + `Streaming.metal`）**：
    - 零拷贝直接消费硬件解码 NV12 `CVPixelBuffer`（Plane 0 Y 直接构建亮度金字塔，彻底跳过全尺寸 NV12→BGRA→Luma 往返；兼容 BGRA 输入）。
    - Ping-Pong 复用上一帧亮度金字塔（每帧仅构建 1 份当前帧 3–4 级金字塔）。
    - `threadgroup` 共享内存优化的粗层双向匹配 + 细层亚像素迭代精化（Lucas-Kanade / 局部 3×3）+ 3×3 中值/空间平滑，合并到极少 Compute Encoder / 单 CommandBuffer 执行。
    - 双向前后向一致性遮挡检测 + 粗层残差场景切换保护（Scene Cut Fallback）+ 单 Pass 直接从原帧 NV12（Y+UV）双线性采样并做双向 Warp/Blend 与 YUV→RGB 转换，写入有界私密纹理池（2–3 张 `bgra8Unorm` lease）。
  - **高分辨率与 30→60 / 60→120 调度（`StreamingFrameInterpolator.swift` + `StreamingRenderWorker.swift`）**：
    - 支持 720p / 1080p / 1440p（任意合法偶数视频尺寸）输入，不再拒绝高分辨率源。
    - 滑动窗口自适应帧率识别：自动区分 ~30 FPS（30→60，需屏幕 ≥60Hz）与 ~60 FPS（60→120，需屏幕 ≥120Hz），允许单帧偶发网络微抖动而不重置整个 cadence。
    - 解耦呈现侧单帧锁死与 `nextDrawable()` 同步卡死风险，保持 `CAMetalLayer.framebufferOnly = true`。
  - **画质增强同步运行合同（`StreamingRenderWorker.swift` + `Streaming.metal` + `MobileSettingsControls.swift`）**：
    - 独立管理超分、帧生成、锐化、去色带、色彩调节，全部可同时开启。
    - `StreamingRenderWorker` 维护双槽 `MTLFXSpatialScaler` 缓存（按 `(inputSize, outputSize)` 键缓存，最多 2 槽，分别服务原帧与不同分辨率的中间帧），确保原帧 1080p/1440p 与中间帧 720p 交替渲染时零动态重建。
    - 统一色彩/锐化/去色带管线：
      - 无超分时：原帧（NV12）和中间帧（BGRA）各自单 Pass 完成色彩调节 + 锐化 + 去色带平滑 + 固定输出抖动直接画入 Drawable。
      - 开启超分时：去色带平滑与色彩/锐化在 `effectsPass`（使用 `rgba16Float` 或高精度有界中间纹理消除 8-bit 量化带，关闭 `ditherOutput`）后送入 `MTLFXSpatialScaler`，`finalPass` 负责最终绘制与 `ditherOutput`；原帧仅在需要放大（`scale > 1.01`）时激活超分（例如 1440p 在小屏上自然跳过无意义超分）；中间帧按输出预算与上限有界超分（在 60→120 紧预算下若启用超分，提供明确的过载降级保护：超分超时优先降级中间帧超分而非丢掉插帧，并在诊断可见）。
  - **设置、本地化与诊断（`MobileSettingsModels.swift`、`MobileSettingsControls.swift`、`StreamingDiagnosticsModel.swift`、`StreamingFrameInterpolationTrace.swift`、`Localizable.xcstrings`）**：
    - 更新设置文案与中英文词条（去掉“请手动选择 720p / 30 FPS / Metal 4 / RIFE”限制说明）。
    - 诊断与 Trace 拆分记录：源尺寸、中间帧工作尺寸、目标帧率模式（30→60 / 60→120）、金字塔 GPU、光流 GPU、Warp GPU、场景切换跳过次数、超分是否作用于原帧/中间帧、原帧/中间帧实际呈现间隔。
- Out of scope:
  - 不改动 WebRTC 传输/信令/解码、音频输出、触控/手柄输入和 Rust 侧协议。
  - 不修改 PC 端渲染管线。
  - 不引入新的第三方 ML/CV 框架或外部模型权重。

## Architecture & Coexistence Contract

### 1. 高分辨率原帧与低分辨率中间帧共存矩阵

| 源分辨率 | 原帧路径（保锐度与低延迟） | 中间帧工作分辨率（用户可选，自动 ≤ 源） | 30→60 FPS | 60→120 FPS（120Hz 屏） |
| --- | --- | --- | --- | --- |
| 720p | 720p NV12 直通（开超分则按屏显放大） | 540p / 720p（选 1080p 时自动夹紧 720p） | 支持 | 支持 |
| 1080p | 1080p NV12 直通（开超分则按屏显放大） | 540p / 720p（默认） / 1080p | 支持 | 支持（推荐 540p/720p） |
| 1440p | 1440p NV12 直通（多数手机屏已 ≥1×，免超分） | 540p / 720p（默认） / 1080p | 支持 | 支持（推荐 540p/720p） |

### 2. 超分 + 帧生成 + 锐化 + 去色带同步运行编排

1. **插帧内部完全保持“原始画质空间”**：光流估计直接吃解码器 NV12 Y 平面，Warp 直接采样原帧 NV12 并做标准 BT.601/709/2020 YUV→RGB，**绝不在插帧器内部提前做锐化/去色带/调色**。
2. **最终渲染阶段统一施加画质增强**：
   - 原帧与中间帧进入同一套 `encodeFrame`：
     - **色彩调节 / 锐化 / 去色带**：对原帧和中间帧施加完全一致的参数，消除交替帧之间的亮度、色带和锐度跳变。
     - **超分（MetalFX Spatial Scaler）**：仅在用户显式打开“超分辨率”开关时生效，不再与帧生成强绑定。采用双槽 `MTLFXSpatialScaler` 缓存，原帧与低分辨率中间帧各自命中独立超分槽位；当源/中间帧分辨率低于目标绘制区域时同步放大，高于目标绘制区域时自动跳过超分直接采样。
     - **120Hz 联合预算守卫**：当 60→120 模式下同时打开超分 + 锐化 + 去色带 + 帧生成时，若连续窗口出现因超分叠加导致的 `deadline` 或 GPU 超预算，可自动仅对原帧保留超分、中间帧直通硬件线性缩放 + 锐化/去色带（保持总帧率 120 FPS 不塌陷，并在诊断中标明状态）。

### 3. 纯 Metal 光流插帧 GPU 预算目标（iPhone A17/A18/A19 级参考）

| 阶段 | 540p 工作分辨率目标 | 720p 工作分辨率目标 | 1080p 工作分辨率目标 |
| --- | --- | --- | --- |
| Y 金字塔构建（复用前帧，单帧 3–4 级） | ≤ 0.20 ms | ≤ 0.30 ms | ≤ 0.55 ms |
| 双向粗到细光流 + 中值平滑 | ≤ 0.60 ms | ≤ 1.00 ms | ≤ 1.80 ms |
| 场景切换检测 + NV12 双向 Warp/Blend | ≤ 0.50 ms | ≤ 0.85 ms | ≤ 1.50 ms |
| **插帧总 GPU 预算** | **≤ 1.3–1.8 ms** | **≤ 2.2–2.8 ms** | **≤ 3.8–4.5 ms** |

> 注：以上为工程预算目标，最终吞吐与温升以真机实测 trace 为准。

## Plan

1. **M1：清理旧后端与依赖（不向下兼容）**
   - 从 Xcode 工程、SwiftPM 配置、资源目录与源码中彻底移除 `RifeMetal`、`StreamingRifeFrameProcessor`、`StreamingMetal4FrameProcessor` 及旧算法切换偏好。
   - 更新 `MobilePicturePreferences`：去掉 `frameInterpolationBackend`，新增 `frameInterpolationResolution`（`p540` / `p720` / `p1080`，默认 `p720`），解除设置页超分与帧生成的互斥锁定。
2. **M2：实现纯 Metal 轻量光流插帧内核与处理器**
   - 在 `Streaming.metal` 实现：
     - `streamingPyramidFromNV12` / `streamingPyramidFromBGRA` / `streamingPyramidDownsample`（硬件线性降采样 + 仅建当前帧，Ping-Pong 复用前帧）；
     - `streamingOpticalFlowCoarse`（`threadgroup` 缓存局部块匹配，双向前/后向）与 `streamingOpticalFlowRefine`（亚像素迭代精化 + 空间中值滤波）；
     - `streamingSceneCutReduce`（粗层全局差异检测，切镜安全回退）；
     - `streamingInterpolateNV12` / `streamingInterpolateBGRA`（双向流前后向一致性遮挡加权 + 色彩矩阵转换，单 Pass 输出到目标工作分辨率私密纹理）。
   - 实现 `StreamingOpticalFlowFrameProcessor`：单 `MTLCommandBuffer` 串联整条计算链路，独立有界私密纹理池（3 槽 lease），支持任意偶数源分辨率与独立工作分辨率热切换。
3. **M3：升级调度器、双槽超分与流水线解除阻塞**
   - 升级 `StreamingFrameInterpolator`：移除 720p/30FPS 硬限，改为滑动窗口自动识别 30 FPS / 60 FPS，支持 30→60 与 60→120 时间轴及抖动容错，60→120 要求屏幕 `maximumFramesPerSecond >= 120`。
   - 升级 `StreamingRenderWorker` 与 `StreamingMetalVideoSurfaceView`：
     - `layer.framebufferOnly = true`；
     - 双槽 `MTLFXSpatialScaler` 缓存，原帧与不同尺寸中间帧共存不重建；
     - 放宽呈现侧单在途锁死，避免 `nextDrawable()` 堵死串行队列，同时保持原帧最新优先（latest-only）与作用域退役安全；
     - 同步运行超分 + 帧生成 + 锐化 + 去色带 + 色彩调节，补齐 120Hz 联合预算守卫与统一 `rgba16Float` 超分中间缓冲（若设备支持）。
4. **M4：诊断、UI、本地化与多维度验证**
   - 更新设置界面、诊断面板、Trace 字段（含分阶段 GPU 耗时、工作分辨率、模式 30→60/60→120、场景切换跳过次数）与中英文词条。
   - 更新并扩展 `XBXRCTests`（`StreamingExecutionTests`、`SettingsAndPersistenceTests`）。
   - 执行主机 Metal GPU 正确性与性能冒烟（覆盖 720p/1080p/1440p 源 × 540p/720p/1080p 中间帧、静止/平移/遮挡/切镜、金字塔复用一致性、超分+锐化+去色带+插帧联合渲染），以及完整 iOS `build-for-testing` 编译验证。

## Validation

- [x] 工程清理验证：`RifeMetal` 引用与 11 MB 权重、`MTL4FXFrameInterpolator` 引用完全移除，`iosapp` 无残留死代码或悬空 pbxproj 引用。
- [x] iOS 设备/模拟器完整编译与测试目标构建通过（Swift 6 严格并发 0 错）。
- [x] 单元测试与生产逻辑探针通过：覆盖新设置模型、滑动窗口 30/60 FPS cadence、时间轴、多分辨率夹紧规则（720p/1080p/1440p × 540p/720p/1080p）、双槽超分与 120Hz 预算守卫。
- [x] 主机实机 Metal GPU 冒烟通过（Apple M2 Pro）：1080p→720p 0.58–0.68ms、1440p→540p/720p/1080p 0.47/0.63/1.23ms，中点与 HUD 保护准确，金字塔复用 `maxDiff=0`，切镜准确检测，双槽 `rgba16Float` 超分+锐化+去色带+插帧联合渲染通过且 0 槽位重建。
- [ ] 真机验收（用户手动验收）：
  - 同机同场景测试 1080p30→60、1080p60→120（720p/540p 中间帧）、1440p30→60/60→120，以及同时开启超分 + 锐化 + 去色带；
  - 核对网络健康、恢复链、media supply、steady supply、原帧 submit/present 长尾、帧供给 delta、实际呈现间隔、画质伪影（HUD/文字/快转镜头）与持续温升。

## Risks

- **纯光流在 30→60 大位移与烧入 HUD 上的伪影**：相比深度学习模型，传统光流在极快速转镜头、半透明粒子和固定 HUD 边缘更容易出现局部拉伸或边缘抖动；已加入前后向一致性遮挡加权、双边空间平滑、静态 HUD 保护与场景切换回退，实际观感以真机验收为准。
- **1440p 源 + 60→120 + 全开超分/锐化/去色带的瞬时热功耗**：已提供 540p/720p/1080p 独立档位与 120Hz 超分联合预算守卫，持续温升以真机实测为准。
- **ProMotion 120Hz 刷新率保持**：真机需确认 60→120 模式下 `CAFrameRateRange(120)` 与 `present(drawable, atTime:)` 稳定步进。

## Progress

- [x] M1：清理旧后端、SPM 依赖与设置模型重构
- [x] M2：纯 Metal 轻量光流插帧 Shader 与处理器实现
- [x] M3：多分辨率/双帧率调度、双槽超分与流水线解阻塞
- [x] M4：设置 UI、诊断埋点、本地化、单测与 GPU 冒烟验证

## Execution Notes

- Date: 2026-12-09 | Status: completed
- Update: M1–M4 全部落地，iPhoneOS metal `-Wall`、设备与 Simulator arm64 `build-for-testing`、主机实机 Metal GPU 冒烟与生产逻辑探针全通过；临时目录已清理（释放 1,348.04 MiB），交付报告已落盘。
- Decision: 工程收口进入真机验收，详见 [交付报告](../reports/2026-12-09-ios-metal-optical-flow-frame-generation.md)。
- Risk/Blocker: 无工程阻塞；真机 120Hz 帧间隔、画质观感与持续温升由用户实机验收。
