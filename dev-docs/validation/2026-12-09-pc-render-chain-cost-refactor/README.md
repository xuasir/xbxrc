# PC 全链路成本改造验收（第一批：M0–M2）

2026-12-09，`release/test` / `005cbfb2` 基线，单窗口。经 RFC 评审修订后，第一批（轻量化 M0 + 精简 M1 + 同步 M2）工程实施与自动验证已闭合；M3/M4 与 1440→1080 显示网格缩小待 Windows/Z2E 实机对照数据准入。

- [改造 RFC](../../../docs/rfcs/2026-12-09-pc-render-chain-cost-refactor.md)
- [实施报告](../../../docs/reports/2026-12-09-pc-render-chain-cost-refactor.md)
- [前轮性能审计](../../../docs/isu/2026-12-09-pc-render-performance-audit.md)
- [方案阶段来源与工作区指纹](source-baseline.json)
- [当前实施与修正验证入口](checks.json)
- [方案阶段最小验证](planning-checks.json)
- [审查后修正及独立定向证据](../2026-12-09-pc-render-chain-cost-review-fixes/README.md)

首批实施报告记录的自动验证结果：
- `pnpm vitest run src/player/infra/render src/player/app/stats src/streaming/runtime`（去重 58 文件 618 项）全部通过；
- 30 分钟生产日志预算与成本门（`PRODUCTION_TRACE_VERIFY_COST=1`）：`maxHealthRowBytes = 3882B <= 4096B`、`normalBytesPerMinute = 308585.1B <= 327680B`、`healthEncodingP95Ms = 0.287ms <= 0.5ms`、`dropped = 0`、`producerRowOversized = 0`；
- `pnpm lint:fix`、`pnpm exec vue-tsc --noEmit`、`git diff --check` 全部通过；
- 本轮无 Rust 源码修改；仅在 `$PI_SCRATCH_DIR` 生成 1 份临时预算 JSON 并已即时清理，工作区无临时文件残留。

实机待验项：Windows/Z2E 3～5 分钟同机对照（同步定标前轮 12/09 画质优化成本与本轮收益）+ PresentMon/ETW 旁证，达门后决定第二批主战场。

审查后修正的独立复验：3 文件 130 项、lint:fix、vue-tsc 通过；覆盖闲置 EASU 目标释放/程序复用及收端原生 JSON 计量。原 `checks.json` 的 planned 记录已保留为 `planning-checks.json`，当前入口区分首批报告记录与本轮实际复验。
