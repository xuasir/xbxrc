# Xbox 自适应串流与 iOS 插帧 cadence 深入诊断

已确认生产准入策略存在持续拒绝机制：**源 RTP 固定30FPS、解码交付平均也为30FPS，只要交付间隔交替为1ms和65.67ms，冷启动与稳态后的300次判定均为0次准入。** 问题集中在源节奏学习与解码交付间隔的耦合。原日志尾段55个采样窗解码1621帧、插帧尝试0、cadence拒绝1599次，与这类准入锁死形态相符；每类拒绝的真实占比需要细分trace确认。

本轮直接分析代码与原始日志，运行逐字提取的生产Swift判定器。交付为诊断、可复核探针与处理建议，工程代码保持当前状态。

## 1. Xbox 自适应质量的处理前提

按用户明确的产品事实：网络改善时Xbox提高码率，网络恶化时降低码率。实际源尺寸也可能随远端质量策略改变。日志中的1440p与720p初始化观测作为实际输入状态处理，运行期升降档属于客户端需要持续适配的场景。

客户端应分别处理三个维度：

| 输入变化 | 对应处理 |
| --- | --- |
| 码率变化，尺寸/色彩/源时钟连续 | 保持源节奏置信度、帧历史与资源；继续原帧反馈和网络观测 |
| 源尺寸/有效色彩变化 | 退役跨格式帧对，重建对应图像历史；按工作尺寸更新资源，保持连续RTP时钟的节奏学习 |
| 交付变成批量/不均匀到达 | 保持有证据的源节奏；为当前帧对检查新鲜度、顺序与剩余呈现预算 |
| 持续源FPS切换 | 经有界窗口确认新模式，重锚目标时间轴并更新显示资格 |
| source/peer/scope退役或时钟断裂 | 清理相关候选、历史、时间轴和节奏基线 |

现有共享Rust协议与标准WebRTC网络反馈继续负责网络/远端质量控制；iOS插帧适配消费当前解码帧、RTP时钟及显示预算。

`preventResolutionDrops=true` 的现有含义是：逐帧Metadata发送副本在真实decode耗时超过10ms时压到10ms，并同量调整render时间；原始观测保留。尾段55个反馈样本真实decode最大3.719ms，归一化调整量均为0。这个设置在该段保持原始时间量级，动态码率仍可随Xbox远端策略变化。

## 2. 调用链与四个确定的机制

### A. `arrivalIntervalMs` 是解码交付间隔

[StreamingRenderWorker.swift:314](/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRC/Platform/Streaming/StreamingRenderWorker.swift:314)在`enqueue(RTCVideoFrame)`入口读取`CACurrentMediaTime`。`accept`把该值传给`interpolator.offer`，`offer`再取相邻值差。

这个边界已经经过libwebrtc接收缓冲、解码回调和帧交付；它同时包含上游批量释放、解码交付和线程唤醒的影响。RTP差值代表源媒体时间，两个时钟承担不同职责。

### B. 单帧交付误差参与源模式的连续确认

[StreamingFrameInterpolator.swift:70](/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRC/Platform/Streaming/StreamingFrameInterpolator.swift:70)要求30FPS交付间隔与RTP期望的误差≤18ms，60FPS≤11ms；连续匹配3次才返回模式。这里使用连续计数，机制上的滑动统计窗口尚未建立。

对固定3000 ticks的30FPS源，可通过的交付区间约为15.33—51.33ms。1/65.67ms或14/52.67ms交替均持续落在区间外。稳态保护又要求交付间隔>2ms；1ms交付会直接把matchingStreak清为0。随后每次仍为0，记录的activeMode可以继续保留30to60。

因此，这个门禁可以持续屏蔽全部生成机会，即使RTP源时间连续、平均交付率保持30FPS。

### C. 单个RTP跨度直接改变模式

[StreamingFrameInterpolator.swift:48](/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRC/Platform/Streaming/StreamingFrameInterpolator.swift:48)按当前一对帧的ticks判定30/60；1500→3000会立即把60FPS模式改成30FPS，下一对1500又改回60FPS，每次重新确认连续匹配。

在60FPS源间歇缺一帧的构造输入中，每四个交付间隔包含一次3000 ticks，生产判定器仅75/300次准入。源丢帧跨度与持续FPS变化需要分别辨认。另一方面，1500/4500 ticks交替的平均供给为30FPS，判定器返回的模式为60to120；它可以表示60FPS源存在间歇缺帧。这证明平均FPS和源媒体模式需要分别解释。

### D. 尺寸/元数据变化与所有时间类拒绝共用cadence计数

[StreamingFrameInterpolator.swift:297](/Users/guo.xu/Documents/code/games/xbxrc/iosapp/XBXRC/Platform/Streaming/StreamingFrameInterpolator.swift:297)在尺寸、格式、旋转或色彩配置变化时同时重置cadence与timeline，并记一次`.cadence`。后续RTP不匹配、刷新率不足、学习期和到达误差也都记`.cadence`。

显示快照的`activeMode`只在通过准入后写入，发生时间类拒绝时保留最后成功模式；它承担“最近成功模式”的含义。`lastPreparation`同样表示最近成功准备尺寸。当前两个字段适合历史锚点，实时判定状态需要补充独立字段。

## 3. 生产Swift探针结果

从当前生产文件逐字提取`StreamingFrameInterpolationCadence`及模式枚举，使用合成输入执行。探针保留当前逻辑、32位回绕运算和真实私有状态，结果未代替原日志逐帧重放。

| 场景 | 源时钟 / 平均交付 | 准入 / 判定 |
| --- | --- | ---: |
| 稳定30FPS | 3000 ticks / 33.33ms | 298 / 300 |
| 稳定60FPS，120Hz屏 | 1500 ticks / 16.67ms | 298 / 300 |
| 30FPS轻微交付抖动 | 3000 ticks / 25、41.67ms交替 | 298 / 300 |
| 30FPS批量交付，冷启动 | 3000 ticks / 1、65.67ms交替 | **0 / 300** |
| 30FPS批量交付，先稳态12帧 | 同上 | **0 / 300** |
| 30FPS略超现有阈值，先稳态 | 3000 ticks / 14、52.67ms交替 | **0 / 300** |
| 60FPS批量交付，先稳态 | 1500 ticks / 1、32.33ms交替 | **0 / 300** |
| 60FPS模式，每4个间隔含一次缺帧跨度 | 1500、3000、1500、1500 ticks，交付与源时间匹配 | 75 / 300 |
| 30FPS每40帧有一组批量交付 | 2/40个交付间隔异常 | 360 / 400 |
| RTP跨度非均匀、平均供给30FPS | 1500、4500 ticks，与源时间匹配 | 148 / 300，返回60to120 |
| 60FPS源、60Hz屏 | 显示能力门禁 | 0 / 300，符合能力约束 |

每40帧仅一组批量交付的输入中，2个异常间隔带来4个拒绝，包含重新累计匹配的额外损失。均匀到达样本则仅承担起始2次学习成本。

[探针源码](cadence-probe.swift) · [全部输入、状态转换及结果](analysis.json)。首次探索断言对缺帧模式的准入次数假定过严，调整该断言后定向复跑一次；生产判定源码保持原样。

## 4. 原日志尾段对照证据

范围为seq763—1145，北京时间13:28:27.207—13:29:22.855，显示单调时钟跨度55.644秒。

| 维度 | 尾段证据与判断 |
| --- | --- |
| 网络健康 | 55个RTC窗口；RTT P50/P95 98/114ms、jitter P95 32ms，视频包丢失13、接收3973，窗口累计丢包率约0.33% |
| 恢复链 | renderEpoch=2、surfaceRevision=6保持；本文件的一次显示恢复位于此前。尾段监督样本stable=51、unknown=3，decodePressureSustainedMs均0；深层ReferenceChain/RecoveryLedger仍缺独立锚点 |
| media supply | 解码增量1621，最小单窗增量20；反馈真实decode P95 3.697ms、最大3.719ms |
| steady supply | 55/55窗口持续正供给，约29.13FPS；逐帧到达均匀度需要RTP/交付delta记录 |
| submit/present长尾 | 末尾原帧提交→GPU完成P95 7.502ms、提交→实际上屏P95 30.417ms；最近全部显示间隔P95/P99 66.673/133.346ms；中间帧最近生成GPU P95 3.092ms、上屏P95约40.470ms |
| 帧供给delta | cadence拒绝+1599，生成尝试+0，上屏中间帧+0；ingressCoalesced+0、mailbox overwrite+1 |

尾段uniformBuildCount保持5、intermediateTextureCreateCount保持6、cacheResetCount保持1，呈现资源表现稳定。输入合并、GPU过载及频繁呈现资源重建的证据弱，时间类准入应优先取证。源尺寸在仅进入offer而未绘制的候选中的连续变化，仍需专门的源格式事件确认。

全文件3787次cadence拒绝包括所有格式与时间类原因。已确认的生产机制具有复现证据；每种机制在原文件中的占比仍属于待补仪表的结论范围。

## 5. 针对性处理建议

1. **源节奏独立学习**：依据有界RTP间隔窗口、回绕/连续性及持续模式证据建立30/60模式；把整数倍跨度作为缺帧候选，持续窗口确认真实FPS变化。交付抖动作为单独事实。
2. **当前候选独立准入**：保持latest-only；检查同一scope、兼容图像历史、RTP帧对跨度、前原帧身份、当前剩余deadline及已测生成/超分/绘制预算。批量交付下保留可用机会，过期候选按具体原因退役，原帧及时接管。
3. **动态质量分层退役**：码率变化保持节奏状态；尺寸/有效色彩变化清理跨格式帧对与图像历史，连续RTP时钟沿用已确认源模式；实际工作尺寸改变时准备对应资源。GPU压力守卫继续使用本地处理成本与deadline事实。
4. **补可定量复盘的trace**：每1Hz输出cadence子原因计数、RTP/交付delta分布、匹配/失配计数、源模式置信度与刷新率；源格式变化输出前后尺寸/色彩、历史退役原因。原帧与中间帧继续各自记录生成、超分、提交与实际呈现边界。

必要子原因包括：historyChanged、clockDuplicate、clockDiscontinuity、sourceGap、modeLearning、modeChanging、displayRateInsufficient、deliveryIrregular、candidateStale和budgetInsufficient；当前统一cadence总数继续保留，细分计数用于配平。

诊断采用有界聚合与状态变化事件，保持trace预算。原帧实际反馈继续发送，合成帧沿独立本地诊断口径。原帧与中间帧共同约+16ms的目标偏差接续校准，并与节奏准入分别验证。

验收重点为：码率阶跃、同源尺寸变化、30/60持续切换、批量交付与偶发缺帧时的模式保持/恢复，候选退役及原帧优先行为。实际总FPS、显示间隔、原帧延迟和网络恢复共同评估；每个生成候选使用现有有界前瞻与有效deadline。

## 6. 验收与归档

本轮完成生产判定器11种输入的最小探针、原始trace关键窗口核对和源码指纹保护核对。源码按当前工作区状态逐字提取，运行时工程文件保持原值。最终保留本文、探针与机器可读结果；临时编译产物、module cache和一次性输出按本轮隔离路径清理。

最终证据核对 **PASS**。临时目录已删除，清理 29.27MiB，剩余本轮临时路径0，可用磁盘约 32.58GiB。保留3份最终证据与用户原始日志。
