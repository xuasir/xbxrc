# PC 导入优化与排队治理方案核对

2026-12-09，单窗口方案细化；业务源码修改 0，第二批工程 planned。

- [更新后的改造 RFC](../../../docs/rfcs/2026-12-09-pc-render-chain-cost-refactor.md)
- [方案前工作区指纹](source-baseline.json)
- [最小文档/源码保护检查](checks.json)
- [导入 API 历史实测约束](../2026-11-26-pc-upload-historical-comparison/README.md)
- [Chromium 导入/合成与解码表面证据](../2026-12-08-pc-flicker-root-investigation/chromium-resource-evidence.md:404)

当前源码确认：FramePacer 的 ≥60FPS 分支按候选节奏放行；RenderWorkerFrameSource 在同步消费后 ACK；Reader 保持 pending latest + 单帧在途；GpuCompletionProbe 使用提交后独立任务插入的 1Hz fence，实际 GPU 队列计数与呈现仍有独立资格。

下一批固定先做 M3+M4：上传前压力准入、GPU 样本帧身份/派发误差资格、采样端等价 Y 映射导入候选；默认启用按 Windows/Z2E 单变量和组合收益选定。显示网格缩小继续沿后续专项。
