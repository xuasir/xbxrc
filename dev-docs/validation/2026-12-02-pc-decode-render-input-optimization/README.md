# PC 解码、渲染与输入分析验收

2026-12-02，Asia/Shanghai。主窗口单窗口执行；本轮交付[分析文档](../../../docs/isu/2026-12-02-pc-decode-render-input-optimization.md)、源码指纹、一次定向冒烟与一次旧输入心跳复现。

| 验收项 | 结果 | 证据 |
| --- | --- | --- |
| 输入 Worker、直接帧源、帧率分类、音频统计既有冒烟 | 4 文件、22 项 PASS，一次运行 | [tests-summary.json](tests-summary.json) |
| Main 停止发布 1200ms，真实 InputWorkerRuntime 继续执行 | 4–1150ms 持续发送旧 A/摇杆；350–1150ms 超过现有 250ms 输入年龄预算 | [input-stale-reproduction.json](input-stale-reproduction.json) |
| 同一复现的 owner barrier 与关闭 | 1200ms neutral 发送，1204ms 关闭归零；残留定时器 0 | [input-stale-reproduction.json](input-stale-reproduction.json) |
| 分析文档、证据解析与本地链接 | 收口结果见 checks | [checks.json](checks.json) |

复现直接加载真实 TypeScript 模块，使用内存转译与确定性时钟，分别建模 Main 停止发布和 Worker 继续推进。验证范围为发送准入与编码后的状态；真实宿主阻塞、远端识别和物理上屏保留实机资格。

历史实机数值来自既有 Home/Cloud 报告，各自保留构建、网络和窗口覆盖。当前源码指纹与输入/输出路径见 [manifest.json](manifest.json)。业务源码与其他任务的工作区内容按原归属保留。

本轮专属临时根为 `/private/tmp/xbxrc-pc-core-review-20261202-r1-9vjdek7r`，包含测试完整 JSON/日志与复现 JSON。测试和复现进程已结束；最终摘要与复现归档后清理该根，路径与磁盘核验记入 checks。

建议按分析文档的 P1 顺序推进输入新鲜度、源帧率诊断和音频缓冲回落。
