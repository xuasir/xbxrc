# iOS 画面增强定向冒烟

2026-12-08 使用 Xcode 27.2 的 Device 与 Simulator SDK，对 iOS 26 部署目标执行 Swift 6 严格并发定向类型检查。画面偏好、画面设置和渲染链使用本轮源码，WebRTC、未改动的设置组件与诊断依赖借用最小接口替身。两个目标退出码均为 0，最后一次原帧抢占修正后单独复验 Device，退出码为 0。

- 主机可执行冒烟通过旧版画面 JSON 保留、两项偏好回存、RTP 回绕与稳态判断、合成过期与候选替换、合成呈现与原帧计数隔离，以及 Swift 传给 Metal 的 uniform 偏移。
- 11 个改动的 Swift 文件语法检查通过，Xcode 工程 plist 合法，6 项设置及诊断用语具备 en 与 zh-Hans，串流边界脚本和 `git diff --check` 通过。
- 本机 XCFramework 缓存为空，WebRTC 发行资产地址访问失败。本机 Xcode 缺少 Metal Toolchain，主机测试进程的系统 Metal GPU 不可用。完整 App 构建、XCTest、GPU 像素和真机 VT 插帧性能待验。

三轮临时目录均在探针进程退出后清理，并确认路径消失。临时卷可用 27.9 GiB。

- `/private/tmp/xbxrc-ios-picture-effects-sngna8ok`
- `/private/tmp/xbxrc-ios-picture-effects-vu8xoqt1`
- `/private/tmp/xbxrc-ios-picture-effects-x4tg1i5i`

## 帧生成日志专项

- iOS 26 Device 和 Simulator 的 Swift 6 严格并发定向类型检查通过。渲染与诊断统计使用本轮源码，WebRTC 和未改动的诊断边界使用接口替身。本机 WebRTC 制品缺失，完整 App 构建和真机录制待验。
- 主机冒烟覆盖四次尝试、一次超时、一次原帧抢占、两次实际呈现和 25% 的尝试准时率，并核对旧图层回调过滤、原帧计数和分位数样本上限 120。
- 将真实 Swift 快照结构按 production schema v3 编码为一条合成 JSONL，行长 2,513 B。iOS Trace 分析器的 schema、序号、隐私和预算门通过。样本只包含一个显示快照。会话边界、Xcode 工程 plist、改动测试语法及 diff 检查通过。

两轮临时目录随探针退出清理，核验可用 26.9 GiB。首轮修正了冒烟对 JSON 整数和浮点值解码的比较方式。

- `/private/tmp/xbxrc-ios-interpolation-trace-d6wsw5he`
- `/private/tmp/xbxrc-ios-interpolation-trace-xuuz4x3z`

## Mac 云游戏实测

用户导出的首份实测 Trace 确认去色带 active、MetalFX 资源建立、VideoToolbox 插帧任务零提交。分段数据及初始化缺口见 [Mac Cloud 1796709796029](mac-cloud-1796709796029.md)。

## VT 初始化分段

- 每次准备输出 `frameInterpolationPreparation`，当前渲染作用域的最近结果随 `displayHealthSnapshot.payload.frameInterpolation.lastPreparation` 导出。阶段依次为 `configuration`、`sourcePixelFormat`、`destinationAttributes`、`pixelBufferPool`、`startSession`，成功为 `ready`。原始尺寸、FourCC 和受支持格式随结果输出。iOS 27 起在系统提供时记录尺寸上限。CVReturn 和 NSError 代码在对应调用失败时保留。
- 使用实际 WebRTC XCFramework 完成 iOS 26 Device 和 Simulator 的 Swift 6 严格并发定向类型检查。宿主冒烟以合成数据核对配置缺失、原始 FourCC 和错误码、健康快照挂载及旧图层结果隔离。两个初始化样本分别为 597 B、643 B，显示健康快照 2,389 B。三条合成 production JSONL 的 schema、序列、隐私和预算门通过。
- 原 Mac Trace 指纹一致。旧文件仍只有 931 次聚合的 `processorUnavailable` 和 0 次插帧尝试。新构建的 1080p/1440p 对照用于确定具体失败阶段。

两次探针目录随进程退出清理。第一轮重编译了宿主脚手架的 MainActor 隔离标记，Device 与 Simulator 已在首轮通过。临时卷核验可用 21.5 GiB。

- `/private/tmp/xbxrc-ios-vt-preparation-afzt_zxn`
- `/private/tmp/xbxrc-ios-vt-preparation-32wqhdfm`

## Mac 帧生成复测

同一 Cloud 会话先后以实际 1440p 和 720p 输入尝试准备 VT，两次均卡在 `420f` 与受支持的 `420v` 格式匹配。79.54 秒内原帧实际呈现 30.00 FPS，合成帧为 0。下一轮先验证 720p 的视频范围转换与实际呈现。 [Mac Cloud 1796711512119](mac-cloud-1796711512119.md)
