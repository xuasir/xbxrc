# 12 月 7 日短游玩日志复核

本次短测完成了缓冲请求、日志保真、连续前台供给与退出清理的实机取证。平均播放接近 60fps，同时捕获一次 693ms 冻结和首帧 406ms 上传调用长尾。停顿改善幅度与闪烁像素来源继续待验。

## 样本与资格

- 构建：Browser/debug，`bd2dda9f`，工作区 clean；日志指纹见 [facts.json](facts.json)。
- 原运行日志：北京时间 13:46:30.528–13:53:07.106，2287 行；包含界面和一次 Home 会话。
- 导出的会话：1920 行，开始 13:51:10.519，清理完成 13:52:40.532。归档 [export.jsonl.gz](export.jsonl.gz) 保留原始导出内容。
- 配置：2560×1440、目标 60fps、WebGL2/USM 锐度 3、Browser WebRTC，Reader/Render 为 worker-direct。
- 连续前台稳定配置段：13:51:36.052–13:52:40.120，共 64.068 秒；65 份健康记录，发布覆盖 99.24%，有效媒体覆盖 99.50%，六维段级门均 PASS。该门覆盖持续供给资格，短时异常另列。
- [全文件健康报告](production-health.json)和[导出健康报告](export-health.json)总体均为 `INSUFFICIENT_EVIDENCE`。分析器同时纳入启动能力窗口及旧 dev 的每秒一个 250ms 区间，旧区间覆盖约 25%；稳定配置段按 productionBucket 独立计算。总体时间存在交叠口径，本文采用独立 64.068 秒段，避免双计。

下文 seq 均指原运行日志；导出行通过 `sourceSequence` 精确对应。

## 停顿与闪烁

首帧 seq546 的新窗口峰值保存了 sequence=1、startup=true 的完整元组：Reader 首次等待 2949ms，交接约 51ms，consume 约 407ms。seq520 的 CPU draw/upload 留存最大值均为 406ms；CPU submit 最大 1ms。这支持继续调查首帧纹理上传、驱动调用与冷启动成本。首次 Browser 呈现里程碑表示底层视频呈现，canvas 的首帧上传有自己的完成时间。

播放约第 9 秒出现独立冻结：

| 原 seq | 时间 | 视频入包 / 收帧 / 解码 | 其他事实 |
| --- | --- | --- | --- |
| 720 | 13:51:44.370 | 8 / 8 / 8 | 开始稀疏 |
| 725 | 13:51:44.621 | 0 / 0 / 0 | 251ms 窗；音频入包 3，补偿 5760 samples |
| 732 | 13:51:44.872 | 0 / 0 / 0 | 253ms 窗；音频入包 0，补偿 12000 samples |
| 745 | 13:51:45.116 | 530 / 12 / 12 | freeze +1、持续 693ms；PLI +0、关键帧 +0 |
| 801 | 13:51:47.138 | 同帧峰值发布 | Reader 等待 693ms、供帧间隔 695ms、交接约 3ms、consume 0ms |

该窗口 RTT 12–14ms，getStats 用时 0–1ms，统计持续推进。音视频到达和视频帧供给共同出现空洞，优先调查远端发送、网络到达及 Browser 接收执行域；精确系统触发点需要逐包到达与调度证据。异常簇持续 4283ms 表示异常观察和恢复确认范围；真实 Browser freeze 为 693ms。

13:52:16 附近另有一次 Reader 等待 129ms、供帧间隔 130ms，窗口峰值 seq1606 完整留存。短测内仍有明显长尾，停顿改善的前后幅度需要同环境对照。闪烁像素来源和物理上屏继续依赖实机观察。

## 新采集的有效性

**诊断所需信息已足够，系统根因和像素闭环仍有能力缺口。**

- 导出序号 1–1920 连续；首行是会话专用 header，其余 1919 行与原运行日志的事件、字段、源时间和身份逐行一致。
- 71 份健康记录、257 份 RTC 采样、62 份帧供给记录、88 份异常样本、29 个独立窗口峰值。693ms 的最强播放峰值实际入选，保留 read/transfer/consume/ACK 时序；第一异常窗口留存前 4789ms、后 10000ms，59 份样本，partial=false。
- 所有 producer 和 backend 丢弃、关键丢弃、超时、缺回执、IO 失败均为 0；退出全部排空。共享运输 2054 条 / 1312 批，较逐条 RPC 减少约 36.12%；峰值 23 条 / 39497B。
- 视频 `jitterBufferTarget=0` 回执为 applied。254 个有效 RTC 区间的实际视频驻留中位 5.02ms、P95 8.63ms；浏览器 minimum/target 统计均值约 33.52ms，各字段保留自身语义。
- 64 份 renderTelemetry 的源时钟均为 RTP；manifest 共 8 份。多数源帧率估算约 58.82–62.5fps，冻结恢复和后续时钟扰动出现瞬时低估，实际供给按计数差分解释。
- Render collect 共 61ms / 665 次，历史单次峰值 1ms；这是快照聚合范围。完整 Main 编码、复制、RPC 与 GC 成本继续需要独立分布。

能力缺口：全部 Main 长任务关联标记 unavailable；当前 Reader 在 Worker，Main 读等待关联计数按合同为 0。VideoFrame timestamp=0、duration 缺失，媒体年龄与两帧交付预算保持 unknown/50ms。GPU 精确 duration unavailable；63 次 fence 完成样本上界最大约 9ms，属于低频完成旁证。物理 scanout、像素探针及 Browser 内部逐帧真实解码完成时刻继续缺证。Browser 的 ReferenceChain、cleanAnchorCommitted、DisplayStable 与 NACK 有效率按能力标记 unsupported。

## 游玩表现：六维结论

| 维度 | 本次事实 |
| --- | --- |
| 网络健康 | RTT 中位 14ms、P95 18ms、最大 20ms；累计视频丢包约 0.0254%。短时到达空洞单独留证。 |
| 恢复链健康 | 全会话 PLI 2、NACK 39、关键帧 7，freeze 1 次；冻结后普通帧供给恢复，连接持续 connected。Native 恢复闭环保留 Browser 能力资格。 |
| media supply | 稳定段接收/解码均 59.129fps；全会话累计 received=decoded=3813，Browser dropped=0。 |
| steady supply | 稳定段 videoPresent 59.114fps、rendererSubmit 58.927fps；rVFC 49.864fps 与 588 次多帧推进合批共同解释回调节拍，真实物理呈现仍缺证。 |
| submit/present 长尾 | 冻结窗提交年龄最大 615ms、视频呈现年龄最大 622ms；末 256 帧 read→submit P95/P99=1/2.5ms，提交间隔 P95/P99=24/31ms，最大 43ms。首帧上传 406ms 独立保留。 |
| 帧供给 delta | 稳定段 received/decoded=3784、videoPresent=3783、read/delivered/submit=3771；计数采样端点存在差异。终态 Worker read3817、overwrite31、delivered/ACK3786，精确配平；heldFrames/GPU 对象归零。 |

冻结后音频自适应 target 升至 480ms，实际缓冲约 447–469ms 维持十余秒；40ms 提示获 applied，5 秒观察后 neutral 并恢复，随后自适应缓冲逐步回落，退出前约 57.69ms。这段声音响应拖尾值得与画面冻结一起验收。

应用侧 activeDeviceId 全程 null。输入 Worker 队列正常排空，反馈过期/截止失败均 0；实体手柄短按、释放及 input-to-photon 继续待实机验收。鼠标退出操作配对完整，用时 438ms，清理完成并 flush。

建议优先复现一次相同配置的音视频断供，联合留存系统网络到达和执行域调度；同时检查首帧纹理上传冷启动。闪烁采用发生时刻对应的实机画面证据。

## 最小验证与清理

本轮执行一次摘要分析、一次运行日志六维报告、一次实际导出报告；逐行源映射、序号、归档哈希及关键锚点作最终冒烟。业务源码写入 0，构建/测试/截图导出进程创建 0，临时目录和一次性脚本文件创建 0。保留本目录最终摘要、诊断、压缩原件与检查清单；原日志保持原样。最终检查见 [checks.json](checks.json)。
