# iOS 去色带与帧生成静态审查

## 范围与结论

本轮仅审查现有实现、历史验收报告和独立逻辑探针，没有修改生产源码或测试。此文档是新增的审查证据，不代表完整 App 或实机验收通过。

结论：去色带基础策略合理，但与 MetalFX 叠加时存在弱平滑被中间量化抹掉的问题；帧生成防护接线较完整，但已有 Mac 实测未打通 VT 输入格式，连续生成、呈现节奏与输入延迟仍未验收。

## 发现与证据等级

### 1. 已确认：所测运行时的 VT 输入格式不匹配

[StreamingFrameInterpolator.swift](/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRC/Platform/Streaming/StreamingFrameInterpolator.swift:279) 使用实际源 FourCC 与 `configuration.supportedPixelFormats` 匹配，不符合即返回；目前没有 `420f` 到 `420v` 的输入转换。

[已有 Mac 复测报告](/Users/guo.xu/Documents/code/games/xbxrc/dev-docs/validation/2026-12-08-ios-stream-picture-effects/mac-cloud-1796711512119.md:20) 记录：2560×1440、1280×720 实收缓冲区均为 `420f`，VT 配置支持列表为 `420v`，两次准备都停在 `sourcePixelFormat`。79.54 秒窗口原帧实际呈现 30.00 FPS，合成实际呈现为 0。

报告还记录该运行时的最长边上限 1920、总像素上限 2,073,600；1440p 同时超过两项，720p 在尺寸上限内仍因格式失败。这是对该次 Mac 运行时和输入的证据，不能外推为所有 iPhone/iPad 都不支持。此轮引用已有报告，未重新运行或重算原始实测 Trace。

建议先打通受支持格式的输入支路，做真实 Y/CbCr 范围转换，保留正确矩阵、原色和传递函数，并按输出范围解释合成结果；不能只改 FourCC。尺寸不支持应明确原帧回退，缩放输入须独立验证。

### 2. 已确认等待机制，实机影响待验：提交预算不等于呈现排程

[候选与期限](/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRC/Platform/Streaming/StreamingFrameInterpolator.swift:180) 以后一张原帧到达加 14 ms 作为提交期限；参考呈现目标是前一张实际呈现原帧加 1/60 秒。

[渲染调度](/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRC/Platform/Streaming/StreamingRenderWorker.swift:536) 在等待 VT 时阻止原帧渲染。生成帧采用立即 `present`，成功 GPU completion 后，后一张原帧使用 `afterMinimumDuration: 1/60`。目标时间没有用于安排生成呈现或拒绝相对目标已迟到的工作。

当前 SDK 的 `MTLCommandBuffer` 注释明确：`afterMinimumDuration` 依据上一张实际呈现帧的时间，保证其至少显示指定时长。因此这条路径确实暂缓后一张原帧，但不能仅凭静态代码量化实际增加的上屏或输入延迟。

独立探针从生产文件原样提取 cadence/deadline 声明并编译运行：在示例 A 于 0 ms 呈现、B 于 33.333 ms 到达的时间线上，40 ms 提交仍通过期限判断，但已经错过 A+16.667 ms 的参考目标。这是逻辑反例，不是实机呈现轨迹，也不证明稳定后一定无法达到 60 FPS。

[准时率统计](/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRC/Platform/Streaming/StreamingFrameInterpolationTrace.swift:181) 只检查 `offsetMs <= 1`，较早呈现也计入。它符合当前 RFC 的统计定义，但不能独立证明呈现间隔均匀。

建议明确允许的原帧额外延迟，并在 VT 成功样本中核验原帧→生成帧→原帧的真实 presentedTime 间隔、模式切换、原帧到达至实际呈现、输入响应和 P95/P99；不要只检查 14 ms 内提交或合成计数。

### 3. CPU 样例已确认，GPU 观感待验：MetalFX 前的 8-bit 量化损失

[平滑与最终抖动](/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRC/Shaders/Streaming.metal:55) 在约 1–3 个八位码值的低对比区域做半径二的四邻域平滑，在最终输出加屏幕坐标固定的半码值抖动。

[MetalFX 中间纹理](/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRC/Platform/Streaming/StreamingRenderWorker.swift:981) 输入和输出均为 `.bgra8Unorm`，处理模式为 `.perceptual`。平滑先写入八位输入纹理，中间 pass 禁用抖动，最终 pass 仅保留抖动而不重复平滑。

使用与 shader 相同的灰阶公式、无锐化的 CPU 样例：中心 32、邻域 `[32,33,32,32]` 得到 32.2，八位量化回 32。半码值抖动的 1,022 个非端点档位中，直接对 32.2 抖动有 204 个档位改变最终码值；先量化为 32 再抖动为 0。宽 32/33 色带边界的 4 个浮点平滑变化像素，在八位中间量化后全部归零。高对比样例保持中心不变。

这些样例证明中间量化可丢失弱平滑的小数信息，未模拟 MetalFX 内部上采样、GPU 数值行为或真实画面，不能据此声称整个去色带功能完全无效。

建议验证将去色带放到 MetalFX 后的最终输出 pass，或使用经过兼容性确认的高精度中间路径。补充暗部渐变、低对比 HUD/纹理和高对比边缘的实际 GPU 对照。

### 4. 验收缺口

[现有测试](/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRCTests/StreamingExecutionTests.swift:46) 主要覆盖 RTP 节奏、回绕、候选 ID、期限和遥测计数隔离；手工记录的合成呈现样本不等于真实 VT 或 drawable 连续呈现测试。

需要补齐：受支持源格式的实际 VT 生成；720p/1080p 连续插帧；尺寸不支持回退；超时/新原帧抢占；退后台/画面开关/重建后恢复；去色带单开及与超分叠加的 GPU 像素/观感对照；同场景的真实呈现节奏、原帧 delta、网络与恢复健康、媒体与稳态供给、输入延迟、GPU 耗时及温升。

## 正确的现有边界

- 两项偏好默认关闭，兼容模式绕过增强而保留设置。
- 使用 VideoToolbox 原生低延迟插帧，不是简单混帧；相邻同格式 IOSurface 缓冲区、一个中间相位 0.5 的 API 用法符合 SDK 定义。
- RTP 回绕安全，连续三段约 30 FPS 才准入；独立处理队列且最多一个处理任务。
- 新候选、过期、上一张原帧未真实呈现和处理器不可用都有原帧回退路径。
- 合成呈现单独计数，不冒充原帧首帧、反馈或恢复事实。
- 生命周期重置和上游 `quiesce()` 已核对；没有保留仅根据 `configure()` 推测出的历史重置缺陷。

## 本轮执行的检查

环境：Xcode SDK 27.2、Swift 6.4.2。所有下列命令均已结束并返回成功。

- 原样提取生产 cadence/deadline 声明的 Swift 可执行探针：通过。
- 灰阶平滑、量化、固定抖动和高对比保护 CPU 样例：通过，并复现上述信息损失。
- `xcrun --sdk iphoneos metal -c iosapp/XBXRC/Shaders/Streaming.metal`：通过。
- `xcrun --sdk iphoneos metallib` 链接上述产物：通过。
- 十个相关 Swift 文件 `swiftc -frontend -parse`：通过，仅语法检查，不是完整类型检查或 App 构建。
- 相关 iOS 源码及既有文档的 `git diff --check`：通过。

未执行完整 App 构建、XCTest、GPU 像素测试、iPhone/iPad 连续 VT 生成及性能长测。当前完整构建依赖可用性未检查；旧报告中的 Metal Toolchain 缺失在本轮已不成立。

临时探针和编译产物位于本会话 scratch 的 `ios-picture-review` 子目录。相关运行结束后已删除该目录并核验路径不存在，清理前目录占用 30,052 KiB（约 29.3 MiB），清理后卷可用约 42 GiB。原始用户日志和既有验证资料均未清理。
