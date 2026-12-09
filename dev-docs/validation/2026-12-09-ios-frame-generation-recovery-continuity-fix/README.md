# 插帧配对连续性与显示恢复截止：验证证据

工程验证 **PASS**，真机验收 **Validation Pending**。[RFC](../../../docs/rfcs/2026-12-09-ios-frame-generation-recovery-continuity-fix.md) · [报告](../../../docs/reports/2026-12-09-ios-frame-generation-recovery-continuity-fix.md)。

## 本轮变化

输入基线为[17:03日志分析](../2026-12-09-ios-cloud-1080-sr-frame-generation/trace-1796807033750-3/README.md)：稳定段46.26 FPS、目标顺序拒绝500次、首视频67.12秒后恢复失败。

- 显示恢复保持3秒连续改善，基础4秒期限；新代际原帧出现后最多扩展3秒，供给中断交还已有媒体监督，持续显示故障保持终态。
- 重锚中间帧取实际排程原帧目标中点，身份/容量/scope门禁保持。
- 时间轴按candidate/drawable实测P95及提交/抖动余量计算前瞻，1.5源间隔封顶。

[本轮代码差异](implementation.patch) · [修改前指纹](source-baseline.json) · [最终指纹](source-manifest.json)

## 最小验证

| 验证 | 结果 | 证据 |
| --- | --- | --- |
| Rust显示恢复回归 | 8项，0失败 | [摘要](rust-recovery-tests-summary.json)、[输出](rust-recovery-tests.txt) |
| 当前生产Swift/Telemetry及正式XCTest主机冒烟 | 12项，0失败 | [摘要](swift-smoke-summary.json)、[输出](swift-smoke.txt) |
| generic iOS build-for-testing | TEST BUILD SUCCEEDED，32.262秒 | [摘要](ios-build-summary.json)、[编译诊断](build-diagnostics.txt) |
| Rust格式化 | cargo fmt完成 | [最终验收](verification.json) |

Swift提取的依赖桩沿用既有探针，生产纯类型、真实Telemetry和测试方法从当前源码逐字提取，仅追加@objc供主机XCTest发现：[探针](presentation-smoke.swift)、[来源](probe-provenance.json)。iOS设备目标编译覆盖本轮Rust bridge、Swift App及两个测试目标。

首次Rust筛选遗漏supervision模块，命中0项；修正后完成有效执行。首次Xcode包解析受SwiftPM系统缓存写入权限限制，标准构建权限下完成同轮编译。[环境诊断](environment-diagnostics.txt)。

## 保留项与清理

临时根路径见[清单](temporary-paths.json)。构建、测试进程结束后，清理本轮隔离的DerivedData、xcresult、SourcePackages副本、SwiftPM/模块缓存、可执行探针、基线副本及临时日志；本目录保留必要源码证据、摘要、诊断及最终探针。共享Cargo/SwiftPM缓存继续支持后续构建，用户原始日志保留。

实际帧率、上屏均匀度、图像质量、输入/音画体验与恢复稳定性由新真机日志验收。[清理与验收结果](verification.json)。
