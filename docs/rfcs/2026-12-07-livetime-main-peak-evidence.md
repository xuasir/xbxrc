# 长玩 Main 派发与窗口峰值证据

状态：Validation Pending，工程完成。日期：2026-12-07。用户“继续”承接前轮自动留证建议，沿既有修复授权实施；单窗口执行。

## 问题与目标

原日志35份异常元组全部长任务 unavailable，首异常保留机制压制同秒更强帧；读等待包含Browser供帧和Main续体派发。为下一次自然游玩补齐有资格的Main事实及同帧峰值，复用现有Reader、Render快照和1Hz生产发布。

## 范围与合同

- RenderWorkerHost有效100ms snapshot入口记录接收epoch，ACK优先释放，按既有时钟校准保留源到入口年龄及下界，最多64条。年龄包含Worker collect、复制和Main派发，结合Main长任务解释。
- Main PerformanceObserver长任务最多16条，明确observing/unavailable/failed/stopped。scope/renderEpoch隔离，destroy断开；读等待与任务关联在低频Main快照消费时执行。Window Reader范围可以与Main事实关联；worker-direct标注执行域资格。
- FrameSupplyDiagnostics首异常保持4条，追加4个一秒窗口峰值。同帧read/receive/transfer/consume/媒体年龄计算severity；ACK更新覆盖两组，旧帧ACK继续保持独立序号。
- Render本地时钟判断峰值窗口闭合；production按窗口顺序优先交付闭合峰，ending释放当前峰。peer/renderer/reader身份与序号水位隔离，emit成功后更新。
- 保持1Hz、2048B单行、128KiB/分钟异常预算。Main详情放到diagnostics同层以通过共享递归投影；必要时精简任务/GPU详情，核心峰值、计数及资格保持。

## 阶段与验证

1. 补类型与有界采集；2. 接线Host与生产发布；3. 定向测试35→200峰值、下一秒轻峰、ACK/代次/停止、延迟任务、派发两模型、失败重试与实际生产JSONL预算；4. lint:fix/typecheck、报告与清理。

## 边界与风险

长任务API依WebView能力；快照派发年龄提供端到端诊断下界，物理present、源/输出像素与设备图形调度继续由后续自然游玩留证。观察代码保持固定存储与低频关联，避免引入逐帧RPC、计时器或Worker。前轮修复、UI并发修改及原日志保留。

## 验收结果

7文件34项与Rust共享合同1项、lint/typecheck及生产预算通过；定向失败与修正、模型、指纹、清理均归档。[报告](../reports/2026-12-07-livetime-main-peak-evidence.md)。自然游玩新日志与设备体验继续待验。
