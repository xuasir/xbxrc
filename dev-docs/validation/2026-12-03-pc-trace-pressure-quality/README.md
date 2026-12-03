# PC trace减负工程验收

日期：2026-12-03（Asia/Shanghai）。代码交付完成，WebView实机成本与六维健康门待验。

- [checks.json](checks.json)：源码基线、索引保护、工程验收及证据指纹。已有音频/帧预算/Browser后端/iOS修改保持原内容与暂存状态。
- [replay-baseline.json](replay-baseline.json) / [replay-after.json](replay-after.json)：60秒、25ms RPC、32条Browser/64条输入突发、代次与结束回放；467条源记录指纹相同，新增丢失0，RPC降至249。黄金逐条指纹为`src/streaming/runtime/__fixtures__/trace-fidelity-baseline.json`。
- [metadata-cost.json](metadata-cost.json)：2000种frame/ACK、25组交错对照；原算法均值0.000793ms，新算法0.000605ms，精确值一致。V8数据，JSC与GC分配量待设备验证。
- [production-cost.json](production-cost.json) / [production-final.log](production-final.log)：正式批量装配、零延迟RPC受控30分钟production夹具；聚合P95约0.213ms、所有行/分钟预算及覆盖通过。
- [frontend-final.log](frontend-final.log)：8文件94项通过；[rust-final.log](rust-final.log)：48项通过，含批量参数/部分入队、writer预算、上下文、并发400行与配置切代。
- [lint-final.log](lint-final.log)、[typecheck-final.log](typecheck-final.log)、[worker-build.log](worker-build.log)：全局lint/typecheck和Reader/Render/Input Worker构建通过。
- [cleanup.json](cleanup.json)：本轮临时源基线、构建配置、Worker bundle、一次性计数模块及临时日志清理结果。最终证据和长期黄金夹具保留。

工程修复记录：旧单条RPC测试更新明确丢弃/质量受损；回放固定wall/timeOrigin后源指纹一致；生产成本夹具在250ms源窗口内排空零延迟微任务，并在健康窗口入口捕获运输状态；临时Worker配置补齐仓库alias。全局UI编辑期间的模板/配置参数错误随后修复，最终全局验收通过。

实机验收采用同档位至少60秒，检查trace覆盖/源时刻/代次/输入边沿/停止摘要及分层丢弃，再按网络、恢复、media supply、steady supply、submit/present长尾与帧供给delta复盘。Diagnostics Worker与writer对象编码迁移依据设备成本接续。
