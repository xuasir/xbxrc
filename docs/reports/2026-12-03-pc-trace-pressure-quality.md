# PC串流trace减负与日志保真交付

本轮完成Render帧/ACK元数据精确计数、Main快照ACK顺序、统一有界运输与Rust生产侧锁收敛。Main继续持有设备采集和现有RPC门面，Reader、Render与Input Worker按原媒体及输入职责运行。截图与协议网络共享沿用户限定范围。

| 执行域 | 交付行为 |
| --- | --- |
| Main | Browser、输入、生命周期、执行层及启动入口手柄诊断进入共享service。16条/64KiB、普通8ms合批、关键记录即时排空；来源独立配额，4个真实RPC slot，超时持续占槽。入队保存不可变JSON值，原源时间/代次/字段保持；健康日志记录窗口入口的运输快照，峰值与终态计数由运输账本保留。 |
| Reader/Render | 每条frame/ACK完整累计UTF-16元数据长度×2；字段名/短枚举长度缓存与浅对象计数减少整对象JSON。复杂扩展保持旧算法。Main快照ACK先于大JSON计数，控制消息先postMessage再计数。现有latest/帧释放/ACK与GPU资源归属持续生效。 |
| Input | InputCore与InputWorkerHost复用同一hook；main.ts的手柄采样/归属诊断也接入输入配额。原100ms详细发布、1Hz聚合和数字边沿选择保持。Worker源64条、Main128条/128KiB覆盖两轮源突发。 |
| Rust | recordBatch整批参数验证后逐条调用原recorder，返回原disposition；recordEvent兼容路径保留。publication共享护栏保留配置FIFO与上下文重放代次，inner独占锁缩至配置克隆。编码、有界reservation、文件序号及写盘沿现有单writer。 |

M0用改造前源码回放60秒，467条日志逐条事件/字段/源时刻/分布指纹相同，新增丢失0；覆盖32条Browser突发、64条输入突发、25ms RPC延迟、异常前后窗口、代次切换及关闭。RPC从467降至249，下降46.68%。另外验证7200条帧/ACK字节累计、undefined/非有限数/负零/转义及代理字符/协议扩展，以及部分入队、迟到或缺失回执、超时占槽和容量越界的质量标记。

Node元数据计数均值从0.000793至0.000605ms/条，约下降24%。正式批量装配的30分钟生产夹具保留1801条健康记录，正常日志约327552B/分钟、异常127687B/分钟；输入1800条健康记录约58051B/分钟，全部硬预算通过。生产聚合P95约0.213ms，前次Node基线为0.190ms；不可变JSON捕获增加少量计算，完整WebView/JSC、复制、GC、IPC与线程长尾净收益接续实机证据。

独立Diagnostics Worker按0.5ms成本门暂缓。Rust编码迁移至writer保持候选状态，当前完成锁收敛，继续使用已验收的64KiB单行与8MiB队列容量合同。

前端定向8文件94项、Rust trace 48项通过；cargo fmt、pnpm lint:fix、完整typecheck、三个Worker/32模块构建和diff检查通过。此前Render Host/InputService/runtime-host入口集成也通过。首轮旧测试的单条RPC假设、回放墙钟及临时Worker构建alias已修正；全局UI编辑中的临时模板/配置参数错误由该工作流修复，本轮保持其变更。源码指纹、索引保护及清理清单见[验收证据](../../dev-docs/validation/2026-12-03-pc-trace-pressure-quality/README.md)。

实机接续：10:46 Cloud/Home日志已运行有界批量运输，共享service累计4218条/2584批、RPC减少38.74%，峰23条/44,417B，所有来源排空且丢弃/超时/缺回执为0。Render终态collect分别平均0.106/0.098ms、约1ms/秒，最大2/1ms。继续暂缓Diagnostics Worker；完整Main编码、复制、RPC同步调用和GC的分布接续取证，详见[实机必要性复核](../../dev-docs/validation/2026-12-03-pc-diagnostics-worker-review/README.md)。

状态为Validation Pending。同档位1440p60、USM锐度3的Home连续前台配置段58.499秒；至少60秒持续资格、实体手柄短按/释放与完整WebView成本门继续待验。已观察运输与局部成本取得证据，网络/恢复、media/steady supply、submit/present长尾和帧供给delta按能力与窗口分别验收。

[RFC](../rfcs/2026-12-03-pc-trace-pressure-quality.md)
