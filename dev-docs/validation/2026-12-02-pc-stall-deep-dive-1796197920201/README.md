# PC 视频断供、RTX恢复与统计身份追查

2026-12-02，接续[首轮六维分析](../2026-12-02-pc-log-review-1796197920201/README.md)。**大停顿中的持续视频入包包含一段完整的RTX-only窗口，画面停顿已定位到新视频供给与接收恢复等待；同时复现了候选对身份丢失和累计字节口径切换两个统计缺口。**

原始trace仍为`runtime-trace-1796197920201-1.jsonl`，2526行，macOS Home、1440p60、锐度3。沿用上一轮完整gzip和哈希，本轮读取同一冻结样本，源码保持现状。数值见[findings.json](findings.json)，最小原始字段见[evidence-anchors.json](evidence-anchors.json)。

## 1. 停顿的直接证据

| 单调钟窗口 | 视频包 / RTX包 | 完整帧 / 解码帧 | 音频 | 定位 |
| --- | --- | --- | --- | --- |
| 53.572–54.580秒，1.008秒 | 0 / 0 | 0 / 0 | 51包，丢包和concealment增量0 | 视频单独断供；发送暂停与选择性路径损失的责任分配待发送端证据 |
| 74.488–75.497秒，1.009秒 | 74 / 0 | 0 / 0 | 2包、concealed samples增加46357 | 音视频到包共同下降，发生明显媒体供给中断 |
| 75.747–77.765秒，2.018秒 | **1487 / 1487** | **0 / 0** | 100包，音频恢复 | 全部新增视频包来自RTX重传；新完整帧持续缺失，恢复等待继续 |
| 77.765–78.519秒，0.754秒 | 296 / 65 | 16 / 4，关键帧2 | 38包 | 新视频包重新到达，完整帧和解码恢复，源降到720p |

RTX-only窗口的8个原始采样逐条满足`packetsReceivedDelta == retransmittedPacketsReceivedDelta`；`lastPacketReceivedTimestamp`固定为`1796197996343.425`，`framesReceived/framesDecoded`均停在2168，assembly和processing时间增量为0。seq1378开始原始包时间重新推进；seq1393首次恢复完整帧和关键帧解码。当前样本中扣除重传的入包估计为0，这一分解与原始时间戳、完整帧计数互相支持。

首轮“到包恢复后仍无完整帧”的定位进一步细化为RTX-only修复阶段。解码器开始消费后的首批4帧平均9.826ms，下一批46帧平均2.201ms；Worker在停止窗口持续ready，snapshot age约1–2ms、交接计数稳定、覆盖数保持2，随后随新帧继续提交。主要等待落在完整可用视频帧形成之前。

## 2. 已复现的候选对身份缺口

原trace的transport始终记录同一`selectedCandidatePairId`，`selectedCandidatePairChanges=1`代表初始选择。候选对详情在45.255秒、75.497–76.252秒、86.336秒分别缺失，共6个250ms采样。

代码链：

1. [StatsService.ts](../../../src/player/app/stats/StatsService.ts:729)只返回state=succeeded的候选对详情；transport仍携带选定路径ID。
2. [browser-stats.ts](../../../src/player/app/stats/browser-stats.ts:179)从详情`pair.id`产生`statsCandidatePairId`；详情缺失时路径身份变成undefined。3s网络窗口按该字段筛选loss、RTT、jitter和RTX样本，覆盖被拆成详情有值/缺值两组。
3. [browser-runtime.ts](../../../src/streaming/runtime/browser-runtime.ts:2063)将上述身份投影为supervision的pathId；[quality.rs](../../../crates/xbox-streaming/src/session/recovery/quality.rs:100)在pathId变化时重置质量状态和RTT基线。

直接执行当前`BrowserStatsProjection`回放全部原始采样：**现状出现6次路径身份变化；保留transport现有路径身份的候选投影出现0次变化。**候选回放仅保留已记录路径ID，缺失RTT继续为未知。结果见[projection-replay.json](projection-replay.json)。

| 原始时点 | 当前3s loss覆盖 / loss | 保留路径身份后的覆盖 / loss |
| --- | --- | --- |
| seq1324，75.747秒 | 502ms / 14.45% | 3000ms / 4.59% |
| seq1341消费seq1339，76.504秒 | 1993ms / 1.24% | 3000ms / 5.66% |
| seq1369消费seq1367，77.512秒 | 1993ms / 0% | 3000ms / 5.65% |

这三个值分别受到窗口覆盖和样本分组影响；修正保留相同路径的完整丢包证据。实际监督消费事件seq1315/1341/1369与现状回放一致。RTT缺失期间的覆盖仍为1993ms等实际有效值，保持证据资格。

trace的故障窗口网络状态从warning进入unknown；稍后RTT基线由故障前约16.007ms重新建立为58.642ms。该统计缺口已确认影响网络诊断和质量监督；画面停顿的直接证据是原始供给停止与RTX-only恢复等待。

## 3. 已复现的累计字节口径切换

[browser-stats.ts](../../../src/player/app/stats/browser-stats.ts:186)当前`inboundBytesTotal`优先候选对字节、再回退视频字节。候选对详情缺失时，transport的累计字节仍然可读并持续增长，投影却切换为较小的视频累计值。

| 原始时点 | 投影累计字节回退 | 同一transport真实累计 |
| --- | --- | --- |
| seq431，45.255秒 | 22722526→21871796 | 22944235 |
| seq1313，75.497秒 | 88738646→84511711 | 88740938 |
| seq1601，86.336秒 | 92665082→88076386 | 92699502 |

三次回退来自同一口径切换，复算见[byte-counter-scope-replay.json](byte-counter-scope-replay.json)。Rust对累计差值采用saturating处理，这个回退会抹掉一部分进展或在恢复详情时制造补跳；本样本的包增量和局部stall仍让关键帧动作执行。建议总下行累计优先绑定transport，视频字节独立保留自己的口径。

## 4. 恢复动作、降档和反馈归属

- seq1346，76.568秒：应用执行一次keyframeRequest。[ControlChannel.ts](../../../src/player/protocol/channels/ControlChannel.ts:62)发送Control DataChannel的`videoKeyframeRequested/ifrRequested`；返回sent表达浏览器接受发送。
- seq1362/1367：Browser公开RTCP PLI分别增加1，RTX-only窗口NACK增加28。应用control请求与RTCP PLI分别拥有自己的通道和计数。
- seq1393，78.519秒：两个关键帧解码成功，距control动作1951ms；seq1452的效果观察在约4秒后返回`improved/freshVideoRecovered`。远端响应与某一次请求的精确绑定仍缺证。
- 源降为720p时，应用quality/SDP降档动作计数0，运行peer/renderer代次持续1。实际源尺寸变化来自发送侧输出；发送端GCC、encoder或其他远端策略的具体归因需要对应事实。
- `preventResolutionDrops`在停止前为effective=true，反馈发送P95约10.5–11ms、队列为空。首停顿前expired/deadline miss均0；大停顿时仍为此前累计expired12/deadline miss3，新增0。64.3秒的输入缓冲受阻早于大停顿约10秒，反馈随后持续发送；远端依据反馈调整的关系需要发送侧证据。

## 5. 现有诊断的语义与下一步

`packetAgeMs`当前表达**所有视频包的活性，包含RTX**。RTX-only期间值为0，与当前字段定义一致；新视频供给需要完整帧推进、RTX分解与原始包时间共同判断。`local_stall.rs`将“视频包持续推进、decode和submit停止”归为decode，其观测集合覆盖接收组帧/关键帧等待；本轮关键帧动作符合恢复链，归因名称需要更精确。

建议按以下边界继续：

1. **优先修候选对身份与累计字节口径。** StatsProjection以当前transport选定路径ID保持身份，候选对详情提供有资格的RTT/地址/状态；累计总下行始终沿transport。保留未知指标和真实路径切换的重置。
2. **补齐RTX-only与完整帧恢复观测。** 在现有Browser统计/健康合同中并列记录总入包、重传、完整帧和decode推进；将接收恢复等待与“完整帧已到达、decode停止”分别归因。关键帧动作、观察期限和公共Rust监督沿现有主线继续。
3. **以同一路径的短测确认收益。** 现有82.398秒窗口received/decode4725、submit4707；主要长尾仍与供给停止重合。物理上屏、Native ReferenceChain和逐NACK有效/late/skipped/expired保留能力限定。先修统计资格，再用一次Home同档短测对照视频单独停顿、RTX-only持续时间和音频缓冲回落。

音频40ms提示的reduce→neutral→restore闭环保持首轮结论；hint原值在同一接收器保存并恢复，minimum自适应升高后的实际缓冲仍需设备证据。网络统计修正的收益与播放实际收益分别验收。

## 最小验证与清理

本轮完成两项针对不同问题的当前Projection回放；原始统计与监督消费事实、RTX分解、源哈希和57个seq锚点做一次最终冒烟，见[checks.json](checks.json)。本轮一次性脚本均通过stdin执行，临时路径创建0、剩余0；保留分析、最小证据和上一轮完整gzip归档，磁盘空间见[manifest.json](manifest.json)。
