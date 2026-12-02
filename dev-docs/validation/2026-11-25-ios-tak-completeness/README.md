# iOS TAK 接续实现与最小验收证据

> 2026-12-02 证据精简：本地保留报告入口、必要摘要与诊断；历史验收明细按[清理记录](../2026-12-02-dev-docs-evidence-cleanup/README.md)收尾。下文的原始数量、哈希和采集过程对应[清理前版本](https://github.com/xuasir/xbxrc/tree/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-25-ios-tak-completeness)。 关键截图历史记录：[tak-official-preview](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-25-ios-tak-completeness/screenshots/tak-official-preview.png) · [tak-directional-gradient](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-25-ios-tak-completeness/screenshots/tak-directional-gradient.png)。

- [验收摘要](test-summary.json)：36项Rust与9个唯一iOS用例通过，8单元+1官方/社区入口UI。
- [主轮摘要](final-smoke-summary.json)保存8项通过和图标失败；[图标补验](icon-smoke-summary.json)证明唯一失败项修复后通过。
- [首次启动失败](initial-smoke-summary.json)、[UniFFI诊断](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-25-ios-tak-completeness/initial-launch-checksum.txt)、[图标诊断](icon-failure-details.json)保留失败来源及定位证据。
- [能力矩阵](support-matrix.md)、[源码哈希](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-25-ios-tak-completeness/source-hashes.json)、[格式验收](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-25-ios-tak-completeness/format-validation.json)、[截图清单](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-25-ios-tak-completeness/screenshot-manifest.json)与[视觉核对](https://github.com/xuasir/xbxrc/blob/5e887ac37222ca4e86decbd5c596cf7d957f785f/dev-docs/validation/2026-11-25-ios-tak-completeness/visual-review.json)。
- screenshots/保存官方、社区预览与DPad样式三张最终截图。fixtures/保留官方schema合同，baseline/保留关联聊天初始源码证据。
- execution-manifest.json记录接续范围、源码基线和临时产物；cleanup.json记录任务临时根清理结果和释放量。现有仓库Rust/WebRTC共享缓存继续保留。

[实现报告](../../../docs/reports/2026-11-25-ios-tak-completeness.md)。本轮UI采用可重复夹具；真实地下城包与实机串流按仓库规范由用户设备侧验收。
