# PC 统计连续性修复与 RTX 联合诊断

2026-12-02，接续[原日志分析](../2026-12-02-pc-log-review-1796197920201/README.md)和[停顿追查](../2026-12-02-pc-stall-deep-dive-1796197920201/README.md)。路径身份、总字节统计和开发日志诊断已修复；原日志单次回放验证了统计连续性与 RTX 归因。

## 代码结果

- `BrowserStatsProjection` 使用 transport 的 `selectedCandidatePairId` 保持路径身份。候选对详情 ID 匹配时提供 RTT 和路径详情；缺失或错配指标保持未知，真实路径切换继续隔离网络窗口。
- 总下行累计优先使用 transport 字节；旧的 pair-only 样本使用候选对累计，视频累计独立保留。码率差分要求相同 peer、来源和计数器 ID；来源切换、计数回退和 delta 重置重新建立基线。transport 字节暂缺时总累计保持未知，面板保留视频码率回退显示。
- 现有 dev 事件 `browserWebRtcStatsObserved.videoProgress` 和 `browserObservationConsumed.facts.videoProgress` 并列记录入包、RTX、扣除 RTX 的包数、完整帧和 decode 增量。消费端要求样本 ID、peer 代次、采样时间匹配且状态 fresh；缺失、重置、过期及不一致证据归为 unknown。production 准入在 payload 构造前过滤这两类事件。
- 诊断区分解码推进、完整帧到达且解码增量为零、RTX-only 且完整帧增量为零、其他到包且完整帧增量为零、视频入包静止。完整帧诊断表达当前窗口计数，队列阻塞的具体原因需要进一步证据。恢复动作及 Rust 决策继续消费既有事实。

## 原日志回放

固定原件 `runtime-trace-1796197920201-1.jsonl`，2526 行、328 个原始 WebRTC 采样，SHA-256 沿用上一轮。直接执行修改后的 Projection 和诊断函数一次，详见 [trace-replay.json](trace-replay.json)。

| 指标 | 修前 | 修后 |
| --- | --- | --- |
| 同一 transport 的路径身份跳变 | 6 次 | 0 次 |
| 总字节累计回退 | 3 次 | 0 次 |
| 累计总字节与 transport 一致 | 详情缺失时口径切换 | 328/328 样本 |
| seq1339 的 3 秒 loss 覆盖 / loss | 1993ms / 1.24% | 3000ms / 5.66% |
| seq1367 的 3 秒 loss 覆盖 / loss | 1993ms / 0% | 3000ms / 5.65% |
| 75.747–77.765 秒供给诊断 | 原始字段人工关联 | 8/8 样本识别 RTX-only |

六个详情缺失样本的当前 RTT 继续保持未知，窗口 RTT 覆盖按实际可读样本计算。RTX-only 窗口累计 1487 入包、1487 RTX、完整帧 0、decode 0；`packetAgeMs` 延续含 RTX 的到包活性语义。

## 六维结果与验收范围

网络统计已保留同一路径的 loss 证据和 RTT 资格。恢复链维持原日志的 control 关键帧请求及随后关键帧解码事实，精确的远端请求响应绑定继续依赖发送侧证据。media supply 的主要等待已落到 RTX-only 且完整帧缺失；steady supply 沿用原日志 82.398 秒前台窗口 received/decode 各 4725、submit 4707。submit/present 长尾仍与供给停止窗口共同评估，帧供给 delta 为 received/decode 到 submit 差 18 帧；物理上屏证据保持平台能力限定。

本轮证明统计口径及诊断归因的修复效果。播放冻结、恢复时长和实际音频缓冲的改善由新构建设备短测验证：重启开发版后进行相同 Home 1440p60、锐度 3 的短测，对照冻结次数/时长、RTX-only 持续时间、received/decode/submit 差值及音频缓冲回落。

## 最小验证和收尾

- [定向测试](tests.txt)：5 文件、91 项通过，覆盖 Projection、StatsService、面板 fallback、运行时事件及 trace 准入。
- [lint](lint.txt)：`pnpm lint:fix` 通过；[类型检查](typecheck.txt)：`pnpm typecheck` 通过。
- 原日志单次回放：路径变化 0、字节回退 0、328 个总计数及逐样本总码率与 transport 差分一致，RTX-only 8 样本/1487 包断言通过。
- 最终 diff、证据结构/哈希、暂存内容保护和清理见 [checks.json](checks.json)、[manifest.json](manifest.json)。一次性逻辑通过 stdin 执行，本轮临时路径 0；保留必要证据和原日志归档。
