# iOS Xbox 视频链路 M1–M4 实施报告

2026-12-10。M1–M4 工程完成，真机验证待用户验收；M5 保持方案阶段。

[RFC](../rfcs/2026-12-10-ios-xbox-video-pipeline-redesign.md) · [工程证据](../../dev-docs/validation/2026-12-10-ios-xbox-video-pipeline-m1-m4/README.md)

## 交付

| 阶段 | 最终行为 |
| --- | --- |
| M1 源事实与时钟 | decoder 完成持续学习完整 RTP 节奏；latest-only 图像携带 decode/delivery/accept、sequence、实际尺寸/色彩/crop/formatEpoch；DisplayLink 通过固定快照提供实际刷新与相位，刷新变动三样本确认，250ms 过期。 |
| M2 预算调度 | 唯一 scheduler 分开物理目标、API request、GPU completion 与 actual-present；低延迟/平衡/流畅提供显式等待额度，完整候选/空间准备/最终 GPU/获取成本共同准入，保护原帧固定提交机会与实际年龄上限。 |
| M3 空间增强 | 原帧和生成帧 SR 使用私密纹理准备，冷 scaler 创建移出 render queue；两角色缓存、各一个准备任务、64MiB 单槽和128MiB共享输入/输出纹理额度；最后 GPU 票据持有 lease。drawable 阶段执行最终融合绘制。 |
| M4 自适应联动 | GPU吞吐、硬 deadline、实际刷新、thermal 和 memory 联动；3压力秒窗降档、5健康秒窗恢复，生成 SR→工作尺寸→source-only；原帧增强保持自身期限，诊断展示实时档位、状态、视频年龄与成本。 |

## 性能与边界

- DisplayLink 每 tick 只更新短锁小快照；解码时间元数据与图像合并解耦。解码/反馈128槽的全扫描限制到10Hz，逐帧取出与wire发送继续校验500ms年龄。
- 成本窗口固定32容量，写入O(1)，初始4样本与250ms边界更新缓存P95；成本带1s freshness。GPU吞吐初值上限800ms/s，按每秒源/生成任务频率计费。
- MetalFX设备支持在初始化缓存。SR尺寸/descriptor和缓存准入前移，基础缩放帧保持零空command buffer；GPU准备超期后原帧进入基础绘制，已提交GPU工作继续按完成回调释放。
- 金字塔、双向光流和warp合成一个command buffer，每候选提交次数从3降至1；总GPU时间使用同一buffer的真实时间戳，分段计时标记为不可用。
- 原帧、生成帧SR预处理先应用crop与色彩/去色带，锐化移到空间放大后的输出，最终抖动执行一次。光流继续消费原始解码亮度。
- 原帧与生成帧的旧代际GPU回调只归还对应票据。获取drawable期间格式/刷新变化可在同一真实drawable上更新未提交reservation，最新原帧立即接管。
- 仅FG实测后修正时钟与票据观测：短暂失鲜暂停新生成准入并保留基线；旧预算的有效实际呈现继续计数，成本/相位学习隔离；呈现生命周期reset继续隔离旧回调。显示delta改用实际displayedCount，固定快照补充基线样本与拒绝原因。
- 质量治理统一消费窗口压力；现有`generatedSuperResolutionDegraded`诊断事件由该治理结果驱动。当前内容节奏记录`unclassified`，Home60承载30内容的检测/复用/重建属于M5。
- 原帧Xbox反馈保持GPU completion wire语义。音频由现有SDK路径管理，策略新增视频等待通过本地年龄与档位观测。

体验额度：低延迟0ms，平衡`min(T/2,16.67ms)`，流畅`min(T,33.33ms)`；基础年龄由8份合格原帧票据冻结，实际年龄上限增加一刷新周期作为显示容差。格式/实际刷新/profile变化重建相关预算，旧票据继续终结。仅原帧路径初值采用50ms客户端年龄上限。

## 验证

1. **31项定向XCTest主机冒烟通过**：生产纯类型与正式方法逐字提取，覆盖完整decoder cadence、30/60 RTP、缺口/回绕、profile兼容、刷新切换、格式与成本隔离、资源字节lease、因果预算、乱序completion/presented、容量保护、同drawable跨格式交接与完整英文词条合同。完整App和XCTest源由iOS工程编译验证。
2. **连续调度通过**：30→60、60→120各180张原帧，稳定段各160/160生成；GPU在原帧request前就绪，模拟实际年龄保持上限，三drawable容量有界，最终回执归零。这是离散回调模型证据。
3. **iOS `build-for-testing`通过**：generic iOS、Debug、签名关闭，使用缓存WebRTC，离线Rust bridge构建。首次沙箱运行受系统SwiftPM缓存访问限制，批准的主机访问完成编译；修复一处测试变量引用和旧连续用例断言后补验，随后对收尾的交接/治理修复完成增量验证。
4. **最小真实GPU冒烟通过**：Apple M2 Pro、8个暖态960×540 BGRA静态帧对，旧/新光流输出逐像素一致，切镜输出取消，三槽纹理lease容量/释放通过。GPU中位0.424→0.379ms（约10.5%），候选完成中位1.002→0.606ms（约39.5%）。MetalFX固色参考的8bit最大误差0.46，验证预处理→SR→锐化/最终单次抖动。
5. **会话边界、15条新增双语词条、diff检查通过**。Xcode自动重排词条后恢复原文本顺序，JSON语义一致；保留任务前已有修改。证据保存必要摘要与可复现探针，完整环境日志和临时构建按清单清理。

## 真机验收

Cloud30仅FG首轮日志已复核：稳态解码29.946FPS、GPU完成29.690FPS，生成尝试6/提交3/记录呈现1，latencyBudget拒绝1600；真实上屏计数存在漏记。已完成时钟失鲜、预算/呈现代际、显示delta三项修复，34项定向冒烟与iOS编译通过，修复后实际收益待新包复测。[实测分析与修复报告](2026-12-10-ios-xbox-video-pipeline-trace-1796879370107-2.md)。

新包Cloud30日志验证基线8样本持续保留，54.368秒稳态原帧提交/GPU/实际上屏均29.944FPS；生成8提交/8呈现、缺失时间0，合计观察到30.091FPS。1600→1588的预算拒绝仍占主导，quality3↔4循环、成本1秒过期回退与轻微未来时钟样本均已复核/机制复现；下一轮优先收敛成本与探测治理。音频尾缓冲201ms/target80ms，输入/功耗与完整A/V仍待验。[新日志报告](2026-12-10-ios-xbox-video-pipeline-trace-1796882156630-2.md)。

Mac GPU静态比较可证明此次提交合并的局部成本与像素等价。iOS网络/恢复健康、media/steady supply、原帧与生成帧推进、submit/present P95/P99、动态720↔1080↔1440和30↔60、120↔60切换需要实际串流trace。工程冒烟尚未覆盖真实运动伪影、持续60/120FPS、功耗、thermal长测、输入到画面与A/V偏差。

按RFC使用同机同游戏同网络短测基础/SR/FG/SR＋FG，优先Cloud30、Cloud60、Home60；核对原帧推进率、实际年龄及等待额度，再观察生成显示收益。首轮推荐平衡档、720p生成工作尺寸；操作响应优先场景选择低延迟档。M5保留独立shadow观测与实验门禁。

## 收尾

用户要求整体复查后，确认并修复6类时序/成本问题。新增5组在修改前复现9个失败断言，修复后50项通过；完整生产Interpolator/Scheduler组合的第二次失败等待36.892→0ms，iOS全量和最终增量编译通过。此前验证覆盖遗漏的退出、冷暖来源、SR计费、回调顺序、恢复信用与存储尺寸边界详见[复审报告](2026-12-10-ios-video-pipeline-whole-chain-review.md)。整体真机稳定性继续待验。

2026-12-10新增成本/探测修复已完成：成本失鲜保留确认值、3对/125ms与2s冷却探测、真实复用证据恢复、物理相位/回调接收新鲜度拆分；单compute encoder、最多一张源纹理导入缓存、固定三槽占用位及批量完成诊断落地。41项定向冒烟、generic iOS编译和BGRA/NV12真实GPU像素对照通过，Mac候选完成中位1.417→0.841ms；真机收益待验。[本轮报告](2026-12-10-ios-video-cost-probe-refinement.md)与[证据](../../dev-docs/validation/2026-12-10-ios-xbox-video-pipeline-m1-m4/cost-probe-refinement/README.md)记录具体边界与清理结果。

[清理证据](../../dev-docs/validation/2026-12-10-ios-xbox-video-pipeline-m1-m4/cleanup.json)：确认本轮构建/测试/GPU进程结束，移除登记的隔离临时目录与全部DerivedData、xcresult、探针app、一次性脚本及中间日志，约913.8MiB；清理后可用空间29.46GiB。最终证据、任务前已有改动、共享依赖/构建缓存保留。
