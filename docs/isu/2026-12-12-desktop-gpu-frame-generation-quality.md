# 桌面 GPU 高质量帧生成方向

2026-12-12。用户确定方向：**调度、预算与生命周期形成正确基础，充分使用桌面 GPU 提供优于 iOS 基线的帧生成。** 本轮为方向评估，工程实施留待范围明确后进入 task-run RFC。

## 问题与目标

目标同时包含有效呈现、运动画质和响应时延。桌面增强应在相同压缩源、输出分辨率与播放延迟下，改善快速转视角、前景遮挡、细线、草地和 HUD 的中间帧画质，并维持原帧推进与均匀输出。

前轮 [专项审查](../reports/2026-12-12-native-video-effects-vertical-review.md) 识别 V01–V08，覆盖统一票据实际装配、Windows 呈现资格、预算零值、完整候选成本与重复工作。基础正确性和高质量算法的离屏研究可各自推进；集成共享一个调度、预算和验收门。

前轮“减少生成输出像素”的建议归入性能档。**桌面质量档优先保留高分原帧采样与屏显匹配的高分生成输出，额外 GPU 预算投入流场和遮挡重建。** 光流工作、局部精化、生成输出与屏显尺寸分别记账。

## 当前约束与源码依据

- 现有原生实现位于 `codex/macos-hybrid-present/bd09e4dc` 及已有工作树，沿 Tauri/Vue/Rust、单一 native_video Render Graph、Metal/D3D11 后端。近期外围整合仍在进行。
- 输入为压缩 NV12 视频，运动矢量由客户端估计；深度、引擎 jitter 和物体可见性依赖图像推断。共享金字塔、流场、置信度、遮挡与 HUD 事实由同一帧对生成。
- iOS 已有连续金字塔复用、轻量块匹配/LK、双向 warp、HUD 保护、可调低分生成及双 SR 槽。其主机 GPU 冒烟只能证明局部成本，iPhone 持续呈现与温升取实机事实。[iOS 报告](../reports/2026-12-09-ios-metal-optical-flow-frame-generation.md)。
- 桌面当前已具备 L3 Census/梯度匹配、两轮 3×3 LK、双边平滑、双向一致性/散度权重和时序 HUD 概率。`streaming.metal:683` 的固定 ±5 搜索、`:728` 的 LK 和 `:945` 的 warp 权重是后续质量基线。[实际源码](/Users/guo.xu/.codex/worktrees/macos-hybrid-present/xbxrc/src-tauri/src/mods/native_video/macos/shaders/streaming.metal)。
- Windows 当前使用 D3D11、`cs_5_0` 和现有 NV12 兼容采样副本；wave/cooperative matrix、DirectML 与 DX12 视频运动估计分别需要新 API/Shader Model/设备能力。扩展统一后端的共享资源和同步合同，工程变更先落 RFC。

## 三条技术路线

| 路线 | 主要工作 | 优势与代价 | 建议 |
| --- | --- | --- | --- |
| A：桌面增强解析式光流 | 多尺度匹配、置信度、运动边界局部精化、遮挡 splat/孔洞处理、高分源 warp | 复用当前 Metal/HLSL、成本和错误可诊断；复杂非刚体与重复纹理继续受匹配质量约束 | 第一阶段默认质量主线 |
| B：学习型流场/残差精化 | 低分网络预测流场、遮挡与受约束残差，高分原帧完成重建 | 提升旋转、非刚体、粒子和困难遮挡的潜力；模型、训练分布、许可证、工作集和功耗形成新增成本 | 第二阶段高质量档，离屏验证提前开展 |
| C：硬件光流种子 | DX12 Video Motion Estimation/NVOFA 等产生运动先验，再做细流场/遮挡精化 | 专用单元可释放 shader 算力；输出粒度、设备覆盖、SDK 和跨 API 同步需逐机验证 | 条件能力加速器，接入同一估计合同 |

推荐 **A 建立可交付的桌面质量基线，B 冲击画质上限，C 提供设备加速**。每个会话只有一个有效估计实现，输出消费同一 reconstruction/scheduler，避免重复计算相同帧对。

## 推荐的桌面质量链路

`原始 NV12 → 共享亮度/梯度/Census 金字塔 → 全局运动与多尺度匹配 → 双向流场和可信度 → 运动边界/遮挡局部精化 → 高分原帧重建 → 统一画质与短呈现`

1. **运动估计增加有效信息。** 720p 全局工作尺寸作为质量档起点；高分原帧提取边缘与局部纹理，在运动边界、细线、前后向冲突和低置信区域执行 1080p 局部精化。粗层加入相机运动先验、亚像素拟合和最佳/次佳匹配差；历史流场提供 warm start，切镜、格式与身份变化清空对应历史。大位移按匹配可信度扩展搜索，避免只靠全屏增加 LK 轮数。
2. **遮挡重建成为核心增益。** 显式形成 visibility/confidence/coverage 图。前向加权 splat 把来源投到中间相位，聚合竞争样本；双向 gather 补充分散区域，孔洞按可见性选择来源并做边缘受约束填补。GPU float atomic 能力有限时评估整数累积或分块 gather；追加 pass/临时字节全部计费。遮挡露出区域以可信来源和有限残差重建，优先压低双影与拖影。
3. **HUD 分层保护。** 当前概率图扩展为屏幕固定结构、场景静态结构与动态 HUD 的不同信用，结合局部运动、邻域相机运动、时序持续性和透明边缘。静态准星/文字保留高分锚点采样，动态数字与血条保持保守相位策略；动画 HUD 的跳变单独验收。
4. **高分重建维持桌面清晰度。** 输出以真实屏显覆盖区域为准，优先 1080p/1440p。720p 流场通过边缘引导上采样和局部精化驱动高分 NV12 warp。4K 输出属于设备能力档。低分生成输出属于性能模式，档位切换沿现有票据与租约。
5. **锐化/SR 与可信度联动。** 原帧和生成帧共用最终颜色、去色带与固定抖动。高可信细节允许保留锐度；遮挡边缘、低可信纹理与压缩块衰减锐化，避免把错误流场强化成边缘闪烁。真实放大场景优先空间 SR；Video-TSR 使用前向/后向方向明确的原帧历史、邻域钳制与可见性信用，生成帧历史反馈需要独立资格。神经残差幅度、色彩和时序变化受约束。

720p/1080p 是起始实验设计，最终档位由同机画质与完整成本定标。提高尺寸与增加算法信息分别消融，判断每一毫秒用于何种可见改善。

## GPU 算力如何真正转为画质

- **共享工作与数据驻留**：每个原帧导入/拷贝一次，连续金字塔复用；预计算梯度/Census 并采用 tile/shared memory 减少候选重复访存。流场/遮挡/HUD 同时服务 FG 与可选 SR，buffer/texture 保持 GPU 驻留。
- **按区域分配计算**：平坦低运动区复用可信估计，复杂运动边界追加匹配/精化。区域判定、工作列表和间接调度的开销计入完整预算；GPU 工作组织按平台实际能力选择。
- **按设备使用运算单元**：Metal 常规 compute 为基础，矩阵/神经路径以设备支持和离屏性能证明；Windows D3D11 为解析式基础，D3D12/DirectML/硬件光流属于能力扩展。FP16 存储、FP16 运算和矩阵加速分别确认。
- **按依赖安排并发**：decode、增强和短呈现共享有界资源图。跨队列 fence 明确覆盖写后读、返回呈现和退休；相同 GPU 执行单元的竞争用真实 queue/start/end 时间衡量。GPU 利用率服务画质和期限，持续排队会消费原帧余量。

设备能力画像包括 GPU/adapter、显存/统一内存、真实刷新率、支持的 API/算子、GPU 排队与阶段 P95、功耗模式和温控。初期固定有界工作集；自适应容量由实际设备和系统内存压力决定。

## 时序与质量准入

先保证原帧本轮的绘制、提交和呈现额度，再分配候选预算。候选准入消费 CPU 编码、GPU 排队、流场、遮挡重建、SR、最终绘制及呈现提前量；成本按 pair/尺寸/质量档/代际绑定，冷启动和连续复用分桶。

60→120 的输出槽为 8.33ms，30→60 为 16.67ms。质量档从可测量的完整候选 P95 出发，以实际截止时间、原帧保留额度和显存共同决定。工程阶段可设置 60→120 完整候选 GPU P95≤4ms 的初始挑战目标；达标资格需覆盖重建、可选 SR 与最终绘制，并另外核对排队/实际呈现。该数值是目标，当前已有证据只支持局部样本。

**多相位需要重新计算共同播放延迟。** 在理想到达间隔为 T、`P_A=arrival_A+D`、中间相位 t 的简化模型中，B 到达后才能开始双帧重建：

`D ≥ (1−t)T + C_ready + C_submit_to_present + J`

2× 最早相位为 1/2，4× 为 1/4；30FPS 源的运动因果部分分别为 16.67ms 和 25ms，60FPS 源分别为 8.33ms 和 12.5ms。更早相位提高其可用前瞻要求，实际网络抖动和 GPU 成本继续追加。优先验证 2×，3×/4× 使用显式流畅档与独立输入/A-V验收。

Xbox 的传输 FPS 和游戏内容 FPS 分别判断。60FPS 传输承载重复 30FPS 内容时，先 shadow 检测，再决定内容重建；所有原帧反馈保持当前 wire 和 GPU 事实合同，生成帧独立计数。

## 如何证明优于 iOS 基线

离屏比较以同一桌面 GPU、同一源/输出尺寸和同一允许播放延迟运行 iOS 算法基线与桌面算法，隔离设备差异。采用有真实中间帧的高帧率素材：保留奇数帧为输入、偶数帧为真值，并在输入上模拟实际 H.264 压缩；原始 30/60 传输与 60 载 30 内容另做集成验证。

| 维度 | 主要指标与素材 |
| --- | --- |
| 运动/遮挡画质 | 快转镜头、相交物体、露出背景、粒子；全图与遮挡/运动边界 ROI 的 SSIM、感知误差和双影/拖影人工对照 |
| 高分细节 | 字幕/准星、远景细线、草地、暗部；边缘位置、细节保真、原/生成交替闪烁与压缩伪影 |
| 流畅与响应 | 原帧有效呈现率、生成有效/保底/失败计数、帧间隔 P95/P99、实际帧龄、submit/present 长尾、输入与物理 A/V |
| 桌面资源收益 | 每阶段 GPU 时间、GPU 排队、拷贝/dispatch/工作集、功耗/温度；单位新增成本的画质变化 |

固定几组素材完成一次最小离屏消融：iOS 基线、当前桌面基线、加入置信度/局部精化、加入遮挡重建。质量进步与完整成本同时达标后进入同场景一次 60 秒实流冒烟，六维网络/恢复/media supply/steady supply/submit-present尾部/帧供给delta 共窗核对。持续热功耗使用后续设备验收。

## 现成帧生成方案选型（2026-12-12 补充）

现成算法值得进入离屏对照。**轻量 RIFE 优先验证内嵌质量收益，FidelityFX Optical Flow 提供可复用运动种子，LSFG 提供 Windows 外部参考。** 算法产物接入同一 native_video 调度、预算、纹理租约和呈现合同。

| 候选 | 输入与集成条件 | 当前推荐 |
| --- | --- | --- |
| RIFE / 轻量视频插帧模型 | 两张图像与时间相位符合客户端输入；官方 RIFE 仓库采用 MIT，具体权重与移植运行时逐项核对；Metal/Vulkan/DirectML 路径分别测量完整成本 | 优先做高质量内嵌离屏候选，与现有解析式基线同场比较；模型选择由质量、时延和工作集共同决定 |
| FidelityFX Optical Flow | 独立图像光流模块，内部保留历史；输出 8×8 块级运动与切镜事实，采用七层金字塔和 SAD 搜索；官方对应 SDK 许可允许使用、修改与分发并要求保留声明 | Windows 优先评估运动种子/算法对照；补齐细流场、遮挡与高分重建，HLSL/后端适配计入工程成本 |
| LSFG / Lossless Scaling | 专有机器学习模型，面向最终应用画面；独立 Windows/DX11 工具，需可用 GPU 余量；公开页面尚未确认可内嵌 SDK 与再分发授权 | Windows 外部画质/流畅性对照；商务 SDK 与许可确认后评估内嵌条件 |
| 完整 FSR Frame Generation | 官方 prepare 合同包含 depth、motionVectors、jitter 和相机信息，使用 DX12/Vulkan；现有输入为压缩视频，现有 Windows 后端为 D3D11 | 当前集成优先级靠后；输入估计与跨 API 资源同步需要独立资格验证。FSR1 EASU/RCAS 继续按空间超分/锐化评估 |
| MetalFX Frame Interpolation | macOS 26+ 条件候选；仓库旧探针使用图像估计运动、实验性常量深度及约 7ms 原生处理，覆盖准备与输出资格 | Mac 平台对照候选；SDK 输入合同、估计深度下的遮挡画质及完整连续成本分别验证 |

RIFE 官方历史数据为 RTX 2080 Ti、720p、2×、30+ FPS，当前 60→120 资格由目标桌面 GPU 实测决定。旧 iPad RIFE 与 iPhone MetalFX 数据分别对应不同设备/实现，桌面比较统一素材、输出尺寸、播放延迟和设备。

社区 `lsfg-vk` 当前为 Linux Vulkan layer、CC BY-NC-ND 4.0，安装还依赖已购买的 Lossless Scaling 与指定分支。其修改、商业使用和分发条件限制了当前产品内嵌路线。Windows 外部 LSFG 的最终捕获/插帧/scanout 超出 native_video trace 的观察范围，外部输出单独测量帧间隔和端到端时延。

下一轮最小对照固定为：**现有桌面 shader、FidelityFX 光流＋现有重建、一个轻量 RIFE**；Windows 另加 LSFG 外部参考，Mac 可加入旧 MetalFX 探针。RIFE 完整模型输出和光流种子属于两种接口，分别接入统一候选输出合同与统一估计合同，避免把模型输出误当成可直接复用的运动/遮挡事实。每次比较保留同一允许播放延迟，并记录颜色转换、推理、重建、SR、GPU 排队、呈现及工作集。

30→60 优先检验快速镜头、遮挡、细线和 HUD；60→120 再检验完整候选期限及原帧保护。双帧因果等待继续遵循前述下界，具体方案的多倍输出能力与本产品响应时延资格分别验收。

### 官方资料与已有探针

- [FSR Frame Interpolation API](https://gpuopen.com/manuals/fsr_sdk/techniques/frame-interpolation-api/) 与 [算法说明](https://gpuopen.com/manuals/fsr_sdk/techniques/frame-interpolation/)。
- [FidelityFX Optical Flow](https://gpuopen.com/manuals/fidelityfx_sdk/techniques/optical-flow/) 与 [对应 FidelityFX SDK 许可](https://gpuopen.com/manuals/fidelityfx_sdk/license/)；该许可结论限定于已核对的 SDK，新增 ML 模块逐项确认。
- [Lossless Scaling 官方 Steam 页面](https://store.steampowered.com/app/993090/Lossless_Scaling/) 与 [官网](https://losslessscaling.com/)；[lsfg-vk](https://lsfg-vk.dev/) 与 [安装说明](https://lsfg-vk.dev/docs/installation/)。
- [RIFE 官方仓库](https://github.com/hzwer/ECCV2022-RIFE)。
- [Apple MetalFX Frame Interpolator](https://developer.apple.com/documentation/metalfx/mtl4fxframeinterpolator)；[仓库旧探针与输入适配](../../dev-docs/validation/2026-12-08-ios-metal4-frame-interpolation/README.md)及 [iOS 工程报告](../reports/2026-12-08-ios-metal4-frame-interpolation.md)。

## 待证问题

- 目标设备的可用 GPU 余量、真实刷新和功耗模式，需要当前 Mac 与 Z2E 的完整阶段成本定标。
- 学习型模型在 Xbox 压缩源、HUD、粒子和切镜上的泛化，以及权重许可证、工作集和高分 residual 质量，需要离屏比较。
- DX12 ME/NVOFA 的设备支持、输出格式与共享纹理开销需要真实 API/SDK 探针；macOS 以实际可编译的公开能力为准。
- 既有顶层规划中的 10–100 倍算力、固定毫秒预算、完全保留细节与多相位延迟承诺，后续 RFC 按设备实测、指标资格和上述因果模型重写。

## 后续任务

1. **复杂：基础与桌面质量档 RFC。** 合并 V01–V04 的装配修复与统一 quality/cost contract，定义帧对、遮挡、输出租约和验收素材，确认执行范围。
2. **复杂：增强解析式光流与遮挡重建。** 720p 全局＋1080p 局部精化、高分输出、HUD 分层、完整成本与一次离屏消融。
3. **复杂：现成算法与硬件流场离屏探针。** 对照现有 shader、FidelityFX 光流＋现有重建、轻量 RIFE；Windows 增加 LSFG 外部参考，Mac 条件加入 MetalFX。结果决定高质量档与平台扩展顺序。

推荐交付目标为：**正确基础＋可验收的桌面质量档**；随后用学习型流场提高画质上限，用硬件能力释放同一链路的 GPU 预算。

## 三组离屏原型结果

2026-12-12完成720p/1080p/1440p对照。现有shader保留低成本基础；FidelityFX运动种子改善720p质量，全分辨率高档成本偏高；RIFE fast在1080p/1440p提升画质上限，HUD和暖运行成本波动纳入独立准入。推荐低分估计/推理＋高分原帧重建，沿统一调度与完整预算集成。[测量报告](../reports/2026-12-12-native-fg-offline-three-way.md) · [证据](../../dev-docs/validation/2026-12-12-native-fg-offline-three-way/README.md)。
