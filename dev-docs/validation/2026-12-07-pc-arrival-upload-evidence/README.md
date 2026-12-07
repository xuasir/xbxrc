# 自动到达与首帧导入证据

工程完成，实机效果待新构建自然游玩。任务见[报告](../../../docs/reports/2026-12-07-pc-arrival-upload-evidence.md)与[RFC](../../../docs/rfcs/2026-12-07-pc-arrival-upload-evidence.md)。

- `arrival-replay.json`：实际新投影回放原日志，视频零到达504ms、总入站零到达253ms、出站391B，恢复增量一致。原日志SHA256与performance epoch保留。
- `replay-arrival.mjs`：复算入口；仓库根执行 `node dev-docs/validation/2026-12-07-pc-arrival-upload-evidence/replay-arrival.mjs`，使用Node24原生TypeScript支持。读取原日志并写回同目录结果。
- `source-manifest.json`、`build-manifest.json`：最终源文件指纹、原日志指纹、最终Worker构建资产摘要。
- `tests-first.txt`、`tests.txt`、`failure-path.txt`、`failure-projection-final.txt`、`projection-final.txt`、`rust-contract.txt`：定向验收、失败回退与共享合同。初次缺字段断言与枚举失败单独保留；最终受影响范围均通过。
- `production-budget.txt`、`production-metrics.json`：30分钟模拟，1801健康行，最大3882B，正常309725.1B/min、异常128585B/min，发布P95 0.434ms，采集丢弃0。
- `production-budget-first.txt`、`health-budget-probe.json`、`budget-probe.txt`：超限诊断。一次性源码探针已删除；模拟健康行保留用于解释紧凑投影决策。
- `lint.txt`、`typecheck.txt`、`build.txt`、`checks.txt`、`cleanup.json`：最终静态/构建/指纹冒烟及临时清理；前次格式、类型与fixture诊断另存。

完整与异常记录的 `receiveArrival` 保持命名字段。生产健康中的 `packetDeltas` 顺序为视频/音频/总入站包，`byteDeltas` 为入站/出站字节，`packetAgeMaxMs` 为视频/音频/候选对，`idleMaxMs` 为视频/音频/总入站；`null` 表示未知，覆盖与重置另存。新首帧状态 `rendererFirstUploadObserved.firstUpload` 记录 `texImageMs`、`errorCheckMs` 与结果，原 upload 总口径保持。

原日志保留；本轮临时目录和预算探针路径已清理，释放约4.99MiB，临时路径剩余0。共享构建缓存与并发诊断导出证据保留。
