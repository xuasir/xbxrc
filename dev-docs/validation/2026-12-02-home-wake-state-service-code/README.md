# PC 待机唤醒状态与注册服务码修复

2026-12-02，基线 `5e887ac3`，接续 PC 接口审计与 Home 唤醒排查。本轮修复两个可由源码和定向测试复现的缺口，实机待机唤醒验收接续。

## 结论与修复

1. **首页与 Rust 的待机状态识别存在缺口。** 首页将 `ConnectedStandby`、`Connected` 映射到待机并展示「唤醒并串流」，Rust 的就绪循环原来只向 `ConnectedStandby`、`Off` 发送主动唤醒。对于 `Connected`，循环会持续等待主机自行进入 `On`，直至就绪超时。修复后，两种待机状态及 `Off` 共用唤醒条件和熔断状态判断；五秒冷却、三次失败且至少十五秒的熔断门槛沿用现有策略。[首页状态](../../../src/pages/Home.vue#L83) · [Rust 唤醒条件](../../../crates/xbox-streaming/src/session/flow.rs#L921) · [熔断条件](../../../crates/xbox-streaming/src/session/startup.rs#L569)
2. **XCCS 注册等待信号在错误转换中丢失。** `WaitingForServerToRegister`、`ErrorCallingWNS` 原来被服务码白名单过滤，HTTP 成功正文中的拒绝被归为通用解析错误；HTTP 错误中已识别的服务码在转换为 `SessionFlowError` 时也会丢失。修复后，只透传白名单服务码，保留固定诊断分类和实际 HTTP 状态，既有注册观察/重试分支可命中这两个信号。响应中的自由文本继续经过安全过滤。[白名单与诊断](../../../crates/xbox-webapi/src/error.rs#L111) · [XCCS 正文解析](../../../crates/xbox-webapi/src/smartglass_api.rs#L167) · [会话错误转换](../../../crates/xbox-streaming/src/session/flow.rs#L655)

HTTP 成功正文中的业务拒绝继续使用现有 `Parse` 合同，安全摘要补充 `serviceCode`，`protocolErrorCode` 保持 `consoleServiceRejected`。本轮保持现有 Rust 协议、Tauri 装配与 Vue 展示边界。

## 当前日志覆盖

本机最新文件是 `/Users/guo.xu/Library/Logs/com.xuasir.xbxrc/runtime-logs/runtime-trace-1796179308193-1.jsonl`，共 1893 行，覆盖 10:41:48.193–10:43:44.067（115.874 秒）。摘要脚本确认全部为 dev profile，`traceBudgetNotice=0`。

| seq | 北京时间 | 事实 |
| --- | --- | --- |
| 66 | 10:42:11.891 | Cloud 进入 resolvingContext |
| 117 | 10:42:29.322 | Cloud 启动 ready/succeeded |
| 183 | 10:42:32.940 | Browser peer connectionState=connected |
| 198 | 10:42:33.413 | 首帧呈现里程碑 |

该样本的 Home startup、powerOnConsoleResult、powerOnConsoleFailed、consoleReadyWaitResult 均为零；本轮两处缺口由代码路径及回归测试证明，设备是否触发对应状态仍需 Home trace。Cloud 网络、恢复、媒体供给、稳态供给、submit/present 长尾与帧供给 delta 沿用[最新成功样本分析](../2026-12-02-pc-log-review-1796179308193/README.md)。Home 的这些维度需要实际会话样本。

better-xcloud `76db611e` 在其 xHome 发现来源将待机定义为 `ConnectedStandby`；XCCS `Connected` 的兼容处理依据本仓库当前首页合同与既有 SmartGlass 资料。`serverId`/XCCS `id` 的兼容性仍按[原审计记录](../2026-12-02-pc-api-call-audit/README.md)等待设备证据。

## 最小验证

| 命令 | 通过数 |
| --- | --- |
| `cargo test --offline -p xbox-webapi --lib wake_command` | 1 |
| `cargo test --offline -p xbox-webapi --lib protocol_diagnostics` | 1 |
| `cargo test --offline -p xbox-webapi --lib interprets_service_status` | 1 |
| `cargo test --offline -p xbox-streaming --lib wake` | 10 |

合计 13 项通过。覆盖实际命令正文解析、固定服务码与正文过滤、成功/认证状态、两种待机唤醒、五秒冷却、显式就绪，以及 HTTP 和正文拒绝经 `SessionFlowError` 转换后继续观察到主机注册完成。[命令解析回归](../../../crates/xbox-webapi/src/console_api.rs#L183) · [流程回归](../../../crates/xbox-streaming/src/session/flow.test.rs#L154)

`cargo fmt -p xbox-webapi -p xbox-streaming`、`git diff --check` 通过。构建复用 `target/browser`；测试输出见 [smoke.log](smoke.log)，清理清单见 [manifest.json](manifest.json)。

## 实机验收

重启当前开发版，开启「启动时唤醒」，将主机置于可远程唤醒的待机状态，再从首页发起一次 Home 串流。核对 `powerOnConsoleResult` / `powerOnConsoleFailed.error.serviceCode`、`consoleReadyWaitResult` 以及后续会话与首帧里程碑。首页的「唤醒并串流」按钮沿现有路由发起连接，主动唤醒由全局 `power_on` 策略控制。

本轮创建的文件全部为此目录中的最终证据。测试进程已结束，临时目录和一次性脚本创建数为零；保留原始日志及已有构建缓存。
