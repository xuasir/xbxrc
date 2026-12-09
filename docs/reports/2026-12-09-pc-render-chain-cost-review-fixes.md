# PC 渲染成本审查后修正

- 日期：2026-12-09
- 状态：两项审查发现已修正，定向冒烟通过；Windows/Z2E 的整链收益接续设备验收。
- 关联：[审查报告](2026-12-09-pc-render-chain-cost-review.md)、[改造 RFC](../rfcs/2026-12-09-pc-render-chain-cost-refactor.md)、[修正证据](../../dev-docs/validation/2026-12-09-pc-render-chain-cost-review-fixes/README.md)。

## 修正结果

1. **EASU 纹理驻留与账本对齐。** [WebGLFrameProcessor](../../src/player/infra/render/webgl-frame-processor.ts:560) 在执行计划退出重建时调用 [Fsr1ReconstructionPass.releaseTarget](../../src/player/infra/render/fsr1-reconstruction-pass.ts:306)，释放纹理/FBO并清空尺寸、精度和容量；保留 EASU 程序。源尺寸回落后重新分配目标，程序直接复用。该处理覆盖 SR 保持开启时源尺寸达到输出尺寸的情况。
2. **收端快照恢复原生计量。** [RenderWorkerHost](../../src/player/infra/render/render-worker-host.ts:190) 对收到的控制回复使用 `JSON.stringify(message).length * 2`，沿审查中本地 V8 更快的基线。入口时钟和 snapshot ACK 保持在计量之前；captureResult 像素继续免计量。帧/ACK 和控制发端保持既有 `renderMetadataBytes` 路径。
3. **验收来源更新。** 原改造的规划阶段检查保留为 `planning-checks.json`；当前入口补入本轮真实定向结果，并将首批实施报告记录与本轮复验范围分开标注。

## 最小验证

- 一次定向 Vitest：3 文件、130 项通过，覆盖 renderer scheduling、RenderWorkerHost、renderMetadataBytes。
- 动态尺寸回归：1920×1080→2560×1440→1920×1080。退出重建时删除原纹理/FBO，`gpuObjects` 减少 2，计划中间目标归零；恢复时重新分配目标，program 编译总数保持 2，最终销毁释放两个分配周期的资源。
- 收端回归：确认事件顺序为 ACK→原生计量，累计字节差与 JSON 基准一致，captureResult 保持免计量；既有校准入口时钟、代次、配置和截图用例一起通过。
- `pnpm lint:fix` 与 `pnpm exec vue-tsc --noEmit` 均 exitCode=0。
- 源码指纹、局部修正 diff、文档链接、`git diff --check` 与清理结果归档于修正证据目录。

## 边界与后续

本轮业务变更限定于 EASU 目标生命周期和 Main 收端计量，锐化、去色带、超分采样及帧调度沿前轮实现。源尺寸在重建边界往返时会发生目标重新分配，保留程序降低同步编译成本；实际往返频率和尾延迟以设备数据确认。

用户常用 1440p 请求 / 1080p 屏幕场景继续按当前单 pass 合同运行。导入、解码表面和 GPU/合成排队仍按原 RFC 的 M3/M4 设备准入推进；下一步建议采集 Z2E 同机分段数据，为显示网格缩小与导入/排队改造排序。
