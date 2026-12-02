# 移动端接口对齐与修复

2026-12-02，源码基线 `5e887ac3`，主窗口单独执行。移动端范围为当前 iPhone/iPad 应用的 SwiftUI → UniFFI → Rust 调用链。对照 PC 云游戏身份查询修复、主机就绪修复、待机状态/注册服务码修复，以及既有 HTTP 行为对齐报告，发现并修复三组缺口。

## 核对结果

| PC 问题或修复 | 移动端状态与处理 |
| --- | --- |
| 云游戏使用串流 titleId 查询商品接口 | iOS 已将 productId 带入 Rust 定向查询，并验证返回商品、串流身份和资格；共享 XcloudApi 的 POST 查询修复同时生效。 |
| 主机 Connected 待机状态、WaitingForServerToRegister / ErrorCallingWNS 透传 | iOS 复用当前 xbox-streaming / xbox-webapi，因此继承工作树中的 PC 修复；自动唤醒使用已有主机 command_id 映射。 |
| 主机就绪查询失败变为空列表并缓存 | iOS 存在同类缺口。现仅缓存成功列表，成功空列表继续缓存；失败携带状态、网络分类和安全摘要进入公共启动错误链，过期缓存后的失败允许后续重新查询。 |
| 认证及 HTTP 错误保真 | iOS 普通 Query 已具备安全分类，串流凭据模块保留了旧版映射。现统一复用 query_failure::credential_error，保留 DNS/connect/TLS/body/request/timeout/unknown、服务码与 HTTP 状态；HTTP 408/504 保持 HTTP 错误，续期失败冷却复用相同错误。 |
| SDP/ICE 非法响应折叠成等待或空候选 | 两端复用的 SignalingApi 存在此缺口。本轮在共享层修复，非法 JSON、缺失字段和错误类型返回固定协议错误；iOS 运行期错误继续携带固定协议码。 |

云游戏身份查询沿用 [Rust 定向查询](../../../crates/xbox-ios-bridge/src/cloud_queries.rs#L132) 与 [Swift 启动校验](../../../iosapp/XBXRC/Platform/Streaming/StreamingRuntime.swift#L125)。11 月 24 日的 [HTTP 行为对齐](../../../docs/reports/2026-11-24-ios-pc-http-behavior-parity.md) 继续作为普通查询、401 恢复、缓存及下载的现有约束。

## 实现边界

- 主机就绪缓存装配在 [home_context.rs](../../../crates/xbox-ios-bridge/src/streaming/home_context.rs#L37)，Provider 继续通过既有会话凭据 owner 执行 Web 查询和一次 401 恢复。
- 凭据错误映射统一在 [query_failure.rs](../../../crates/xbox-ios-bridge/src/query_failure.rs#L124)。网络和 HTTP 的重试属性在 Query → WebApiError 转换中保留；后续启动提示沿用公共 SessionFlowError 的既有策略。
- [信令响应解析](../../../crates/xbox-webapi/src/signaling_api.rs#L163) 保留空 HTTP 正文和显式空 exchangeResponse 的待就绪约定，保留合法空 ICE 数组、字符串数组包装及结束候选。协议失败只输出 `invalidSdpExchangeResponse` / `invalidIceExchangeResponse`，自由文本通过固定诊断边界过滤。
- Swift 接口和 UniFFI 记录结构沿用当前版本，iOS 在已有 failureCode 字段接收信令协议码。共享信令修复同时用于 PC。

## 最小验证

| 命令 | 结果 |
| --- | --- |
| `cargo test --offline -p xbox-webapi --lib signaling_api` | 5 项通过，覆盖待就绪响应、有效 SDP、有效/空/结束 ICE、非法结构与安全错误。 |
| `cargo test --offline -p xbox-ios-bridge --lib api_parity` | 6 项通过，覆盖就绪错误透传、成功空列表缓存、过期失败后重查、7 类网络错误、6 类 HTTP 状态和续期冷却、运行期协议码投影。 |
| `cargo check --offline -p xbox-ios-bridge --target aarch64-apple-ios` | 通过，实际 iOS Rust 目标及公共依赖编译检查完成。 |
| `cargo fmt -p xbox-ios-bridge -p xbox-webapi` / `git diff --check` | 通过。 |

共 11 项定向回归，采用本地数据夹具；真实设备登录、服务响应与串流效果按项目约定由用户验收。此轮验收覆盖 Rust 修复和 iOS 目标编译，Xcode 整包安装及首帧运行证据接续设备验收。原始命令输出见同目录日志，检查与清理记录见 [manifest.json](manifest.json)。

## 清理与设备验收

本轮隔离目录 `/private/tmp/xbxrc-mobile-api-parity-2026-12-02-r1.qvEZmf` 和本轮新建的 `target/browser/aarch64-apple-ios` 编译检查目录列入清理清单。三个 Cargo 子进程均已结束，文件占用检查通过后归档必要日志并清理；释放量及路径核验见 manifest。现有 `target/ios`、主机共享缓存、用户运行日志和其他任务改动保留。

重新构建并启动 iPhone/iPad 开发版，连接一次云游戏，再开启「启动时唤醒」连接一次待机主机。确认认证/网络失败显示对应提示，待机主机完成注册后进入会话，并查看运行期信令错误的固定诊断码。
