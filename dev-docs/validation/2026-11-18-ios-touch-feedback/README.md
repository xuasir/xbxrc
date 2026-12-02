# 触控按压反馈修正

> 2026-12-02 证据精简：本地保留报告入口、必要摘要与诊断；历史验收明细按[清理记录](../2026-12-02-dev-docs-evidence-cleanup/README.md)收尾。下文的原始数量、哈希和采集过程对应[清理前版本](https://github.com/xuasir/xbxrc/tree/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-18-ios-touch-feedback)。

按下显示彩色高亮描边、白色按键文字和轻微缩放；持续按住保持高亮，短按视觉保留至少 140ms。输入按真实按下/释放事件即时采集，后台、切布局和取消会清空反馈。

原实现使用低对比填充，短按的按下/释放还可能在同一显示帧完成。修正后，绘制直接消费输入批次并保留短按可见时间；Forza 默认透明 outline/knob 在按下时获得明确高亮。空闲样式与输入聚合合同保持一致。

触觉与按键音使用现有 `MobileInteractionFeedback`，遵循应用“操作触觉/操作音效”开关。

- [按压对照](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-18-ios-touch-feedback/feedback-comparison.png)：20% 空闲透明度、持续按下、输入已释放的短按视觉状态。
- [完整摘要](test-summary.json)：最终 22 项输入/渲染回归通过，包含短按中立输入、140ms 反馈、持续按压、取消与 Forza 透明控件像素检查。
- [UI 回归](phone-summary.log)：实际控制器入口、按键、拖动、布局切换、sticky 与清空输入通过。
- Swift format、会话边界检查通过；实机触觉/声音体验接续用户手动验收。

本轮临时目录为 `/private/tmp/xbxrc-ios-touch-feedback-20261118/r1`，测试与导出结束后归档必要证据并清理，结果记录在 `cleanup.json`。

本轮临时根目录已清理，释放约 473.7 MiB；最终证据与共用依赖缓存保留。[清理记录](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-18-ios-touch-feedback/cleanup.json)。
