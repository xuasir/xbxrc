# PC Home 自动唤醒命令身份修复

2026-12-02，接续 PC 接口审计。启动流程向 provider 传入 `plan.session.target_id`，首页优先将主机 `serverId` 写入该字段。原 PC provider 直接把这个值传给 XCCS `linkedXboxId`。同一记录的 `serverId` 与 `id` 不同时，自动唤醒和手动电源命令选取的身份不同。

## 来源核对

- Xbox 官方公开 SDK `8128.1aca8038.chunk.js` 使用 `/v6/servers/home` 发现主机，Home 会话请求将 `consoleId` 写入 `serverId`，再调用 `sendPlayHome`。这份证据确认串流身份用途。[官方脚本](https://assets.play.xbox.com/playxbox/static/js/8128.1aca8038.chunk.js)
- better-xcloud `76db611e610c45ea996f6d35a9df5f980e8f0f85` 同样读取 xHome 主机列表，将 `serverId` 用于 `/consoles/launch/`，并转发网页的 Home play 请求体。[发现与启动](https://github.com/redphx/better-xcloud/blob/76db611e610c45ea996f6d35a9df5f980e8f0f85/src/modules/remote-play-manager.ts#L185-L227) · [play 转发](https://github.com/redphx/better-xcloud/blob/76db611e610c45ea996f6d35a9df5f980e8f0f85/src/utils/xhome-interceptor.ts#L123-L136)
- 本仓库的手动电源命令与 iOS `HomeHostFacts::command_id()` 均优先使用主机记录的 `id`，依次兼容 `serverId` 和 `deviceId`。PC 自动唤醒与现有命令身份规则对齐。[首页命令身份](../../../src/pages/Home.vue#L58) · [iOS 身份规则](../../../crates/xbox-ios-bridge/src/cloud_access.rs#L94)

公开脚本覆盖串流入口。XCCS 对同一主机多个 ID 的服务端兼容情况仍由真实命令与设备状态验收。来源 URL、SHA-256、官方原文偏移和 better-xcloud 行号摘录归档于 [reference-sources.json](reference-sources.json)。

## 实现

PC provider 复用就绪检查的成功主机快照，使用传入目标匹配该记录的 `serverId`、`id` 或 `deviceId`，再优先选择非空 `id` 发送命令。单字段记录沿现有回退顺序兼容；找不到主机时返回可重试的 Target 错误。查询与命令错误继续沿原错误合同传递。

首次唤醒与就绪等待中的重试都调用这个 provider。会话请求继续使用 plan 中的串流 `serverId`。`powerOnConsoleResult` / `powerOnConsoleFailed` 分别记录原 `targetId` 与实际 `consoleId`，用于复盘身份映射。[唤醒适配器](../../../src-tauri/src/mods/streaming/service.rs#L413) · [初次与重试调用](../../../crates/xbox-streaming/src/session/startup.rs#L496)

## 最小验收

`cargo test --offline -p xbxrc --lib home_console_wake` 覆盖四项：不同 ID 和三种目标别名的实际命令传参、成功快照复用和命令受理结果、单字段与空字段兼容、目标缺失和查询/命令错误。测试调用实际生产 helper，并使用注入的命令回调检查传参。

最终测试结果与清理记录见 [manifest.json](manifest.json)，测试输出见 [smoke.log](smoke.log)。首轮测试消息格式断言、第二轮 HTTP 400 启动提示断言与既有合同不符；修正为检查实际 HTTP 状态与服务码后复跑同一组用例，诊断保留于 [test-diagnostics.txt](test-diagnostics.txt)。

## 实机验收与清理

重启开发版，开启「启动时唤醒」，从首页连接一台 `serverId` 与 `id` 不同的待机主机。核对唤醒事件中的两种 ID、命令受理或服务码、主机就绪与首帧里程碑。设备唤醒结果保持待验。

本轮临时目录登记为 `/private/tmp/xbxrc-home-wake-id-20261202-4j60axgg`，包含公开脚本、源码快照、检查输出与测试日志。验收结束后归档必要摘录和诊断，再清理该目录；共享 `target/browser` 编译缓存与此前任务证据保留。
