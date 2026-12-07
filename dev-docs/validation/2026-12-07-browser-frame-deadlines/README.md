# Browser 帧期限修复证据

工程修复与离线复核通过；真实Windows游玩、屏幕闪烁与输入到像素响应为Validation Pending。

- [报告](../../../docs/reports/2026-12-07-browser-frame-deadlines.md)与[RFC](../../../docs/rfcs/2026-12-07-browser-frame-deadlines.md)。
- [replay.mjs](replay.mjs)：从仓库根执行`node dev-docs/validation/2026-12-07-browser-frame-deadlines/replay.mjs`，加载实际TS源码，校验并只读前轮gzip，执行六组回放。
- [replay.json](replay.json)：90份真实供给记录过producer；逐帧节拍、新增时钟与成熟health为明确标注的机制模型。
- [production-metrics.json](production-metrics.json)：259项定向测试中的30分钟模型；并发成本值保持模型资格。
- [production-cost-isolated.json](production-cost-isolated.json)：启用成本硬门的单独runner，编码P95=0.2855ms。
- [trace-loss-recheck.json](trace-loss-recheck.json)：仅重算五窗损失门，D缺计数的PASS保持能力限定。
- [budget-diagnostic.json](budget-diagnostic.json)：高精度历史health成熟模型的压缩分段大小。
- [validation-repairs.json](validation-repairs.json)：验证发现的问题及修正，代替重复中间日志。
- [checks.json](checks.json)、[cleanup.json](cleanup.json)：最终指纹、计数、链接、diff冒烟与清理清单。

最终Vitest/Python/Rust/lint/typecheck/独立成本/回放输出合并保存在[verification-outputs.txt](verification-outputs.txt)，重复日志按本轮清单清理。源码回归fixture为[src/streaming/runtime/__fixtures__/livetime-supply.json](../../../src/streaming/runtime/__fixtures__/livetime-supply.json)。

范围约束：原件无写入，单窗口执行，既有Tauri/Vue/TS/Rust与Browser WebRTC主线；GPU探针保持异步单fence。原日志的设备事实与修复后模型分别记录，物理present证据接续实机验收。
