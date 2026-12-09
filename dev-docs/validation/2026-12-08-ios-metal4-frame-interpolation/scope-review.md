# 后端切换与 GPU 资源作用域审查

`StreamingMetalVideoSurfaceView.updatePicture` → `requestConfiguration` 先推进 surface fence，再 `await worker.quiesce()`，最后用最新偏好 `worker.configure`。`StreamingRenderWorker.quiesce` 在 RenderQueue 清空插帧候选；`StreamingFrameInterpolator.reset` 清空前帧/节奏/pending，推进 revision，并在 processingQueue 顺序退役旧 session。

旧 prepare 完成以 revision 核验回报，旧生成完成以 source ID 与 execution scope 核验 pending；旧 drawable 的回报检查 surface fence/render epoch。`Format.backend` 参与等值比较，切换后按选中算法重新准备。配置、后台、停止仍沿既有退役合同。

最后审查移除 `frameInterpolationEnabled` 中冗余的全局 Metal 4 条件。offer、等待、取合成候选与呈现统一消费 `supports(selectedBackend)`：MetalFX 依赖原生 Metal 4 插帧与空间超分能力，RIFE 消费其既有空间超分能力门禁。固定 1080p 增强尺寸独立于选中插帧后端的能力，实际空间超分沿既有支持检查。

资源方面，经典 Metal 的颜色转换/运动完成 → Metal 4 commit feedback 完成 → 经典 Metal private 输出复制完成，均在 processingQueue 等待。allocator 在 native GPU 完成后 reset；输入 CVMetalTexture、原帧和输出缓冲保持至完成；residency set 覆盖 Metal 4 实际使用的公开纹理；同时最多一个处理任务、两张输出池分配。

本轮静态审查与完整设备编译覆盖上述路径。串流中的切换、后台恢复与实际呈现由真机验收。
