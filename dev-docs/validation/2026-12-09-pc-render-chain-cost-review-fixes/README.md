# PC 渲染成本审查后修正证据

2026-12-09，主窗口直接修正 EASU 闲置目标与收端计量两项发现。

- [修正报告](../../../docs/reports/2026-12-09-pc-render-chain-cost-review-fixes.md)
- [修正前工作区指纹](source-baseline.json)
- [本轮局部源码补丁](source-fix.patch)
- [定向测试摘要](unit-tests.txt)：一次 3 文件、130 项通过。
- [格式检查摘要](lint.txt)：`pnpm lint:fix` exitCode=0。
- [类型检查摘要](typecheck.txt)：`pnpm exec vue-tsc --noEmit` exitCode=0。
- [最终检查及临时清理](checks.json)
- [前轮实际 WebGL/CPU 审查证据](../2026-12-09-pc-render-chain-cost-review/gpu-and-cost-probe.json)

回归重点：EASU→原尺寸→恢复 EASU 的目标释放/重新分配/程序复用；控制回复 ACK 先于原生字节计量，累计字节精确，截图像素保持免计量。算法像素证据沿用前轮，Windows/Z2E 整链性能收益接续实机验收。
