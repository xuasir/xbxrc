# Windows Home 原生串流性能：NV12 修复后首次实跑

## 结论

用户确认新跑后正常看到游戏画面。最新日志已能持续呈现 **2560×1440** 原生帧，前轮 SRV 首帧故障未再出现。

**常态接近 60 FPS，解码/渲染调用开销低；但不是无顿挫的稳定 60 FPS。** 约 75 秒有效播放中有一次 574ms 原生回执间隔及一次 109ms 间隔；前者伴随视频接收空窗，后者伴随解码前排队上升。暂无证据支持持续 GPU/解码算力不足。

本轮只读性能分析，没有进一步修改网络、认证、媒体管线或渲染源码。NV12 修复的测试/构建证据见 [修复记录](../2026-12-12-windows-nv12-srv-fix/README.md)。

## 范围与证据身份

- 原件：`runtime-logs/runtime-trace-1797006770041-1.jsonl`，seq 1–2072，2026-12-12 00:32:50.041–00:35:21.465（UTC+08:00），151.424 秒；完整退出，不是仍在写入的尾部。
- SHA-256：`34cc45724122c7da20d7b7e373f52b86d62ec9b7cb1c10c91d82ecedb529c8b7`。
- schema v3 / dev；2072 行连续。seq 2 的源码指纹为 `72198280d773e13fa01585b29319425cfe3c9e3ae335929ca9f2145c04417489`，与本次修复一致；Native WIP / debug / dirty，HEAD=`08abc62a`。
- 用户在本窗口归档期间从外部启动 dev；这次启动重新生成 exe。build timestamp=`1797006739877`，exe 最后写入 00:32:47、41,041,920 字节，SHA-256=`2c90583155f2e3995213d2e91eb2bd50f1214ce6f4be99dfcadcde5418d559ca`。不要与本窗口 00:25:30 的独立 `cargo build` 产物哈希混用。
- 75 份原生回执驱动的 `renderTelemetryObserved`、79 份健康快照、301 份 WebRTC stats、3 份直接原生快照。稳态统计排除首帧后的前 5 秒，得到 70 份周期 telemetry。
- [结构化指标](metrics.json)与[异常窗口](anomaly.json)记录实际数字和行锚点；[行为门禁摘要](behavior-gate.json)记录资格限制。

**计数口径：** Windows 原型沿用 `metal` / `metalPresented` / `macHybridVideo` 标签，实际后端为 MFT/D3D11。周期 telemetry 的 `mediaDiagnostics.hybridVideo` 来自真实原生回执；浏览器 `inboundVideo` 的 16×16 解码为保活哑帧，不能作为实际游戏 FPS/解码耗时。原生只在首帧/结束时直接写快照，不能从中途事件数量少推断停帧。

## 最小时间线

| seq | 事实 |
| --- | --- |
| 147 | 原生 waiting-idr，接收/提交/呈现为 0。 |
| 196 | 首个 2560×1440 原生帧提交与呈现成功。 |
| 201 / 203 | 进入 firstPresented；connected→firstPresented=854.7ms。 |
| 221 | 唯一一次视频丢包计数突增：250.2ms 采样内增加 80 包，处于启动早期。 |
| 1046→1075→1081/1082 | 第一异常逐步记录 submitDelayed→arrivalGap→freeze/callbackGap。 |
| 1092 / 1120 | 原生回执最大间隔 574.44 / 258.31ms；先下降约 23.87 FPS，再追赶约 72.12 FPS。 |
| 1447 / 1461 | 第二异常 callbackGap，最大间隔 108.81ms；恢复窗口约 84.41 FPS。 |
| 2029 | native 结束：接收4443、提交4442、呈现4442，recoveries=0。 |
| 2061 / 2064 / 2072 | runtimeStopCompleted、traceFlushObserved、terminateCompleted；收口正常。 |

## 六维性能

### 1. 网络健康

- RTT P50/P95/最大 = **2 / 5 / 6ms**；视频 RTP jitter P50/P95/最大 = **4 / 6 / 12ms**。
- 301 份 stats 的正向 packet delta：收到215592包、丢80包，比例 **0.03709%**。末段累计收到215751包、丢80包；所有丢包增量集中在 seq221，后续异常窗口没有新增丢包。
- 周期健康窗口视频码率 P50≈**22.17Mbps**、最大≈30.04Mbps。浏览器接收 jitter-buffer P50≈11.43ms，仅是浏览器接收辅助指标，不是原生调度缓冲时延。
- 低 RTT / 低丢包不等于连续供帧。第一停顿附近 seq1069 的250.8ms窗口仅收到5包/550字节，seq1076随后249.4ms收到0包/0字节，视频最后包年龄升到423.78ms。网络保持connected，RTT约5ms。
- 这证明视频接收存在空窗，但不能仅凭本机trace区分主机编码/发送暂停、网络短时供给中断与接收调度迟延。

### 2. 恢复链健康

- 原生 recoveries=0，没有执行失败或 SRV 错误；不是此前重复本地失败→等IDR→终止的链路。
- 浏览器 PLI=3、NACK=1、FIR=0，重传299包；不能把它们当原生恢复建链结果。
- 原型没有 `receiveFeedbackDecision` / ReferenceChain / cleanAnchorCommitted / DisplayStable 的完整合同。建链成功率、NACK有效率、repairability连续性及恢复综合评分均 **证据不足/不支持**，不是测得0%。

### 3. media supply 与帧供给 delta

- 原生收口：**received=4443 → submitted=4442 → presented=4442**；skipped=1、replacedCount=0、undisplayed=0，source=2560×1440。
- 前端 decoded=4441 与最后回执 decodedCount=4442 相差1：回执处理和 `invoke` 完成后的计数递增存在收口时序差，不能判为 MFT 丢失1帧。最后真实回执 decodedCount/submitCount均4442。
- 已提交帧与原生回执配平；skipped同时包含等IDR/队列清理，不能从这1项指定丢包原因。

### 4. steady supply

- 首帧至最后回执间隔 **74.913秒**，以原生计数差计算约 **59.28 FPS**。
- 排除首5秒后，以相邻原生累计计数/回执时间加权约 **59.16 FPS**，窗口中位数约 **59.97 FPS**。
- 70个周期 telemetry 中只有1窗低于55/50 FPS，最低约23.87 FPS；随后72.12/84.41 FPS是追赶突发，不能据此宣称超过60 FPS的稳定供给。
- 合计3次 callback-gap / dropped-like信号、presented jump=0。它们是原生回执间隔超限，不是3张真实像素坏帧或3张GPU绘制失败。
- 所有稳态健康快照均visible；第一大停顿不由已记录的隐藏/后台状态解释。
- `renderCause=renderStable`覆盖全部70窗仍漏掉瞬时长间隔，单个分类字符串不能代替时序证据。

### 5. 解码、提交与呈现长尾

末段120帧滚动窗口（不是全局4442帧P95）：

| 阶段 | P50 | P95 |
| --- | ---: | ---: |
| 原生 ingress→decodeStart | 2.19ms | 3.12ms |
| MFT decode调用 | 0.41ms | 0.50ms |
| decoded→submitted | 0.13ms | 0.17ms |
| submitted→presented回执 | 0.04ms | 0.05ms |
| 原生 ingress→presented回执 | 2.80ms | 3.70ms |

70份稳态滚动窗口中，decode P95最大0.56ms，decoded→submitted P95最大0.21ms，submit→present回执P95最大0.06ms。多数排队耗时低，较大的阶段尾巴出现在 **ingress→decodeStart**：窗口P95最大26.15ms，整体ingress→present回执窗口P95最大26.69ms。

- 第一停顿 seq1092 的decode P95仍0.47ms，decoded→submitted P95=0.18ms，submit→present回执P95=0.06ms；与接收空窗相符，不像持续shader/MFT计算过载。
- 第二停顿 seq1461附近网络持续收到约650–870包/250ms、无丢包；原生ingress→decodeStart窗口P95升到26.15ms，值得继续检查接收/IPC/解码前排队及窗口调度。
- 原生帧间隔最大574ms是**帧供给/回执间隔**，不等于某一帧的submit→present用了574ms；滚动P95也可能隐藏少数极端帧。

**上屏证据边界：** [Windows Present](../../../src-tauri/src/mods/native_video/windows/surface_host.rs:149) 调用 `Present(1, 0)` 并轮询VBlank统计；[回执填充](../../../src-tauri/src/mods/native_video/windows/mod.rs:127) 无可用/合格统计时退回本机当前时间。因此0.04ms主要说明软件调用/回执路径快，不能当物理扫描出时延或glass-to-glass。健康快照 `screenPresentState=unavailable`，GPU timing为空；本轮没有GPU时间戳、PresentMon帧关联或摄像头测量。

### 6. 声画与观测可靠性

- 音频ready、无音频恢复重试；末段累计收到3595200采样，concealed=10758（约 **0.299%**）、5次concealment事件、丢1音频包。
- video audio-relative phase clock累计reset=2；第一视频停顿附近由0→1。重置可证明相位重建，不足以给出真实声画偏差或宣称无AV漂移。
- traceBudgetNotice=0，业务trace的队列溢出、essential drop、IPC超时/失败均未观测。日志结构与正常结束证据通过。
- 标准浏览器行为报告（启用稳定性要求）退出2：`browserRuntimeStability=INSUFFICIENT_EVIDENCE`。主体健康发布覆盖99.74%，有效媒体覆盖88.89%，低于90%门槛，另有原生屏幕/GPU/ReferenceChain能力限制。不能把它解释为修复仍失败，也不能将当前运行升级为完整稳定性PASS。

## 建议优先级

1. **优先复盘首个供帧空窗**：主机编码/发送节拍、接收原始AU到达与原生入队对齐，区分源端暂停、网络供给空窗和接收调度迟延。当前不建议先改shader或硬解后端。
2. **再查局部排队尾巴**：对109ms窗口增加受控的AU到达→IPC→MFT开始→真实Present关联；现有120帧P95不能保留所有极端帧。
3. **真实上屏/AV单独验收**：后续按实际显示刷新率做PresentMon/显示关联或同源光声对照；日志中的120Hz来自rAF估计，不当成物理显示器实测，软件回执0.04ms也不是物理时延。
4. 延长到10–30分钟及实际操作窗口复验，再判断长时健康度；本轮只有约75秒播放，不做长测通过声明。

## 检查与收尾

执行了 `summarize_runtime_trace.py --exclude-categories log`、`trace_browser_webrtc_behavior_report.py --require-stability`、独立原生计数/帧率/阶段窗口/异常对齐审计；重新打开原始锚点并核对Windows回执语义。未额外执行前端或Rust测试，修复测试证据沿用同轮已完成结果。

临时文件按本轮清单隔离在 scratch 的 `windows-hybrid-perf-1797006770041`，并与前序修复的 `windows-nv12-fix-20261212` 一起归档后清理。原始运行日志、历史证据、共享构建缓存和最终exe保留；不会操作用户Git暂存区。

最终核验：原始日志SHA-256与冻结快照一致，2072行连续、原生4443→4442计数和59.28FPS复算通过，JSON与文档链接、工作区diff检查通过。两个任务合计清理21份临时文件、8,257,191字节（7.87MiB），隔离目录与本轮两份长输出均已消失。相关进程已结束，原始日志、历史证据、共享target/browser、最终exe和用户暂存区保留；清理后C:/D:可用空间分别158,233,583,616/383,465,537,536字节。
