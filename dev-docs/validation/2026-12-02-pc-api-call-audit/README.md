# PC 接口参数、调用与错误传递审计

2026-12-02，源码基线 `5e887ac3`。核对 PC Browser 版的 Vue → Tauri RPC → Xbox API 链路，重点覆盖 Cloud 启动、Home 发现与唤醒、SDP/ICE、Web 数据查询和凭据续期。发现三组影响连接或故障恢复的问题，以及两处 Cloud 边界问题。

## 影响连接和故障恢复

### P1 · Home 就绪查询丢失错误，唤醒身份兼容性待实测

已确认的错误折叠发生在就绪检查。读取 SmartGlass 主机列表失败时，`unwrap_or_default()` 将错误变为空列表，并写入就绪检查缓存。真实空列表和 401 续期失败、网络超时等场景会沿相同的等待分支推进，最终可见 `remoteConsoleNotReady`。应保留查询错误，同时继续接受服务端确认的空列表。[列表读取与缓存](../../../src-tauri/src/mods/streaming/service.rs#L248) · [就绪超时](../../../crates/xbox-streaming/src/session/startup.rs#L589)

审计基线的外部源码复核将自动唤醒传参列为「字段值不同时的兼容性风险」。xbxrc 的首页主机列表来自 XCCS，`targetId` 优先取列表记录的 `serverId`，缺省时取 `id`。基线建会话把 `targetId` 写入 `serverId`，自动唤醒将同一个值写入 XCCS 的 `linkedXboxId`。手动关机和发送文本另从路由读 `consoleId`，该值优先取列表记录的 `id`。因此，列表记录只有 `id`、或者两个字段值相同时，两条路径使用同一个值。下文记录接续的命令身份修复。[首页数据](../../../src/pages/home/use-hosts.ts#L7) · [首页路由](../../../src/pages/Home.vue#L54) · [启动唤醒](../../../crates/xbox-streaming/src/session/startup.rs#L518) · [建会话请求体](../../../crates/xbox-streaming/src/session/api/session.rs#L37) · [XCCS 请求体](../../../crates/xbox-webapi/src/console_api.rs#L79)

- better-xcloud `76db611e` 从 `GET /v6/servers/home` 读 `serverId`，用它跳到 Xbox 网页的 `/consoles/launch/<serverId>`，并转发 `/sessions/home/play` 的原有请求体。证据覆盖串流入口，XCCS 唤醒由下面的源码交叉核对。[主机发现](https://github.com/redphx/better-xcloud/blob/76db611e610c45ea996f6d35a9df5f980e8f0f85/src/modules/remote-play-manager.ts#L193-L226) · [转发 play](https://github.com/redphx/better-xcloud/blob/76db611e610c45ea996f6d35a9df5f980e8f0f85/src/utils/xhome-interceptor.ts#L123-L135)
- XStreaming `dc55470f` 优先使用 xHome 的列表，点击唤醒时直接传 `item.serverId`，`POST /commands` 将它写入 `linkedXboxId`。回退到 XCCS 列表时，XStreaming 把 `item.id` 赋给 `item.serverId`。该实现说明开源客户端实际采用了两种来源，服务端是否接受一台主机的两个不同值仍待实机确认。[列表选择](https://github.com/Geocld/XStreaming/blob/dc55470ff96733d176af528a4b89ceed76e1953a/src/pages/Home.tsx#L198-L205) · [唤醒入口](https://github.com/Geocld/XStreaming/blob/dc55470ff96733d176af528a4b89ceed76e1953a/src/pages/Home.tsx#L730-L739) · [请求体](https://github.com/Geocld/XStreaming/blob/dc55470ff96733d176af528a4b89ceed76e1953a/src/web/index.ts#L33-L47) · [XCCS 列表映射](https://github.com/Geocld/XStreaming/blob/dc55470ff96733d176af528a4b89ceed76e1953a/src/web/index.ts#L153-L159)

当前日志样本缺少包含两种 ID 且值不同的 Home 唤醒记录。就绪错误透传已修复，验收见下文。12 月 2 日接续官方 SDK、better-xcloud 与既有命令合同核对，PC 自动唤醒已改为匹配同一主机记录后优先选取 `id`，与手动电源操作及 iOS 对齐。不同 ID 回归、来源摘录与实机验收步骤见[命令身份修复证据](../2026-12-02-home-wake-command-identity/README.md)。服务端别名兼容与设备唤醒结果接续实机验收。

12 月 2 日接续唤醒排查，已修复 `Connected` 状态跳过主动唤醒，以及 `WaitingForServerToRegister` / `ErrorCallingWNS` 在安全过滤与会话转换中丢失的问题。13 项 Rust 定向冒烟通过，Home 实机验收待补。[接续修复证据](../2026-12-02-home-wake-state-service-code/README.md)

### P1 · 信令协议错误被当成等待 SDP 或候选

`GET /ice` 的成功响应如果含有非法内层 JSON、错误字段类型或缺失 `exchangeResponse`，`unwrap_or_default()` 会生成空候选。上层把新候选未到、重复候选和这类失败都投影为空快照，Browser 继续按约一秒轮询。远端 SDP 和 Home 补候选都无法完成连接时，用户可见的是约 45 秒后的交换超时。`GET /sdp` 的外层字段缺失或类型错误也会进入等待分支，内层 JSON 非法则被报成 SDP 字段缺失。应保留现有空响应待就绪约定，并让错误结构或内层解析失败返回可区分的协议错误。[信令解析](../../../crates/xbox-webapi/src/signaling_api.rs#L95) · [ICE 快照投影](../../../crates/xbox-streaming/src/session/flow.rs#L1238) · [Browser 轮询](../../../src/streaming/runtime/browser-negotiation.ts#L309) · [交换期限](../../../src/streaming/runtime/browser-negotiation.ts#L407)

### P1 · 运行期 RPC 错误两次丢失类型

`exchangeOffer`、`submitIce`、`pollIce` 和 `sendKeepalive` 等经过 `map_flow_error` 后只剩 `AppError::Streaming(String)`。RPC 的 `details` 无法向 UI 提供原来已有的 HTTP 状态、诊断摘要和分类。`exchangeOfferResult` 还把超时、解析失败等统一记录为 `httpError`。前端 RPC 客户端支持附有 `details` 和诊断编号的 Error，runtime host 的失败入口又只传递 `.message`。例如，HTTP 503 可能落到串流页面的 `unknown` / `retryable=false`，影响重试入口。建议端到端断言 401、503、超时和协议解析错误的分类、诊断编号与可重试性。[Rust 错误映射](../../../src-tauri/src/mods/streaming/service.rs#L1163) · [SDP 失败日志](../../../src-tauri/src/mods/streaming/service.rs#L990) · [RPC 错误封包](../../../src-tauri/src/shell/rpc.rs#L39) · [Runtime 错误入口](../../../src/streaming/runtime/runtime-host.ts#L208) · [页面重试分支](../../../src/pages/Stream.vue#L396)

## Cloud 边界

### P2 · 云游戏启动依赖当前目录仍能反查商品 ID

详情页实时以 `productId` 解析并检查访问资格，跳转时只携带串流 `titleId`。后端启动再次通过当前账户与区域的目录视图反查 `productId`，目录无条目、读取失败或反查时区域已切换会使启动在 `resolvingContext` 提前结束，甚至还没发出单游戏查询。同样的反查用于 Cloud 输入配置。建议启动上下文保留商品与串流 ID，在 Rust 定向查询中核对两者和当前地区的资格。正常详情页与目录一致时的成功日志已存在，目录缺项路径按源码确认。[详情页启动](../../../src/pages/CloudGameDetail.vue#L241) · [目录反查与定向查询](../../../src-tauri/src/mods/data/cloud_queries.rs#L240) · [缺映射分支](../../../src-tauri/src/mods/data/cloud_queries.rs#L467)

### P2 · 输入配置用成功状态和键名推断能力

Cloud 输入查询已发送数字 Xbox TitleId，并使用 Cloud scoped Bearer。服务返回任意成功 JSON 时，PC 将 `input_config_resolved` 置真，并递归扫描所有键和值。`{"supportsMouse":false}` 也会识别出鼠标，空对象也会以已解析的配置覆盖兜底能力。应校验响应中目标标题与已知能力字段，再把有效结果标为已解析。仓库保存的微软 `game-stream` 证据显示 Cloud 的官方触控布局目录来自标题详情 `details.supportedTabs`，Home 当前游戏才调用 `inputconfigs` 获取布局能力。这条证据用于核对 TAK 语义，通用输入字段的 Cloud 响应仍需独立实测。[Cloud 请求](../../../crates/xbox-webapi/src/xcloud_api.rs#L55) · [成功分支](../../../src-tauri/src/mods/streaming/context.rs#L224) · [能力解析](../../../src-tauri/src/mods/streaming/context.rs#L335) · [能力优先级](../../../crates/xbox-streaming/src/policy/input/compiler.rs#L64) · [官方 TAK 调用证据](../2026-11-24-ios-official-touch-layouts-404/README.md)

## 已核对的调用和实机证据

- Cloud 单游戏资格查询按商品 ID 发 `/v2/titles`，核对返回的商品与串流 ID。详情页等待时间查询也先按商品解析，随后使用串流 `titleId` 查 `/v1/waittime`。这两条请求的 ID 用途与现有合同一致。[Cloud 查询](../../../src-tauri/src/mods/data/cloud_queries.rs#L253) · [等待时间](../../../src-tauri/src/mods/data/cloud_queries.rs#L413)
- 个人资料、历史、成就、时长、主机管理和媒体页的抽查覆盖 RPC 参数、XUID/Xbox TitleId、续页 token、Web XSTS 和 `DataDetailed` 错误摘要。当前发现集中在上面的串流调用链。Session 与 Signaling 网关都装配 Bearer 401 续期，普通 Web 数据查询走独立的 Web token 恢复。[Web 数据恢复](../../../src-tauri/src/mods/data/session_resolver.rs#L82) · [数据错误投影](../../../src-tauri/src/mods/data/error.rs#L48) · [串流认证装配](../../../crates/xbox-streaming/src/session/flow.rs#L562) · [此前非串流接口实测](../../../docs/reports/2026-11-08-non-streaming-http-audit-fixes.md)
- 12 月 2 日 09:43 的 macOS Browser 日志里，同一款云游戏三次止于 `resolvingContext`，seq 373、422、460。10:43 写完的最新日志中，该游戏 seq 117 启动就绪，seq 183 peer 已连接，seq 198 呈现首帧，运行期错误和 `executionFailed` 均为 0。成功日志的构建标识为 `41a36123`、debug、dirty。以 `5e887ac3` 重启后的对应实机日志待补，Home 待机与信令失败分支本轮按源码核对。[早期故障证据](../2026-12-02-pc-connect-failure-1796175601175/README.md) · [最新成功证据](../2026-12-02-pc-log-review-1796179308193/README.md)

## 最小冒烟与收尾

`cargo test --offline -p xbox-streaming --lib session::signaling` 通过 26 项，覆盖信令状态、正常候选和代际判断。`pnpm test src/streaming/stream-errors.test.ts src/streaming/runtime/browser-negotiation.test.ts` 通过 21 项，覆盖 Browser 协商与页面既有错误分类。上述问题由源码和已有证据确认，异常响应、唤醒和目录缺项应在修复时加入各自的回归用例。[检查与清理记录](manifest.json)

## Home 就绪错误修复验收

启动前的 SmartGlass 查询失败时，沿既有启动错误链传递 HTTP 状态、错误类型和安全诊断摘要。401 进入登录提示，网络超时进入可重试错误。就绪检查只缓存成功结果，服务端成功返回的空列表仍可短期复用。[查询与缓存](../../../src-tauri/src/mods/streaming/service.rs#L246)

`cargo test --offline -p xbxrc --lib console_ready` 通过 3 项，覆盖 401 和服务码透传、响应正文过滤、网络超时后的重新查询，以及成功空列表和正常列表。`cargo fmt` 与 `git diff --check` 通过。测试复用 `target/browser`，本轮未创建独立临时产物。实机验收使用启用启动唤醒的 Home 会话，确认查询失败时显示对应的认证或网络错误。[回归测试](../../../src-tauri/src/mods/streaming/service.test.rs#L25)
