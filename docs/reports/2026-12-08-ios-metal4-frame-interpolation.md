# iOS Metal 4 原生 MetalFX 插帧工程交付

已接入 `MTL4FXFrameInterpolator`，由 `MTLFXFrameInterpolatorDescriptor.makeFrameInterpolator(device:compiler:)` 创建，使用 Metal 4 command buffer/queue 编码与提交。工程阶段完成，任务状态为 Validation Pending，真机实际呈现与画质待验。[RFC](../rfcs/2026-12-08-ios-metal4-frame-interpolation.md) · [验证证据](../../dev-docs/validation/2026-12-08-ios-metal4-frame-interpolation/README.md)。

设置支持选择“MetalFX（Metal 4）”和“RIFE Metal”，默认 MetalFX；旧偏好缺少算法字段时迁移到新默认。原生后端按 `supportsMetal4FX` 和空间超分能力准入，RIFE 保留其独立能力门禁。帧生成仍由用户手动选择 1280×720，要求稳定约 30 FPS；原帧和 720p 合成帧统一经 MetalFX 空间超分到 1920×1080，再沿既有 CAMetalLayer 呈现。

串流的图像辅助输入沿现有 GPU 色彩转换与三级亮度金字塔块匹配产生，最终运动纹理为 320×180，方向为当前像素指向上一帧，缩放系数为 4。深度采用常量 0.5 的实验性平面适配，抖动为零，UI 输入留空，iOS 27 相机矩阵为 identity。trace 明示 `metalFXMetal4`、`imagePyramidBlockMatching`、`experimentalFlatPlane`，并记录转换、运动、原生插帧、复制耗时和处理错误。

原生输出使用 SDK 要求的 private 纹理，再复制至现有有界 BGRA 输出池。颜色/运动 GPU 完成、Metal 4 commit feedback 完成、输出复制完成构成顺序边界；等待归 processingQueue，allocator 在完成后重置，residency set 管理实际使用的纹理。首次及前帧历史跳跃先按真实前帧预置；转换、运动或输出失败会清空历史标识。

原帧反馈、恢复、mailbox、RenderQueue 和 14 ms 候选提交期限保持。配置更新先 `quiesce` 清空候选并推进 revision，后端进入格式键；旧生成结果校验 source ID/execution scope，旧 drawable 校验 surface fence/render epoch。最后审查修复 RIFE 呈现准入的重复 Metal 4 能力条件，两个后端统一消费所选算法的能力结果。

iPhoneOS 27.2 / iOS 26.0 最低目标的 `build-for-testing` 通过，包含应用、更新的 XBXRCTests 和 XBXRCUITests 编译。主机逻辑探针实际执行通过，覆盖旧 JSON 迁移、RIFE 保存、原生输入来源/错误/耗时 trace、720p→1080p 和期限合同。工程 plist、串流边界和 diff 检查通过。

M2 Pro 实际 GPU 冒烟确认静止运动为零，(+8,-4) 平移对应的运动中位为 (-2,+1)，检测 ROI 精确匹配 84.58%；原生预热与 720p 常色输出成功。单次主机转换/运动/原生插帧/复制约 1.93/0.99/7.33/0.33 ms，其中原生处理包含历史预置。主机测试使用最小 frame metadata 适配，iOS 完整构建使用真实生产类型；设备 XCTest 执行和移动端连续性能由真机验收。

剩余风险集中在实验性平面深度对遮挡的处理、有限运动搜索与周期纹理误匹配、烧入 HUD/透明物体及快速镜头，以及真机预算与温升。常色 GPU 冒烟证明系统线路可执行，连续视频中的中间相位和实际显示节奏需视频样例证明。

真机选择“MetalFX（Metal 4）”、手动 720p，先核验 backend 为 `metalFXMetal4`、准备进入 `ready`、合成实际呈现持续增加、增强尺寸为 1920×1080。对照同场景的网络健康、恢复链、media supply、steady supply、原帧 delta、提交/实际呈现 P95/P99，同时检查镜头/HUD、输入响应、音画同步、算法切换和后台恢复。后续以保持源帧率/画质为约束优化GPU与显示流水线，核验1080p源能力。

本轮保留精简构建/GPU/逻辑证据、可复现探针、源指纹及清理记录；隔离临时目录的清理结果见 [cleanup.txt](../../dev-docs/validation/2026-12-08-ios-metal4-frame-interpolation/cleanup.txt)。

2026-12-09 用户 iPhone18,2 实测确认原生 MetalFX ready、720p/420f、1080p空间超分与1004张合成实际呈现。1687次尝试中683次deadline，稳定统计段总帧率约37.59FPS，合成onTime=0；原生处理末窗P95/P99约11.37/13.72ms，成功候选sourceToReady约13.63/13.91ms，余量接近14ms期限。优先统一原帧/合成实际呈现时间轴并压缩本地处理开销，均匀60FPS、同机画质与温升继续验收。[真机日志分析](../../dev-docs/validation/2026-12-08-ios-metal4-frame-interpolation/iphone-cloud-1796778868929.md)。

同日用户明确保持源帧率与清晰度，性能版优先优化候选准入、GPU同步、连续历史、颜色/金字塔复用及输出纹理直通，核验1080p源与30/60FPS源合同。前轮推进降频的建议过早；当前方向由本次约束承接。[性能瓶颈与同类产品对照](../../dev-docs/validation/2026-12-08-ios-metal4-frame-interpolation/performance-review-2026-12-09.md)。
