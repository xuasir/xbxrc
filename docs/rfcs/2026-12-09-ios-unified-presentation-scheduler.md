# iOS 原帧、帧生成与真实上屏统一调度

## 状态与授权

- Completion：工程完成，真机验收待进行；Current State：validation-pending；Owner：主窗口；更新：2026-12-10。
- 用户要求核对原上屏逻辑与帧生成的适配，并明确授权“梳理完后直接实施”。本轮按现有 Swift/Metal 模块完成调度收敛。

## 背景与证据

帧生成接入前的 `d6cf6f6a` RenderWorker 使用 latest-only 原帧 mailbox、单个原帧 GPU 在途槽和 drawable 获取后选最新帧。随后加入 RTP 时间轴、候选截止、配对身份与共同相位；当前原帧计划保存在 interpolator，已提交前原帧保存在 worker，原帧 GPU 槽与生成 GPU 槽分别计数，真实 drawable 容量由 CAMetalLayer 管理。

[Home 1440p60 日志](../../dev-docs/validation/2026-12-09-ios-home-1440-sr-frame-generation/trace-1796808217249-4/README.md)稳定段原帧/生成帧/合计为 58.47/15.06/73.53 FPS，预算拒绝占 eligible 的 62.11%，请求到显示约 18.53ms、实际提前量 8.33ms。稳定网络 RTT P95=26ms，丢包约 0.027%，全部 121 个稳态窗口完整帧供给为正。启动供给停滞、恢复监督与呈现损失各自保留独立事实。

[生产纯类型探针](../../dev-docs/validation/2026-12-09-ios-unified-presentation-scheduler/scheduler-geometry.json)确认：连续 60 FPS、已提交相邻前原帧、1080p 默认预算 6.25ms 时，可用时间约 6.533ms；增加 0.4ms 派发等待后 119 对候选全部拒绝。30 FPS 与 720p 工作尺寸具备更多余量。0.4ms 为敏感性实验参数。

旧公式把**逻辑上屏目标**封顶为 arrival+1.5T，同时把相位提前量封顶为半源间隔。稳态候选 deadline 近似 `D−T/2−advance−submitLead`，1080p60 只剩 0.283ms 默认裕量。实测相位补偿与逻辑目标上限需要共同调整。6.56ms 光流 GPU 成本按每秒 60 对源帧核算吞吐；候选截止、呈现资源占用与平均吞吐分别验证。

## 目标与边界

1. 同一调度器持有当前原帧计划、可选中间帧目标、已提交原帧身份与请求、drawable 预留及 GPU 完成事实。
2. 原帧保持源画质与最新帧优先；生成到期、配对失效及资源不足时原帧继续推进。
3. 请求时间、期望真实上屏时间与实际 drawable 时间单列。前瞻保护约束落在**实际请求时间**，共同相位独立学习并有界。
4. 提交顺序保持 A→G(A,B)→B；已提交票据保持不可变，新源帧退役尚未提交的旧候选。
5. GPU 资源在 completion 后释放；drawable 容量在 presented/失败后归还；两个边界独立计数。

沿用现有 WebRTC、VideoToolbox、纯 Metal 光流、资源缓存、latest-only 入口、render/surface fence、原帧反馈和 Rust 恢复监督。前端、传输及生成算法保持现有职责。

## 调度与时间合同

`SDK decoded frame → latest ingress → source pair/cadence → PresentationScheduler → acquire/encode/commit → GPU completion / drawable presented → 原帧恢复事实与独立生成统计`

- `StreamingPresentationScheduler` 位于现有 render queue，统一维护计划和资源预留；interpolator 负责源格式/历史、cadence、准备与生成结果。
- 原帧、生成帧共享一份固定相位和一份配对计划。worker 从 scheduler 读取 original target/request，生成 Attempt 持有该次固定 target/request/deadline。
- 相位学习保留 8 样本、至少 3 样本生效和异常延迟过滤。实际提前量上限为 20ms，目标前瞻同时增加相位补偿；取消半源间隔对补偿值的耦合。
- 原帧请求前瞻上限保持 `1.5T`；逻辑真实上屏目标上限改为 `arrival + advance + 1.5T`。常态选择满足候选预算、原帧顺序与刷新相位的最早目标。共同相位变化投影到 RTP 预测目标；旧原帧使中点预算越过前瞻上限时，当前原帧沿最早目标推进。刷新相位舍入和预算比较保留浮点容差，保持连续节拍。
- 生成目标仍为两张已排程原帧逻辑目标的中点；准入同时校验前原帧身份、逻辑顺序和实际请求顺序。相位变化导致的跨期候选按同一门禁退役。
- 原帧提交窗口消费原帧 GPU P95（首样默认2ms），以 `min(originalRequest−cost, arrival+T−cost−1ms)` 限制候选等待。生成帧占满 drawable 时，按共同相位估计既有票据释放时间，要求原帧提交期限内仍有容量；相位初学阶段优先保留原帧槽位。
- drawable 获取前先预留容量；容量最多取当前 layer 的 2/3 张配置。GPU 完成后仍待上屏的 drawable 继续占用预留。容量恢复和完成回调均唤醒同一 render queue。
- 帧生成关闭或准备阶段沿用原帧直通；切换过程继续尊重已提交请求的单调顺序。scope/surface 重置退役计划，旧票据仅负责归还其资源。

## 模块与阶段

| 阶段 | 实施范围 | 验收 |
| --- | --- | --- |
| M1 调度所有权 | 新 scheduler；移出 interpolator 时间计划；worker 提交/完成/上屏反馈统一记账 | 连续身份、不可变计划、原帧优先和有界容量 |
| M2 时间与预算 | 相位/请求前瞻联动，候选预算与原帧提交窗口，实际请求顺序门禁 | 30/60 FPS 连续配对、18.53ms 相位、0.4ms 派发与成本变化 |
| M3 诊断与装配 | 原帧/生成 GPU 与 drawable 预留分开投影；Xcode 文件装配 | 正式定向测试及一次 generic iOS build-for-testing |

现有 `StreamingFrameInterpolation*` 纯类型名称保留，相关类型归入 scheduler 文件；业务调用统一经过 scheduler。旧 scheduling、presentation-fix、recovery-continuity RFC 保留历史与真机待验记录，本任务承接当前调度改造。

## 最小验证与真机边界

- [x] 生产纯类型与正式定向测试：连续稳态、批量源帧、相位变化、候选超期、GPU/present 回调顺序、容量恢复与重置。
- [x] 一次 generic iOS build-for-testing，验证 app/test 装配；源码格式和 diff 冒烟。
- [x] 保存修改后指纹、测试/编译摘要、失败诊断与临时清理清单。
- [ ] 真机同场景开关帧生成各约 60 秒：网络健康、恢复链、media/steady supply、帧 delta、原帧/生成上屏率、请求偏差与 submit/present P95/P99。

真实 120 FPS、输入到画面的延迟、音画同步、温升和图像伪影由真机验收。逻辑目标的补偿增加可能改变 drawable 等待分布；容量预留和原帧期限共同限制实际排队。当前 trace 缺少构建指纹，日志用作问题证据，源码与主机探针用作工程验证。

## 执行记录

- [x] 链路、历史与成熟配对预算审查完成；5 个生产纯类型敏感性场景通过。
- [x] M1–M3 工程改造；20项当前生产纯类型/Telemetry/正式XCTest主机冒烟通过。连续30/60 FPS各180张原帧保留全部提交机会，稳态160对候选全部通过模型门禁；包含双/三drawable容量、GPU/present回调乱序、失败、旧票据退役、原帧期限与请求顺序。
- [x] generic iOS工程编译通过（37.963s）；报告与证据归档，临时清理按本轮路径清单完成。
