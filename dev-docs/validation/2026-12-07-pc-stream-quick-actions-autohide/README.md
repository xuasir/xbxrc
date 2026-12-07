# PC 串流右上快捷按钮修复验收

日期：2026-12-07；分支：main；主窗口直接执行。

## 交付

- `src/pages/Stream.vue` 中的 Xbox 与截图入口接入既有 `shouldShowChrome`，闲置 2 秒后同步淡出；鼠标移动、触屏、键盘输入沿现有事件唤回并重新计时。
- 隐藏状态同步关闭点击、Tab 与几何导航入口，并通过 `aria-hidden` 和 `visibility` 隐藏整个快捷区。
- 快捷导航或 Xbox 按键输出期间保持两个入口可见；动作完成或 Esc/B 退出后归还游玩输入、恢复 focus sink，再开始 2 秒隐藏计时。
- 右上快捷按钮背景覆盖率由 88% 降至 12%，悬停和焦点态为 24%，边框减淡；手柄焦点沿用现有圆形外圈。样式限定在右上快捷区。
- 从左到右排列为截图、Xbox，Xbox 保持距屏幕右侧 24px 的安全区布局。

## 最小冒烟

| 检查 | 结果 |
| --- | --- |
| `pnpm exec vitest run src/pages/stream/stream-experience-ui.test.ts src/styles/ui-design-contract.test.ts` | 2 文件、15 项通过，1.47 秒 |
| `pnpm lint:fix` | 通过，exit 0 |
| `pnpm typecheck` | 通过，exit 0 |
| `git diff --check` | 通过 |

新增 4 项行为用例覆盖鼠标/触屏/键盘唤回、持续活动重置计时、隐藏后的点击拦截与导航移除、截图/Xbox 排列、导航期间保持可见及 Esc 退出后的输入归还。既有触屏和手柄短按/长按、补发 click、异步截图保存、退出与主题合同随同通过。

自动化使用真实 Vue 页面与组件、受控 DOM 和 InputController。实际串流中的画面透出、边缘位置与实体手柄交互由用户实机确认；建议静置 2 秒、移动鼠标或轻触画面唤回，再验证 Xbox 短按/长按及截图。

## 收尾

本轮临时产物创建清单为空；测试与检查进程均已结束。保留源码、行为用例、本摘要与共享依赖缓存。临时清理目标数为 0，`df -h /private/tmp` 核验可用空间为 35 GiB。
