# 桌面生产日志

## 采集与保存

串流开始时创建独立会话，持续保存每秒健康窗、实际配置与能力、输入聚合、错误与异常前后窗/最强同帧证据、结束摘要及清理结果。媒体异常保存在同一时间线，主动采集和请求异常保留为可单独选择的专项记录。轻量模式继续保存串流每秒摘要，并减少串流外的后台详情。

唯一Rust writer执行应用日志、会话分片、专项窗口与索引写入。RTC事实250ms、业务状态100ms；详细Renderer分布和供给证据沿原1Hz聚合，逐帧路径只推进已有数值环。前端日志入口先准入、按生产白名单投影，再批量运输；普通运行期记录8ms合批，执行边界与明确关键事件立即排空。

## 导出

串流菜单的「导出本次完整日志」和设置的「导出最近串流日志」默认选择最近会话，从启动到点击导出后的写入确认点。设置历史记录可选择更早的串流；专项记录和手动采集各自按引用导出。后台导出固定来源句柄、长度和确认序号，ZIP流式压缩，源记录继续保留。

ZIP包含 `runtime-trace.jsonl`、`manifest.json`、`config-snapshot.json`、`summary.md`。账户、token、地址、路径、输入内容与动态文本沿生产白名单脱敏，sessionId在每份导出中映射为局部编号。config-snapshot属于导出时设置，播放manifest记录实际应用配置。

## 保留预算

| 保存内容 | 预算 | 超预算行为 |
| --- | --- | --- |
| 串流会话 | 最多8次，共256MiB；每次8片×16MiB | 整次淘汰最旧会话；当前会话保留首片与最近7片，累计storageDroppedRows |
| 应用production日志 | 5片×16MiB | 原应用轮转 |
| 专项记录 | 最多12条，共64MiB；自动2MiB、手动16MiB | 原专项裁剪/淘汰 |
| 前端运输 | 256条/512KiB，4个真实RPC槽 | 保留来源配额，关键事件可释放本来源普通记录，完整记账 |

常态媒体回放约291KiB/min，输入约55KiB/min；128MiB会话可保留约6小时常态详细证据，实际长度随异常密度变化。超过预算会在清单声明裁剪。启动时按分片头/尾恢复未及时写入索引的正文；活跃会话跨重启标记中断。外部清理或磁盘写入失败按缺口/错误声明。

## 解读与验收

`seq`属于会话归档，`sourceSequence`属于原写线程；跨分片裁剪会形成会话序号缺口。源observedAtMs及generation用于跨线程时序；tsMs属于Rust接纳时刻。

manifest bundle v2保持trace schema v3 / production contract v1。`evidenceQuality`分别声明实际健康行数、缺失healthSequence、采集有效比例、最大采样间隔、生命周期覆盖与存储裁剪；`rangeTruncated`覆盖存储/导出裁剪，`exportBytesTruncated`专门表示导出字节预算裁剪。活动会话可导出当前全部证据，正常结束声明start/cleanup/ended summary。

结束/检查点摘要的trace附`constructionCpuTotalMs/MaxMs`、`batchSendCpuMaxMs`、`submittedBytes`与`ackWaitMaxMs`。构造包含同步入队，RPC同步提交是其中可能重叠的子范围，两个CPU指标分别解读；submittedBytes计记录JSON正文，ACK等待包含后端排队与处理。GC、跨线程复制、GPU和真实scanout继续按独立能力与实机观测解释。

直接分析ZIP，整个过程在内存中读取：

```sh
python3 -B scripts/production_trace_health_report.py /absolute/path/stream.zip --output /absolute/path/report.json
python3 -B scripts/production_trace_health_report.py /absolute/path/stream.zip --fail-on-gate --require-clean-ending
```

分析器同时读取清单、原写线程序号和六维健康。存储/导出裁剪、健康缺口及异常证据状态进入`INSUFFICIENT_EVIDENCE`。网络、恢复、media supply、steady supply、submit/present长尾和帧供给delta分别依据真实字段判断。
