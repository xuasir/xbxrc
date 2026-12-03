# 桌面 CI 测试整理

2026-12-03 完成用户确认范围：前端、公共协议/串流与桌面Rust、工具、发行和生命周期。全入口清单与风险扫描覆盖原137个前端/Node文件及67个Rust测试源码；行为复核集中在渲染、共享回放、环境/时钟、生命周期和发行。完整列表与清理依据见 [audit.json](audit.json)。

## 整理结果

- 清理8项编译后的旧/重复验证：两项源码文本检查、四项旧渲染器夹具、两种renderer重复的单帧提交断言。渲染器测试精简约500行，CSS用例清理旧SVG夹具，独立实例补齐destroy。
- 补充4项真实GPU导入矩阵（两种renderer × CAS/USM），验证帧导入、CPU复制守卫、GPU读回、2D画布和每帧close。实际shaderSource校验共享常量，具名uniform验证锐化强度；噪声回归使用实际输出1.2倍预算。
- PC/Rust六组186条事实夹具移动到 `tests/fixtures/streaming-runtime/`，内容SHA256保持一致，两个消费者与原证据链接同步。Rust ICE预算向前推进Tokio时钟，SDP待就绪夹具同步显式空exchangeResponse。
- 工具/发行用例按Node原生glob发现；发行完整模拟执行一次。生命周期22组夹具逐项精确比较违规代码集合。测试维护标准和所有CI入口见 [tests/README.md](../../../tests/README.md)。

## 验收

| 范围 | 当前macOS结果 |
| --- | --- |
| 前端 | 133文件、1167项通过；全量一轮后仅新增断言所属文件108项复验 |
| Rust | 412个唯一用例通过：streaming202、protocol11、desktop199；本地HTTP监听按诊断复验 |
| 工具 / 发行 | 4 / 9项通过，两版型完整模拟一次 |
| 生命周期 | 3项测试、22组正反夹具通过 |
| 格式 / 类型 | pnpm lint:fix、cargo fmt --all、类型检查通过；差异收尾检查记录于validation.json |

[验证摘要](validation.json)与[失败诊断](diagnostics.json)记录初次结果和定向复验。测试通过证明当前平台的自动合同；Windows平台取证接续 `release/test` CI。主线触发配置保持现状，main开发构建继续暂停。

本轮临时根 `/private/tmp/xbxrc-desktop-test-audit-20261203-r1`；清理范围、释放量和保留项见 [cleanup.json](cleanup.json)。
