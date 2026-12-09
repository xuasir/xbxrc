# Metal 4 原生 MetalFX 插帧验证

路径为：手动 1280×720 原帧 → GPU 图像运动适配 → `MTL4FXFrameInterpolator` 720p 生帧 → MetalFX 空间超分 1920×1080 → 既有呈现。RIFE 保留可选后端。[工程报告](../../../docs/reports/2026-12-08-ios-metal4-frame-interpolation.md)。

| 验证 | 结果与资格 |
| --- | --- |
| [设备构建](device-build-summary.txt) | iPhoneOS 27.2 / iOS 26.0 最低目标；应用与 XCTest/UI 测试目标编译通过 |
| [主机 GPU](host-runtime.log) | Apple M2 Pro 实际运动估计、原生 Metal 4 预热、720p 常色输出通过 |
| [逻辑冒烟](policy-runtime.txt) | JSON 迁移、后端保存、原生 trace 输入/错误/耗时、固定 1080p/期限通过 |
| [作用域审查](scope-review.md) | 配置切换、历史退役、GPU 完成边界、后端独立能力准入 |
| [源指纹](source-sha256.txt) | 最终生产源码、工程、依赖锁定与测试源 SHA-256 |
| [清理](cleanup.txt) | 本轮隔离构建目录、缓存和一次性产物的实际清理记录 |

运动输入为三级亮度金字塔块匹配，四分之一网格，scale=4。深度采用实验性常量平面 0.5，零抖动、UI nil，iOS 27 相机矩阵 identity；trace 分别记录 `imagePyramidBlockMatching` / `experimentalFlatPlane`。SDK 使用 `MTLFXFrameInterpolatorDescriptor.makeFrameInterpolator(device:compiler:)`、`MTL4FXFrameInterpolator`、`MTL4CommandBuffer` / `MTL4CommandQueue`，设备按 `supportsMetal4FX` 查询。

## GPU 冒烟与修复

主机静止输入的运动全部为零；全尺寸 (+8,-4) 平移样例的网格运动中位为 (-2,+1)，ROI 精确匹配 812/960，即 84.58%。初始粗层整数搜索受周期纹理与量化影响，精确匹配约 17.92%；粗层改用半像素搜索后通过预期方向与匹配比例断言。该样例验证运动方向和缩放，快速运动及遮挡仍需真实画面。

Apple M2 Pro 的原生 Metal 4 预热和 1280×720 常色输入输出成功，输出中心 BGRA 为 [32,64,96]。单次转换/运动/原生处理/输出复制为 1.925/0.993/7.331/0.329 ms，合计约 10.58 ms，原生处理包括前帧历史预置。该记录为主机单次冒烟；移动设备持续时序、实际合成呈现和中间相位画质由真机证明。

默认工具沙箱的 GPU 设备创建失败，经授权工具环境执行主机 GPU 探针成功。主机 `xcrun metal` 入口缺少组件时，复用已安装的 iPhoneOS Metal 工具并显式指定 macOS target/SDK 编译成功。逻辑探针的首次编译修正了 `try` 放在 precondition autoclosure 的写法；后续编译与执行通过。

## 探针复现

[host-probe.swift](host-probe.swift) 保存实际执行的生产运动/原生处理声明快照，frame metadata、clock 和 pipeline 类型为最小主机适配。成功路径对应已验证算法；最终生产类另增加了任意阶段失败时清空缓存标识的 defer。设备完整构建覆盖真实生产类型与该失败退役修复。

在独立临时目录创建 `Metal4Probe.app/Contents/MacOS` 和 `Contents/Resources`，Info.plist 指定 executable=Metal4Probe、package type=APPL。用可用 Metal 工具编译仓库 `iosapp/XBXRC/Shaders/Streaming.metal` 到 `Contents/Resources/default.metallib`，target 为 `air64-apple-macos26.0`，SDK 为 macOS。随后编译探针到 app executable 并运行：

```sh
xcrun --sdk macosx swiftc -swift-version 6 -target arm64-apple-macos26.0 \
  -module-cache-path <临时缓存> host-probe.swift \
  -o <临时目录>/Metal4Probe.app/Contents/MacOS/Metal4Probe
<临时目录>/Metal4Probe.app/Contents/MacOS/Metal4Probe
```

[policy-probe.swift](policy-probe.swift) 为生产纯逻辑声明快照：

```sh
xcrun swiftc -swift-version 6 -module-cache-path <临时缓存> \
  policy-probe.swift -o <临时目录>/policy-probe
<临时目录>/policy-probe
```

## 真机验收

选择“MetalFX（Metal 4）”，手动 720p，先确认稳定约 30 FPS 原帧，再查看 `metalFXMetal4`、准备 `ready`、合成实际呈现持续增加、1920×1080 增强输出。能力不足或超时沿原帧处理路径。

同场景对照网络健康、恢复链健康、media supply、steady supply、原帧 delta、提交/实际呈现 P95/P99，并检查快速镜头、遮挡、HUD、输入响应、音画同步、温升、算法切换与后台恢复。14 ms 提交期限与实际显示目标分别核验；保持源帧率和画质，优先优化GPU流程与呈现节奏。

临时清单仅 `/private/tmp/xbxrc-ios-metal4fx-z99d8a64`，包含独立 SourcePackages 副本、DerivedData、Swift/Metal 缓存、构建日志、探针 app 与一次性可执行文件。原 Xcode 缓存及其他任务证据按既有归属保留。

## 2026-12-09 iPhone 实测

[首轮分析](iphone-cloud-1796778868929.md) · [精简统计](iphone-cloud-1796778868929-summary.json) · [门禁](iphone-cloud-1796778868929-gate.json) · [分析清理](iphone-cloud-1796778868929-cleanup.txt)。iPhone18,2 真机确认 `metalFXMetal4` ready、720p / 420f 输入、1080p增强与1004张合成实际呈现。1687次尝试中683次deadline；稳定统计段原帧29.98 + 合成7.61 ≈37.59FPS；合成准时计数0，呈现目标及显示队列需要校准。优先统一原帧/合成实际呈现时序并提高预算通过率，保持源帧率和画质进行同机验收。

同日用户明确保持源帧率与画质，后续方向更新为优化GPU/呈现流水线、核验1080p源与独立辅助网格。[性能复盘及 Console Remote / VoidLink 官方说明对照](performance-review-2026-12-09.md)。
