# iOS Metal 4 插帧接入与呈现调度优化

已完成工程优化，保持手动720p、源帧率及原帧/合成统一1080p空间超分。任务进入真机验收。[RFC](../rfcs/2026-12-09-ios-frame-generation-scheduling.md) · [证据](../../dev-docs/validation/2026-12-09-ios-frame-generation-scheduling/README.md)。

## 交付

1. 生成启动与前帧实际呈现解耦。源帧到达即启动处理；提交中间帧时校验前原帧提交身份、目标顺序、following source、scope与surface/render fence。旧结果退役继续保持latest-only入口。
2. 原帧与中间帧使用有界RTP时间轴和present(atTime:)，以实际原帧上屏作为显示相位参考。稳定目标为A→中间帧→B；抖动重锚、cadence回退和配置/恢复退役清理时间轴。前瞻上限1.5个源间隔，30FPS约33～50ms；原帧在目标前至多33.33ms提交。deadline从中间帧目标减3ms提交余量得到。
3. 颜色/运动预处理移到独立经典Metal队列，shared event建立到Metal4的GPU依赖。连续候选保留一次native完成等待；最终汇合生产者完成状态后检查错误并释放输入。历史跳跃保留prime与本次native的独立完成边界，错误事件解除等待，全部生产者退役后复用资源。
4. 相邻候选复用前帧颜色和三级亮度金字塔：颜色转换由两张降为一张，亮度pass由六个降为三个；运动搜索和输出分辨率保持。跳跃与处理失败重建缓存/历史。
5. native输出使用两张私有纹理lease直通呈现，释放边界为呈现GPU completion或候选退役，输出CVPixelBuffer blit/import已移除。RIFE沿用两缓冲输出池，复用同一呈现合同。
6. trace增加native单次GPU/prime GPU、预处理GPU/排队、完整候选（含失败/到期）、history命中/prime次数、全显示间隔及原帧目标偏差。原帧submit/GPU/实际present/恢复反馈保持独立；合成计数单列。原帧GPU失败清理其有序呈现凭据。

## 验证与边界

完整iOS build-for-testing及最终时序/失败退役修正编译通过，正式单测补齐时间轴与诊断行为。主机GPU验证720p native输出、连续/跳跃历史、两纹理池持有/耗尽/回收；运动金字塔复用与完整重建的960个向量逐值一致。逻辑冒烟覆盖500组抖动上限、RTP回绕、cadence、deadline/身份、reset和有界诊断。完整构建后native最终状态汇合修正通过Swift6定向编译；实机XCTest和串流由用户验收。

M2 Pro功能探针中，连续候选颜色GPU0.070ms、运动GPU0.434ms、native单次GPU6.799ms、prime0。该样本确认接入路径与缓存收益方向，iPhone吞吐/均匀帧率/温升使用新日志判定。现有真机基线仍为稳定约37.59FPS、683/1687到期、onTime0。

本轮局限明确：辅助运动仍采用图像块匹配，深度仍为实验性平面；遮挡、HUD/文字和帧间清晰度需要真机判断。工程准入继续为720p/约30FPS，1080p原帧与60FPS源接续基于GPU和呈现实测扩展。

真机验收同时检查网络RTT/jitter、恢复链、media supply、steady supply、原帧submit/present长尾及帧供给delta。旧日志网络持续正供给、RTT P95约98ms、jitter P95约4ms；本轮新增时序前瞻的输入响应和音画同步需单独比较。推荐同机同场景记录开关插帧各一段，优先验证A/中间帧/B的实际间隔、候选到期比例及nativeGPU时间。

本轮构建、导出进程均结束，隔离临时目录及首次失败xcresult按清单清理；必要探针、摘要、指纹及日志归档，共享构建依赖缓存保留。[清理结果](../../dev-docs/validation/2026-12-09-ios-frame-generation-scheduling/cleanup.txt)。
