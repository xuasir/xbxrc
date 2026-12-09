# iOS Metal 4 原生 MetalFX 插帧

## 状态与授权

2026-12-08，Validation Pending；工程完成，真机验收待执行，主窗口直接执行。用户明确要求接入 MetalFX 原生插帧，基于 Metal 4；沿用此前手动 720p、固定 1080p 空间超分和原帧回退的范围。本 RFC 在实施前明确本轮输入适配与 GPU 生命周期，用户本轮指令为执行授权。[工程报告](../reports/2026-12-08-ios-metal4-frame-interpolation.md) · [证据](../../dev-docs/validation/2026-12-08-ios-metal4-frame-interpolation/README.md)。

## 目标与边界

新增可选 MetalFX Metal 4 后端，使用 `MTLFXFrameInterpolatorDescriptor.makeFrameInterpolator(device:compiler:)` 创建 `MTL4FXFrameInterpolator`，通过 `MTL4CommandBuffer` 编码与 `MTL4CommandQueue` 提交。MetalFX 与 RIFE 共用现有插帧候选、输出池、期限及 RenderQueue/CAMetalLayer 呈现合同，原帧继续承担反馈和恢复事实。

保持实际 1280×720、稳定约 30 FPS 准入，原帧与合成帧共用 1920×1080 空间超分。默认选择 MetalFX，RIFE 保留用于对照；旧 JSON 缺少算法字段时采用新默认。设备以 `supportsMetal4FX` 与空间超分能力查询准入，能力失败记录明确原因。

## 视频输入适配

串流提供解码画面。先沿现有 GPU 色彩转换取得原始 BGRA，再以三级亮度金字塔及局部块匹配估计当前像素指向上一帧的图像运动，低分辨率运动场与像素缩放写入 MetalFX。深度采用明确标记的实验性平面深度；抖动为零、UI 纹理留空，iOS 27 相机矩阵保持 identity（SDK 定义为未提供）。输入策略通过 trace 明示，真实深度、相机和独立 HUD 合同留给后续阶段。

该适配验证系统插帧在二维视频上的可用性。遮挡、快速转镜头、透明物体及烧入 HUD 的画质需要真机样例；系统 API 支持与游戏引擎原始辅助数据的画质分别验收。场景/候选跳跃按实际前帧重新预置历史。

## GPU 资源与同步

MetalFX 要求 private 输出纹理。固定复用颜色、运动、平面深度及 private 输出，Metal 4 residency set 管理使用资源。RGB/运动估计复用当前 Metal 管线，GPU 完成后进入 Metal 4 插帧；Metal 4 commit feedback 确认完成与错误，随后 blit 至现有有界 BGRA 输出池。GPU 等待均归插帧 processingQueue，原帧渲染继续由现有 RenderQueue 承担。

allocator 在 GPU 完成后重置；历史预置、格式/配置/后台/停止退役保持作用域合同。最多一个处理任务，输出池上限两张，所有纹理/缓冲引用保留到完成。

## 实施与验收

- [x] 设置算法选择与偏好迁移，动态设备准入。
- [x] GPU 颜色/图像运动适配与 Metal 4 原生插帧。
- [x] 后端、输入策略、转换/运动/插帧/输出耗时及错误诊断。
- [x] Swift/Metal 及 iOS 应用/测试目标编译；主机 GPU 与迁移/期限逻辑实际冒烟。
- [x] 归档证据与清理本轮 `/private/tmp/xbxrc-ios-metal4fx-z99d8a64`（目录占用约 922 MiB，已确认路径消失）。
- [ ] 真机均匀60FPS、原帧延迟、运动/HUD画质、功耗与温升；iPhone18,2首轮已确认1004张合成实际呈现，稳定统计段总帧率约37.59FPS，调度与处理预算待优化。[实测](../../dev-docs/validation/2026-12-08-ios-metal4-frame-interpolation/iphone-cloud-1796778868929.md)。

14 ms 提交期限与合成实际呈现目标继续独立观测；本轮先完成 Metal 4 线路与正确退役。2026-12-09 用户明确保持源帧率与画质，后续优先优化GPU流水线与显示时间轴，并核验1080p原帧/合成能力。上一轮 iPad8,6 的 RIFE balanced 处理 P95/P99 49/64 ms、合成呈现 0，为后端对照基线。

## 工程验证结果

iPhoneOS 27.2 SDK、iOS 26.0 最低目标的完整 `build-for-testing` 通过，覆盖应用和更新的 XCTest/UI 测试目标编译。初始接线后，分别对粗层半像素修复、失败历史退役及 RIFE 独立能力门禁修复做定向复验，通过后结束构建验证。

M2 Pro 实际 GPU 执行确认静止运动为零，(+8,-4) 平移的四分之一网格运动中位为 (-2,+1)，ROI 精确匹配 84.58%；原生 Metal 4 插帧预热与 720p 常色输出成功。单次主机颜色转换/运动/原生处理/复制约 1.93/0.99/7.33/0.33 ms，原生处理包含历史预置；这组记录具备主机冒烟资格，移动端连续预算由真机记录确认。

配置更新经 `quiesce` 清空候选与推进 revision，旧 GPU 结果以 source ID/execution scope 退役；算法参与格式键。帧生成呈现准入统一查询所选后端能力，固定 1080p 增强输出保留独立能力检查。

## 2026-12-09 性能方向修正

当前720p/约30FPS是原型工程准入，14ms是应用候选期限。真机主要问题包括前帧实际呈现准入、4～5次GPU完成往返、历史跳跃双次native编码、前帧颜色/金字塔重复处理及输出复制。MetalFX单次native GPU耗时与历史重置占比需补齐；以保持源帧率和原帧清晰度为约束优化，扩展1080p源与独立辅助运动网格。[源码与产品对照复盘](../../dev-docs/validation/2026-12-08-ios-metal4-frame-interpolation/performance-review-2026-12-09.md)。
