# iOS 胶囊导航选中样式

2026-12-04：`PrimaryNavigation` 移除选中项底部绿色横条及配套的图标上移，选中态沿用中性胶囊背景、图标高亮与切换动画。手柄连接圆点、48pt 点击区域和 VoiceOver 选中语义沿用现有实现。

最小源码冒烟结果：

- `xcrun swiftc -frontend -parse iosapp/XBXRC/App/AppRootView.swift`：通过。
- `PrimaryNavigation` 源码通过标准输入执行 `xcrun swift-format lint --strict -`：通过。
- `bash iosapp/scripts/check-streaming-session-boundary.sh`：通过。
- `git diff --check`：通过。

诊断：全文件格式检查出现 47 处既有缩进提示，`HEAD` 原件复核数量一致，位置为导航外壳修饰链（410–456 行）。模拟器清单读取受到当前沙箱的 CoreSimulator 服务访问限制。本轮验收采用上述源码检查。

清理：本轮使用标准输入和内存读取完成检查，临时目录、结果包与构建产物创建清单为空；保留本摘要。任务开始前已有的临时目录保持原有归属。
