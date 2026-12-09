# Metal 4 插帧性能瓶颈与同类产品对照

当前证据优先指向接入开销、候选准入与显示调度。用户在 2026-12-09 明确要求保持源帧率和画质；当前优化方向调整为保留源帧率与分辨率，优化内部辅助网格、GPU 数据流和呈现时序。前轮推进降频的建议过早，1080p 原帧和合成的能力应在优化接入后实测。

## 产品公开证据

- [Console Remote 官方商店](https://apps.apple.com/ca/app/console-remote/id6738534883)：描述包含 30→60 / 60→120 FPS、motion interpolation 与 frame timing optimization；29.0.2 写明“Fixed a green line issue with 1080p frame generation”，并修复插帧模糊。28.0.7 声称处理速度提高 100%，29.0.0/28.0.13 持续优化插帧延迟。这些内容具备开发者功能/更新声明资格，内部 GPU 管线与延迟数值需源码或实测证据。
- [VoidLink - Extreme 官方商店](https://apps.apple.com/ca/app/voidlink-extreme/id6755103808)：3.5.2 明确“stable 60 → 120 FPS ... (720p-class intermediate frames)”和“Freely adjustable intermediate-frame resolution levels”。串流分辨率和合成帧档位独立管理；其公开稳定性能目标明确针对 720p 级中间帧。该产品的高分辨率串流、内部中间帧尺寸和显示输出分别评估。

两家公开说明具备帧生成功能证据，Metal 4 命令结构、运动估计器及历史处理属于未公开实现。公开说明作为对照依据，内部实现作为待核验项。

## 当前实现的具体瓶颈

| 优先级 | 源码事实与日志证据 | 影响 |
| --- | --- | --- |
| 1：呈现准入与时间轴 | `StreamingFrameInterpolator` 要求上一相邻原帧已经实际呈现才启动生成；跳过 1569 次。期限为当前到达+14ms，目标为上一原帧呈现+16.667ms；合成即时提交，末窗提交→实际呈现20.07ms，onTime=0 | 后一原帧已经可用时，生成启动、目标与屏幕时钟之间存在错位；影响生成覆盖率及间隔 |
| 2：多次 CPU/GPU 完成往返 | `StreamingMetal4FrameProcessor.generate`：颜色完成等待→运动完成等待→native反馈等待→copy完成等待；历史重建再增加一次native反馈等待。颜色/运动/copy使用与原帧渲染共用的经典Metal队列 | 每候选4～5次完成等待，线程唤醒和共享队列排队计入阶段墙钟；阶段间保持串行，流水并行空间受限 |
| 3：历史跳跃双次 native 编码 | cachedFrameID与真正前帧不符时，先reset/prime前帧，再编码当前帧；准入跳过和处理期间源帧推进可触发跳跃 | nativeProcessing末窗P95/P99=11.37/13.72ms包含历史重建与GPU完成往返；重置频次、单次native GPU成本待拆分 |
| 4：重复前帧处理 | 每个候选都转换前/后两张原帧；运动阶段重新构建两套三级亮度金字塔，6个亮度compute pass和3个流场pass | 颜色P95=2.37ms、运动P95=3.27ms；相邻原帧颜色/金字塔存在缓存复用机会。720p流场搜索约1053万次patch像素比较/候选，需按GPU时间衡量算法成本 |
| 5：输出适配与重绘 | native private输出先blit到BGRA CVPixelBuffer，再导入渲染，绘制超分输入并做空间超分，最后绘制drawable | copy末窗P95=2.57ms；GPU纹理→CVPixelBuffer→GPU纹理的适配增加复制/等待，直接传递有界GPU输出纹理是优化候选 |

nativeProcessing的11.37ms、其他阶段的P95分别读取；全程端到端耗时与各阶段GPU执行时间需独立采样。sourceToReady末窗P95/P99=13.63/13.91ms仅包含期限内ready的样本。1687次尝试中683次deadline，处理预算和显示节奏共同限制当前约37.59FPS总显示效果。

## 工程准入与质量目标

`StreamingFrameInterpolationPolicy` 固定1280×720，cadence只接受约30FPS；两项来自前轮原型范围。`StreamingMetal4FrameProcessor` 的descriptor按传入width/height构造native输出和1/4辅助网格，设备能力通过supportsMetal4FX查询。更大输入和60FPS源需要扩展工程准入、节奏及输出合同并实测。

推荐保留1080p原帧和源帧率，运动估计采用可调较小辅助网格；原帧和合成输出维持质量一致。质量验证同时覆盖运动精度、遮挡、HUD/文字及帧间清晰度一致性。

## 推荐执行顺序

1. 先补齐逐次native编码GPU耗时、historyReset/prime次数、各队列等待、完整候选结束/丢弃和原帧/合成实际呈现时间；以现有真机基线区分纯算法与调度成本。
2. 生成启动与原帧实际呈现检查按有序呈现合同重新安排，统一RTP源时间与有界显示时间轴，保持原帧恢复/反馈和候选退役合同。
3. 复用前帧颜色与金字塔，维护连续native历史；用GPU事件/完成依赖替代阶段CPU往返，保留有界资源生命周期。历史重置正确性与GPU跨队列依赖按SDK合同验证。
4. 评估native私有输出的有界纹理直通，减少CVPixelBuffer适配复制；扩展1080p及30/60FPS源准入，使用同机同场景验收源画质、实际间隔和输入延迟。

本轮为源码/日志与公开产品说明复盘，生产源码保持。网页临时研究标签均已关闭，本轮未创建分析或构建临时目录；静态文档与现有计数核对完成。
