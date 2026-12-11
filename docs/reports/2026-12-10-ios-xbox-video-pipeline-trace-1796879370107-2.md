# iOS 帧生成实测复核与时钟修复

2026-12-10。用户确认仅开启帧生成，SR 关闭。本次 Cloud30 实测的帧生成收益极低；已修复时钟失鲜重置预算、旧预算票据呈现漏记和显示增量来源三个问题，工程冒烟通过，实际收益待新包真机验证。

[M1–M4报告](2026-12-10-ios-xbox-video-pipeline-m1-m4.md) · [RFC](../rfcs/2026-12-10-ios-xbox-video-pipeline-redesign.md) · [原始事实与工程证据](../../dev-docs/validation/2026-12-10-ios-xbox-video-pipeline-m1-m4/trace-1796879370107-2/README.md)

## 范围与门禁

来源 `runtime-trace-ios-1796879370107-2.jsonl`，1个dev会话、766行、seq29–794，上海时间13:09:30.109–13:11:54.345，1,048,727字节。设备iPhone18,2 / iOS27.3；请求1920×1080，实际源2560×1440后切到1280×720，模式为30→60，工作尺寸1080→720→540。SR准备、空间纹理分配均为0，与用户设置一致。本次属于云游戏30帧源，M5的Home60承载30帧内容专项继续保持方案阶段。

Schema v3、JSONL完整性、序列、隐私、文件预算均PASS，pressure notice为0。全流程门禁FAIL：缺3个启动锚点，4个图片候选缺结束事件（seq46/50/52/54）；文件从seq29开始，启动覆盖受截取范围影响。串流核心门禁FAIL7项：旧版`displayFirstPresent`/`videoSurfaceRendererReady`/`videoSurfaceSized`锚点缺失导致完整peer与playing prerequisites失败，另缺terminal和4个cleanup锚点。现代码已有`displayPipelineReady`和首帧readiness，日志已有playing、正drawable计数及steadyMediaObserved；这些缺失属于观测合同/采集范围缺口。文件末仍在串流，cleanup结论待完整退出日志。

## 六维实测结果

| 维度 | 事实与判断 |
| --- | --- |
| 网络健康 | RTT峰值2779ms，累计丢1020/收到10009包，累计损失约9.25%；NACK218、PLI4、freeze8次共12.724秒。恢复后的58个完整窗口新增丢包0，前段扰动与稳态分开评估。 |
| 恢复链健康 | seq354同时inbound/decode/present约0.667 FPS，videoPresentAge约5.02秒，networkPressure=congested；seq355选择drawablePresentationStalled，seq356 renderEpoch2确认reset，seq357动作完成。该时段媒体断供事实明确，显示恢复的独立归因资格需后续核对。日志缺receive ReferenceChain/cleanAnchor详细事实。 |
| Media supply | 末端SDK解码1877帧，VideoToolbox create1/release0，pending0、discardedDecode0、反馈发送1831。SDK与本地计数采样时间/作用域各自独立。 |
| Steady supply | 58窗共58.573秒，解码1754帧=29.946 FPS；原帧提交/GPU完成1739帧=29.690 FPS；记录到的原帧drawable1329帧=22.690 FPS。计数漏记机制已复现，真实屏幕FPS需要修复后的回调取证。 |
| Submit/present长尾 | seq790原帧submit→GPU completion P95 2.375ms；submit→drawable P95 24.368ms、P99 24.894ms。GPU执行与物理呈现具有明显不同的成本，继续按两类事实记录。生成GPU P95约1.2005ms、GPU失败0，样本量仅4。 |
| 帧供给delta | 稳态GPU完成1739、记录drawable1329，比率76.423%，相差410。原`displayedFrameDelta`取GPU completion delta，修复为真实displayedCount delta。逐票据拒绝原因在旧日志中缺失，复现仅证明漏记机制成立，410帧差额的完整归因仍需新trace。 |

最终seq790原帧GPU完成1841、记录drawable1368；生成尝试6、ready5、提交3、记录呈现1，missingPresentationTime2；`latencyBudget`拒绝1600次。71份有源供给快照为warming61、budget-limited10，active0；刷新120Hz65份、0Hz6份，多数displayEpoch保持9。最终qualityLevel4，baselineAge29.877ms、ageCap54.878ms、criticalPath23.188ms，估算GPU167.417ms/s，低于800ms/s限额。这些事实支持优先核对基线与准入的连续性。

代码中的warming表示冻结基线尚未建立，此时`baselineAgeMs`显示GPU成本、共同相位与刷新周期构成的估算值。新字段`baselineSampleCount`与`baselineFrozenAgeMs`分别给出实际学习进度和冻结结果，便于核对连续8份原帧采样。

音频前段jitter-buffer升到约1.492秒，末端恢复54.8ms/target60ms；视频末端实际jitter-buffer16.37ms、target176.73ms。输入acceptedEdges为0、event-to-send样本为空；输入到画面、实际A/V、功耗和温升需要独立真机证据。

## 复现与修复

生产纯类型复现：相同displayEpoch9先读120Hz，提交原帧并完成GPU，250ms后同一快照读成0Hz；原代码把120→0当成预算变化，真实present回调返回false，资源已归还，基线采样丢失。帧接受时间早于随后读取的DisplayLink快照，也会使有效新快照被判为未来样本；render worker现改为读取快照之后采当前单调时间。

- **时钟新鲜度与物理刷新分开**：0Hz只暂停生成准入；确认的物理epoch、有效刷新变化或profile变化才重建预算/基线。恢复freshness后保留已学基线，原帧即时路径与deadline继续生效。
- **呈现生命周期与预算分开**：Ticket提交时固定presentationEpoch。当前呈现生命周期的有效实际回调继续计数；旧预算票据跳过新预算的GPU成本、基线、相位与年龄学习。reset后的旧生命周期继续归还资源并隔离观测，重复回执保持幂等。
- **显示事实修正**：Actor秒窗以`displayedCountDelta`产生显示增量；设备端只在实际drawable回调更新即时显示增量，Simulator继续采用GPU completion fallback。
- **固定小快照补证**：新增budgetEpoch、confirmedRefreshHz、clockSampleCount/age、baselineSampleCount/frozenAge，以及旧预算呈现/无效时间/旧生命周期计数；`clock-unavailable`单独标记失鲜状态。新增字段按固定标量更新，保持既有队列、GPU提交与纹理lease结构。

## 验证与收尾

34项正式定向XCTest生产类型主机冒烟通过，包括失鲜暂停与恢复、确认刷新/profile切换、旧预算实际呈现与成本隔离、旧scope/无效时间计数；30→60和60→120连续模型各180原帧、稳定段160/160生成，资源回执归零。generic iOS Debug `build-for-testing`通过，完整App/XCTest源完成编译；会话边界与范围格式/diff通过。首次新测试把历史clientAge错误预期为0，已改为检查旧回调保留历史值，修正后一次补验通过；该失败诊断保存在证据中。

Xcode重排词条已恢复原文本顺序，JSON语义一致。最终证据保留分析、哈希、选定事实、门禁、生产探针和编译摘要；原Downloads日志保留。本轮临时DerivedData、xcresult、缓存副本、可执行文件及一次性中间产物按清单清理，见[清理记录](../../dev-docs/validation/2026-12-10-ios-xbox-video-pipeline-m1-m4/trace-1796879370107-2/cleanup.json)。

建议新包先保持同机同游戏、Cloud30、仅FG、原体验档位，采60秒稳态并包含退出；核对warming持续时间、冻结基线、生成提交/真实呈现、原帧推进率及P95/P99。当前修复的真机收益仍待这轮对照验证。
