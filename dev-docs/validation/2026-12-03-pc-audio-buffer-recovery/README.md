# PC 音频完整窗口与扰动后缓冲恢复验收

2026-12-03。工程实现与最小验证完成，实机验收待补充。电脑 Wi-Fi、Xbox 有线、跨局域网作为下一轮固定条件。

## 验证结果

- 前端 7 个定向文件共 87 个独立用例通过。初轮 [74 项](frontend-initial-tests.log)覆盖统计、StatsService、receiver 与运行时；统计后续 [10 项](stats-followup-and-health-budget-failure.log)通过记录与健康预算失败诊断共存；最终受影响范围 [59 项](runtime-tests.log)和生产预算 [2 项](production-budget-tests.log)通过。重复执行的用例按唯一集合计数。
- Rust 恢复模块 [46 项](rust-tests.log)通过；`cargo fmt --package xbox-streaming` 完成，后续 Rust 源码保持该验收版本。
- 全前端 [lint](lint.log)与 [typecheck](typecheck.log)通过。
- [生产预算指标](production-metrics.json)：模拟 30 分钟，健康 1801 行、音频 600 行、Reader 详情 900 行；健康最大 3939/4096 字节，音频最大 871/1024 字节；稳态 302490.43/327680 字节每分钟，异常最高 127687/131072 字节每分钟，编码 P95 0.207/0.5ms。producer 超限、丢弃、IPC 失败与最终在途均为 0。

本轮保留原事件描述与全部上限；完整音频窗与 Reader 同时开启的 production 会话，Reader 详情每 2 秒记录一次，身份变化在下一次健康发布补发。音频/视频健康、帧供给 delta 与 renderer 延迟仍为 1Hz，异常样本沿原频率；manifest 记录详情节拍。dev 继续保留完整音频动作事实。

## 冻结日志回放

复用[原件](../2026-12-03-pc-log-review-1796265975622/trace.jsonl.gz)与[音频专项分析](../2026-12-03-home-audio-deep-review-1796265975622/README.md)。[回放结果](trace-window-replay.json)使用 232 个原始音频样本和 58 个监督消费锚点，57 个完整监督窗口连续覆盖 57.208 秒，在具备完整窗的可监督区间内覆盖率 100%；原直接短窗覆盖 14.610 秒。

| 场景 | 完整窗补偿 | 原始短窗峰值 | 新门槛分类 |
| --- | --- | --- | --- |
| 孤立一包，seq4219→4222 | 1.788% | 7.225% | 保留提示；加权补偿低于 2% 观察门 |
| 扰动 A，seq3471→3491 | 13.810% | 55.242% | 严重保护门 |
| 扰动 B，seq4274→4276 | 10.388% | 41.550% | 严重保护门 |
| 扰动 C，seq4545→4546 | 7.673% | 29.808% | 严重保护门 |

A 的原最新短窗补偿为 0，完整窗保留了监督消费前的严重峰。回放验证统计覆盖与阈值分类；实际缓冲响应和可听延迟由新构建实机验证。

## 六维事实与验收边界

| 维度 | 冻结基线与新日志支持 |
| --- | --- |
| 网络健康 | 原会话同一 UDP 直连、connected；三段到达扰动沿原事实。下一轮联合网络状态、音频补偿及包数差分判断期限损害。 |
| 恢复链健康 | 原会话应用关键帧/rebuild/reconnect 均 0，Browser NACK32/PLI1/FIR0；新音频策略沿唯一 Rust 监督与标准 receiver。Browser ReferenceChain/物理显示能力继续按原观测范围解释。 |
| media supply | 三段音频补偿簇与视频四次 freeze 对齐；完整窗保留各峰，累计包数/样本/补偿支持联合重建供给。 |
| steady supply | 原 ready 后音频驻留超过 150ms 覆盖 29.233 秒，约 50.7%；新策略支持扰动后连续健康、冷却与有界重试，驻留收益待实测。 |
| submit/present 长尾 | 原末窗收帧至提交 P95/P99=1/1ms、提交间隔29/38ms；新健康桶保留 renderer 完整延迟分布。实际屏幕和耳机/扬声器输出继续由设备证据补齐。 |
| 帧供给 delta | 原 received−decoded P95=2、max5，最终均3459；1秒 received/decode/present/submit 及 Reader delta 保持连续，Reader 详情节拍单独注明。 |

## 预算失败与收口证据

完整音频健康首次出现行超限，见[失败记录](stats-followup-and-health-budget-failure.log)和[字节诊断](health-budget-before.json)；健康裁剪后的[诊断](health-budget-after.json)保持完整核心事实。音频动作/状态原完整负载为 1311 字节，IPC 准入为 768 字节，见[诊断](audio-budget-before.json)和[失败记录](audio-budget-failure.log)。单行通过后，Reader 同时开启造成[分钟预算失败](minute-budget-failure.log)，最终采用上述详情节拍并通过原预算。

[Manifest](manifest.json)记录本轮归属、原工作区指纹与临时根。[首次保护观察](protection-observation.json)记录 5 个同期 UI 文件更新；收口又观察到4个UI源码/报告更新，列表见[最终检查](checks.json)，全部保留当前内容。HEAD、暂存区及事件预算描述保持原值。[清理结果](cleanup.json)确认本轮37个临时脚本、转译模块及重复日志已清理，逻辑大小约139KB，原冻结日志继续复用。

建议新构建在当前网络与串流设置下连续前台至少 90 秒，记录可听断续/迟滞时刻，核对完整窗口、reduce/restore 回执、冷却、每分钟动作预算及音频驻留回落。
