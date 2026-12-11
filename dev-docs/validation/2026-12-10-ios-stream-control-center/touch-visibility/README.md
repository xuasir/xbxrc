# 串流触屏自动显示与纯图标入口

日期：2026-12-10。工程与最小冒烟完成，真机串流由更新安装构建后验收。

## 行为

- 无实体手柄时默认显示触屏；手柄接入隐藏、断开恢复。
- 控制中心或其他输入抑制期间隐藏，关闭后按当前手柄恢复，旧触点释放、新触点正常产生输入。
- 覆盖层保持挂载，保留会话布局与云游戏资源；菜单期间虚拟手柄逻辑连接保持。
- automatic、always、hidden 历史字段保留存储兼容，串流统一自动显示；设置页显示“自动”。
- 常驻入口只显示圆形图标，取消文字与标题占位，辅助功能名称继续为“打开串流菜单”。

## 最小验证

| 项目 | 结果 | 证据 |
| --- | --- | --- |
| 三种旧显示设置、手柄切换、菜单中立与恢复 | 3 项单元通过 | initial-test-summary.json |
| 默认触屏、菜单隐藏、文字页返回、新 B 键输入 | 1 项 UI 最终通过，30.085 秒 | final-test-summary.json、final-diagnostics.txt |
| 入口去文字 | 增量编译通过，12.564 秒；一次启动截图确认 | entry-build-summary.json、entry-icon-only.png |
| Swift 语法、严格格式、串流边界、diff | 通过 | verification.json |

3 项已通过单元沿用首次结果。界面续验只执行失败用例。父任务的 12 项设计合同验证对应原轮次；本轮复用已有设置组件、主题 token 与双语文案，沿用该结果。

## 失败诊断

首次 UI 的 A 键掩码保持 0，录像显示触屏已隐藏，但 UIKit 自定义访问性节点仍存在。补充实际状态标记后，续验记录明确为 controller：模拟器转接宿主手柄，隐藏符合新规则。最终夹具通过显式 DEBUG 参数固定无手柄，显示与实际 A/B 掩码 16/32 均通过。认证退出路径的临时排查修改已撤回；正式认证行为沿用既有实现。

入口追加编译完成后模拟器已经关闭，首次截图安装返回 Shutdown。启动同一既有设备后，安装、启动与截图成功，结束时恢复关闭状态。

## 截图

- streaming-game-gesture-entry.png：旧 hidden 设置下默认触屏及游戏手势。
- streaming-input-suppressed-control-center.png：控制中心打开，触屏完全隐藏。
- streaming-control-center-entry-restored.png：关闭后恢复触屏，真实 B 键输入为 32。
- entry-icon-only.png：入口追加去文字后的最新编译截图。
- initial-hidden-touch-failure.png：宿主手柄转接造成的首次失败录像帧，仅用于诊断。

前三张截图来自入口文字追加前的最终 UI 用例；最新入口以 entry-icon-only.png 为准。截图中央的布局名、掩码与状态是 DEBUG 验收标记，正式应用沿生产界面显示。source-sha256.json 对应本轮最终源码。

## 清理

本轮临时范围限定为 temporary-paths.json 中的隔离目录，覆盖 DerivedData、SourcePackages、SwiftPMCache、三个 xcresult、重复附件、录像、日志与格式配置。所有构建、测试、导出和截图结束后清理，统计及磁盘空间见 cleanup.json；必要截图与摘要、共享缓存和既有模拟器设备保留。
