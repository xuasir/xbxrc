# 圆形选中与串流输入归还跟进

日期：2026-12-04；main；主窗口直接执行。

- chrome 的焦点半径统一使用圆形令牌，Xbox 与截图本体及外圈保持同一圆形语义。
- Xbox 在捕获阶段消费 pointerup 后补发的 click；快捷区父 focusin 捕获与“返回游玩”已移除。
- Xbox 短按输出、长按触发、截图启动共用完成路径：同步释放 UI 捕获，下一次 Vue 更新后聚焦既有串流 focus sink；截图抓帧、编码与保存后台继续。
- 真实页面、Focusable、Scope、InputController 定向 3 文件 13 项通过。覆盖触屏/导航短按长按、补发 click、持键隔离与下次 A 恢复、异步截图保存期间的 owner 与焦点。
- 全量 pnpm lint:fix、typecheck、235 处导航覆盖、470 模块前端构建通过。首轮 3 项夹具失败已修正，受影响页面 7 项复验通过；其余检查沿通过结果收口。
- 实体手柄与触屏、真实串流、圆形外圈实机视觉沿 README 操作验收。本轮自动化使用受控 DOM 和逻辑 A 状态测试源。

[用户复现截图](focus-handoff-user-reproduction.png) 记录修复前的矩形外圈及“返回游玩”；最终实机截图待补。[结果与源码指纹](focus-handoff-checks.json)、[最小检查摘要](focus-handoff-checks.log)、[首轮失败诊断](focus-handoff-initial-tests.log)、[页面定向复验](focus-handoff-page-recheck.log) 已保留，首轮 checks.json 保持历史指纹。

本轮临时路径 /private/tmp/xbxrc-quick-actions-focus-20261204.A7mUIW 已精确删除，清理 11000 字节；原用户截图保留，最终源码、测试与构建输出保留。所有构建/测试均取得完成回执，清理后路径余量 0，可用磁盘空间 52.64 GiB。
