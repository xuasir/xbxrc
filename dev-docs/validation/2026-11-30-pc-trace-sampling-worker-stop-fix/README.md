# PC 采样告警与 Worker 退出观察修复

2026-11-30开始，2026-12-01完成。已修复[原始日志追查](../2026-11-30-pc-log-review-1795701183517/followup.md)确认的采样时序误报与Worker停机订阅过早释放，并补齐音频缓冲回落所需的生产观测。

## 行为与范围

- 采样：健康发布逾期继续发布心跳；samplingUnavailable按上次样本超过1000ms或在途采样实际超过1000ms判定。251ms新鲜样本、新采样刚开始0ms的情形保留正常观测；真实过期样本继续告警。
- 退出：当前、待切换及已经观测过的旧Worker最终资源观察保留到终端事件收齐；deadline1250ms后释放订阅并记录缺失观察。stop在有界等待完成后flush生产者和Rust日志；回执绑定原sessionId/runtimeGeneration/clientGeneration。前台UI和其他业务订阅按既有退出顺序释放。
- 音频：同一emitted样本覆盖计算实际、target、minimum缓冲毫秒值；新增jitterBufferTargetMs/jitterBufferMinimumMs及insertedSamplesDelta/removedSamplesDelta，进入现有音频健康记录与共享生产投影。字段缺失或零输出覆盖保留未知资格。浏览器音频同步和缓冲继续沿现有WebRTC媒体栈调节。

主要实现位于browser-playback-trace.ts、browser-client-retirement.ts、browser-runtime.ts、audio-stats.ts及playback-health.ts；共享生产JSON追加数值字段，Rust边界继续消费同一合同。

## 最小验证

| 检查 | 结果 | 证据 |
| --- | --- | --- |
| runtime最终回归 | 43 PASS；dev/production覆盖旧Worker及当前Worker回执、原代次和flush顺序 | [final-runtime-tests.log](final-runtime-tests.log) |
| 新鲜/过期采样、退出deadline、音频差分和生产投影 | 20 PASS | [final-targeted-tests.log](final-targeted-tests.log) |
| Worker实际宿主回执与其余初轮冒烟 | 初轮4文件60 PASS；后续修改影响的模块由最终回归覆盖 | [targeted-tests.log](targeted-tests.log) |
| 生产trace资源/成本预算 | 2 PASS，独立运行 | [production-budget.log](production-budget.log) |
| 类型检查 | PASS | [typecheck.log](typecheck.log) |
| pnpm lint:fix | PASS | [lint-fix.log](lint-fix.log) |
| diff与证据收口 | PASS | [checks.json](checks.json) |

首轮lint的5项声明顺序/单行多语句提示已修正，诊断保留在[lint-fix-initial.log](lint-fix-initial.log)。初轮类型检查记录保留在[typecheck-initial.log](typecheck-initial.log)。测试与预算检查各按实际变更范围执行，最终通过后完成收口。

## 实机验收与清理

静态验证证明告警时序、终端回执订阅和字段投影行为。新实机日志接续确认samplingUnavailable误报消失、renderExecutionStopped包含stop.acknowledged/heldFrames/gpuObjects且位于最终flush之前，并核对音频target/min与补偿delta的回落阶段。网络、Browser公开恢复、media supply、steady supply、submit/present尾部及帧供给delta沿现有六维合同验收。

本轮命令输出直接写入最终证据目录；一次性脚本在内存执行。本轮专属临时路径清单为空，所有验证进程已结束。最终源码指纹、命令结果、路径及磁盘核验见[manifest.json](manifest.json)和[checks.json](checks.json)。

重新启动修复后的桌面应用，进行一次短串流并正常退出，用新日志完成实机验收。
