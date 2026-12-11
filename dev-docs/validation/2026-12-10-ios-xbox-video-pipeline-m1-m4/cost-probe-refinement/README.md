# 候选成本与探测修复证据

2026-12-10，工程完成，真机收益待验。[实施报告](../../../../docs/reports/2026-12-10-ios-video-cost-probe-refinement.md)。

- [验收摘要](validation.json)：41项定向冒烟、两种连续调度、generic iOS编译及真实GPU对照。
- [主机结果](host-smoke.txt) · [主机探针](host-smoke.swift) · [提取清单](host-provenance.json)：生产纯类型与正式测试；最后环境门禁随主机复验。
- [GPU结果](gpu-smoke.json) · [GPU探针](gpu-probe.swift)：本轮修改前/后生产处理器与同一生产Metal源码，BGRA静态/运动及NV12运动像素等价、切场与输出lease；单次Mac耗时作为局部证据。
- [iOS结果包摘要](build-results.json) · [编译诊断](build-diagnostics.txt) · [会话边界](session-boundary.txt)：工程succeeded/errorCount=0，现有告警及Xcode额外输出留证。
- [源码来源](source-provenance.json) · [本轮代码差异](changes.diff) · [已有改动核对](fingerprint-check.json)：保留其他聊天的音频/会话/工程文件改动；原始实测日志只读。
- [临时清单](temporary-manifest.json) · [清理记录](cleanup.json)：隔离缓存、DerivedData、xcresult与一次性中间产物；正式探针与摘要保留。

推荐同游戏Cloud30、仅FG、平衡档90秒真机复测，优先核对原帧年龄/长尾、真实探测资格与呈现收益。
