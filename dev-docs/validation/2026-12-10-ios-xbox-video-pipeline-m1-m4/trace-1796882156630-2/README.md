# Cloud30 新日志复核证据

[本轮分析报告](../../../../docs/reports/2026-12-10-ios-xbox-video-pipeline-trace-1796882156630-2.md) · [M1–M4报告](../../../../docs/reports/2026-12-10-ios-xbox-video-pipeline-m1-m4.md)

- [analysis.json](analysis.json)、[可复算脚本](analyze.py)、[事实锚点](selected-facts.json)：54.368秒稳态解码29.962 FPS，原帧提交/GPU/实际drawable均29.944 FPS，生成收益约0.147 FPS。
- [trace gate](trace-gate.json)、[streaming gate](streaming-gate.json)：完整性/隐私/预算PASS，启动/显示生命周期/退出锚点覆盖缺口保留FAIL。
- [机制探针](mechanism-smoke.swift)、[执行输出](mechanism-smoke.txt)、[来源指纹](source-provenance.json)：生产类型复现未来样本、成本1秒过期、预算余量跨零与4→3→4窗口循环；模型与逐帧完整归因的边界见报告。
- [验证摘要](validation.json)、[清理记录](cleanup.json)：本轮生产源指纹匹配上一轮修复，机制探针单次执行通过，必要数据归档；原Downloads日志与共享缓存保留。
