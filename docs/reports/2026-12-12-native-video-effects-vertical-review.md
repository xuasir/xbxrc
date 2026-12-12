# Native Video 锐化、超分与帧生成专项审查

2026-12-12，单窗口静态审查。结论：**优先兑现统一调度、有效呈现和硬预算，再做重复工作消除与画质算法升级。** 当前可确认的主要空间集中在双平台后端装配、完整增强成本、源纹理复用与生成输出尺寸。

同日用户补充目标后，交付方向明确为 **正确基础＋桌面高质量帧生成**。高分原帧采样与屏显匹配的生成输出作为质量主线，GPU余量投入运动边界、遮挡重建和可信度精化；下文降低生成输出尺寸的建议归入性能档。基础修复与质量算法离屏验证可独立推进，集成共享同一调度和预算门。[方向评估](../isu/2026-12-12-desktop-gpu-frame-generation-quality.md)。

审查工作区为 `/Users/guo.xu/.codex/worktrees/macos-hybrid-present/xbxrc`，HEAD `bd09e4dc`，包括本轮读取时已有的待提交修改。审查文档、方向评估、验收证据与任务记录统一归档到该 native 工作区（`codex/macos-hybrid-present`）。原生业务源码保持原样。[源码指纹与最小核对](../../dev-docs/validation/2026-12-12-native-video-effects-vertical-review/README.md)。

## 优先级与发现

| 编号 | 优先级 | 已确认事实 | 优化目标 |
| --- | --- | --- | --- |
| V01 | P1 | Rust 核心的 `admit_decoded_frame`、`pop_due_ticket` 仅由测试调用；平台各自重写 FG 时间轴 | 让同一原帧/生成帧票据实际驱动两平台，统一期限、代际与原帧优先 |
| V02 | P1 | Windows 在一次解码调用中连续 Present G、B；target 仅写回执，GPU/呈现缺测时写当前时间 | 落实物理时隙、提交容量与有效呈现事实，分开软件回执和物理上屏 |
| V03 | P1 | 剩余显存为 0 时，macOS 回到默认预算，Windows 跳过上限检查；Windows 命中旧 FG 池先返回 | 显式区分默认预算与耗尽额度，分配和复用均消费同一硬租约 |
| V04 | P1 | macOS FG、生成帧 SR、生成帧 Present 都在原帧 B 之前提交；生成帧 SR 缺少 GPU 成本回调 | 用完整候选成本准入，保护 B 的可兑现期限，避免无收益 GPU 工作占用原帧机会 |
| V05 | P2 | 两平台每对均重建 A/B 金字塔；Windows 常规 MFT 路径同一 B 在光流和原帧绘制各复制一次 | 连续帧复用前帧金字塔，源纹理按身份一次导入/拷贝，减少 CPU/驱动与 GPU 带宽 |
| V06 | P2 | 两平台低档只降低光流尺寸，warp 输出仍为源尺寸 RGBA16F | 独立规划光流、生成输出与屏显尺寸，减少屏显之外的像素处理 |
| V07 | P2 | 单 pass 已融合锐化/去色带/颜色；USM 每像素 9 个 RGB 邻域、CAS 5 个，各 RGB 点采样 Y/UV | 保持数学和画质合同，评估纹理邻域复用、色度转换复用与输出空间缩小采样 |
| V08 | P2 | 光流回执使用异步更新的 last GPU/cut 值；切镜 shader 输出 B 并继续走生成呈现 | 将工作成本/切镜结果绑定 pair、尺寸和代际，取消无插值价值的候选并独立记账 |

## 1. 调度与有效呈现是收益前提

V01 的生产入口 `SessionHandle::decode` 只同步显示快照、取治理参数并调用后端；`ReceiptBridge::emit` 在回执返回后做成本观察。Rust 核心的完整票据模型具有测试覆盖，实际调度仍分别位于 `macos/metal_engine.m` 和 `windows/mod.rs`。因此统一核心测试通过的资格范围是核心模型，跨平台呈现行为继续由真实装配决定。

Windows `windows/mod.rs:234` 启动光流后立即绘制并 Present G，随后绘制并 Present B；`surface_host.rs:149` 使用 `Present(1,0)`。计算出的固定前瞻和中点没有被用作等待/排槽依据，两个提交的节拍依赖 DXGI 队列和刷新。`windows/mod.rs:272`、`:312` 将缺测呈现填为当前时间，同时 GPU completion 也取当前时间。有效生成数量、期限治理和 Xbox 原帧反馈需要分别绑定实际证据来源。

macOS 使用真实 drawable presented callback；现有 [12-12 Metal 探针](/Users/guo.xu/.codex/worktrees/macos-hybrid-present/xbxrc/dev-docs/validation/2026-12-12-native-gen-fps-zero/README.md) 在 120Hz、1440p60、540p 光流下记录原帧 150、有效生成 74、生成 `-203` 错误 63，原因是 `presentedTime=0`。Rust 治理器被探针绕过，最后 GPU 样本约 4.199ms；这是后端短时证据，持续 120 FPS 和纯原生新包收益待实流验证。

建议同一调度器签发 prepared/submit/present 票据，平台负责 GPU 编码与显示事实；原帧预留提交机会，候选在开始、GPU 就绪和最终提交分别检查期限。GPU 完成归还图像与纹理使用权，呈现回执单独计数；保留 macOS 现有双帧在途基线，容量按两类帧联合约束。

## 2. 完整成本与资源预算

V03 有两个确定路径：macOS `srBudget/fgBudget = total - otherPool` 被夹为 0 后，池的 `budgetBytes > 0 ? budgetBytes : default` 重开 256MiB；Windows `sr_budget_bytes=0` 后，`resolve_sr_target` 的 `>0` 检查跳过，`ensure_fg_pool` 也采用同样的零值含义。Windows FG 池尺寸命中时，当前预算检查发生在早返回之后。Rust `MemoryBudget::try_reserve` 当前仅在测试中消费。

建议预算在配置层解析一次，执行层接受明确的剩余字节，0 表示额度耗尽。SR 与 FG 共用租约，池复用时核对新额度，退休池在最后 GPU 引用结束后归还。诊断同时列出当前池、退休在途池、源采样副本与平台内部工作集可观测部分；平台内部工作集保留测量资格说明。

V04 中 `preparedSrTex` 的“准备”仅表示 prep command buffer 已提交。相同 Metal queue 会保证依赖顺序，最终 drawable 仍可能等待之前的 FG/SR GPU 工作。原帧 SR 的 CPU 保护测量编码耗时，GPU 超限后设置后续 backoff；本帧提交后的 GPU 工作已经占用队列。生成帧 SR 既缺少同等编码预算，也缺少 `observeSrGpuDurationMs` 回调，原帧和生成帧组合成本可能被低估。

建议至少记录候选 CPU 编码、GPU 排队、FG GPU、SR GPU、最终绘制 GPU、request→present 和实际帧龄，按 pair/尺寸/代际保留确认 P95。准入消费原帧 deadline 之外的余量；生成帧 SR 可按明确策略降低，原帧保持画质与提交资格。继续沿同一 Render Graph 和设备装配，具体队列数量由 profiling 决定。

## 3. 重复工作消除：优先保持画质等价

连续 `(A,B)→(B,C)` 可交换 prev/curr 金字塔并复用 B，省去每候选 8 次金字塔 dispatch 中的 4 次。两平台当前每次均提取两份 L0 并建立两套 L1–L3。iOS `StreamingOpticalFlowFrameProcessor.swift:235` 已按 frame identifier 复用前帧金字塔和源平面，提供同架构参考。

Windows `nv12_plane_views` 对 MFT 数组/decoder texture 复制到可采样 NV12，属于已验证的兼容装配。光流用 A/cache0、B/cache1，原帧绘制再用 B/cache0；同一 B 被重复复制，下一对也重新复制前帧。建议采样纹理随 frame identity、device、subresource 和格式持有租约，B 的原帧与下一对复用同一来源。每帧 1440p NV12 原始数据约 5.27MiB；减少一次完整拷贝的收益需用 copy count/bytes 和 GPU 时间测量。

macOS 原帧 NV12→RGB 和 FG 分别创建 CVMetalTexture 映射，原帧 SR 预处理也单独映射。建议按最多一张或有界在途帧缓存映射，保留完整 CVPixelBuffer/CVMetalTexture 生命周期。缓存命中、退休与 GPU 归还由实际 frame identity 决定。

Cold start 也有空间：Windows FSR/FG shader 在 render 调用内同步编译；macOS 已有异步 PSO 预热。Windows 可在配置变更时预热现有变体，首帧继续基础绘制，测首帧与切换 P99。

## 4. 生成输出尺寸：高收益且有画质取舍

`macos/metal_engine.m:425` 和 `windows/d3d11_engine.rs:523` 以源尺寸分配生成 RGBA16F；warp dispatch/UV 同样以源尺寸计算。因此 1440p 源选择 540p 光流后，生成输出仍有 3,686,400 像素、每槽 28.125MiB。全分辨率 warp 是当前桌面设计的明确画质选择，工作档位表示光流分辨率。

| 16:9 生成输出 | RGBA16F 单槽 | 相对 1440p 的输出像素减少 |
| --- | ---: | ---: |
| 1440p | 28.125MiB | 0% |
| 1080p | 15.820MiB | 43.75% |
| 720p | 7.031MiB | 75% |
| 540p | 3.955MiB | 85.94% |

这些比例仅衡量输出像素和纹理字节，整体帧生成耗时由光流、采样、调度和呈现共同决定。推荐优先实验 **1440p 源→1080p 屏幕的 1080p 生成输出**，将输出限制到实际可见区域；进一步降低到 720p/540p 作为显式质量档。原帧继续保留高分来源，HUD/字幕可采样高分原帧保护，检查原/生成交替的锐度与纹理闪烁。

低分生成输出加入后，SR 池要按原帧/生成帧输入尺寸分别缓存；当前单个 SR 池按 src/out 尺寸命中，两种输入轮流进入会反复重建。保持 `原始亮度光流→warp→统一色彩/去色带→SR→最终锐化/单次抖动` 的消费者合同。融合阶段以等价像素与实际带宽收益决定，邻域锐化重复执行 warp 的方案需计入其额外采样成本。

## 5. 锐化与超分的具体空间

当前正向基础值得保留：真实放大才启用 SR；1440p 播放到 1080p 通常保持单 pass；颜色已预计算仿射矩阵；Metal function constants/HLSL macros 已专用化；SR 前处理保持 RGBA16F，锐化位于 SR 后，固定抖动位于最终 8-bit 写出。

单 pass USM 的 9 个 RGB 点对应约 18 次逻辑 Y/UV 纹理采样，CAS 的 5 点对应约 10 次；去色带另采 4 个 RGB 点。这些是源码级逻辑采样数量，实际访问由缓存和编译器决定。优先评估相邻线程 tile 复用、公共色度/颜色变换与短呈现取样路径；将 RGB 裁剪、结构门限、噪声/色度/过冲保护纳入像素对照。亮度锐化会改变既有公式，作为独立实验档评估。

SR 后端先按实际设备成本选择。现有桌面 GPU 冒烟记录 720p→1440p MetalFX/FSR1 为 2.521/2.528ms，1080p→4K 为 5.572/5.102ms；这些是历史探针口径，平台算法的纯阶段成本需要重新分开。1440p→1080p 常用场景优先优化缩小采样与锐化，720p/1080p→1440p/4K 场景再优化重建带宽、EASU 邻域复用和缓存。

时域增强可复用 FG 光流/遮挡/HUD 事实，但 Xbox 视频流缺少引擎级运动向量、深度与 jitter，Video-TSR 的历史可信度和压缩伪影需独立评估。现阶段优先完成当前空间效果和轻量光流的期限、画质、功耗闭环。

## 6. 切镜与成本身份

V08：macOS 将异步完成的 `fgLastGpuMs/fgLastSceneCut` 写入当次生成回执；Windows `FgDispatchResult` 直接返回之前非阻塞读出的 last 值。回执同时附当前 work height，缺少样本 pair/尺寸/epoch 身份，切档后的成本容易串桶。macOS 共用 scene buffer 的 CPU 读取也需要和具体候选生命周期核对。

切镜在 GPU shader 中输出清晰 B，后端继续 Present G；同一 B 随后作为原帧呈现。画面安全得到保护，但该候选的插值价值与呈现数量需要分开。建议完成事实携带 pair/epoch/work/output/cost source，切镜取消候选呈现并消费其时隙；对于 GPU 端保底输出，单列 fallback generation，避免以重复内容评估帧生成收益。

## 推荐实施顺序与最小验收

1. **调度与计量**：接通统一票据，Windows 区分 GPU/软件/有效呈现事实；修复零额度和旧池复用门禁。定向覆盖双平台真实后端的 G/B 顺序、FG 退出、450ms 交付停顿、预算收紧和旧代际回执。
2. **等价成本优化**：同帧 NV12 映射/拷贝复用、连续金字塔复用、异步 PSO 预热、完整候选成本。各平台一次 GPU 冒烟，覆盖静止、平移、遮挡、切镜和一次动态格式变化；核对像素差、copy/dispatch 次数与 lease 配平。
3. **质量实验**：屏显匹配的生成输出、原/生成双 SR 槽、锐化邻域优化。分别对暗部、HUD/字幕、细线、草地与快速转视角做原/生成交替对照。

首轮实流采用同机同场景 **基础 / 锐化 / SR / FG / SR+FG**，每档一次 60 秒短测；同时匹配实际源、工作、生成、屏显尺寸及真实刷新率。逐窗覆盖网络 RTT/丢包/NACK/PLI，恢复链/cleanAnchor/DisplayStable，media supply，steady supply，原/生成 submit/GPU/有效 present delta，以及 submit→present P95/P99、实际年龄与最强供给空窗。A/V、输入体验、功耗与温度记录为设备验收事实。

本轮只做源码、历史证据与尺寸/预算的最小核对；工程性能收益与实机画质保留待验资格。推荐下一批先处理 **V01–V04**，随后推进 **V05**，再开放 **V06–V08** 的质量优化。
