# PC 最新日志分析

2026-12-03。主机 Browser 串流稳定段接近 60fps；短时音视频共同断供造成冻结和源分辨率下降。音频完整窗口、保护性 restore、冷却与再次 reduce 均已取得运行证据。整体稳定性门禁为 FAIL。

## 样本与边界

- [原日志](../../../runtime-logs/runtime-trace-1796285635404-1.jsonl)：北京时间 16:13:55.404–16:17:53.534，238.130 秒、2012 行、4,326,729 字节。[冻结副本](trace.jsonl.gz)，原件 SHA256 `12204eb40ff34c543f9290821d33f053d9445a590b054654624a67e873fa01aa`。
- schema v3/dev，预算 notice 为 0；212 条原始 WebRTC 样本、63 个健康桶、53 条渲染遥测、51 条 Reader 供给快照。详细统计见 [trace-summary.json](trace-summary.json)、[facts.json](facts.json)。
- 一次 Home 会话 `301F9637`。运行构建为 macOS Browser debug、Git `78c181d7`、workspaceDirty=true，源码指纹 `66b9d8c0753adc81037f334fa9580048f2013fc2d1034005c55fec059f3ac51d`；该指纹记录运行构建身份，当前工作区与运行构建的逐文件对应关系留待专门核验。
- 请求 2560×1440、60fps，WebGL2、USM quality、锐度 3、Worker direct。会话生命周期 62.953 秒，其中原始媒体计数窗口 53.163 秒。源变化前后的配置段分别评估。

## 六维健康

| 维度 | 本轮事实与判断 |
| --- | --- |
| 网络健康 | 有效 RTT 样本均值 13.45ms、P95 20ms、峰 28ms；累计视频丢包 448/(91305+448)=0.488%，RTX/received=0.913%。短时共同断流后视频 jitter 峰 78ms，seq1205 单窗新增视频丢包 159、音频丢包 49。稳态 RTT 良好与突发断供分别保留。 |
| 恢复链健康 | 6 次冻结累计 3.399 秒，最长 1.856 秒；RTCP 累计 NACK 74、PLI 2、FIR 0，关键帧解码 13。应用另执行一次 ControlChannel keyframeRequest，随后登记 freshVideoRecovered/improved、healthyLongWindow。 |
| media supply | 累计完整帧/解码均 3050，平均解码约 3.48ms。最大异常先音视频入包中断，再视频到包且完整帧为 0，恢复后出现关键帧与持续解码。 |
| steady supply | 末 15.624 秒健康桶 received/decode/videoPresent 均约 59.14fps，submit 58.88fps，callback 53.89Hz。源 RTP 节拍约 60fps。回调合批与呈现推进共同解释 callback 频率。 |
| submit/present 长尾 | 最后健康桶的 256 帧留存提交间隔 P95/P99=22/41ms；历史最大提交间隔 1862ms、提交年龄峰 1550ms。末 Reader 收帧→提交 P95/P99=1/1ms，read→submit=1.5/5.5ms；本地收帧后的处理保持较短。 |
| 帧供给 delta | 同一会话 summary 终点 received/decode=3050、read=3046、submit=3040；Reader overwrite=6，stale drop、submit failure 均 0。该终点 decode→submit 差 10；随后停机快照累计 read=3057、delivered=3051，分别记录终点资格。videoPresent 3056 是独立浏览器呈现代理计数。 |

首次连接到首入包/首解码/首关键帧解码均 263ms，到首呈现 481ms。Browser 物理 scanout、精确 GPU timer 与 Native ReferenceChain 为能力限制项；末 GPU fence 完成上界 8ms、timeout 0，现有证据支持应用提交与浏览器呈现代理。

## 最大冻结时间线与定位

关键原始行见 [evidence-anchors.json](evidence-anchors.json)。

1. seq1177–1200，采样时钟 177951–178959ms：连续 1008ms 音频入包为 0，视频共 34 包，其中后 753ms 视频包为 0；完整帧/解码停止，音频补偿增加 43642 个样本。
2. seq1190，16:16:54.347：音频观测中的 buffer 指标缺失、完整窗口重置，监督以 `audioObservationUnavailable` 执行 restore，回执 applied，原提示值为 40ms。
3. seq1205–1226：接续 757ms 视频共到包 999 个，完整帧/解码均 0；第一窗 RTX 112、NACK 增量 50、PLI 增量 1，视频丢包增量 159、音频 49。seq1216 完整音频窗覆盖 1008ms、补偿比例 61.19%、短窗峰 100%，进入 5 秒 retryCooldown。
4. seq1217→1220→1221，16:16:55.344–55.346：decode 无进度约 1550ms，监督计划并执行一次控制通道 keyframeRequest。
5. seq1230，16:16:55.758：完整帧/解码增量各 10、关键帧增量 1，登记最长冻结 1.856 秒。seq1329 经 3 秒覆盖判断 freshVideoRecovered/improved；seq1641 结束恢复 epoch。

高置信度定位为媒体入包与 Browser 完整帧供给阶段的短时中断。远端发送、本地网络栈、系统调度与 Browser 接收缓冲的具体责任需要系统或远端同步证据；控制请求与关键帧到达存在时间关联。

源尺寸实际变化：seq442 的 1440p → seq1245（16:16:56.264）的 720p → seq1698（16:17:12.897）的 1080p → seq1833（16:17:17.427）的 1440p。输出持续 2560×1440，720p 源持续约 16.63 秒。`preventResolutionDrops=true` 与实际源降档同时存在，远端响应与分辨率反馈效果需要接续核对。

## 音频恢复效果

- seq928，16:16:44.300：第一次 reduce，40ms 提示回执 applied。实际 buffer 323.57ms，约 6 秒后 seq1090 记录 improved（183.57ms），seq1114 降至 98.46ms。
- 最大断流期间 seq1190 保护性 restore；seq1216 记录 5 秒冷却，恢复健康资格后 seq1452（16:17:04.381）第二次 reduce。seq1640（16:17:11.409）记录 improved，实际 buffer 188.46ms，末健康桶 119.17ms、target/minimum 100ms，完整 1007ms 窗补偿为 0。
- 原始有效音频 buffer 样本均值 160.99ms、P95 327.42ms、峰 330ms；累计补偿样本 71695/2562240=2.798%，补偿事件 9、音频丢包 54。末段回落与全会话高缓冲分别保留；40ms 为 receiver 提示，实际驻留和 target 由日志另行观测。
- 完整窗口、健康资格、保护恢复、冷却和再次尝试已经留证。单轮最多三次尝试的上限分支、提示写入后的完整 getter 回执和实际可听延迟继续待验。

## Browser 渲染与恢复能力资格

53 条渲染遥测的 trackingSource 均为 videoFrameCallback，RTP 源估计均值 59.60fps、范围 55.56–62.50fps。会话终态 callbackGap=11、presentedJump=442，renderTelemetry 汇总 callbackGap=12（记录窗口端点分别保留）、dropped-like=448；最大回调间隔 1850ms。renderCause 为 renderStable 51 次、frameDeliveryLimited 2 次，独立 renderBackpressureChanged/renderFrameDropped 事件为 0。presentedFrames 多帧推进与回调稀疏需联合解读。

Native 结构化事件按既定顺序检查：pictureRecoveryTransition、pictureRecoveryBlockerObserved、videoIngressTermination、firstFrameLatencyObserved、h264InspectionObserved 均为 0；cleanAnchorCommitted、DisplayStable 及 Native request sent/response/decoded 链为缺证。Browser 已观察应用关键帧请求实际执行、关键帧解码与新视频恢复。Native 请求合并/抑制、NACK 有效/迟到/跳过/过期、建链成功率、repairability 持久化和综合恢复评分均为能力资格待补；脚本零值保持空证据含义。

## 门禁与退出

[production-health.json](production-health.json) 和 [browser-behavior.json](browser-behavior.json) 的严格命令各执行一次，exit2、总体 FAIL：首 1440p 段存在持续约 3 秒源供给/呈现不足与提交延迟。恢复后的 720p、1080p、1440p 配置段六维分项均 PASS，单段时长分别 15.876、5.041、2.891 秒，持续验收资格为 INSUFFICIENT_EVIDENCE。脚本的 steadyDurationMs=105451 包含 dev/production 重叠窗口，本文使用 observationEpoch=1 的独立配置段，总计 53.799 秒。

[receive-feedback.json](receive-feedback.json) exit0、空证据 PASS，按 Browser Native ReferenceChain unsupported 限定。seq1940 输入队列释放、中性状态 accepted；seq1941 Render stop acknowledged、GPU 对象及 heldFrames 归零；seq1955 powerOff 清理 completed、producer flushed，seq1972 页面卸载补充清理 completed。菜单 operation 结果 cancelled，运行资源清理结果为 completed，远端设备实际关机由设备状态确认。

producer/backend 丢弃、失败、超时及 ackMissing 均 0；末尾 traceFlush 到 seq1972，日志运输与退出清理健康。

## 下一步与最小验收

优先追查 16:16:53–16:16:55 音视频共同断流、恢复到包后的完整帧缺口及远端分辨率降档。保持当前设置，接续至少 90 秒连续前台主机样本，记录可听断续时间，联合核对音频 buffer 回落、保护恢复、源分辨率、冻结和六维健康。

本轮仅分析与证据归档。四个分析脚本各运行一次，一次最小校验覆盖 JSON 解析、seq 连续、冻结快照与原件哈希、关键计数、报告链接及清理记录；见 [checks.json](checks.json)、[manifest.json](manifest.json)、[cleanup.json](cleanup.json)。本轮临时创建清单为空，原日志、压缩证据与最终摘要保留。
