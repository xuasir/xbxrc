# iOS Metal 4 插帧接入与呈现调度优化

状态：工程完成，真机验收待接续。2026-12-09 用户明确授权“先深度完整优先优化接入流程和呈现调度”。沿用 [Metal 4 接入 RFC](2026-12-08-ios-metal4-frame-interpolation.md)，本轮保持源帧率、720p 原帧和统一 1080p 空间超分，1080p 源准入接续实测后推进。

## 背景与目标

[真机复盘](../../dev-docs/validation/2026-12-08-ios-metal4-frame-interpolation/performance-review-2026-12-09.md)记录 1687 次尝试、683 次 deadline、1569 次 previousOriginalUnavailable；稳定总呈现约 37.59 FPS，合成 onTime 为 0。当前接入每候选有 4～5 次 CPU/GPU 往返与输出拷贝。

目标是提高连续候选覆盖率、降低接入成本，并使原帧与合成在同一源时间轴上有序呈现。原帧反馈、恢复事实、libwebrtc 解码、RenderQueue、latest-only mailbox 与 surface/render fence 保持现有职责。

## 呈现合同

- 连续三段约 30 FPS 的 RTP/到达间隔确认 cadence。按 90 kHz 源时间推进目标；起始原帧目标由 arrival + 一个源间隔对齐最近实际原帧的显示相位，中间帧目标为该目标减半个源间隔。
- 前瞻限制在 1.5 个源间隔，目标偏离新锚点超过 12ms 或超出上限时重新锚定。断供、格式/旋转/色彩变化、cadence 变化与 scope 退役清理时间轴。
- 生成启动只依赖源帧、处理器与期限。提交合成时检查前原帧已提交、目标有序和 following source/scope 仍有效。每时刻保持一个最新原帧、一个候选、一个合成渲染票据。
- 原帧与合成使用 present(atTime:)；原帧在目标前至多 33.33ms 的提交窗口获取 drawable。合成到期退役后原帧按原目标推进。实际上屏与 GPU completion 分开测量。
- 前瞻会增加约 33～50ms 的 30 FPS 本地前瞻（稳定抖动下可更短）；它提供后一原帧依赖所需时间。实机输入响应、音画同步与原帧长尾必须验收。

## GPU 接入合同

- 颜色转换和运动估计使用独立经典 Metal 预处理队列；GPU shared event 建立该队列到 Metal 4 的依赖，完成回报作为 allocator/输入纹理安全复用边界。
- 连续相邻候选复用前帧颜色与三级亮度金字塔；跳跃、错误清理缓存并按真正前帧重建 native 历史。历史 prime 保持独立编码完成边界。
- native 输出使用固定数量私有纹理 lease；lease 持有到呈现 GPU completion，退役候选自动归还。RIFE 沿用有界 CVPixelBuffer 输出。
- 删除 native 输出到 CVPixelBuffer 的 blit/import。最终画质处理和空间超分维持两类帧一致。

## 诊断与验证

补齐完整候选耗时（含失败/到期）、预处理 GPU 时间/排队、native 单次 GPU 时间/prime 次数、缓存命中及全显示时间轴间隔。保持原帧恢复/反馈计数独立。

必要验收：时间轴 wrap/抖动/退役、前帧缓存与 lease 有界生命周期、诊断隔离；一次 iOS build-for-testing 与主机 GPU/逻辑冒烟。真机同场景比较供给、恢复健康、提交/上屏长尾、原帧/合成间隔和输入响应。归档最小证据并清理本轮临时构建目录。

## 交付结果

接入、缓存、lease、时序与诊断已实施，iOS构建及主机GPU/逻辑冒烟通过。[工程报告](../reports/2026-12-09-ios-frame-generation-scheduling.md)记录最终行为、证据与真机边界。
