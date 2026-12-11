# 视频整链路复审证据

[复审报告](../../../../docs/reports/2026-12-10-ios-video-pipeline-whole-chain-review.md)。工程修复完成，真机整体稳定性待验。

- [验证摘要](validation.json)：修改前5组失败/9个断言，修改后50项通过，完整生产组件组合与iOS工程结果。
- [修改前结果](review-before.txt) · [修改前探针](review-before.swift)：原41项继续通过，新增5组复现失败。
- [修改后结果](review-after.txt) · [修改后探针](review-after.swift) · [方法清单](host-provenance.json)：生产类型/正式XCTest提取，退出、相位、冷暖、恢复、SR与容量验证。
- [组件组合结果](integration-review.json) · [组件组合探针](integration-review.swift)：完整生产Interpolator、Scheduler和真实Metal资源准备；帧/诊断夹具，处理器默认库加载替换为同一生产shader运行时编译。修改前第二次等待36.892ms，修改后0ms。
- [全量编译](build-results.json) · [最终增量编译](accepted-build-results.json) · [诊断](build-diagnostics.txt)：工程结果succeeded/errorCount=0，保留告警与工具输出。
- [本轮代码差异](changes.diff) · [源码核对](source-provenance.json)：其他源码指纹保持，词条语义一致，原始实测日志保留。
- [临时清单](manifest.json) · [清理结果](cleanup.json)：隔离的二进制、module cache、SourcePackages副本、DerivedData、xcresult及中间日志；最终证据与复现探针保留。
