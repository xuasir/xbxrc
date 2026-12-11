# 原生布局编辑返回修复

日期：2026-12-10。串流页持有全屏布局弹窗，自定义布局和已保存布局通过显式 onClose 关闭该弹窗。所有编辑退出动作复用该路径，普通导航场景保留环境 dismiss。

## 最小运行验证

`testStreamingLayoutEditorsDismissToControlCenter` 在 iPhone 18 Pro / iOS 27.2 Simulator 上通过，单个 UI 用例包含 10 条返回路径：两类布局各自的直接返回、放弃和保存，以及布局选择、画面、文字、诊断页关闭。最终 0 失败，UI 用例耗时 72.998 秒，构建及测试合计 136.316 秒。

首次失败发生在已保存布局的小幅滑块调整后，实际草稿与初始值一致，返回直接关闭。测试改为端点调整并先断言大小数值变化，同一用例续验通过。首次失败层级、诊断与构建摘要按原轮次保留。

## 全部控制中心入口检查

| 入口 | 动作与返回路径 | 本轮证据 |
| --- | --- | --- |
| 触屏布局 | 关闭返回控制中心，选择后恢复游戏 | UI 冒烟 |
| 调整布局 | 呈现者关闭全屏弹窗；保存/应用决定游戏或控制中心归属 | 6 条 UI 返回路径 |
| 画面设置 | onClose 返回控制中心 | UI 冒烟 |
| 画面比例 | 现有 store 原地切换 | 源码检查 |
| 声音 | 能力门控制可用性，现有 store 原地切换 | 源码检查 |
| 麦克风 | 现有 store 开关及待授权取消 | 源码检查 |
| 发送文字 | 明确发送及 onClose 返回，512 字符上限 | UI 返回冒烟及源码检查 |
| 运行指标 | 现有设置原地切换 | 源码检查 |
| 诊断详情 | onClose 返回控制中心 | UI 冒烟 |
| 诊断录制 | 导出任务防重入，分享页关闭返回控制中心 | 源码检查 |
| 导出日志 | 分享页或失败提示关闭返回控制中心 | 源码检查 |
| 结束串流 | 取消返回控制中心，确认沿 store 停止 | 源码检查 |
| 关闭主机 | 取消返回控制中心，确认沿 store 关机及停止 | 源码检查 |
| 回到游戏 | 收起控制中心，恢复新触点输入 | 源码检查及编辑保存 UI 冒烟 |

Swift 语法与格式、串流会话边界、原型 JavaScript 语法及 diff 检查通过。原型 8 个功能页鼠标返回通过；键盘入口记录保护已修正，键盘自动化调用超时另行记录。

## 归档与清理

- streaming-layout-editor-returned.png：已保存布局返回控制中心。
- streaming-saved-layout-discard-confirmation.png：大小实际变为 150% 后的放弃/保存确认。
- final-test-summary.json / final-build-summary.json / final-diagnostics.txt：最终运行结果。
- initial-build-summary.json / initial-diagnostics.txt / initial-failure-hierarchy.txt：首次失败诊断。
- verification.json / source-sha256.json / prototype-checks.json / prototype.html：入口审计、源码来源与原型返回记录。
- temporary-paths.json / cleanup.json：本轮临时清单和清理结果。构建、测试、导出与预览结束后清理本轮隔离目录；保留上述最终证据、既有模拟器及共享缓存。
