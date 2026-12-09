# iOS 插帧原帧排程与相位修复证据

工程交付完成，真机验收待执行。[报告](../../../docs/reports/2026-12-09-ios-frame-generation-presentation-fix.md) · [RFC](../../../docs/rfcs/2026-12-09-ios-frame-generation-presentation-fix.md)。

- [9项定向冒烟摘要](smoke-summary.json)：生产纯类型、真实 Telemetry 和正式 XCTest 方法逐字提取，Swift6编译与一次测试执行均退出0。
- [冒烟输出](smoke.txt) · [必要探针](presentation-smoke.swift) · [提取依据与指纹](probe-provenance.json)。
- [设备编译摘要](ios-build-summary.json)：generic iOS arm64 Debug、CODE_SIGNING_ALLOWED=NO，App及两组测试目标 build-for-testing通过，33.2秒。
- [编译诊断](build-diagnostics.txt)：保留当前工作区编译警告与最终成功锚点。
- [源码指纹与收口](verification.json) · [临时路径清单](temporary-paths.json) · [清理结果](cleanup.json)。

原帧提交前瞻覆盖1.5个源间隔；候选同时核验前原帧提交身份与目标顺序。共同 request→present 定标为8样本、至少3样本启动；实际请求提前量受半个源间隔封顶，deadline基于实际请求。trace中的 `estimatedRequestToPresentDelayMs` 为测得延迟，实际采用提前量可从各帧 target-request 得到。

下一份真机日志重点核对 `previousOriginalIdentityMismatch`/`previousOriginalTargetUnordered`、mailbox覆盖、原帧/中间帧实际上屏计数、target/request差值、目标偏移及全显示间隔；结合网络、恢复链、media/steady supply和submit/present长尾解释效果。
