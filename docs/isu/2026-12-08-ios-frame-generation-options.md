# iOS 视频帧生成：MetalFX、RIFE Metal 与传统光流

2026-12-08 方案探索。用户明确要求后续帧生成方案避开 `VTFrameProcessor`，本记录比较替代方向。用户已确认手动 720p → RIFE 生帧 → MetalFX 1080p 输出，工程执行与验证见 [RFC](../rfcs/2026-12-08-ios-rife-720p-frame-generation.md)。

## 问题与目标

当前帧生成依赖 VideoToolbox 的专用配置，已有 Mac 实测的 `420f` 输入与 `420v` 支持要求发生阻断，并存在运行时尺寸限制。替代方案需要以 Xbox 串流解码帧为输入，在移动设备上取得可接受的画质、呈现节奏、输入延迟与功耗。

推荐优先验证 RIFE Metal 的视频插值路径，传统 Metal 光流作为低功耗候选，MetalFX 原生帧生成保留为需要额外输入契约验证的方案。

## 当前约束

- 客户端取得 NV12/BGRA 解码帧；远端游戏的深度、对象运动矢量、相机矩阵及独立游戏 HUD 图层均未接入。
- 保持现有 WebRTC 解码、音频、CVMetalTextureCache、RenderQueue、mailbox、commandBuffer 与 CAMetalLayer 呈现主线。算法接在解码后的现有画面处理链中。
- 原帧继续承担首帧、反馈和恢复事实，合成帧独立统计；输入/配置/后台/尺寸变化时重置历史。
- iOS 设备的热限制与持续功耗决定有效能力。分辨率灵活性需要由内存、带宽与处理预算共同限制。
- 双帧中间插值需要后一张原帧。在稳定 30 FPS、源帧间隔约 33.3 ms 的理想时间线上，要按均匀 60 FPS 显示 A→中间帧→B，显示缓冲至少覆盖约 16.7 ms 加合成处理时间；已有显示缓冲可以覆盖其中一部分。算法替换与呈现调度应分别验证。

## 方案比较

| 方案 | 主要输入与接入 | 画质与成本 | 当前优先级 |
| --- | --- | --- | --- |
| MetalFX 原生插帧 | `MTLFXFrameInterpolator`，标准接入使用当前/前帧颜色、运动与深度纹理及相关相机参数，设备运行时查询支持 | 系统实现、Metal 调度集成直接；现有串流需要补齐或估算辅助信息，其成本与误差必须一并计入 | 较低，先证明视频输入契约可用 |
| RIFE Metal | 两张 RGB 视频帧，MPSGraph IFNet 推理和自定义 Metal warp/blend | 有望改善遮挡和非刚体运动；模型推理、全分辨率 warp、特征缓存与内存带宽增加持续成本，HUD/文字仍可能变形 | 首选原型 |
| 自研传统 Metal 光流 | 两张亮度/颜色帧，图像金字塔、双向流、置信度、遮挡处理和 warp | 可按低分辨率流场控制预算，模型资源需求小；快速转镜头、遮挡、粒子、透明效果与纹理不足区域容易产生拉伸、重影或错误填补 | 低功耗候选，工程投入较高 |

上述画质与成本是算法和接口层面的判断，iPhone 同场景实测决定最终采用路线。本轮取得文档与源码证据，性能数据仍待设备测量。

### MetalFX 的实际能力与契约

上一轮回答描述的是仓库当前 MetalFX 空间超分用途。iOS 26 的框架本身已提供帧生成：[`MTLFXFrameInterpolator`](https://developer.apple.com/documentation/metalfx/mtlfxframeinterpolator)、[`MTLFXFrameInterpolatorBase`](https://developer.apple.com/documentation/metalfx/mtlfxframeinterpolatorbase)。本机 iPhoneOS 27.2 SDK 的 `MTLFXFrameInterpolator.h` 与官方页面均已核对。

描述符分别声明 color/depth/motion/UI 格式与尺寸，并提供 `supportsDevice`。插值器声明 `depthTexture`、`motionTexture`、motion vector scale、near/far plane、FOV、jitter 和历史颜色；iOS 27 增加相机矩阵等参数。标准运动方向为当前像素指向其上一帧位置。

深度、运动等纹理属性采用 nullable 类型；这点及文档中的协议 `Required` 标记分别描述类型与协议要求。仅靠这些声明推导任意 nil/常量辅助输入的画质与支持行为，需要运行时验证。对于视频客户端，可靠补充深度和运动输入会引入另一组估计工作，最终总成本应包含这些步骤。

### RifeMetal 的实际能力与待验项

已直接读取 [`cinemore/rife-metal`](https://github.com/cinemore/rife-metal) 当前 README、[`RifeInterpolator.swift`](https://github.com/cinemore/rife-metal/blob/main/Sources/RifeMetal/RifeInterpolator.swift) 和 [`RifeStream.swift`](https://github.com/cinemore/rife-metal/blob/main/Sources/RifeMetal/RifeStream.swift)。

- SwiftPM 库使用 MPSGraph 与 Metal，内置 Practical-RIFE v4.25 权重，资源约 11 MB。README 的依赖示例固定 0.1.8；模型资源大小与运行时内存占用分别计量。
- 当前 CVPixelBuffer 接口接受 BGRA/RGBA 8-bit，现有 NV12 需要沿 Metal 做正确的 YCbCr→RGB 转换。支持任意中间相位及 hq/balanced/fast 档位；balanced 使用半分辨率内部网格，fast 使用四分之一网格，最终全分辨率 warp 仍有成本。
- `RifeStream` 缓存前帧特征，支持单张合成结果写入调用者提供的输出缓冲区；部分档位与输出条件可直接 GPU 裁剪写入。其他路径仍存在 CPU pad/crop 或额外分配，应按实际尺寸和档位核对。
- 公共调用使用串行 `queue.sync`，GPU 完成等待必须放到现有渲染链之外的处理队列，RenderQueue 保持期限和结果选择职责。
- README 明确 iOS 16+ 目标可编译，iOS 真机运行验证仍列入待办；fast 的 4K30 属于项目目标描述。iPhone 的实时能力、持续功耗和高分辨率支持需要本项目测量。
- 仓库为 Apache-2.0，内置权重标注来源为 Practical-RIFE/MIT；具体采用版本和归因文件在接入时固定。

### 传统光流的实现边界

可在 Metal 亮度金字塔上估计双向流，在全分辨率颜色/NV12 上 warp，并利用前后向一致性与局部置信度处理遮挡。低置信度、场景切换及迟到工作应走明确的原帧回退；远端 HUD 已烧入视频，文字质量需要专项样例。

Apple Vision 的 `VNGenerateOpticalFlowRequest` 可用于快速构造流场对照，SDK 标注其计算资源密集，建议同时最多一个请求，精度越高计算通常越长。Revision 2 涉及 ML 网络输出；使用 Vision 时需明确实现版本。纯传统路线可选择自研 Metal 金字塔算法，估计阶段和 warp 阶段分别计时。

### 降采样插值与升采样输出

用户追加考虑“降采样插值 + 升采样输出”。这是可叠加到 RIFE 或传统光流上的分辨率策略，应按保留原帧细节的方式分成两条路径。

| 路径 | 处理流程 | 收益与代价 | 建议 |
| --- | --- | --- | --- |
| 整帧低分辨率合成后放大 | 1080p 原帧 A/B→带抗混叠的 720p 降采样→720p 插值→MetalFX 空间超分到 1080p | 推理及低分辨率 warp 都降低成本；合成帧的细节由低分辨率图像和升采样重建，细字/细线容易变软，原帧与合成帧的清晰度差异可能逐帧跳动 | 低功耗档候选 |
| 低分辨率估计运动，全分辨率合成 | 原帧保留 1080p→低分辨率估计中间流和融合权重→流场上采样→从原分辨率 A/B warp/blend→1080p 合成帧 | 压低运动估计/模型计算，保留原帧采样细节；全分辨率 warp、纹理读取和输出仍有成本，低分辨率流估计误差也可能影响细小运动 | 优先原型 |

RifeMetal `.balanced` 的半分辨率内部推理与最终全分辨率 warp 属于第二类。首轮应先用该能力，在维持源帧分辨率的同时降低内部推理网格；外部缩小比例与模型内部 scale 合并管理，便于控制实际运动估计分辨率。

1080p 降到 720p 的像素量变为 44.44%；宽高各减半的内部网格像素量变为 25%。这些比例只描述对应网格的像素量，整体速度还受图构建、模型算子、全分辨率 warp、带宽、升采样及 GPU 同步影响。

实现时统一采样坐标：若流场以其网格像素为单位，上采样后的水平向量乘输出宽/流场宽，垂直向量乘输出高/流场高。融合权重保持标量含义。颜色转换与降采样沿 Metal 执行，纹理和输出池复用；原帧与合成帧使用一致的最终色彩、去色带、锐化及显示缩放策略。尺寸和推理 scale 变化时重置历史并预热。

将整帧低分辨率合成作为对照时，特别验证原帧/生成帧交替的清晰度稳定性、HUD/字幕及细线。空间超分与最终画面调节的八位中间量化问题一并纳入验证。双帧等待及显示缓冲的时序要求继续沿统一调度器执行。

## 推荐方向

先做 RIFE Metal `.balanced` 的实际 720p、30→60 FPS 原型，采用低分辨率内部估计和源分辨率 warp/blend，复用现有纹理导入、颜色转换、输出池和呈现统计。优先验证单相位 0.5；原帧与生成帧共享一个按显示时钟控制的调度器，合成迟到时按既定延迟目标退回原帧。后续以实际 1080p 对照内部降采样与“720p 整帧合成后空间超分”两种路径。

首轮建议把颜色转换、推理及输出处理的 GPU P95 目标设为 10 ms 内，为 16.7 ms 刷新周期保留余量。该数值是拟定验收目标。同步测量原帧到达至实际呈现、相邻原帧/合成帧实际间隔、输入响应、音画同步、内存与温升；超分和去色带叠加后再确定有效档位。

RIFE 的持续功耗或延迟超出目标时，评估低分辨率传统光流的降档收益。两条候选按阶段选型，最终产品使用统一帧生成接口和一个活动实现。

## 需要证据解决的问题

1. 目标 iPhone/iPad 的 720p 和 1080p balanced 推理 P95/P99、峰值内存与持续热状态。
2. RifeMetal 选定版本在 iOS 的运行正确性、预热/尺寸重建成本、输出池复用和 CPU pad/crop 占比。
3. 快速转镜头、遮挡、透明粒子、游戏 HUD/字幕及切场景时，RIFE 与传统光流的真实伪影对照。
4. 用户可接受的显示缓冲及新增输入延迟预算，以及现有显示缓冲能覆盖的部分。
5. 两种降采样路径的总 GPU 耗时、生成帧细节、原帧/合成帧交替清晰度与持续热状态。

## 后续候选任务

- complex：建立 RIFE Metal 帧生成原型的 RFC，明确依赖版本、NV12 转换、输出池、处理/呈现时序、历史重置和诊断合同；原型通过真机门后替换现有 VT 实现。
- complex：依据原型结果，建立传统 Metal 光流对照或降档 RFC。
- simple：增加同场景录制的快速转镜头、HUD、遮挡和切场景验收样例说明。

本轮最小验收为官方 API、第三方 README/真实源码和仓库输入合同交叉核对，以及本文链接/空白检查。临时研究浏览器页已关闭，本轮临时文件创建数为 0。
