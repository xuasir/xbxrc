# iOS 去色带与帧生成正确性复核

2026-12-08 在 `release/test` 工作区复核当前源码、Apple iPhoneOS 27.2 SDK 定义和已归档的 Mac/iPhone 实测。生产源码保持本轮审查时的内容。结论：去色带的低阈值平滑与固定抖动方向合理，超分叠加存在中间量化损失；帧生成的 API 和保护边界合理，输入适配存在已确认阻断，时序与体验仍须实机验收。

## 1. 优先修正：VT 输入适配

[`makeSession`](../../../iosapp/XBXRC/Platform/Streaming/StreamingFrameInterpolator.swift#L279) 将实际 FourCC 与 VT 支持列表直接匹配。当前代码提供直接兼容路径，格式适配支路待补。

[Mac 复测](mac-cloud-1796711512119.md) 的实际 2560×1440 和 1280×720 缓冲区均为 `420f`，VT 支持列表为 `420v`，两次均在 `sourcePixelFormat` 返回。79.54 秒窗口的合成实际呈现为 0，原帧实际呈现 30.00 FPS。该运行时还报告最长边 1920、总像素 2,073,600 的限制，1440p 同时超出这两项。

[iPhone 实测](iphone-cloud-1796713552777.md) 的合成尝试、提交、实际呈现也均为 0，累计 `processorUnavailable=68`。该日志记录请求 1440p，具体解码尺寸、FourCC 和准备阶段仍待新构建取证。Mac 结果适用于该次运行时，iPhone 的具体失败原因需自己的准备事件确认。

建议先为 VT 支路实现真实 `420f`→`420v` 的 Y/CbCr 范围转换，并传播矩阵、原色和传递函数；合成输出按其实际范围构建颜色转换。仅重标 FourCC 会把数值范围解释错。先以实际 720p 获得 `ready` 与连续合成呈现，再验实际 1080p；超限尺寸保留明确的原帧回退。

## 2. 时序风险：提交期限与显示目标分别控制

[`Deadline`](../../../iosapp/XBXRC/Platform/Streaming/StreamingFrameInterpolator.swift#L26) 允许后一张原帧到达后 14 ms 内提交；[`Attempt`](../../../iosapp/XBXRC/Platform/Streaming/StreamingFrameInterpolator.swift#L187) 的参考目标是前一张原帧实际呈现加 16.667 ms。

[`requestRender`](../../../iosapp/XBXRC/Platform/Streaming/StreamingRenderWorker.swift#L357) 在 VT 等待期暂缓原帧，合成帧立即 `present`，随后原帧使用 `afterMinimumDuration: 1/60`。Apple SDK 明确该 API 为前一张实际呈现帧保留至少指定的显示时长。当前参考目标参与统计，调度与拒绝迟到合成的判断使用另一组条件。

原样提取生产 cadence/deadline 声明的 Swift 探针确认：A 在 0 ms 呈现，B 在 33.333 ms 到达，40 ms 提交仍被允许；A+16.667 ms 的参考目标已过去 23.333 ms。这是逻辑反例。稳态是否能形成均匀 60 FPS、具体多出的输入延迟和原帧上屏延迟，需要实际 `presentedTime` 序列确认。

[`onTimePresentCount`](../../../iosapp/XBXRC/Platform/Streaming/StreamingFrameInterpolationTrace.swift#L179) 采用 `offset <= 1 ms`，提前呈现也计入。该定义符合当前 RFC，证明均匀节奏还需原帧→合成帧→原帧的双侧间隔和偏差分布。

建议明确原帧可接受的额外延迟，统一合成目标与迟到处理，验收连续插帧、超时、新原帧抢占、开关/后台/重建、输入响应与音画同步。

## 3. 量化问题：去色带与 MetalFX 叠加

[`smoothBanding`](../../../iosapp/XBXRC/Shaders/Streaming.metal#L55) 在半径二的四点邻域里，以约 1–3 个八位码值的色差控制平滑并衰减锐化；最终 pass 添加固定屏幕坐标、最多半码值的抖动。高对比边缘受到保护，固定噪声也避免主动引入逐帧噪声变化。

[`MetalFX`](../../../iosapp/XBXRC/Platform/Streaming/StreamingRenderWorker.swift#L981) 的输入和输出均为 `.bgra8Unorm`。平滑结果先写入八位输入，输入 pass 关闭抖动；超分后的最终 pass 只保留抖动标志。因此部分平滑小数会在最终抖动前丢失。

本轮 BGRA 灰阶、关闭锐化的 CPU 样例与 shader 公式一致：中心 32、邻域 `[32,33,32,32]` 得到 32.2，八位量化回 32。1,022 个内部抖动档位中，直接对 32.2 抖动有 204 档改变最终码值；先量化再抖动为 0 档。32/33 宽色带边界的 4 个浮点变化像素全部量化回原值。高对比样例保持中心 32。

证据范围为灰阶数学及量化行为；MetalFX 内部计算、GPU 数值与真实画面观感需要设备对照。建议优先验证超分后的最终 pass 去色带，或验证兼容的高精度中间路径，并对照暗部渐变、低对比纹理/HUD、高对比边缘。

## 已有实测的健康上下文

下表引用归档报告；本轮复核直接引用报告，原始 Trace 的重新分析留给后续需要更细时间线的验收。

| 指标 | Mac 播放窗 | iPhone 播放窗 |
| --- | --- | --- |
| 接收/解码供给 | 30.43 FPS | 29.00 FPS |
| 原帧实际呈现/合成 | 30.00 FPS / 0 | 28.24 FPS / 0 |
| 原帧解码与提交 delta | 29 帧 | 45 帧 |
| 稳态逐窗帧供给 delta | 7–63，持续为正 | 8–44，持续为正 |
| 网络健康 | 丢包 1.02%；RTT P95 183.6 ms；抖动 P95 30.1 ms | 丢包 1.64%；RTT P95 334 ms；抖动 P95 41 ms |
| 恢复/反馈 | 监督快照恢复未激活；NACK +574，PLI/FIR +0 | 监督快照恢复未激活；NACK +76，PLI +1，FIR +0 |
| 提交到实际呈现 P95/P99 中位值 | 30.75 / 34.02 ms | 25.74 / 28.74 ms |

iPhone 报告还记录一次 1.017 秒实际呈现间隔；同窗解码增加 44、GPU 完成增加 1。当前样本证明供给与显示存在波动，具体网络到达、调度和显示各自的贡献需逐帧取证。合成呈现为 0 的样本提供输入阻断和基础播放证据，插帧效果与开关收益需成功生成后的同场景对照。

## 已核对的合理边界

- 偏好默认关闭，旧 JSON 逐字段迁移；兼容显示保留偏好并走原画。
- VT 纯时间插值、相邻 IOSurface 缓冲区、一个 0.5 相位符合 SDK 定义。
- RTP 回绕安全、三段约 30 FPS 准入、独立处理队列、最多一个任务和最多两张输出分配。
- 新候选、超时、上一张原帧未实际呈现和处理器不可用都有原帧回退。
- 合成呈现单列计数，原帧承担首帧、反馈和恢复事实。
- 配置变更的上游 `quiesce()`、后台和重建路径重置插帧历史。

## 最小验证与清理

- 生产 cadence/deadline 原样声明的 Swift 可执行探针：通过，覆盖 RTP 回绕、30/60 FPS、到达抖动、候选替换与截止边界。
- 灰阶平滑/量化/固定抖动/高对比保护 CPU 探针：通过，复现上述信息损失。
- `xcrun --sdk iphoneos metal -fmodules-cache-path=<scratch>/metal-cache -c` 与 `metallib`：通过。首次调用因默认缓存目录的沙箱写权限失败，改用本轮临时目录后成功。
- 本轮验证范围为上述逻辑与 Metal 编译；完整 App、实际 VT 和 GPU 画面对照仍属实机验收。

临时清单仅 `/private/tmp/xbxrc-ios-effects-audit-8ahizke2`，包含 Swift 探针、可执行文件、Swift/Metal 缓存和 Metal 编译产物。验证进程结束后清理，释放约 18.97 MiB，核验路径消失，卷可用约 45.39 GiB。[验证摘要](correctness-review-smoke.txt) · [清理记录](correctness-review-cleanup.txt)。

审查源码 SHA-256：

```text
StreamingFrameInterpolator.swift       7e0d6fc1cbd45d50ebe326a5a7e8aecda1e6ae322a16d51c12f275390d84fc18
StreamingFrameInterpolationTrace.swift b28611465cb12305bd4c15741551fba771f5291a4a9bccc9ef78da58eebdc762
StreamingRenderWorker.swift            d64447061a5ec1bb58483aae8add6dd7c5a462de9d1d2c7c565b0a4d8e57b22b
Streaming.metal                        40e64dff5e936dd097942dc336cc2f6bd91684959205a8c185cfdec4e5f7ac2b
```
