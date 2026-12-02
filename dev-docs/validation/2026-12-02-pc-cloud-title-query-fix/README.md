# PC 云游戏启动身份查询修复

2026-12-02。启动访问校验和云输入配置查询共用当前账户/地区目录中的商品映射，统一向 `POST /v2/titles` 发送 `alternateIdType=productId`。服务返回结果同时校验商品 ID 和请求的串流 titleId；目录映射缺失时明确提示刷新目录。

原始问题与真实请求对照见[连接失败分析](../2026-12-02-pc-connect-failure-1796175601175/README.md)：当前 titleId 请求复现 HTTP 500，商品请求返回 200、目标游戏和有效资格。

## 实现

- `mods/data/cloud_queries.rs` 在原有账户与地区边界内读取已交付目录，将串流 titleId 映射到商品 ID。商品查询继续支持目录缺省；原有单游戏缓存及 401 恢复保持复用。新增 `cloudTitle` 查询结果观测，记录安全错误摘要和耗时。
- `xbox-webapi/xcloud_api.rs` 对定向目录查询仅接受已验证的 productId 合同，防止串流身份再次进入 alternateIds 请求。
- `mods/streaming/context.rs` 直接传递公共 SessionFlowError。认证操作继续使用认证映射；数据查询保留 HTTP 状态、错误类别和安全诊断摘要，页面使用数据层安全文案。上下文字段解析和策略编译保留具体错误。

## 最小验证

| 验证 | 结果 |
| --- | --- |
| WebAPI 商品身份合同，覆盖拒绝错误 titleId 请求 | 1/1 通过 |
| 串流→商品映射、商品直接查询、映射缺失、非法类型 | 4/4 通过 |
| HTTP 500/403/TLS 分类与安全摘要、资格文案，以及现有上下文兼容冒烟 | 4/4 通过 |
| Tauri Rust 测试目标编译/链接、cargo fmt、git diff --check | 通过 |

三组测试各执行一次，共 9 项通过；本轮验证使用离线 Cargo 依赖缓存，结果见 [checks.json](checks.json) 和三个日志文件。HTTP 与资格测试验证当前状态和安全字段；完整串流由用户重启开发版后实机验收。

## 验收与清理

重启开发版并连接刚才的 ASDUSKFALLS，确认启动进入会话创建、SDP/ICE 和首帧阶段。后续异常可从 `data/httpQueryFinished operation=cloudTitle` 与启动错误中的 HTTP 状态和诊断摘要定位。

本轮三个临时测试日志已归档，测试进程全部结束；临时目录清理结果见 [manifest.json](manifest.json)。原始诊断日志与既有 Cargo 缓存继续保留。
