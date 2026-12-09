# iOS Xbox 自适应串流插帧准入工程证据

工程实现与最小自动验证通过，真机串流验收待执行。[RFC](../../../docs/rfcs/2026-12-09-ios-xbox-adaptive-cadence.md) · [报告](../../../docs/reports/2026-12-09-ios-xbox-adaptive-cadence.md) · [原日志深入诊断](../2026-12-09-ios-xbox-adaptive-cadence-analysis/README.md)。

## 修复行为

| 输入条件 | 处理结果 |
| --- | --- |
| Xbox纯码率升降，图像格式和RTP连续 | 保持源节奏、帧历史与处理器 |
| 1ms/65.67ms批量交付，固定30FPS RTP | RTP窗口持续确认30FPS，交付间隔单独诊断，候选按deadline与预算准入 |
| 偶发60FPS缺一帧，当前跨度3000 ticks | 保留60FPS模式，当前帧对归sourceGap；持续6票确认后切换30FPS |
| 源尺寸/旋转/色彩/像素格式变化 | 图像历史和时间轴退役，连续RTP学习结果保留；处理器按工作尺寸复用/准备 |
| 60FPS源，显示能力从60Hz升至120Hz | 源模式持续学习，刷新率达标后当前有效帧对可准入 |
| 候选实测成本上升或deadline不足 | 分别记录budgetInsufficient和deadline，1秒无新成本样本后清理旧分布、恢复初始预算 |

## 最小验证

| 验证 | 结果与证据 |
| --- | --- |
| 生产逻辑与正式XCTest方法 | Swift 6主机XCTestSuite 7项通过、0失败；覆盖批量交付、缺帧/变速、RTP回绕/重复/断裂、刷新率、预算独立过期、trace、时间轴与候选退役。[探针](cadence-smoke.swift) · [日志](smoke.log) · [命令/摘要](smoke-summary.json) |
| 固定30/60FPS批量交付 | 新cadence均298/300准入；原30FPS冷/热状态均0/300。前2个观测处于学习期。[汇总](validation-summary.json) |
| 真实iOS设备编译路径 | generic iOS arm64 build-for-testing，App、XBXRCTests、XBXRCUITests编译通过；成本过期补充后最终增量复核通过。[最终命令/摘要](ios-build-verified-summary.json) · [诊断](build-diagnostics.txt) |
| 变更与身份 | [本轮差异](implementation.patch) · [前后SHA256](source-manifest.json)；比较基线包含此前工作区修改 |

主机探针按生产声明和正式测试方法逐字提取，仅添加XCTest主机入口及ObjC方法导出。[声明/方法来源与指纹](probe-provenance.json)已逐项核对当前生产源码一致。测试以合成输入检验策略；原JSONL缺少逐帧RTP/交付细节，实际3787次拒绝的原因占比接续新trace确认。设备测试执行与游戏FPS、GPU性能、画质、温升均待真机。

首次沙箱构建在SwiftPM缓存写入处中断，授权环境使用已缓存WebRTC完成编译。[环境失败摘要](build-environment-failure.txt)。最终构建日志仍包含已有光流回调Sendable/capture与其他模块警告，具体位置归档在编译诊断；本轮以编译成功与定向策略测试作为工程门槛。

## 新trace验收

- 对齐`frameInterpolationSourceChanged`、`currentSource`与最近准备尺寸，确认实际源质量升降和工作尺寸。
- 对齐`cadence.observationCount`、`eligiblePairCount`、`rejectedByReason`、`sourceMode`、`eligibleMode`和交付抖动；sourceGap表示相对当前模式的整数倍跨度，持续窗口用于FPS切换判定。
- 对齐候选预算、skipped/discarded子原因及attempt/ready/submit/present增量，再核对准时呈现率、原帧与生成帧间隔/目标偏差P95/P99。
- 同窗覆盖网络健康、恢复链健康、media supply、steady supply、submit-to-present长尾与帧供给delta，接续定标原日志约+16ms共同呈现相位。

## 收尾

隔离目录`/private/tmp/xbxrc-ios-adaptive-cadence-pwm6y_lr`及本轮自动生成的失败xcresult列入清理；保留此处最终证据、共享SDK缓存与`target/ios`构建缓存。[清理结果](cleanup.json)。
