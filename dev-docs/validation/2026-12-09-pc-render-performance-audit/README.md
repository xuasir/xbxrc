# PC 渲染性能审计证据

2026-12-09，`release/test` / `005cbfb2`，当前工作区包含上一轮PC画质及既有iOS变更。本轮单窗口深度分析，业务源码变更0。

- [分析与候选任务](../../../docs/isu/2026-12-09-pc-render-performance-audit.md)
- [实际计划/调度模型](cost-model.json)
- [解码与receiver源码合同](decode-source-contract.json)
- [进入本轮时的已修改tracked文件指纹](workspace-baseline.json)
- [最小验收结果](checks.json)
- [首次工作区差分记录](initial-verification.json)

## 模型方法与计量边界

在内存中通过esbuild加载当前TypeScript，执行 `resolveBrowserRendererPlan`、`resolveSuperResolutionTierPlan` 和 `FramePacer`；模型保持当前清晰USM、去色带与配置合同。输入源/显示尺寸、SR开关和实际输出保存在 `cost-model.json.cases`；计划与shader源码指纹保存在 `sourceHashes`。

非SR分支：输出等于源时1 pass；输出大于源、锐化启用时源尺寸锐化 + 最终呈现2 pass。USM源pass为5条纹理指令/像素；启用去色带的最终缩放呈现为6条；1:1组合为9条。真实SR分支为EASU + 最终增强2 pass，兼容gather源码展开16条fetch、最终组合9条。源码指令与双线性过滤涉及的texel、编译器裁剪、缓存流量及GPU时间分别解释。

`applicationRasterPixels` 为各私有pass输出像素数之和。源网格候选用源像素数一次输出，减少比例为 `1-sourcePixels/applicationRasterPixels`。该候选保留最终合成成本；1440→1080当前已是一次源尺寸输出，源网格候选的减少比例为0。另行显示尺寸缩小的43.75%只表示单次最终输出像素减少。

中间量容量按每像素RGBA16F=8B、RGBA8=4B计算；一遍完整写+一遍完整读、60FPS的逻辑量为 `intermediatePixels * bytesPerPixel * 2 * 60 / 1e9` GB/s。实际重复采样、缓存/压缩、driver布局与DRAM流量具有设备测量范围。

准入模型为target60，一秒内按 `atMs = index * 1000/sourceFps` 产生均匀候选并调用当前 `FramePacer.admit`。60/90/120/144/165个候选全部准入，确认target≥60的latest-first语义。当前用户独立源帧率、GPU在途与呈现能力各有设备资格。

本轮模型用于验证结构性工作量和设计语义。Windows实际导入/执行/呈现收益与持续功耗接续同机对照；上一轮SwiftShader像素验证保留画质资格。

## 最小验证与清理

一次检查模型计算、模型源码指纹、已有tracked dirty文件指纹、文档本地链接和 `git diff --check`。分析文档沿探索模式交付，后续实施由 `task-run` 承接；本轮前端/Rust工程变更0。

用户追加全链路与功能完整保留要求后，补查WebRTC decoder/receiver合同并修订建议。视频receiver已经请求jitterBufferTarget=0；现有H.264 SDP patch声明maxFrameRate=60，高候选率模型保留调度压力资格。硬解信息、decode累计时长与buffer累计量已有Stats采集，Browser实际成本由新设备证据确认。

首次工作区指纹比对观察到6个iOS/任务账本文件在审计期间变化，其中账本的iOS调度任务从In Progress推进到Validation Pending。它们位于本轮写入范围之外，现状保留；本轮13个PC模型来源指纹全部一致。该差分作为共享工作区信息记录，审计产物独立验收。

本轮临时目录、系统临时文件、一次性脚本、截图、DerivedData与xcresult创建0；最终证据保留本目录。已有PC画质、iOS工程及其他任务产物保持各自归属。验收记录包含当前证据容量与可用磁盘空间。
