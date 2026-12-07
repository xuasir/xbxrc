# 长玩接收缓冲与源节拍修复验收

[报告](../../../docs/reports/2026-12-07-livetime-receive-cadence-fixes.md) · [RFC](../../../docs/rfcs/2026-12-07-livetime-receive-cadence-fixes.md)

- `checks.json`：定向112项前端测试、Rust合同、lint/typecheck、范围保护、失败修复摘要及清理结果。
- `runtime-tests-final.txt`、`rust-contract.txt`、`lint-final.txt`、`typecheck-final.txt`：最终验证输出；其余通过项及受影响复验记录汇总于checks。
- `replay-manifests.mjs`、`manifest-replay.json`：当前TS发布实现对原225份manifest的回放，保留62份及原seq；原gzip与源码SHA256可复核。

运行回放：在仓库根目录执行`node dev-docs/validation/2026-12-07-livetime-receive-cadence-fixes/replay-manifests.mjs`。

视频jitterBufferTarget=0属于标准额外缓冲请求；实际最小值仍由浏览器自适应。原接收→预计呈现代理、原生源节拍、物理canvas上屏分别保留时间边界，200ms系统停顿与闪烁像素结果待新构建自然游玩验收。
