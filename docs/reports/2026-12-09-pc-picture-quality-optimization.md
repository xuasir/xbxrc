# PC 去色带、锐化与超分画质优化

2026-12-09，单窗口执行。按照[画质分析](../isu/2026-12-09-pc-motion-clarity-review.md)完成一次共享 WebGL 模块内的局部优化，工程验证通过，Z2E 实机运动观感与 GPU 成本待验。

## 结果

- 去色带复用四点采样，增加 RGB 方向反转保护，最大平滑权重从 0.8 收敛到 0.35。修正采用 `processed + weight × (neighborMean − center)`，保留经过保护的锐化增量；低对比周期纹理的方向反转抑制平滑。[shader](../../src/player/infra/render/debanding-shader.ts)
- USM/CAS 用既有采样的方向梯度及邻域范围建立结构置信度，定向弱边缘采用较低软门限，平坦残差沿用原噪声底。增益上限、色度和过冲保护保持既有参数。「清晰」强度继续为 0.6。[处理器](../../src/player/infra/render/webgl-frame-processor.ts) · [参数](../../src/player/infra/render/sharpening-tuning.ts)
- EASU 重建和缩放锐化的中间颜色目标共用资源准入，支持 `EXT_color_buffer_float` 且 FBO 完整时采用 RGBA16F/LINEAR；扩展缺省或半浮点 FBO 准入失败时采用 RGBA8。能力结果绑定 context 缓存，资源失败清理闭合。[颜色目标](../../src/player/infra/render/webgl-color-target.ts) · [EASU](../../src/player/infra/render/fsr1-reconstruction-pass.ts)

帧源、所有权、latest-only、pass 数量、采样预算、源尺寸下限和配置合同沿现有机制执行。Windows `desynchronized=false` 修复继续生效。原画直通的零效果路径沿用单次读取，SR 达到源尺寸时继续跳过重建。最终 CSS/DPR 的缩小映射沿既有显示计划执行。

## 最小验收

一次定向 5 文件 150 项通过，覆盖锐化噪声/过冲、结构弱边缘、两种纹理精度/回退/资源失败，以及既有渲染调度与生命周期。`pnpm lint:fix`、`pnpm typecheck` 通过。

一次隔离无界面 Chromium / ANGLE SwiftShader 编译实际 shader，并运行 USM、CAS、缩放锐化 + 最终呈现、实际 EASU + 锐化 + 去色带，以及屏蔽扩展后的实际 EASU RGBA8 回退。[像素证据](../../dev-docs/validation/2026-12-09-pc-picture-quality-optimization/pixels.json)

| 同源图案/指标 | 优化前 | 优化后 |
| --- | --- | --- |
| 两像素周期 125/131，最终纹理幅度 | 3.262 码值 | 4.272 码值 |
| 四像素周期 127/127/129/129，原图幅度 1 | 0.614 码值 | 1.000 码值 |
| 四像素周期 125/125/131/131，最终纹理幅度 | 3.614 码值 | 4.185 码值 |
| 无锐化暗部台阶边界绝对差 | 原画 140 | 去色带后 110 |
| 去色带开/关硬边缘最大差 | — | 1 码值 |
| 固定 ±1 码值噪声，USM 新增最大差 | — | 0 码值 |
| EASU 中间量对 RGBA32F 参考的 RGB 平均绝对误差 | 0.0003986 | 0.00003279 |

上述纹理幅度为固定输出区域内按输入相位相关统计，包含最终量化与固定抖动；精度误差约降低 12.2 倍。它们证明所测空间处理的质量和回退行为，Z2E 原视频的运动收益及硬件性能由实机确认。

## 成本与实机范围

方向保护复用已有读取，新增工作主要为局部 ALU。RGBA16F 中间目标每像素 8 字节，RGBA8 为 4 字节；仅在原本需要重建或缩放锐化中间目标时分配。该变化增加目标纹理显存和读写带宽，软件 GPU 像素结果与 Windows 吞吐各有验证范围。较低平滑权重优先保留细节，明显色带的平滑程度需要实机对照。

当前用户反馈局域网网络很好、主机串流 1440p。网络健康与实际码率、恢复链事件、media supply、steady supply、submit/present 长尾及帧供给 delta 的新量化证据均待同场景日志；本轮代码保持这些监督与口径。真实 GPU、物理上屏与屏幕运动清晰度继续由设备证据确认。

建议 Z2E 保持 1440p 和当前串流设置，用「清晰锐化 + 去色带」在相同场景转动约 10 秒、停止约 5 秒，随后单独关闭去色带比较细节、台阶、颗粒和节拍。SR 用真实低分辨率放大场景验收。

证据、工作区保护、链接/diff 检查及清理结果归档于[验收目录](../../dev-docs/validation/2026-12-09-pc-picture-quality-optimization/README.md)。
