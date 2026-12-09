# iOS 插帧原帧排程与呈现相位修复

## 执行与范围

用户在日志 1796802464219 的分析和明确修复建议后要求“修复”，主窗口直接执行现有 Swift/Metal 呈现模块的接续修正。沿用纯 Metal 光流、RTP cadence、latest-only、实际 drawable 回调及现有超分装配。

## 问题与方案

新日志 cadence 准入 99.89%，实际上屏 33.97 FPS；mailbox 覆盖 6308，previousOriginalUnavailable 丢弃 6173，原帧和中间帧共同约 +16ms 目标偏差。

1. 候选启动前核验前一源帧已经提交、身份一致、前原帧目标早于中间帧目标。失败时直接释放当前原帧提交，省下无效 GPU 计算和候选等待；提交前继续核验，区分身份与目标顺序原因。
2. 原帧提交前瞻覆盖现有 1.5 个源间隔上限，及时把当前原帧交给既有有序 GPU/drawable 流水。保留 latest-only 与在途原帧有界约束。
3. 用原帧与中间帧的真实上屏时间减实际 present(atTime:) 请求时间，学习共同呈现提前量。8 个有界样本中位数，至少3个样本后生效，异常延迟样本排除；学习样本上限20ms，实际提前量受半个源间隔封顶，保留中间帧计算预算。
4. 时间轴在既有1.5个间隔前瞻内给光流处理和呈现提前量保留预算；logical target 表示期望真实上屏时刻，requested time 单列并向前修正。候选 deadline 基于实际请求时间与现有提交余量。所有帧保留当前候选的定标值，避免异步回调改变同一候选的请求。
5. trace 补充配对身份/目标、实际请求时间和定标样本数，原帧/中间帧实际计数与恢复反馈沿用现有口径。

## 验证与风险

正式 XCTest 覆盖准入身份/顺序、源帧抢占后的原帧释放、30/60模式有界前瞻、共同延迟定标与异常样本、实际请求 deadline。主机提取生产纯逻辑执行定向冒烟，并做一次 generic iOS build-for-testing。

定标只能修正稳定的 request→present 相位差；实际刷新率、网络抖动、GPU/drawable竞争、画质及输入/音画感受用新真机日志验收。继续保留原帧/生成帧独立计数，避免合成帧推进媒体反馈与恢复事实。归档最终摘要、源码指纹及必要探针，清理本轮隔离目录。

## 状态

Validation Pending；实现完成，9项生产纯类型/真实Telemetry/正式XCTest冒烟与一次generic iOS build-for-testing通过。实际串流帧率及相位改善由新真机日志确认。[报告](../reports/2026-12-09-ios-frame-generation-presentation-fix.md) · [证据](../../dev-docs/validation/2026-12-09-ios-frame-generation-presentation-fix/README.md)。
