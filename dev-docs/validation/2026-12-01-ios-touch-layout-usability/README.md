# iOS 触屏布局易用性验收

日期：2026-12-01。任务：[RFC](../../../docs/rfcs/2026-12-01-ios-touch-layout-usability.md) · [Report](../../../docs/reports/2026-12-01-ios-touch-layout-usability.md)。

## 最小结果

- [首轮最终摘要](smoke-summary.json)：8 项合同与 2 条 UI，10/10 通过。
- [Home 摘要](home-summary.json)：本机布局点选与串流内试按/常用设置，1/1 通过。
- 两次最终工程编译成功，20 份 Swift 格式、语言资源 JSON、`pnpm lint:fix`、串流会话边界、差异空白检查通过。
- UI 使用正式页面与既有冻结布局夹具；Cloud 重启恢复使用相同保存身份的夹具资源，下载包数为 0。真实资源落盘和包处理复用既有 Rust 验证；实机手感接续用户验收。

## 截图

- [本机试按与此游戏常用](screenshots/saved-layout-local-favorite-preview.png)
- [Cloud 本机常用使用](screenshots/cloud-favorite-local-use.png)
- [调整后试按](screenshots/unified-layout-trial.png)
- [个人布局与外观重启恢复](screenshots/unified-layout-restored.png)
- [Home 常用与串流内调整](screenshots/home-favorite-picker-after-streaming-editor.png)

已查看工作区与本机预览的截图，并核对 Home 的当前名称、常用分组及选中反馈。

## 日志与诊断

- [最终编译](build.log)、[首轮编译诊断](build-initial.log)、[合同与两条 UI](smoke.log)、[Home](home.log)、[lint](lint.log)、[串流边界](boundary.log)。
- 首轮错误为选择面板的多行字符串插值语法，修正为独立当前名称属性后编译成功。
- `xcresulttool` 在沙箱内访问 XCTest 报告缓存受限，获准访问后完成截图与摘要导出；此过程保持已完成的测试结果。
- [执行与源码指纹](execution-manifest.json)、[清理记录](cleanup.json)。

## 临时产物

登记路径 `/private/tmp/xbxrc-ios-touch-usability-20261201/r1`，含 DerivedData、smoke/home xcresult、导出截图、格式配置与日志。最终证据已复制至本目录，清理覆盖整个登记根。共享 SDK/Rust/WebRTC 缓存和应用数据保留，原始模拟器状态为 Shutdown。
