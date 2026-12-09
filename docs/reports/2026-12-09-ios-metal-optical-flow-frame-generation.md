# iOS 纯 Metal 轻量光流插帧与高分辨率解耦架构交付报告

已完成 iOS 端帧生成引擎的彻底替换与画质增强解耦，不保留旧 RIFE Metal 与 Metal 4 `MTL4FXFrameInterpolator` 后端；工程交付与主机 Metal GPU/双平台构建验证通过，任务进入真机串流验收。[RFC](../rfcs/2026-12-09-ios-metal-optical-flow-frame-generation.md) · [验证证据](../../dev-docs/validation/2026-12-09-ios-metal-optical-flow-frame-generation/README.md)。

## 核心变更

1. **彻底清理重型旧后端与依赖（不向下兼容）**：
   - 移除 `RifeMetal` SwiftPM 远端依赖、`Package.resolved`、`iosapp/XBXRC/Resources/ThirdParty/RifeMetal/`（11 MB 权重与许可目录）以及 `StreamingRifeFrameProcessor.swift`、`StreamingMetal4FrameProcessor.swift`、`StreamingFrameMotionEstimator.swift`。
   - 移除 `MobileFrameInterpolationBackend` 算法切换项，新增独立的 `MobileFrameInterpolationResolution`（`540p` / `720p（默认）` / `1080p`）。
2. **纯 Metal 轻量双向光流插帧引擎（`StreamingOpticalFlowFrameProcessor` + `Streaming.metal`）**：
   - 零拷贝消费硬件解码 NV12 `CVPixelBuffer`（Plane 0 Y 直接 4-tap 硬件双线性降采样构建 4 级亮度金字塔 `1/4, 1/8, 1/16, 1/32`，跳过全尺寸 NV12→BGRA→Luma 往返，兼容 BGRA）。
   - Ping-Pong 复用上一帧金字塔，每帧仅重建当前帧。
   - L3/L2/L1 使用 `threadgroup` 10×10 共享内存块匹配 + 亚像素抛物线拟合（60→120 模式自动收缩粗层半径），L0 使用 2 步亚像素逆向合成 Lucas-Kanade 精化 + 3×3 亮度/向量双边空间平滑。
   - L3 单线程组归约检测场景切换（切镜零 CPU 往返自动回退），单 Pass `streamingOpticalFlowWarp` 完成中点一步回查、前后向一致性遮挡加权、静态 HUD/字幕保护与 NV12→RGB 转换，写入 3 槽私密纹理 lease 池；三段轻量 `MTLCommandBuffer` 异步零阻塞提交并精确采集硬件 GPU 分阶段耗时。
3. **高分辨率原帧与可调中间帧共存（720p / 1080p / 1440p × 30→60 / 60→120）**：
   - 取消 `1280×720` 与 `30 FPS` 硬限；原帧以 720p / 1080p / 1440p 原始分辨率直通进入呈现链，中间帧按所选 540p / 720p / 1080p 独立生成并受源尺寸封顶不反向放大。
   - 滑动窗口 `StreamingFrameInterpolationCadence` 自动识别 ~30 FPS（30→60，需 ≥60Hz 屏）与 ~60 FPS（60→120，需 ≥120Hz 屏），容忍单帧偶发网络微抖动而不重置整个稳态。
4. **超分 + 帧生成 + 锐化 + 去色带 + 调色全面同步运行**：
   - 解除超分开关与帧生成的强绑定，全部增强项可独立开关并同时生效。
   - `StreamingRenderWorker` 改为双槽 `MTLFXSpatialScaler` 缓存（按输入/输出尺寸与格式键缓存 2 槽），原帧（如 1080p/1440p）与较低分辨率中间帧（如 720p/540p）交替渲染时零动态重建；开启去色带时优先使用 `rgba16Float` 超分中间缓冲（`StreamingRenderResourceCache` 预编译对应浮点管线）并在最终绘制统一施加 `ditherOutput`。
   - 新增 `StreamingGeneratedSuperResolutionGuard`：在 60→120 紧预算下若连续过载，仅临时降级中间帧超分（保留原帧超分与全部锐化/去色带/调色），健康后自动恢复。
   - 恢复 `CAMetalLayer.framebufferOnly = true` 释放 Apple GPU TBDR 压缩优化，并允许 1 帧中间帧与 1 帧原帧在 3 缓冲内有序流水提交。
5. **设置、诊断与本地化**：
   - 更新画面调节 UI、显示诊断行（引擎/模式/中间帧分辨率/总 GPU P95·P99/金字塔·光流·Warp P95/切镜跳过）与 `Localizable.xcstrings` 全部中英文词条。

## 验证结果

- **Metal 编译**：`xcrun -sdk iphoneos metal -Wall` 0 错误 0 警告。
- **双平台完整构建**：
  - `generic/platform=iOS` `build-for-testing`：**TEST BUILD SUCCEEDED**（App + `XBXRCTests` + `XBXRCUITests`，Swift 6 严格并发 0 错）。
  - `generic/platform=iOS Simulator`（arm64）`build-for-testing`：**TEST BUILD SUCCEEDED**。
- **主机真实 Metal GPU 冒烟（Apple M2 Pro）**：
  - `1080p → 720p (30→60)`：**0.677 ms**（金字塔 0.097 / 光流 0.340 / Warp 0.240 ms），移动块中点对齐且静态 HUD 完好；对比旧 Metal 4 720p（~7.3 ms）提速约 **10.8×**。
  - `1080p → 720p (60→120, 复用金字塔)`：**0.580 ms**（0.058 / 0.285 / 0.237 ms）。
  - `1440p → 540p (60→120)`：**0.474 ms**；`1440p → 720p (60→120)`：**0.629 ms**；`1440p → 1080p (30→60)`：**1.234 ms**。
  - Ping-Pong 金字塔复用与全量重建逐像素最大误差 `maxDiff = 0`；切镜准确触发 `SCENE_CUT_DETECTED true`。
  - 同时开启双槽 `rgba16Float` MetalFX 超分 + 锐化 + 去色带 + 调色 + 帧生成（1080p 原帧与 720p 中间帧交替绘制到 1440p）：渲染通过、0 槽位重建、无黑屏/量化异常。
- **生产逻辑探针**：全部策略夹紧、30/60 双帧率 cadence 与单帧抖动容错、500 组 120Hz 有界时间轴、120Hz 超分守卫与偏好 JSON 编解码全项 PASS。
- **清理**：隔离临时 DerivedData、构建日志与临时脚本已全部清理，释放 **1,348.04 MiB**，临时目录剩余 0 项。

## 真机验收重点

请在真机（尤其 120Hz ProMotion iPhone/iPad）同场景验收：
1. `1080p 60→120 FPS`（中间帧 720p / 540p）与 `1080p / 1440p 30→60 FPS`（中间帧 720p / 1080p）的实际总帧率、帧间隔均匀度、HUD/文字/快转镜头观感及持续温升；
2. 同时开启 **超分 + 帧生成 + 锐化 + 去色带** 的画面一致性与 120Hz 流畅度；
3. 对照网络 RTT/jitter、恢复链、media supply、steady supply、原帧 submit/present 长尾及帧供给 delta。
