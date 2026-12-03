# PC 新构建串流日志分析

2026-12-02。输入发送侧与反馈期限取得改善证据，视频保留三次短冻结，音频接收缓冲仍偏高；渲染末窗节拍仅小幅改善。下一步优先覆盖实体手柄和至少 90 秒同档位运行，联查视频已解码供给、声音缓冲与实际输入响应。

## 样本与构建资格

- 原件：[runtime-trace-1796204585244-1.jsonl](../../../runtime-logs/runtime-trace-1796204585244-1.jsonl)，1591 行、105.478 秒；187 个 WebRTC 原始采样。
- SHA-256：`e442ede91eafd5be23fe433f8af8d1a78a6effb2e7cc7f6b88aa079f4fd3b78a`。冻结原件压缩保留为 [trace.jsonl.gz](trace.jsonl.gz)。
- 构建：Browser debug、macOS Home，Git `98d563a7`，workspaceDirty=false；构建提交中九个热路径源码/测试文件的哈希全部匹配上一轮工程验收。配置为 2560×1440、60fps、USM quality、锐度 3，Reader/Render/Input Worker 沿当前装配。
- 有效同配置段 47.162 秒，计数覆盖 46.872 秒；发布覆盖 99.22%，媒体有效覆盖 98.85%，采样 gap 最大 255ms。完整验收要求 60 秒持续段，当前门禁为 `INSUFFICIENT_EVIDENCE`。production/dev 重叠观察段分别计数，综合 steadyDurationMs 含重复覆盖；本报告使用单一 production 配置段。

## 与前一轮对照

前轮原件为 `runtime-trace-1796197920201-1.jsonl`，媒体计数覆盖 82.398 秒。请求配置相同；前轮实际源曾处于 720p 约 31 秒，本轮有效媒体维持 1440p。运行时长、实际分辨率覆盖和网络条件均有差异；数值支持本轮样本改善，优化贡献继续保留因果限定。

| 指标 | 前轮 | 本轮 | 解释 |
| --- | --- | --- | --- |
| 冻结次数 / 累计时长 | 8 / 6.878s | 3 / 0.745s | 按媒体计数覆盖归一化：冻结占比 8.35%→1.59%，次数 5.83→3.84 次/分钟 |
| Browser 输入旧缓冲 / 排空账本历史 max | 388ms / 489ms | 采样旧缓冲年龄 0ms / 排空 max 1ms | 本轮采样 bufferedBytes 最大 43，browser-buffer-aged 事件 0 |
| 反馈过期 / Worker 末次 deadline miss | 12 / 4 | 0 / 0 | 最后已发送 2099 帧反馈，sendAge P95/P99=11/11ms，历史最大 12ms，16ms 期限内 |
| renderer 最后留存 256 帧 interval P95/P99 | 27/35ms | 26/33ms | 末窗节拍小幅改善；全程提交间隔历史最大仍为 363ms |
| 音频末尾 / 峰值接收缓冲 | 213.08 / 471.54ms | 170 / 262.5ms | 缓冲整体偏高，40ms receiver 提示效果仍为 neutral |
| 平均解码每帧 | 混合分辨率 3.271ms；首段 1440p 4.170ms | 1440p 4.582ms | 两轮分辨率覆盖有差异；本轮接收/解码仍配平，稳定 15 秒约 60fps |

## 六维健康与执行域

| 维度 | 本轮证据与判定 |
| --- | --- |
| 网络健康 | RTT 样本平均 19.35ms、P95 31ms、最大 57ms；视频累计损失 193/(127490+193)，约 0.151%。局部仍有到包/帧供给下降；当前采样 RTX-only 完整帧断供窗口 0。窗口网络 gate PASS。 |
| 恢复链健康 | 三次 freeze 增量为 360/196/189ms，之后解码继续推进；Browser RTCP PLI=2、NACK=31、关键帧累计 6。应用 control 关键帧请求事件 0。Browser 公共统计窗口 gate PASS；Native ReferenceChain、cleanAnchorCommitted、DisplayStable、逐 NACK 有效/late/skipped/expired、repairability 连续性和综合有效性为 UNSUPPORTED/无证据，脚本 0 事件的 PASS 保留该资格限定。 |
| media supply | 全会话 received=decode=2763。最后 15 秒入站/解码均 59.92fps；三次短冻结集中于完整帧到达或 Browser 已解码供给。平均 decode 4.582ms 保持吞吐余量。 |
| steady supply | 最后 15 秒 submit=59.64fps、videoPresent=59.99fps、callback=45.99Hz；rVFC 通知合批与呈现推进并存。RTP cadence 有效；局部 sourceFpsEstimate 30.30fps 的短值和稳定窗口约 60fps 分别保留。renderCause 39 次 renderStable、7 次 frameDeliveryLimited。 |
| submit/present 长尾 | 最后 256 帧上传/绘制 CPU P95/P99=1/1ms，received→submit P95/P99=1/1ms，read→submit P95/P99=2/4.5ms。Render ready、在途上限 1、应用持有上限 3，最后 pendingWait P95=0ms。GPU fence 完成上界 P95/P99=10/11ms、timeout=0；精确 GPU timer 与物理 scanout 为 unavailable。 |
| 帧供给 delta | 全会话 received→decode 差 0；decode→submit 差 5（0.181%），Reader overwrite=3、submit failure=0、stale drop=0、duplicate=0。bucket 窗口终点与全会话终点分别给出 submit=2757/2758，保持各自覆盖范围。 |

输入与 Main：最后观察→send 留存窗口 P95/P99=5/6ms；Worker 交接历史 max=2ms。队列排空历史 max=1ms，反馈 max=12ms，输入/反馈过期与容量丢弃均保持健康证据。主线程实际轮询约 185Hz，配置 250Hz；播放期间留存窗口采样 gap P99 最大 10ms、max 最大 28ms。开菜单和 Nexus 操作有配对结果；长任务观察 taskState=unavailable。

观察→send 116/136ms 与 physicalSampleAge 186ms 的峰值包含已有采样和 Worker 心跳年龄：seq536→537 复用 sampleSequence=6991，后者 queueWait=0；seq1040→1042 复用 sampleSequence=10520，状态由中性变为虚拟摇杆 -1，观察时间亦更新，后者 queueWait=0。InputCore 的 100ms 心跳取 latestFrame，GamepadDriver 的 sampledAtMs 使用 InputSnapshot.observedAt；虚拟状态更新可复用采样序号。当前 trace 对相同数字按钮状态下的摇杆发送按 100ms 节流，新摇杆边沿首发时间需要更细的源/发送证据；现有统计与实时源和实际输入响应一起解释。本轮 activeDeviceId 全程 null，实体手柄接入资格待补。

音频：direct/ready、track live、最后 concealmentRatio=0；累计 concealment 11772/2246400，约 0.524%，7 次事件、接收包损失 1。采样接收缓冲平均 173.76ms、P95 252.31ms、峰值 262.5ms。40ms reduce 在 seq633 应用，seq789 以 neutral 恢复；末尾 actual/target/minimum=170/180/180ms。当前标准提示动作与恢复闭环成立，声音低缓冲效果继续待解决，estimated playout unavailable。

## 最小时间线

| 原件 seq | 相对文件起点 | 事实 |
| --- | --- | --- |
| 2 | 0.076s | 新构建指纹，九个热路径文件与工程验收匹配 |
| 526/535/540 | 62.494–63.000s | 完整帧由常态约 15/250ms 降为 2、4；首次 freeze 360ms，到包同降，audio 继续收到包 |
| 633→789 | 66.188→72.211s | 音频 40ms reduce 应用，neutral 后 restore 应用 |
| 1039/1050→1057 | 81.903–82.403s | rx/decode=18/7 的窗口出现 freeze 196ms，下一窗 14/26 追平；Render 收帧后绘制保持约 1ms |
| 1214→1225 | 88.200–88.450s | rx/decode=16/8 出现 freeze 189ms，下一窗 14/22 追平；与菜单时间邻近，Main 采样 gap 仍有界，直接因果依赖 Browser/系统证据 |
| 1508/1521 | 97.397/97.802s | input 队列空、排空 max 1ms；反馈 deadline miss/过期均 0 |
| 1547/1548 | 98.315s | 最终 health/summary：2763 decode、2758 submit、音频缓冲 170ms |
| 1551/1552/1567 | 98.323–98.722s | 输入 neutralAccepted，pending 清零；Render stop 7ms、GPU/heldFrames=0，结束 flush/cleanup PASS |

第一处异常的高置信度归因为到包与完整帧供给不足；后两处停顿落在 Browser 接收→已解码供给阶段，随后积压追平。当前 Reader/Render 队列与绘制耗时支持应用侧交付有界；Browser jitter buffer 调度、解码内部队列和系统媒体执行需要系统级测量进一步划分。

## 验证与证据

[facts.json](facts.json)包含原始计数、覆盖、分位数与比较；[evidence-anchors.json](evidence-anchors.json)保留 24 个原件锚点。[production-health.json](production-health.json)、[browser-behavior.json](browser-behavior.json)、[receive-feedback.json](receive-feedback.json)、[trace-summary.json](trace-summary.json)为四个脚本的一次执行结果。production/browser 稳定性命令 exit 2 对应持续样本不足；trace loss、输入 UI 配对和结束清理 PASS。

[checks.json](checks.json)、[manifest.json](manifest.json)记录最小解析、哈希、供给计数、链接、Git 索引保护和本轮临时目录清理。业务源码沿本次构建保持，测试复跑按分析任务范围省略。截图继续按用户指定退出优化与验收范围，网络沿现有协议。
