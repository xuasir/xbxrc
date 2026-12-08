# iOS ProMotion 与游戏模式冒烟

- 本地视频首帧呈现后，支持高刷的屏幕通过绑定当前窗口场景的 `CADisplayLink` 提交 60 Hz 至屏幕上限的偏好，优先请求上限。后台、轨道退役、视图离窗及关闭时释放请求。RenderQueue 按解码帧到达触发绘制。
- 应用的 `Info.plist` 将 `CADisableMinimumFrameDurationOnPhone` 和 `LSSupportsGameMode` 设为 `true`。iOS 负责选择实际刷新档位及启用游戏模式。 [ProMotion 指南](https://developer.apple.com/documentation/quartzcore/optimizing-iphone-and-ipad-apps-to-support-promotion-displays) · [Game Mode 声明](https://developer.apple.com/documentation/bundleresources/information-property-list/lssupportsgamemode)
- Xcode 27.2 使用 Swift 6 严格并发检查实际呈现视图源码，iOS 26 Device 与 Simulator 目标均通过。WebRTC 和未改动的呈现依赖使用接口替身。应用 plist、Xcode 工程结构、两个布尔值、串流会话边界脚本以及 `git diff --check` 均通过。
- 定向探针退出后清理 `/private/tmp/xbxrc-ios-promotion-x8x6dras`，核验目录消失，临时卷剩余 24.0 GiB。

完整应用构建与实机待验。ProMotion 真机先用同一场景核对系统刷新档位和 `presentedTime`，再切后台及回前台。用控制中心核对 Game Mode 状态。若评估延迟收益，同窗核对网络、恢复、媒体与稳态供给、原帧供给差以及提交到实际呈现的 P95/P99。
