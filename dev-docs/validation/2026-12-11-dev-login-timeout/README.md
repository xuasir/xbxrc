# Windows dev 登录超时诊断

## 范围与结论

- 只读调查登录失败；没有修改业务源码、启动脚本、代理设置、凭据或超时策略。
- 原始日志：`runtime-logs/runtime-trace-1797001322936-1.jsonl`，867 行，schema v3 / dev，时间为 2026-12-11 23:02:02.936–23:15:28.396（UTC+08:00）。
- 构建：Native WIP / debug，提交 `8239a45e`，日志记录工作区 clean；调查时分支为 `codex/macos-hybrid-present`。
- 两次 `auth.login` 均在启动 OAuth 前置握手时出现网络超时，未收到 HTTP 状态码。不能归因为账号密码错误，也没有证据指向 OAuth 窗口、回调或登录后路由。
- 现有证据不能区分 Device Token 与 SISU Authenticate 两个前置请求，也不能确定当时实际经过的代理、DNS、TCP/TLS 或响应等待环节。

## 最小时间线

| 本地时间 | seq | 事实 |
| --- | --- | --- |
| 23:02:02.952 | 3 | `authInitialized`：未认证，未在认证中。 |
| 23:02:02.954 | 6 / 10 | Home 凭据无效，缺有效快照且不能静默登录；启动检查正常完成。 |
| 23:02:06.126 | 47 | 前端登录恢复完成，保持未认证，等待显式登录。 |
| 23:12:29.290 | 657 | 第一次 `loginSignInStarted`。 |
| 23:12:34.305 | 665 | `diagnosticRequestFailed`：`auth.login`，耗时 5009ms，`WEBAPI_ERROR`，`errorKind=network`，`networkErrorKind=timeout`，`retriable=true`，`statusCode=null`。 |
| 23:12:34.311 | 668 | 前端 `loginSignInFailed`，耗时 5021ms；页面恢复 idle。 |
| 23:13:40.682 | 754 | 第二次 `loginSignInStarted`。 |
| 23:13:50.028 | 767 | 同类后端超时，耗时 9338ms，仍没有 HTTP 状态码。 |
| 23:13:50.033 | 770 | 第二次前端失败，耗时 9351ms；页面恢复 idle。 |

用户补充的六行终端输出与上述时间窗一致（终端为 UTC），两次明确记录：`Auth: 启动 OAuth 登录流程失败` 与 `Network error: request timed out`。

## 代码核对

- [登录服务](../../../src-tauri/src/mods/auth/service.rs:62) 在返回 OAuth 地址前调用 `AuthFlow::start_oauth_login`；上述错误直接由该调用返回。
- [OAuth RPC](../../../src-tauri/src/mods/auth/rpc.rs:41) 仅在 `auth.login().await` 成功后打开登录窗口，因此本次失败没有进入窗口创建。
- [前置握手](../../../crates/xbox-auth-flow/src/flow.rs:86) 顺序是生成密钥 → `get_device_token` → `sisu_authenticate` → 返回 OAuth 地址；目前没有逐请求 stage 诊断。
- [认证接口](../../../crates/xbox-webapi/src/auth_api.rs:118) 使用 `HttpTransport::for_commands()`；[传输预算](../../../crates/xbox-webapi/src/transport.rs:108) 为连接 5s、单请求 12s、查询总预算 18s，命令不自动重试。不能将两次整体耗时直接当成相同请求的截止时间。
- reqwest 0.13.2 使用默认代理装配；[既有依赖审计](../2026-11-24-ios-pc-http-parity-audit/upstream-evidence.md:14) 确认支持 Windows 系统代理，不能因为缺少环境变量就认定没有走代理。

## 当前网络探测（约 23:19–23:21）

Windows WinINET 系统代理启用 `127.0.0.1:7897`；WinHTTP 为直连；调查终端未配置 `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` / `NO_PROXY`。以上仅为调查时配置，不代表已退出的 dev 进程当时路径。

使用 `curl.exe`，分别显式直连与 HTTP 代理访问两个接口；不使用账号、凭据、签名或服务端返回正文。连接预算 5s、总预算 12s。

| 接口 | GET 直连 / 代理 | 空 JSON POST 直连 / 代理 |
| --- | --- | --- |
| `device.auth.xboxlive.com/device/authenticate` | HTTP 405，0.436s / 0.546s | HTTP 400，0.449s / 0.698s |
| `sisu.xboxlive.com/authenticate` | HTTP 405，0.783s / 0.298s | HTTP 400，1.507s / 0.340s |

八次 curl 均退出 0；405/400 是此类不完整请求的响应，不是成功登录。结果只能证明当前两种网络路径能完成 HTTP 往返，不证明历史故障已修复，也不等同于 Rust/reqwest 的真实签名认证请求。

## 验证与下一步

- 已运行仓库 `summarize_runtime_trace.py --exclude-categories log`；867 行均被解析，全部 dev，认证域 35 行，未观察到 writer 队列丢弃通知。
- 对照原始 seq 665 / 767 与终端输出，确认后端错误类型和耗时；前端收到失败后正常回到 idle。
- 不清理认证缓存，不盲目增加超时，不改网络或 transport 主线。
- 下一次重新启动原 dev 命令并重试登录；若仍超时，最小后续改动应为 Device/SISU 两步增加安全的开始/完成/失败与耗时诊断，先定位具体接口，再做同一 reqwest 客户端的网络对照。
- 本轮仅生成一份 scratch 汇总，归档后删除；用户粘贴文本和原始 runtime 日志保留。没有执行项目编译或单元测试，因为本轮没有业务代码改动。
