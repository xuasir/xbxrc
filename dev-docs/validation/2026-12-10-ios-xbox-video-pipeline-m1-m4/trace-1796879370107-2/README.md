# Cloud30 仅帧生成实测与修复证据

[分析报告](../../../../docs/reports/2026-12-10-ios-xbox-video-pipeline-trace-1796879370107-2.md) · [M1–M4报告](../../../../docs/reports/2026-12-10-ios-xbox-video-pipeline-m1-m4.md)

- [分析数据](analysis.json)、[可复算脚本](analyze.py)、[原始事实锚点](selected-facts.json)：来源Downloads日志，文件哈希固定，用户确认仅FG、SR关闭；记录FPS与真实屏幕FPS的证据边界分开。
- [通用门禁](trace-gate.json)、[串流门禁](streaming-gate.json)：完整性/预算/隐私通过；启动、旧版显示生命周期和退出锚点覆盖缺口保留为FAIL。
- [修复前机制复现](freshness-replay-before.txt)：相同物理epoch时钟失鲜导致票据漏记；完整410帧差额仍待逐票据证据。
- [34项冒烟输出](host-smoke.txt)、[生产探针](host-smoke.swift)、[来源](host-provenance.json)：生产类型和正式测试方法提取；新增用例验证基线保留、准入暂停/恢复、预算与呈现生命周期隔离。
- [工程摘要](validation.json)、[编译诊断](build-diagnostics.txt)、[首次测试失败说明](first-test-failure.txt)、[会话边界](session-boundary.txt)：首次新增断言预期修正后通过；iOS `build-for-testing`确认完整编译，实际设备效果待复测。
- [本轮变更](changes.diff)、[清理记录](cleanup.json)：diff以任务开始时文件为基准，保留既有工作区修改；原Downloads日志与共享依赖缓存保留。
