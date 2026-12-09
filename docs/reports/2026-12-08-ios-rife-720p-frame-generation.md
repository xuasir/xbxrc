# iOS 720p RIFE 生帧与 1080p MetalFX 工程交付

已将当前帧生成实现接入 `手动 1280×720 原帧 → RIFE 720p 生帧 → MetalFX 空间超分 1920×1080 → 呈现`。生帧模式下，720p 原帧与合成帧共用最终 1080p 处理纹理，drawable 继续按既有画面比例输出。[RFC](../rfcs/2026-12-08-ios-rife-720p-frame-generation.md)

RifeMetal 固定 v0.1.8 和对应提交，使用 `.balanced`、单个 0.5 中间相位。NV12 全/有限范围沿现有颜色矩阵转为 BGRA，RIFE 的前帧特征缓存按真正相邻候选复用。模型加载、完整预热、GPU 颜色转换和同步推理由独立队列承担；两张 RGB 输入复用，输出池分配上限两张，最多一个处理任务。

RenderQueue 继续管理候选、14 ms 提交期限、合成后原帧的最小显示间隔及作用域退役。原帧承担首帧、反馈和恢复事实，合成帧单列实际呈现计数。准备失败、尺寸/格式不符、更新原帧及超时均沿原帧路径。帧率识别沿用稳定约 30 FPS 准入；本轮使用用户手动 720p，后续降频由线路验收承接。

设置已说明 720p 输入与 1080p 输出，帧生成开启时显示有效超分状态，保存的独立超分偏好保持。显示诊断加入后端、准备阶段、生帧处理 P95/P99 与增强处理尺寸，trace 记录 `enhancementOutputWidth/Height`。固定模型、iOS shader、Apache-2.0 与模型上游 MIT 归因均确认打入应用。

iPhoneOS 27.2 完整无签名构建通过；设备 `build-for-testing` 编译通过，覆盖更新的 StreamingExecutionTests 及现有 UI 合同测试。host 实际执行生产声明提取的尺寸、720p 准入、兼容回退、RTP 回绕/节奏、候选/期限、RIFE trace、有界耗时样本和增强纹理尺寸探针。工程 plist、串流边界与 diff 检查通过。[验证证据](../../dev-docs/validation/2026-12-08-ios-rife-720p-frame-generation/README.md)

真机验收关注准备进入 `ready`、合成实际呈现计数连续增加、增强处理尺寸 `1920×1080`，并对照同场景的网络/恢复、媒体与稳态供给、原帧 delta、提交/实际呈现 P95/P99、输入响应、音画同步与持续温升。当前 14 ms 提交期限可能使较慢设备频繁回退；iPhone 实时预算和均匀 60 FPS 节奏需实际呈现时间线证明。

本轮临时目录及构建产物已清理，保留精简日志摘要、可复现逻辑探针、源/资源指纹和清理记录。优先完成手动 720p 的真机线路验收，再推进降频。

用户首轮 iPad8,6 实测确认 720p / 420f、RIFE balanced 准备 ready 与 1080p 原帧增强处理。合成尝试 581，deadline 577、newerOriginal 4，合成实际呈现 0；末窗 RIFE 处理 P95/P99 49.26/64.03 ms。当前本地处理预算阻断实时生帧，优先验证 fast 和拆分缓存重建/纯推理耗时。[实测分析](../../dev-docs/validation/2026-12-08-ios-rife-720p-frame-generation/ipad-cloud-1796723776869.md)。

后续已接入可选 Metal 4 原生 MetalFX 后端，默认选择 MetalFX，RIFE 保留对照；手动720p/1080p输出与候选期限合同保持。[Metal 4 工程报告](2026-12-08-ios-metal4-frame-interpolation.md)。
