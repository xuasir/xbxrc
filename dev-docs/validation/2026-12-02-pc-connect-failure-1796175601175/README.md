# 最新 PC 端连接失败分析

2026-12-02。结论：PC 启动前的单游戏查询把串流 titleId 写入 `alternateIds`，并使用 `alternateIdType=titleId`；同账户、同地区真实请求复现 HTTP 500。使用目标商品 ID 的查询返回 HTTP 200，并确认目标游戏及有效游玩资格。启动上下文的错误映射进一步覆盖了原始异常，最终显示“认证续期暂不可用，请重试”。修复应统一商品身份查询，并保留真实错误类型。

## 样本与证据资格

- 来源：`/Users/guo.xu/Library/Logs/com.xuasir.xbxrc/runtime-logs/runtime-trace-1796175601175-1.jsonl`。
- 冻结窗口：北京时间 09:40:01.175–09:47:48.444，共 665 行、426,475 字节；源文件复制期间稳定，运行中的应用继续写入后续输入采样。
- schema v3、dev profile、macOS Browser edition、debug 构建 `41a36123`，构建时工作区 clean；源码指纹见 [facts.json](facts.json)。本轮检索时工作区 HEAD 同为 `41a36123`。
- 观测维度包含 core/lifecycle/network/recovery/media_supply/presentation/input/frontend 等；本段实际行集中在 core/lifecycle/frontend/input。`traceBudgetNotice=0`，三个失败后 flush 的 key/essential/debug/raw/io 丢弃及 I/O 失败均为 0。
- 同时读取自动诊断记录 `diagnostic-record-1796175790877-1.jsonl`；记录提供相同的包装错误和失败后清理信息。

## 最小时间线

| 北京时间 | seq | 证据 |
| --- | --- | --- |
| 09:40:04.910–09:40:05.788 | 33、36、41 | homeToken 获取、保存及 home 认证成功 |
| 09:40:08.840–09:40:09.732 | 90、93、98 | cloudToken 获取、保存及 cloud 认证成功，appLevel=2 |
| 09:43:05.522–09:43:05.758 | 357–359 | cloudCatalog 和 xcloudAccess 查询成功 |
| 09:43:08.214 | 363–364 | 路由读取 isAuthenticated=true、isAuthenticating=false，允许进入云游戏串流页 |
| 09:43:08.522→09:43:10.876 | 368–373 | startup-1 在 resolvingContext 失败，约 2.354 秒 |
| 09:43:28.691→09:43:31.027 | 417–422 | startup-2 在相同阶段失败，约 2.336 秒 |
| 09:43:36.330→09:43:38.639 | 454–460 | startup-3 在相同阶段失败，约 2.309 秒 |
| 三次失败后 | 388/389、437/438、475/476 | 清理及随后 flush 均完成，清理耗时 56/15/8ms |

目标均为云游戏 `ASDUSKFALLS`。每次原始 trace 的最终错误为 `Parse error: 认证续期暂不可用，请重试`，errorKind=unknown、HTTP status/body=null，frontend retryable=true。诊断 summary 同时保留通用 parse 的 retriable=false；当前两层重试投影有口径差异。

## 确认的代码问题

`src-tauri/src/mods/streaming/service.rs:745` 对整个 `resolve_streaming_plan` 使用 `.map_err(map_auth_error)`。

该解析过程包含凭据获取、接入字段解析、云游戏访问校验和策略编译。`context.rs:161` 调用 `validate_cloud_stream`，并在第 163 行把查询或资格错误转换为 `AppError::Streaming`；`service.rs:1172` 随后将这一错误统一转换为固定的认证续期 parse 错误。因此，实际的单游戏查询错误、资格错误或上下文字段错误会产生相同日志。

已确定的阻塞位置是启动上下文解析；“认证续期”字样属于错误映射结果。日志中的认证操作在 09:40:09.732 完成，三次启动窗口的认证刷新事件数为 0。

## 真实请求对照与具体原因

`src-tauri/src/mods/data/service.rs:672` 调用 `cloud_title(stream, "titleId")`。`crates/xbox-webapi/src/xcloud_api.rs:171` 对所有 identity 类型统一生成 `alternateIds` 和 `alternateIdType`，由此产生当前失败请求。

使用当前应用已登录凭据，对默认 JAPANEAST 地区的 `POST /v2/titles` 执行三种只读目录查询。凭据保持在内存和 curl 标准输入中，TLS 校验开启，归档保留经过筛选的响应字段。

| 请求形式 | HTTP / 结果 | 证据 |
| --- | --- | --- |
| `{"alternateIds":["ASDUSKFALLS"],"alternateIdType":"titleId"}` | 500，`code=InternalError`，约 820ms | [当前请求响应](single-title-query-current-payload.json) |
| `{"alternateIds":["9NR7XDNVP5SW"],"alternateIdType":"productId"}` | 200，1 条结果，titleId=ASDUSKFALLS、hasEntitlement=true，约 1208ms | [商品请求响应](single-title-query-product-payload.json) |
| `{"titleIds":["ASDUSKFALLS"]}` | 200，results=[]，约 1036ms | [直接 titleIds 尝试](single-title-query-native-payload.json) |

同一账户、地区和目标游戏的请求对照将问题收敛到当前 `titleId` 查询合同。商品身份查询是已经验证可用的路径。

本地 JAPANEAST overlay 在北京时间 09:43:52.883 更新，目标游戏的 `entitlementKnown=true`、`hasEntitlement=true`；同日真实商品查询再次确认有效资格。筛选后的缓存证据见 [catalog-entitlement-evidence.json](catalog-entitlement-evidence.json)，账户标识和凭据字段均已省略。

故障链为：启动访问校验 → 生成 `alternateIdType=titleId` 请求 → 单游戏服务查询失败 → 转为 AppError::Streaming → map_auth_error 生成固定认证提示 → resolvingContext 失败并清理。历史 trace 中失败当时的 HTTP 状态已被覆盖；本轮同合同真实请求提供了直接复现证据。

`src-tauri/src/mods/data/cloud_queries.rs:321` 的 cloud input config 也通过 `cloud_title(stream_id, "titleId")` 查询。修复应覆盖这两个调用共享的身份解析；iOS 云详情和布局目录使用已验证的 productId 查询合同。

## 传输与播放六维边界

| 维度 | 本段结论 |
| --- | --- |
| 网络健康 | 认证及目录查询成功；媒体传输健康评估需要后续会话证据 |
| 恢复链健康 | 启动止于上下文解析，恢复链证据资格尚未建立 |
| media supply | 视频运行时启动前结束，媒体供给观测尚未建立 |
| steady supply | 稳定播放窗口尚未建立 |
| submit/present 长尾 | 上屏执行及帧龄观测尚未建立 |
| 帧供给 delta | 接收、解码、呈现和提交计数尚未建立 |

`sessionId` 全部为空；contextSnapshot、compiledPlan、sessionVideoConstraintsResolved、statsSnapshot、生产播放健康桶、renderTelemetryObserved 计数均为 0。三次失败清理记录 runtimeAvailable=false。上述证据将本次阻塞定位到远端会话及 Browser WebRTC 运行时创建之前。

首轮和第三轮失败附近有后台输入采样切换；本次错误在 Rust 上下文解析阶段产生，当前样本的播放启动阶段尚未建立，后台切换因果归因需要额外证据。

## 最小验证与收尾

汇总脚本执行一次；JSONL 解析、序号连续性、三次失败锚点、清理/flush 顺序、压缩快照 SHA-256 核对均通过，见 [checks.json](checks.json)。追加三种请求的合同对照核对，确认当前格式 500、商品格式 200 且目标资格有效、直接 titleIds 结果为空。原始快照压缩归档为 `runtime-trace-1796175601175-1.jsonl.gz`，摘要、计算值和证据锚点一并保留。本轮产物范围为诊断证据，源码保持原状态。

临时目录路径和清理结果见 [manifest.json](manifest.json)。追加请求对照使用内存和标准输入，新增临时文件数为 0，查询进程均已结束。原始应用日志继续保留，供后续复现使用。

建议将串流 titleId 通过现有目录映射到 productId，使用已验证的商品查询并核对返回的 titleId；同步修正 `resolvingContext` 错误映射，保留原始类型、HTTP 状态和安全摘要，再用一次连接做端到端冒烟。
