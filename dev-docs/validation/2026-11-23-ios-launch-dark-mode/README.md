# iOS 启动画面深浅色验收

> 2026-12-02 证据精简：本地保留报告入口、必要摘要与诊断；历史验收明细按[清理记录](../2026-12-02-dev-docs-evidence-cleanup/README.md)收尾。下文的原始数量、哈希和采集过程对应[清理前版本](https://github.com/xuasir/xbxrc/tree/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-23-ios-launch-dark-mode)。

2026-11-23。系统启动屏和 SwiftUI 恢复层共用 `LaunchBackground`：浅色 `#FFFFFF`，暗色采用应用画布色 `#202E27`。系统首帧按系统外观选择，SwiftUI 接管后按有效应用外观选择，支持应用设置覆盖系统外观。

[验收摘要](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-23-ios-launch-dark-mode/validation.json)记录生产启动视图与资源的隔离模拟器构建、8组背景像素和居中校验、手机/iPad深浅色视觉复核、Swift格式/解析与资源检查。系统暗色首帧和SwiftUI截图的最大通道差为4/255；两阶段均呈现深色背景。

保留[手机系统暗色首帧](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-23-ios-launch-dark-mode/phone-system-dark.png)、[手机应用暗色启动层](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-23-ios-launch-dark-mode/phone-app-dark.png)、[手机系统浅色首帧](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-23-ios-launch-dark-mode/phone-system-light.png)、[手机应用浅色启动层](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-23-ios-launch-dark-mode/phone-app-light.png)、[平板暗色](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-23-ios-launch-dark-mode/tablet-app-dark.png)和[平板浅色](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-23-ios-launch-dark-mode/tablet-app-light.png)。

[清理记录](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-23-ios-launch-dark-mode/cleanup.json)记录验收应用卸载、模拟器原外观恢复及本轮临时根目录清理；源代码哈希与原暂存区核验见验收摘要。实机冷启动过渡由用户手动确认。
