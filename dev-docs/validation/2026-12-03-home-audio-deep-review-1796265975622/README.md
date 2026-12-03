# Home 音频补偿、缓冲驻留与恢复策略专项分析

2026-12-03。当前证据指向三层连续问题：短暂媒体到达扰动引发音频补偿，浏览器随后维持较高的自适应缓冲，应用的降缓冲提示在一次轻微丢包后撤回并耗尽当前身份的尝试资格。优先完善音频监督的完整窗口、撤回门槛与扰动后重试资格。用户电脑使用 Wi-Fi，Xbox 使用有线，两端跨局域网；本轮建议以现有接入条件和应用侧恢复为前提。

## 范围与度量

复用[前轮冻结原件](../2026-12-03-pc-log-review-1796265975622/trace.jsonl.gz)、[总分析](../2026-12-03-pc-log-review-1796265975622/README.md)及[Home 六维分析](../2026-12-03-home-stream-deep-review-1796265975622/README.md)。原件 SHA256 为 `b12e2b806d4fd56a5ec02423f9f27fa74e51252650c7515a2e27ebf1b892c9cb`。专项计算见 [audio-facts.json](audio-facts.json)，包含232份原始音频样本、231份有效差分、58份监督消费对齐、动作及反事实资格证据。音频身份/peer/播放代次保持同一组，只有首个样本复位，最大采样间隔254ms。

`jitterBufferMs = ΔjitterBufferDelay × 1000 / ΔjitterBufferEmittedCount`，表示该窗口已输出音频样本的平均抖动缓冲驻留时间；target/minimum 使用同一分母。窗口算术均值、按 emitted 加权均值与末窗口分别列示。样本分位数描述约250ms窗口均值的分布。`concealedSamples / totalSamplesReceived` 描述补偿比例，补偿时长按 Opus 48kHz 时间轴换算，每48个样本折合1ms；双声道沿同一采样时间轴计数。

`totalSamplesReceived` 包含补偿推进，包数与实际媒体供给需要联合读取。seq4274只有2个音频包，totalSamplesReceived仍增加12000，补偿增加4986。因此约48k samples/s及播放 ready 表达播放管线推进，线上的正常音频供给由 packet delta 与补偿事实共同验证。

## 播放路径与启动补偿

本次为 Opus 48kHz/双声道、`enableAudioControl=false`、`route=direct`。一个既有 HTMLAudioElement 绑定远端 MediaStream，AudioEffectsService 仅管理音量及播放生命周期。Web Audio 图只在音量控制或单声道请求时启用。本次 ready 后 track live/unmuted、generation=1、recoveryAttempts=0；音频状态与源码共同支持直接播放路径保持连续。

源码锚点：[PlaybackService](../../../src/player/app/media/PlaybackService.ts:216)、[AudioEffectsService](../../../src/player/app/media/AudioEffectsService.ts:191)、[音频差分/摘要](../../../src/player/app/stats/audio-stats.ts:45)。本轮重点落在浏览器接收缓冲及其监督政策，系统输出设备延迟继续保留为待测项。

首次 ready 事件seq3138采用最近原始样本seq3132，sampledAt=337029ms。以该可观察基线拆分：

| 计数范围 | 补偿样本及时间等价 | 比例与事件 | 音频 lost |
| --- | --- | --- | --- |
| 启动至首次 ready 的统计基线 | 5280，约110ms | 2个事件，包含启动补偿 | 3包 |
| 基线之后57.712秒 | 20413，约425.27ms | 0.737%，11个事件 | 6包 |
| 其中三次主要扰动的4个窗口 | 16045，约334.27ms | 占 ready 后全部补偿78.6%，3个事件 | 0包 |
| 其余225个采样窗，56.705秒 | 4368，约91ms | 0.161%，8个事件 | 6包 |

启动基线来自 ready 发布时已存在的最新样本，边界精度约为一个250ms采样窗。全日志累计25693/2800320=0.918%，该值同时包含启动补偿与后续扰动。补偿样本时间等价用于衡量播放期限损害，实际听感由PLC生成内容、音频内容和输出设备共同决定。

三次主要扰动处的 lost delta 均0，随后有正常或突发补送，说明播放期限受损可与最终包计数完整同时发生。Wi-Fi、公网路径、Xbox发送时序及浏览器内部调度均保留归因资格；音频 RTP 到达时刻及源发送证据可以进一步定位。

## 从短补偿到持续高驻留

| 时段/锚点 | 音频实际驻留 | 有效 target/minimum 与补偿 |
| --- | --- | --- |
| 首次主要扰动前12.097秒，seq3145–3458 | 窗口均值51.21ms | 约40–74ms，2包lost对应的补偿已包含在本段 |
| 扰动A，seq3471→3479→3484 | 50→158.33→210.83ms | 单窗6629样本约138.10ms补偿，target/minimum升至220ms |
| A恢复后、提示前3.528秒，seq3484–3584 | 均208.11ms | 补偿0、lost0，驻留维持高位 |
| 40ms提示后前24窗，6.048秒 | 均175.88ms | 实际target/minimum100ms，补偿0.137% |
| 后48窗，12.096秒 | 均151.50ms | 实际target/minimum100→80ms，补偿0.139% |
| 提示末24窗，6.048秒 | 均108.21ms | 实际target/minimum80ms，补偿0.299% |
| 扰动B，seq4274→4285→4289 | 114.29→110→227.69ms | 音频包2→24→12，补偿4986+710样本约118.67ms |
| B后首16个恢复窗，4.03秒 | 均206.51ms | 补偿0、lost0，浏览器加速删除1757样本约36.60ms |
| 扰动C，seq4545→4576 | 84.44→211.54ms | 单窗3720样本约77.50ms补偿 |
| 最后原始窗seq4774 | 140.77ms | target/minimum120ms、补偿0、正常12包/15视频帧 |

高于150ms的音频驻留窗口覆盖29.233秒，约占 ready 后可观察段50.7%。这解释了短扰动之后持续的声音延迟风险：包供给及视频吞吐已恢复，接收端音频驻留仍在100–230ms区间。

全231窗算术均值134.87ms，差分按 emitted 加权均值135.44ms，全累计按 emitted 分母135.36ms；ready 后加权均值136.14ms。前序分析的约135ms口径继续按窗口算术均值解释。全窗P95=213.85ms、峰233.85ms。

累计 `removedSamplesForAcceleration=10974` 折合228.63ms，inserted=531折合11.06ms。提示持有期间删除2974样本约61.96ms；撤回之后仍删除8000样本约166.67ms。浏览器自行加速持续参与回落，应用当前通过标准receiver提示影响策略。删除样本与窗口驻留变化分别度量时间伸缩和样本驻留，提示的独立因果收益需要同条件对照。

## 40ms提示的实际结果与撤回原因

seq3587在353304ms写入40ms，getter核对成功后标记 applied。[控制器](../../../src/player/infra/webrtc/audio-buffer-target.ts:25)的成功条件为属性值相等；浏览器的实际 target 与 minimum 来自RTC输出计数。231个有效窗中二者完全相同，提示期间仍为80–100ms。属性写入成功与实际播放目标分别成立。

提示前最近窗口seq3584已从minimum220ms下降到185.71ms，提示后下一窗seq3597两者下降到100ms。实际驻留从209.29ms逐步降至171.67ms；seq3764在359328ms结算 improved。动作回执由下一次约1Hz监督确认，5秒效果计时约在354308ms开始，因此实际写入到结算相隔6.024秒。improved要求较基线下降至少20ms，结算后继续保留提示；本次持有24.096秒。本次验证了普通5秒效果分支与改善后持有行为，最近增加的15秒minimum维持分支仍需独立触发证据。

撤回由seq4219的867/12000=7.225%补偿触发，trace紧凑值为7.22%。该252ms窗lost增加1包，折合补偿18.06ms；视频received/decode均14，freeze增量0，RTT15ms、audio jitter6ms、网络监督 `stable`。seq4222/4223在377400ms消费并撤回提示，下一次明显共同断供seq4274在1965ms之后发生。

源码[AudioBufferState](../../../crates/xbox-streaming/src/session/recovery/audio.rs:219)在提示持有期间，network非健康或 `concealment > max(baseline+1%, 2%)` 即写degraded并restore。基线补偿0，因此本次阈值为2%。2%在约250ms窗内只容许约5ms补偿，一次20ms音频包的期限损害就足以越界。撤回时最近完整约1秒窗的加权补偿为1.79%，提示整个持有段为0.179%。这些观察支持短窗口门槛对孤立丢包较敏感；本次degraded标签描述触发时补偿越界，提示导致恶化的因果强度仍需对照。

## 同一身份一次尝试与采样盲区

降缓冲动作把attempted置true，成功restore仅清除hinted，attempted保持到身份/代次切换或reset。[资格条件](../../../crates/xbox-streaming/src/session/recovery/audio.rs:242)要求 `!attempted`；[12-02交付记录](../../../docs/reports/2026-12-02-pc-latency-tail-followup.md)明确沿用每代次一次政策。本次音频身份持续相同，所以全部后续扰动共享已耗尽的资格。

第二次主要扰动恢复之后，日志存在两次其余可观察门槛同时成立的机会：

| 监督锚点 | 驻留/target | 其余可观察条件 |
| --- | --- | --- |
| seq4386，383424ms | 175.38/100ms | 连续健康样本跨度3024ms，concealed0，网络stable，ready，样本年龄27ms，视频呈现年龄上界37ms |
| seq4423，384429ms | 179.23/100ms | 连续健康样本跨度4031ms，concealed0，网络stable，ready，样本年龄25ms，视频呈现年龄上界26ms |

视频年龄上界使用同sampleId、提前24–26ms的健康快照年龄加时间差推导，期间新呈现只会缩短年龄；身份保持连续。这里复盘的是其余资格，重试后的效果仍需执行证据。当前attempted门明确阻止了这两次机会。第三次扰动后还存在短暂network warning，后续资格须继续同时满足全部健康门槛。

另一个关键边界位于[Browser监督入口](../../../src/streaming/runtime/browser-runtime.ts:2078)：约1Hz调用沿用最新音频摘要，该摘要仅包含最新约250ms差分。58个直接消费窗累计14.610秒，占58.215秒原始差分覆盖25.10%。ready后的11个正补偿窗中直接消费4个；包括首次6629样本补偿及提示期间398、691等峰值的7个窗由累计计数保留，但当次补偿比例未进入决策。

当前网络健康来自Rust约3秒视频loss/RTT窗口，音频健康及撤回来自最新250ms音频比例。该时间尺度组合可以解释“网络stable、音频一次越界立刻restore”，也意味着连续健康资格受被选中采样窗影响。监督维持1Hz即可，前提是音频观察在既有RTC统计入口聚合所有采样。

effect `degraded`在恢复后继续作为上一次尝试结果保留，seq4547的当前phase已经stable、末窗补偿0时仍可见该标签。诊断展示需要分别表达当前音频健康、上一次动作效果及可重试状态。

## 六维健康与证据边界

- 网络：同一UDP直连candidatePair、全程connected；首次与后两次共同扰动具有到达期限证据。435ms RTT峰来自一次ICE响应测量及其保持，网络warning随后自动回stable。局部音频lost及补偿与3秒网络评估分别解释。
- 恢复链：应用级关键帧/rebuild/reconnect均0；浏览器累计NACK32/PLI1/FIR0、关键帧6，扰动后自动接续。Browser的ReferenceChain、cleanAnchorCommitted、DisplayStable、NACK终态有效率和repairability能力保持限定；前轮receive报告空事件的PASS用于一致性检查，终态恢复成效需能力范围内的供给事实。
- media supply：三次主要音频补偿簇与视频4次freeze对应；B段2包后24包及视频1/2帧后28/28帧支持短暂停顿后的补送。
- steady supply：多数窗口音频供给正常、补偿很低，高驻留维持约半段。视频received/decoded最终均3459，解码累计均4.59ms、jitter驻留8.19ms。
- submit/present长尾：末留存Render收帧至提交P95/P99=1/1ms，提交间隔29/38ms；局部长间隔与上游供给扰动对齐。物理屏幕scanout及扬声器/耳机输出时间由设备证据补齐。
- 帧供给delta：received−decoded P95=2、max5帧；B/C后追平，音频仍有高驻留。音画同步及源到耳朵延迟需要统一时钟和实际输出观测；本次 estimatedPlayoutTimestamp 缺失。

原始媒体58.215秒、连续前台生产配置58.499秒，完整60秒持续验收仍证据不足。专项分析覆盖已有问题机制及代码政策；实机收益由下一次新构建连续播放验证。

## 应用侧优先建议

1. 在既有RTC统计入口聚合完整约1秒音频窗，使用concealed/totalSamples差分加权；同时携带最大短窗补偿、包供给缺口及窗口覆盖。Rust监督继续1Hz执行，稳定资格覆盖连续事实。
2. 区分孤立轻微补偿与持续/严重恶化。孤立一包损害进入短期观察，持续越界或明显断供保留立即restore；效果评估同时比较驻留下降和完整窗补偿。阈值、迟滞及紧急门由本次原始窗口回放形成可审查参数。
3. 扰动恢复后，以连续健康、冷却及动作预算重建尝试资格。使用同一receiver、标准jitterBufferTarget和现有Rust状态，避免每身份一次长期锁住后续机会；两次可见重试机会作为回放场景。
4. 低频记录receiver原属性值、写后/restore后getter、实际target/minimum、完整观察窗、动作原因、attempted/冷却及恢复代次。保留双声道direct配置，减少音量图切换对音频专项对照的变量。

下一轮工程改动先在现有恢复RFC补齐这些机制的目标、风险及边界，再实施。最小工程验证覆盖孤立1包补偿、持续严重补偿、完整采样覆盖和恢复后有界重试；用户实机维持现有Wi-Fi/跨公网条件，取至少90秒连续前台音频样本并记录可听到的迟滞/断续时刻。

## 最小验收与清理

前轮四分析脚本结果继续复用。本轮只执行定向计数及源码政策分析，完成原件哈希、232/231样本、启动/后续计数守恒、两动作、target/minimum与重试机会、链接/JSON/diff及索引/源码保护的一次冒烟，见 [checks.json](checks.json)。运行时代码沿当前实现；专项证据复用单份冻结日志。[manifest.json](manifest.json)记录11份审计源码指纹及本轮临时清单，解压日志和一次性计算脚本完成归档后清理，结果见 [cleanup.json](cleanup.json)。
