# iOS 串流 XBX 视觉与交互验收

2026-12-11 · 工程整改及定向冒烟通过；设备验收待续（Validation Pending）。

[RFC](../../../docs/rfcs/2026-12-11-ios-stream-controls-psrc.md) · [报告](../../../docs/reports/2026-12-11-ios-stream-controls-psrc.md)

## 最终变更

控制中心与子页采用 XBX 颜色、材质和选中样式。色彩按钮通过私有 `UIButton` 适配提供原生辅助功能命中、选中及禁用语义，SwiftUI 继续持有通道、参数和返回动作。模态范围收敛到底部操作区，菜单顺序、布局编辑流程和串流业务沿用。

## 验收结果

环境：Xcode 27.2，iPhone 18 Pro Max／iOS 27.2 Simulator，关闭并行测试。

- 视觉实施阶段：5 项单元与 5 项界面测试通过，退出码 0。
- 交互整改阶段：29 项单元、英文反馈／搜索清除交互通过；回游戏输入在独立定向轮通过。
- 最终色彩修复：`TouchLayoutInteractionTests/testStreamingPictureChoicesAndColorPreview` 1／1 通过，退出码 0；覆盖三个通道的唯一节点、44pt 触点、实际命中、选中、调整、重置，以及完成返回和三类默认画面反馈。各阶段结果分别记录。
- 最终 Swift 语法解析、串流边界检查及 `git diff --check` 通过。

[控制中心最终截图](control-center.png) · [色彩调整最终截图](color-adjustment.png)。截图来自模拟器测试 fixture。

## 历史问题

此前色彩按钮出现实际中心点击可以切换通道、辅助功能 `isHittable` 失败的差异。底部容器、背景和 SwiftUI 按压样式调整后仍有失败，最终采用原生按钮适配并保留实际命中断言；一次测试进程以 `signal term` 退出，恢复模拟器后的最终用例通过。诊断实验代码已撤回。

## 待设备验收

原生 iPad UI、Reduce Motion／Reduce Transparency 系统开关及真实 Xbox 串流的亮暗画面、握持体验待验。

## 清理

本轮临时构建、结果包、录屏与诊断导出已清理约 1.63 GiB，模拟器恢复为关闭状态。此次将两个证据目录的 98 个文件收敛为本摘要及两张最终截图；逐轮日志、JSON 快照、源码指纹、一次性检查脚本和重复截图已清理，必要失败诊断合并到本摘要。
