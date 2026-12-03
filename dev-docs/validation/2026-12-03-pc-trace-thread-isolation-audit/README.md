# PC 串流 trace 执行域与同步成本审计

2026-12-03，按用户要求分析现有 Browser 功能架构内的诊断隔离。范围为 Main、Reader、Render、Input Worker 的诊断生产，以及当前 Rust recorder/writer。运行时代码沿用当前实现；本轮归档源码事实、既有日志与一次成本冒烟。

## 判断与建议

trace 的聚合、投影、编码可以进入独立诊断执行域；Window 继续承担 DOM/peer/Gamepad 事实读取和当前 Tauri RPC 的最小交接。当前已有独立写盘线程，值得优先处理的是逐帧诊断 JSON 和日志准入覆盖。建议先完成这两项局部收敛，再按 WebView 的聚合/编码成本决定独立 Diagnostics Worker；媒体、输入、恢复、轨道与 GPU 所有权沿当前架构。

| 执行域 | 当前同步工作 | 隔离判断 |
| --- | --- | --- |
| Main | Browser trace 在准入后构造 payload、production 投影、JSON.stringify/TextEncoder；Render 控制快照又做 JSON 字节估计；输入日志逐条调用 RPC | 优先统一有界异步入口、前置过滤和低频聚合；独立诊断 Worker 可承担纯计算，Window 保留必要事实和 RPC 交接 |
| Reader Worker | 连续 read、latest/inFlight、每帧数值时钟与小型 timing 元数据 | 当前已与 Main/Render 直接帧链分离；保持读帧、latest 和 ACK 资格，诊断输出只留有界数值事实 |
| Render Worker | 每帧接收与 ACK 的元数据字节统计各做一次 JSON；100ms 数值快照，1Hz 分位数排序与诊断对象复制 | 移出或批量化逐帧 JSON 诊断，保留即时帧处理/ACK和当前监督所需累计事实；1Hz聚合迁移按成本门决定 |
| Rust recorder/writer | recorder 在生产侧持 inner 锁执行策略、JSONL 编码和诊断上下文维护；writer 独占文件、轮转、裁剪和flush | 写盘已独立且有界try_send；生产侧锁与编码可再收敛，迁移时保留64KiB单行、8MiB队列、代次FIFO和诊断上下文合同 |

## 源码证据

- [Browser trace准入与编码](/Users/guo.xu/Documents/code/games/xbxrc/src/streaming/runtime/browser-runtime-trace.ts:113)：profile、节流和条数准入先于payload；每条接受事件在Main计算JSON UTF-8字节。队列32条/256KiB，RPC并发4，2秒超时继续占用真实在途slot。这些约束属于该producer。
- [输入日志入口](/Users/guo.xu/Documents/code/games/xbxrc/src/player/app/input/InputService.ts:14)、[批量日志转发](/Users/guo.xu/Documents/code/games/xbxrc/src/player/app/input/input-worker-host.ts:335)：Input Worker 内最多64条trace，100ms快照交接；Main逐条调用recordEvent，producer的32条/256KiB/4并发约束覆盖范围独立。普通输入trace按100ms节流，数字边沿可以立即记录；慢RPC场景的Main在途日志缺少该producer统一账本。
- [逐帧字节估计](/Users/guo.xu/Documents/code/games/xbxrc/src/player/infra/render/render-worker-protocol.ts:68)、[接收前估计](/Users/guo.xu/Documents/code/games/xbxrc/src/player/infra/render/render-worker-frame-source.ts:78)、[ACK后估计](/Users/guo.xu/Documents/code/games/xbxrc/src/player/infra/render/render-worker-frame-source.ts:139)：统计JSON元数据字符串长度×2；60fps对应约120次JSON/秒。收到帧时估计位于accept之前；ACK实际postMessage之后的估计继续占用Render事件循环。
- [Main快照估计](/Users/guo.xu/Documents/code/games/xbxrc/src/player/infra/render/render-worker-host.ts:178)：收到控制消息先JSON估计，快照随后接纳和ACK；约10Hz快照与1Hz完整聚合均经过该路径。这里统计应用元数据估计，宿主VideoFrame、structured clone和IPC真实字节分别属于能力观测。
- [Render收集计时](/Users/guo.xu/Documents/code/games/xbxrc/src/player/infra/render/render-worker-runtime.ts:225)、[分位数排序](/Users/guo.xu/Documents/code/games/xbxrc/src/shared/latency-window.ts:36)：collect每100ms调度，aggregate每秒一次；固定数值环在record时写入，snapshot时排序并缓存。
- [异常取证](/Users/guo.xu/Documents/code/games/xbxrc/src/player/infra/render/decoded-frame-observer.ts:162)、[采样门](/Users/guo.xu/Documents/code/games/xbxrc/src/player/infra/render/frame-supply-diagnostics.ts:32)：异常对象的reasons/times在每次异常时构造，随后在record内按1Hz取证。持续异常时可将采样资格前移，保留累计次数和必要故障事实。
- [Rust编码锁](/Users/guo.xu/Documents/code/games/xbxrc/src-tauri/src/mods/runtime_trace/service.rs:760)、[行编码](/Users/guo.xu/Documents/code/games/xbxrc/src-tauri/src/mods/runtime_trace/service.rs:805)、[独立writer](/Users/guo.xu/Documents/code/games/xbxrc/src-tauri/src/mods/runtime_trace/writer.rs:142)、[try_send](/Users/guo.xu/Documents/code/games/xbxrc/src-tauri/src/mods/runtime_trace/writer.rs:187)：当前异步范围覆盖文件I/O，生产侧编码及Mutex竞争另行计入。

## 既有日志与成本证据

复用[前一轮日志审计](../2026-12-02-pc-log-review-1796204585244/README.md)，原件SHA256为e442ede91eafd5be23fe433f8af8d1a78a6effb2e7cc7f6b88aa079f4fd3b78a，构建98d563a7；1591行均为dev、187个原始RTC采样，媒体计数覆盖46.872秒。原摘要和原始终态seq重新核对，见[log-facts.json](log-facts.json)。

- seq1552的Render终态：486次快照、49次aggregate，collect累计53ms、均值0.109ms、最大1ms；Main收到506条Render控制消息，累计元数据估计约2.10MB。帧链2762帧/2762ACK，元数据计数函数同时承担逐帧诊断工作。
- collect计时范围覆盖快照收集；postMessage structured clone、帧/ACK的JSON统计、Main快照回调成本分别位于该计时之外。longtask状态46份均为unavailable，关键线程上的长任务归因保留能力边界。
- seq1553及既有健康摘要的producer/backend丢弃、超时、失败计数均为0；预算通知0。日志证明该样本的已观察队列有界，输入直调RPC的Main在途状态仍需专门取证。
- 同窗网络RTT均值约19.35ms、累计视频丢包约0.151%，NACK31、PLI1；received/decode各2763、submit2758。三次冻结累计0.745秒、末窗submit间隔P95/P99=26/33ms，既有报告将首处定位到接收供给、后两处定位到短暂接收→解码积压。当前trace成本证据与冻结的因果链需要设备级对照；Browser ReferenceChain和物理scanout按原能力限定。

一次独立runner执行[tests.log](tests.log)：2文件9项通过，覆盖准入前过滤、真实RPC在途slot、慢桥接队列预算、production 30分钟覆盖与成本门。受控production聚合/编码P95=0.190333ms，满足既有0.5ms门；健康记录1801条、最大3890字节。见[production-cost.json](production-cost.json)。

一次Node v24.21.0微测使用真实日志中最大payload和生产frameMessageBytes函数：23,313字节renderTelemetry JSON/UTF-8编码P95约0.046ms；代表性frame+ACK两次元数据估计均值约0.00147ms/对。见[metadata-cost.json](metadata-cost.json)。这组结果覆盖V8本地编码，WKWebView/JSC、IPC、structured clone、GC和线程调度由设备证据补齐。

## 保持功能架构的优化次序

1. 收敛帧/ACK与Main快照中的同步JSON字节诊断。核心路径记录固定数字、有界样本；字节聚合进入低频诊断环节。已有字节字段明确估计口径，变更时保留schema及来源说明；原生帧transfer、ACK资格、latest、shader和媒体调度保持当前合同。
2. 将输入与各串流诊断入口纳入统一producer预算，先检查profile/节流/容量，再构造和排队。日志压力通过合并/丢弃低价值观测结算，关键事件优先，丢弃事实持续记账。业务发送、首帧、恢复和帧ACK的完成资格由原事实链决定；日志交接独立结算。
3. 聚合/编码持续成为WebView长尾来源时，在现有诊断服务内部接入独立Diagnostics Worker。Window采集事实，Worker消费有界批次和固定数值环，输出低频不可变诊断；当前Tauri RPC的Window交接及单一Rust writer继续使用原服务。新Worker的消息、复制、内存和终止代次成本与原方案一并验收。

把生产侧Rust行编码移入writer需要同步处理对象入队前的容量预算、配置代次与诊断上下文FIFO；只移动编码位置会改变现有队列记账基础。该项按当前recorder/writer内部收敛，前置保持原预算合同。

当前成本证据支持先做1/2，独立诊断Worker作为成本驱动的接续。隔离目标是日志拥塞时Main采样、Reader更新latest、Render处理/ACK和输入发送继续推进；CPU和内存带宽的共享影响以长尾对照验收。

## 最小验收与清理

[manifest.json](manifest.json)记录19个源码/测试指纹与证据；[checks.json](checks.json)记录源码和索引保护、原日志哈希、测试计数、链接/diff与临时清理结果。测试与微测各执行一次，当前功能代码保持原指纹；原日志继续复用已有归档。临时根/private/tmp/xbxrc-pc-trace-isolation-20261203-r1-_1f9aiu0在最终证据归档后清理，保留证据与共享缓存。

历史边界见[PC执行域RFC](../../../docs/rfcs/2026-11-26-pc-streaming-execution-domains.md)：M3允许按聚合成本引入独立诊断执行域，Window事实、现有RPC与单一Rust writer继续保持归属。
