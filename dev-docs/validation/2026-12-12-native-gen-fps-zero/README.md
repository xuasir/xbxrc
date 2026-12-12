# 原生 Gen FPS 为 0 排查与修复

2026-12-12，工作区 `codex/macos-hybrid-present`。用户上一局原帧约 60 FPS、使用内置屏幕；本轮针对纯原生串流路径，沿现有 native_video 调度与监督合同修复。

## 上一局事实

源日志 `runtime-logs/runtime-trace-1797070071471-1.jsonl` 共 39,273 行，跨度 532.568s。稳定窗口 seq4103→39181 / 205.5s，原生视频转发增量 12,234，约59.53FPS。RTT P50/P95为3/9ms，末次NACK1、PLI2，cleanAnchorCommitted与DisplayStable均成立。seq39192为用户菜单退出。来源SHA256及数值见 [observations.json](observations.json)。

- 网络健康：RTT低、反馈请求少。
- 恢复链健康：末次媒体锚点与显示稳定闭环均成立。
- Media supply：稳定窗口转发约59.53FPS。
- Steady supply：源帧持续推进；旧日志缺少FG候选与有效生成回执事实。
- Submit/present长尾：上一局缺少完整证据；本轮探针提供有效回执数量和错误状态。
- 帧供给delta：原帧转发增量12,234；生成帧计数缺测。

旧构建日志没有FG开关、模式、降级、工作成本与两类呈现计数。该局的具体FG停产原因保持待证，源码缺陷与探针现象独立记录。

## 已确认的问题

1. `NativeRuntime` 原先Gen FPS只计算生成中间帧贡献，横条把缺测投影为0。按既有指标合同，Gen FPS应为同一有效窗口中原帧与生成帧的合计实际呈现率，缺测显示`--`。原帧60、生成0时合计应为60。
2. SourceOnly门禁关闭生成，治理器仅由生成回执驱动，导致5s恢复条件失去成本采样入口。定向失败用例在原始代码触发`probe must refresh platform params`。
3. 实机内置屏与同源CVDisplayLink均为120Hz。真实Metal后端能够生成帧，分类探针原帧150/150、生成74、生成失败63次，全部为`-203`（drawable presentedTime为0）。探针绕过Rust治理器；此现象尚需实际串流日志核对。前后两次探针最后FG GPU样本6.163/4.199ms，仅代表最后一个样本。

## 修复

- 沿原BudgetGovernor增加SourceOnly恢复探测：原帧推动5s冷却，在符合源/屏幕模式且强制降级解除时开启最长250ms真实工作窗口；Auto探测从540p起步，手动档恢复其选定工作高度。两份合格FG成本与有效按期回执后恢复；缺成本、超限、失败或超期关闭探测并重新冷却。
- 恢复信用使用光流工作成本。原帧和最终绘制CB的低成本保留各自诊断用途。硬资源门禁与既有提交期限继续生效。
- Gen FPS优先按原生有效原帧/生成帧累计计数在同一单调采样窗口求差，回执事件共窗合计作为兼容回退。原帧FPS与Xbox反馈继续独立；跨会话、格式/表面、覆盖层和FG开关边界的计数窗口作废。
- 横条缺测显示`--`，有效零值沿既有格式显示`0.0`。
- 现有1Hz healthSnapshot补齐fgEnabled、模式、屏幕Hz、源FPS、工作高度、降级档位、两类有效呈现计数、生成失败计数、光流成本与prepare/present P95。新字段经已有videoPipeline进程内摘要透传。

## 验收

- RED：前端2项失败，分别为生成贡献20与预期合计35以上、缺测0与预期`--`；Rust SourceOnly恢复用例失败。
- GREEN：NativeRuntime 12/12；指标view-model 11/11。覆盖合计、纯原帧、缺测、有效零、失败回执、原生计数60+50=110、跨表面窗口作废。
- Rust原生视频核心16/16通过。进一步收紧真实光流成本门禁后，FG定向5/5通过，缺光流成本时最终绘制CB耗时1ms也保持SourceOnly。
- `pnpm lint:fix`、`pnpm typecheck`、`cargo fmt --check`、`git diff --check`通过。
- 最终验收期间并发改动留下`build_native_static_meta_payload`调用，定义缺失导致Rust E0425。已沿用原配置摘要字段补齐该函数，保留新增调用；FG5/5与dev重编译通过。dev最终编译41.38s，features=`pure-native,native-gamepad`，会话88255持续运行。
- Metal探针是短时隔离诊断，63次零呈现错误使其退出码为1。真实串流FG产出、恢复与长期上屏收益由用户新一局验收。

## 清理与保留

本轮临时路径 `/private/tmp/xbxrc-gen-fps-audit.Xuanef`，包含两份探针源码及二进制。探针进程与窗口均已结束，汇总证据归档后已删除临时目录并确认不存在。删除文件249,831B（目录占用252KiB），清理后可用空间约27.40GB。原始游玩日志、共享target与运行中dev保留。
