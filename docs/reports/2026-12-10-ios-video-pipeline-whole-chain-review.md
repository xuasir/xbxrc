# iOS 视频链路整体复审与修复

2026-12-10。本轮确认并修复6类问题。此前41项用例覆盖遗漏了退出、回调顺序和成本来源等边界；新增5组场景在修改前产生9个失败断言，生产组件组合探针另外复现了重复配对失败后的原帧等待。

[证据](../../dev-docs/validation/2026-12-10-ios-xbox-video-pipeline-m1-m4/whole-chain-review/README.md) · [RFC](../rfcs/2026-12-10-ios-xbox-video-pipeline-redesign.md)

## 发现与修复

| 优先级 | 问题与证据 | 修复 |
| --- | --- | --- |
| P1 | 候选失败/忙/未启动仍保留生成计划；时钟失效后原帧继续等待24.323ms。生产Interpolator连续两次身份配对失败，原帧仍等待约23ms、37ms，状态保持active且候选数为0。 | 未启动的退出路径统一交还原帧；真实失败、切场、超期/超预算候选撤销准入，旧候选完成按sourceID隔离。时钟失效立即结束等待。共同相位需要的准备单独标记phase-reanchor，最多每2秒一次，保持既定期限和零恢复信用；组合探针第二次失败等待降至0ms。 |
| P1 | 已有两份暖样本时，下一对冷候选持续按3ms准入，已确认冷成本9.83ms被忽略。 | 冷/暖成本独立记账；Interpolator依据最近实际GPU完成帧身份预测连续金字塔复用，Scheduler按该事实选桶。历史失效/重建同步清理预测身份；成本失鲜继续保留确认值。 |
| P1 | SR等非候选成本过期回到初值：实测60ms后仍重新允许原帧准备与FG等待；SR成功但超时的任务仅记丢弃。 | 原帧/生成帧准备、最终GPU与drawable获取使用确认成本；同作用域/格式的成功SR任务完整计费，包括超时和回派。重锚时SR使用原帧提交期限，内存冷却暂停原帧SR；formatEpoch隔离旧准备成本。 |
| P1 | actual-present先到、GPU回调后到时，相位样本为0；相反顺序可得到3样本/10ms。 | 票据保留物理呈现时间，第二个回调到达时完成一次学习；GPU就绪事实使用gpuEndTime，资源继续等待两类回执归还。旧预算/作用域与无效时间保持隔离。 |
| P1 | 合格暖探测信用可穿过失败冷探测及2秒冷却窗口，使最低档提前恢复。 | 每个新探测短窗重置恢复信用，任何失败重置信用；同一成功短窗累计至少两份合格复用，距降档至少5秒。 |
| P2 | 预算工作高度采用逻辑画面高度，处理器使用真实CVPixelBuffer存储高度。逻辑480、存储1080、请求720时，预算480与处理器720不一致。 | 工作尺寸事实统一按真实存储尺寸计算，显示裁剪/旋转与源RTP节奏沿用现有合同。此项由代码合同审查确认。 |

变更集中在[Scheduler](../../iosapp/XBXRC/Platform/Streaming/StreamingPresentationScheduler.swift)、[Interpolator](../../iosapp/XBXRC/Platform/Streaming/StreamingFrameInterpolator.swift)、[质量治理](../../iosapp/XBXRC/Platform/Streaming/StreamingVideoPipeline.swift)与[RenderWorker](../../iosapp/XBXRC/Platform/Streaming/StreamingRenderWorker.swift)。

## 验证证据

- **失败基线**：原41项通过；新增5组全部失败，46项共9个失败断言。保留原始输出和修改前探针。
- **修复后50项通过**：增加旧结果隔离、失败交还、有界重锚与因果重新准入；同时覆盖重锚中的SR期限、内存冷却、回调顺序、旧代际票据、成本来源与两种连续节奏。30→60、60→120各180原帧，稳态各160/160生成属于离散调度模型。
- **生产组件组合通过**：直接运行本轮修改前/后的完整Interpolator与Scheduler，真实Metal处理器资源/生产shader完成准备；连续身份配对失败的第二次等待由36.892ms降至0ms，候选数保持0。模型依赖由明确的帧/诊断夹具提供，配对失败场景保持零像素生成。
- **iOS工程通过**：一次全量build-for-testing为26.778秒，最终收尾增量为10.201秒，结果包均succeeded/errorCount=0。最终增量包含GPU时间来源、SR期限/内存冷却和格式代际隔离；既有告警留证。
- **边界与收尾**：会话边界、diff及词条JSON语义通过，其他源码指纹保持。生产Metal shader与光流处理器算法保持前轮版本，前轮BGRA/NV12像素证据可复用。GPU组合验证首次自动审批超时，工具允许的一次重试成功；本轮临时构建按清单清理。

## 覆盖与限制

本轮检查完整decoder反馈/RTP cadence、latest ingress/mailbox、实际显示时钟、候选准入/退出/期限、冷暖身份、质量/热/内存探测、SR准备/资源与GPU/呈现票据。Xbox原帧反馈继续采用既有GPU completion wire语义，transport与SDK音频沿用现有实现，M5保持方案阶段。

真机整体稳定性继续待验。Mac组件组合和调度模型证明本轮具体问题及修复；完整Worker的WebRTC/UIKit运行、运动伪影、输入到画面、持续功耗/thermal与物理A/V需要真机证据。旧日志的网络恢复、54.368秒稳态原帧29.944FPS、生成8提交/8呈现和长尾作为修复前基线，保持与新包数据分别记账。

使用同一Cloud30游戏、仅FG、平衡档做90秒复测，核对phase-reanchor频率、真实冷/暖成本、probe资格、原帧等待与submit/present P95/P99，并同步检查网络/恢复链、media/steady supply和显示delta。修复后的整体状态保持Validation Pending。

[清理记录](../../dev-docs/validation/2026-12-10-ios-xbox-video-pipeline-m1-m4/whole-chain-review/cleanup.json)记录移除路径、释放量及保留项。
