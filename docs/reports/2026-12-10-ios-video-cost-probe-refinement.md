# iOS 视频候选成本与探测修复

2026-12-10。用户确认实施后，三项修复已完成，真机收益待复测。M5继续保持方案阶段。

[RFC](../rfcs/2026-12-10-ios-xbox-video-pipeline-redesign.md) · [新日志分析](2026-12-10-ios-xbox-video-pipeline-trace-1796882156630-2.md) · [验收证据](../../dev-docs/validation/2026-12-10-ios-xbox-video-pipeline-m1-m4/cost-probe-refinement/README.md)

## 行为与边界

- **成本证据与探测分开**：确认成本失鲜后保留数值；正常准入要求新鲜证据，候选完成按冷启动/连续金字塔复用分桶，复用桶满两份后参与准入，超时复用样本仍计入成本。主动探测最多3对/125ms，窗口结束后冷却2s，额度在候选实际开始时消费。
- **恢复依赖真实工作**：source-only省略的候选保持无恢复信用；最低档恢复需要至少两份实际合格复用探测，距最近降档至少5s。持续最低档压力保留原降档时间；切场成本可采样，恢复资格要求可用输出。预算epoch/工作尺寸隔离旧成本，探测呈现再次检查本次成本、期限、身份与热/内存状态。
- **候选开销收紧**：保留一个command buffer，三个compute encoder合并为一个串行encoder，阶段间明确texture/buffer依赖。最多缓存一张解码源的完整CVMetalTexture映射，连续帧对复用前帧导入；三槽输出lease用固定占用位管理。完成回调直接派回render queue，完整成本先采样，GPU/编码/排队/回派诊断一次锁更新。
- **显示时钟分工明确**：DisplayLink物理timestamp用于相位，CPU回调接收时间用于250ms新鲜度。轻微领先CPU时间的物理采样仍可确认刷新率；逐tick继续只写固定小快照。

原帧固定提交机会、profile等待额度、实际年龄上限及800ms/s GPU吞吐准入继续约束候选。当前音频、会话和工程文件的其他聊天改动完整保留。

## 最小验证

| 验证 | 结果 |
| --- | --- |
| 生产Swift类型与正式XCTest定向冒烟 | 41项，0失败；新增7项覆盖未来相位/回调新鲜度、失鲜证据、探测额度与恢复、复用超时成本、旧成本隔离、实测呈现资格和热/等待保护。收尾补齐候选完成后的热/内存门禁，并通过同一组主机冒烟。 |
| 连续调度模型 | 30→60、60→120各180原帧，稳态各160/160生成；原帧容量与期限保护通过。 |
| generic iOS Debug build-for-testing | 25.584秒，退出0；xcresult为succeeded，errorCount=0。最后的纯Swift环境门禁由主机Swift 6编译/冒烟验证。11项现有告警留证；Xcode输出出现一次“exit code 0 without further output”，结果包确认工程成功。 |
| Apple M2 Pro真实GPU对照 | 9组BGRA静态/运动帧对、3组NV12运动帧对逐像素一致，NV12连续复用2次；切场取消、三槽lease释放和MetalFX固色参考通过。 |
| GPU局部耗时 | 单次探针8个暖态样本：GPU中位0.384→0.359ms，候选完成中位1.417→0.841ms，约下降40.7%。这是Mac局部证据，真机收益需串流复测。 |
| 会话、格式与收尾 | 会话边界、词条JSON语义和diff通过；其他聊天改动保留，必要摘要/探针归档，隔离临时目录按清单清理。 |

## 真机验收

新日志原帧稳态29.944FPS、生成8提交/8呈现与收益0.147FPS作为复测基线。使用同一Cloud30游戏、同网络、仅FG、平衡档复测至少90秒；核对probeAttempt/Completed/Qualified、candidateEvidence/Estimate/Encode/GpuQueue/CompletionDispatch、requiredAge/admissionCap及admissionReason，确认最低档恢复由真实完成证据驱动。

同时检查网络/恢复链、media/steady supply、原帧与生成帧实际呈现delta及submit/present P95/P99；输入、功耗和物理A/V继续真机验收。动态分辨率使用解码实际尺寸，Home60承载30帧内容专项按M5方案推进。

[本轮清理记录](../../dev-docs/validation/2026-12-10-ios-xbox-video-pipeline-m1-m4/cost-probe-refinement/cleanup.json)保留释放量、路径核验与保留项。
