# 桌面测试

桌面 CI 按下面的入口执行。前端测试随模块放置，工具与发行测试由目录自动发现，共享合同夹具固定在 `tests/fixtures/`。

| 入口 | 覆盖 |
| --- | --- |
| `pnpm test` | Vue 页面交互、输入路由、媒体/渲染行为、统计和恢复合同 |
| `pnpm test:tools` | 工具 CLI、参数、文件权限与临时资源隔离 |
| `pnpm release:verify-pipeline` | 两版型来源/版本/身份、产物闭包、签名文件、updater manifest 与受干扰 Git 环境；完整模拟执行一次 |
| `pnpm test:lifecycle` | 启动、取消、恢复、代际、drain 与资源关闭的 22 组正反夹具 |
| `cargo test -p xbox-streaming-protocol -p xbox-streaming -p xbxrc --lib --locked` | 公共协议、会话/信令/恢复与桌面服务 |

有效用例应有明确的触发、生产代码执行和可观察结果：

- 断言输出、事件、状态变化、协议字段或资源释放；测试故障需要实际进入目标分支。
- 渲染测试通过解码帧与 WebGL 调用验证 GPU 导入、shader 参数和暂停/恢复；共享夹具使用固定事实回放。
- 相同责任使用参数矩阵或一个行为用例；历史故障保留可复现的行为边界。
- 时间与环境依赖显式控制，临时资源在用例结束时释放；Rust 超时用 Tokio 暂停时钟推进。

`fixtures/streaming-runtime/shared-supervision-baseline.json` 由 PC 与公共 Rust 监督共同消费，保存六组 186 条固定事实。验收资料通过链接引用正式夹具。

本地修改执行受影响的用例与必要校验。整理整个测试集合时，全量执行一轮，后续失败修复按受影响范围复验。

## 日志分析工具回归

`runtime-trace/` 统一承载仓库 Python 门禁测试，`fixtures/streaming-session-lifecycle/` 保存通过与失败场景，场景合同由 `cases.json` 指定。

```sh
python3 -B -m unittest discover -s tests/runtime-trace -p 'test_*.py'
```

- `test_browser_runtime_stability_report.py` 验证共享观测、代际隔离、资源预算、诊断成本、CLI 返回码与退出清理；调用 `scripts/browser_runtime_stability_report.py`。
- `test_production_trace_health_report.py` 验证生产 trace 的媒体供给、呈现和跨文件事件配对；调用 `scripts/production_trace_health_report.py`。
- `test_streaming_session_lifecycle_gate.py` 验证启动、取消、恢复授权/效果、代际、drain、超时和资源关闭；调用 `.agents/skills/analyze-runtime-logs/scripts/trace_streaming_session_lifecycle_gate.py`。可用 `STREAMING_LIFECYCLE_GATE_SCRIPT` 指定待验证的脚本。

前端模块回归与源码共置，通过 `pnpm test` 执行；Rust 回归位于对应 crate，通过 `cargo test -p <crate>` 执行。skill 自身测试保留在 `.agents/skills/analyze-runtime-logs/tests/`。实机验证顺序见 [本地验收手册](../dev-docs/streaming-reliability-local-validation.md)。
