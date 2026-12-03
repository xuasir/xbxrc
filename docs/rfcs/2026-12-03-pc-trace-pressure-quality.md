# PC 串流 trace 减负与日志保真 RFC

## 状态

- 完成度：M0/M1/M2与M4锁收敛已交付；M3与writer编码迁移按成本门保留当前执行域。
- 当前状态：validation-pending；工程验收完成，实机运输/局部成本已取证，完整成本与持续资格待验。
- 执行方式：主窗口单窗口，按阶段直接执行。
- 更新日期：2026-12-03，Asia/Shanghai。
- 用户要求：保持功能架构，降低 Main/Reader/Render 的诊断压力，同时保持采集日志质量。

## 背景与目标

[源码与成本审计](../../dev-docs/validation/2026-12-03-pc-trace-thread-isolation-audit/README.md)定位到Render逐帧接收/ACK约120次每秒的JSON字节诊断、Main快照编码、输入日志直调RPC的准入覆盖缺口。现有Rust writer已独立写盘；旧dev日志collect均值0.109ms/max1ms，Node production聚合/编码P95为0.190ms。WebView完整编码、复制和调度成本接续设备取证。

方案通过减少重复工作、批量运输及按成本迁移纯诊断计算来减负。日志保真与性能构成两道验收门；当前profile的事件选择、字段和事实采样节拍作为基线。

## 固定边界

Window持有Vue/DOM、peer/音频、Gamepad与几何导航、当前RPC门面；Reader/Render/Input Worker保持现有职责。诊断接续现有service与单一Rust writer，schema v3、production contract v1、文件预算、诊断导出与账户/会话隔离保持原合同。

恢复监督使用现有事实快照和Rust决策权；首帧、输入发送、latest、帧transfer、ACK及GPU资源生命周期依据原媒体链推进。截图与协议网络共享沿用户限定范围。独立Diagnostics Worker仅作为现有诊断服务内部执行域，按成本门进入。

## 日志保真合同

| 项目 | 保持要求 | 验证方式 |
| --- | --- | --- |
| 事件与字段 | 相同profile下每条已入选事件的event、category、dimension、importance、sessionId及payload保持原语义；dev详细事件保留 | 相同输入回放逐事件比较；运输回执/写入顺序字段单独比较 |
| 事实节拍 | RTC 250ms、Worker事实100ms、健康/分位数1Hz及当前异常前后窗口保持 | 检查sampleId、覆盖时长、窗口范围与序列连续性 |
| 发生时间 | 源事件发生时保存原observedAtMs、clockDomain和各generation；排队和写盘耗时单独记账 | 延迟RPC后核对源时间原值、时钟转换次数与作用域 |
| 计数与分布 | 每次帧/ACK/输入状态累计保持准确，256项等原保留样本窗口原样计算分位数；峰值、异常与归零继续留证 | 累计值、P95/P99/max、源重置和结束摘要对照 |
| 顺序与关闭 | 同producer逐事件有序；writer继续分配单调seq；跨producer按源时钟复盘；停止排空同代次已接纳事件 | 部分入队、迟到回执、重绑、flush/停止夹具 |
| 容量压力 | 正常与约定压力夹具新增丢失为0；关键事件和异常前后证据完整 | 明确逐层计数与缺口；容量越界标记证据受损，质量门判失败 |

批量运输保留每条已入选记录，内部样本聚合保留原窗口的全部样本。统一准入使用Rust导出的策略；未知事件先保留原语义并纳入容量账本，补齐策略后才前置过滤。各producer保留独立配额，健康快照、输入突发与生命周期事件具有明确余量。

有限缓冲与持续不可用writer具有既有容量边界。容量越界通过现有budget notice和分层摘要明确记录，相关窗口标记证据受损；该窗口进入验收失败，优化版本按原模式保留或回退。计数完整与记录完整分别验收。

## 分阶段方案

### M0：建立保真基线与压力范围

复用已有日志、production成本runner和典型frame/ACK消息。构造一次包含60fps持续供给、64条输入trace突发、Browser队列32条占满、短RPC延迟、异常前后窗口、代次切换和结束flush的受控回放。

记录原输出事件清单、源时间、字段、累计值、分位数、字节诊断与层级丢弃计数。测量完整Main/Render诊断CPU、JSON次数、IPC次数/正文量、队列峰值和帧交付/ACK长尾；计时覆盖编码及postMessage/RPC调用的同步部分。明确该夹具支持的延迟与突发上限。

### M1：移出热路径重复JSON，保持原字节口径

处理[frameMessageBytes](/Users/guo.xu/Documents/code/games/xbxrc/src/player/infra/render/render-worker-protocol.ts:68)、Render帧入口/ACK与Main控制快照计数。

- 固定scope、字段名与枚举的序列化长度按代次缓存；固定协议的数值和可选字段使用轻量计数。保持现有JSON元数据UTF-16长度×2的估计值。
- 旧JSON算法作为等价oracle，覆盖undefined、NaN/Infinity、负零、转义字符串、代理字符、可选字段和协议扩展；新消息形状沿兼容路径处理。
- 相同不可变快照的长度计算复用一次；发生变化的新快照取得新值。每条frame/ACK继续完整累计。
- 一次成本对照同时检查CPU和分配量。轻量计数取得净收益后替换；原算法作为成本门未通过时的保留实现。

该阶段保持日志采样、事件数量和字段内容；减少大JSON字符串及重复计算。避免把Main的编码负担集中转移到Render。

### M2：统一入口、保留配额、批量RPC运输

将[Browser producer](/Users/guo.xu/Documents/code/games/xbxrc/src/streaming/runtime/browser-runtime-trace.ts:113)、InputService、InputWorkerHost与串流生命周期trace接入同一诊断服务入口。Rust继续提供profile/descriptor及最终入队判定。

- 捕获源事实后进入所属producer队列；先执行同语义策略与容量准入，再进行重投影/编码。
- 保留Browser现有32条/256KiB、Input Worker源64条以及执行层现有32在途限制的独立性。Main新增共享pending候选上限为256条/512KiB，按M0最高突发和阻塞积压分配输入、健康与生命周期余量；最终配额在M0后固定，并在getPolicy合同中明确归属。
- 在现有runtimeTrace RPC命名空间增加recordBatch，调用现有recorder处理每条记录；recordEvent继续作为兼容路径。候选批次最多16条/64KiB，普通记录8ms合批，关键故障/生命周期事件即时触发排空，保持RPC并发上限4。
- 全局计数同时覆盖pending与真实在途批次；每条记录返回原disposition。超时继续占用真实slot，批内部分入队分别记账，传输结果不明确时记录unknown，重试资格通过明确幂等合同确定。
- 内部producer序号、batchId和回执账本与最终JSONL语义分开；正常行继续使用现有字段，质量异常进入现有notice/终态摘要，兼顾production行/分钟预算。

初值属于原型参数，M0验证容量和延迟后固定。普通记录的运输等待保持源observedAtMs原值；root tsMs继续遵循Rust现有记录时刻含义。相同producer顺序、关键故障时序与所有门禁结果需在回放中一致。

批量RPC摊薄调用、Promise及回执成本。对象批次的Window序列化与复制继续计入成本门，保留当前Tauri桥接装配。

### M3：按收益迁移纯诊断聚合

M1/M2后，WebView聚合/编码超过既有0.5ms成本门，或受控对照确认其显著影响Main/Render长尾时，接入独立Diagnostics Worker。

各核心执行域写固定数值环和累计值；按原1Hz窗口交付不可变样本快照，Worker使用全部原保留样本完成分位数、trace投影与编码。数据携带源时刻、样本范围及代次，低频交接使用有界双缓冲。逐帧业务路径保持当前frame/ACK链；Window承担必要事实采集和RPC交接，Rust writer继续唯一落盘。

用于实时恢复与输入资格的当前事实保留在原执行域；诊断Worker结果按来源/新鲜度接纳。额外消息、源复制、返回复制、内存和停止排空成本进入同一个成本门。收益不足时采用M1/M2结果。

### M4：Rust生产侧锁与编码的内部收敛

先缩短recorder持锁区域，把不可变policy/generation事实与后续编码分开，同时保持配置FIFO和诊断上下文一致性。将行编码移入writer作为后续候选，需要先建立对象入队前的容量约束，保持64KiB单行、8MiB队列与reservation覆盖在途正文的原合同；文件与控制指令仍由现有writer处理。

## 影响模块

- M1：render-worker-protocol、render-worker-frame-source、render-worker-host及其诊断计数测试。
- M2：browser-runtime-trace、InputService/InputWorkerHost、runtime-host/useStreamExecution、shared/rpc/runtimeTrace与contract、Rust runtime_trace/rpc及trace_contract。
- M3：LatencyWindow/RenderObservation/DecodedFrameObserver的诊断快照、现有诊断service及Worker适配；StatsService中的业务事实继续按原装配。
- M4：Rust runtime_trace/service、writer、runtime_state及诊断上下文合同。

## 验收与交付顺序

- [x] 保真门：同profile逐事件/字段/源时刻/顺序/累计值/分布及结束摘要一致，正常与约定压力用例新增丢失0。
- [x] 预算门：现有单行、分钟、队列和分层丢弃合同通过，critical/健康/输入配额能够覆盖M0负载。
- [ ] 成本门：同环境一次受控前后对照，Main/Render同步CPU、分配、RPC数与长尾取得净改善；原0.5msproduction成本门持续通过。
- [ ] 实机门：同档位至少60秒，日志覆盖/时序与六维健康联合复盘，网络/恢复、media/steady supply、submit/present长尾和帧供给delta各自留证。
- [x] 最小工程验收：定向前端/Rust测试及必要fmt/lint/typecheck，各阶段仅复验改变的范围；证据归档与本轮临时清理收口。

推荐实施顺序为M0→M1→M2；M3按成本门接续，M4按剩余锁/编码成本接续。每阶段独立验证日志保真，收益与质量均通过后进入下一阶段。

## 规划进度

- [x] 复用源码审计与已有成本基线。
- [x] 明确保真合同、容量边界和实施次序。
- [x] 完成文档/源码保护最小冒烟：[规划检查](../../dev-docs/validation/2026-12-03-pc-trace-pressure-quality-plan/checks.json)。
- [x] 实施M0/M1/M2。
- [x] 按成本门决定M3/M4：M3暂缓；M4完成锁收敛，保留有界编码与现有writer。

## 实施结果（2026-12-03）

- M0：改造前producer源码生成60秒黄金回放，467条事件/字段/源时刻/分布指纹一致；含32条Browser突发、64条输入突发、25ms RPC延迟、异常前后窗口、代次切换和关闭排空。逐帧字节oracle另外覆盖3600帧/ACK累计及特殊JSON值。
- M1：采用字段名/短枚举长度缓存和浅对象精确计数，复杂扩展回落原JSON算法；Main快照ACK前移到计数之前，命令计数在postMessage后完成。完整大快照继续使用一次原生JSON计数。健康日志运输字段取窗口入口快照，本轮新增压力峰值与结束累计由运输账本留证。
- M2：Browser、InputService/InputWorkerHost、runtime-host、useStreamExecution及main.ts手柄采样/归属诊断接入同一service。16条/64KiB、8ms合批、4个真实RPC slot；同来源批次依回执FIFO，critical触发即时排空。Browser保留32 pending/256KiB、36条总归属；Input Main配额128条/128KiB，源Worker64条保持；execution/runtimeHost各32条/64KiB。共享上限256条/512KiB覆盖pending与真实在途正文。每条入队时保留与旧IPC相同的不可变JSON值；逐条disposition、unknown、受超时影响记录、丢失与证据受损分别累计。`inFlight`保持RPC槽含义，`inFlightRows`额外记录在途条数。质量异常使用已有终态trace字段与failed/timeout状态，dev附完整运输账本。
- M4：共享publication护栏覆盖配置切代、记录入队及诊断上下文重放；inner独占锁缩至不可变配置克隆，编码在其外完成。单writer、64KiB行、8MiB reservation/FIFO继续使用原实现；4 producer/400行/8次配置切换回放保持全量及来源顺序。
- M3决策：Node生产聚合P95约0.213ms，低于0.5ms门；额外Diagnostics Worker接续设备成本证据。Rust对象入队/编码迁移保持候选状态，现有容量合同与writer继续生效。

Node元数据计数均值约降低24%，受控RPC从467降至249（46.68%）；生产聚合P95由前次Node基线0.190ms至0.213ms，新增不可变JSON捕获具有额外成本。完整WebView/JSC、GC、IPC及Main/Render长尾净收益保留实机门，成本验收项持续待证。

实机接续M3决策（2026-12-03）：最近完整串流日志为10:46的Cloud/Home两会话，Render终态collect分别95ms/900次与60ms/614次，平均0.106/0.098ms，约1ms/秒；单次历史峰2/1ms。共享service累计4218条/2584批，RPC减少38.74%，峰23条/44,417B，全部排空，丢弃/超时/缺回执及backend IO失败为0。继续暂缓独立Diagnostics Worker，保留有界批量方案。

collect仅覆盖快照与1Hz聚合；逐帧计数、structured clone、Main payload/JSON/RPC同步调用及GC的完整实机分布继续待证。Cloud的2ms峰首次投影与零入包同窗，因果仍需完整成本/系统证据；Home主要冻结伴随已解码帧供给停顿，同窗transfer/ACK≤5ms。Home连续前台配置段58.499秒，60秒持续资格继续保留待验。[专项复核](../../dev-docs/validation/2026-12-03-pc-diagnostics-worker-review/README.md)记录源锚点、六维健康与最小验证。

工程证据：[验收目录](../../dev-docs/validation/2026-12-03-pc-trace-pressure-quality/README.md)；[交付报告](../reports/2026-12-03-pc-trace-pressure-quality.md)。
