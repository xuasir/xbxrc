# PC 核心体验第 2、4、5 点验收

2026-12-02。首帧等待/取消、来源返回/关机确认、账户范围最近使用/启动页面已完成工程交付。

- [RFC](../../../docs/rfcs/2026-12-02-pc-core-experience-continuity.md)
- [Report](../../../docs/reports/2026-12-02-pc-core-experience-continuity.md)

## 验证摘要

| 检查 | 证据与结果 |
| --- | --- |
| Rust 合同 | [rust-tests.txt](rust-tests.txt)，4 项通过，Tauri 测试目标编译/链接完成 |
| 前端业务/已有用例 | [首轮日志](frontend-tests-initial-diagnostic.txt)，62 项通过；另外 3 项组件夹具诊断保留 |
| 修复夹具后的组件冒烟 | [component-smoke.txt](component-smoke.txt)，3 项通过；实际生产 SFC 模板和受控 DOM，执行/RPC 模拟 |
| 格式/静态检查 | [lint.txt](lint.txt)、[typecheck.txt](typecheck.txt)，均通过；cargo fmt --all 已执行 |
| 前端生产构建 | [build.txt](build.txt)，463 模块，2.28 秒通过，保留大 chunk 提示 |
| 几何导航入口覆盖 | [navigation.txt](navigation.txt)，220 处交互、0 违规 |

前端共 65 个独立用例取得通过结果；修复夹具后只重跑受影响的 3 项组件用例。未重复全量前端或 Rust 测试。

## 覆盖场景

1. 账户读取/保存迟到、账户 scope 变化、页面与最近记录串行合并、保存失败后继续保存。
2. 初次连接、连接到首帧的状态区分、成功出画每轮记忆一次。
3. 来源详情路径保留、跨类型/串流/登录/外部路径回退、清理完成后返回。
4. 实际 App 壳层往返保留页面实例与筛选，串流期间暂停壳层，账户退出后清除旧缓存。
5. 实际 Stream 组件保留首帧前取消入口，有效首帧后收起；关机取消保持游玩，确认调用一次。
6. 启动主机/云游戏/上次一级页面，显式串流入口保留目标。

## 收尾与实机接续

- 本轮一次性脚本通过标准输入执行，临时创建路径清单为空。
- 所有本轮 lint、测试与构建进程已结束；保留本证据目录与 RFC/Report，共享构建/测试缓存保留。
- 工作区与 `/private/tmp` 所在卷可用空间约 72 GiB；本轮临时清理范围为零。
- 真实 Home/Cloud、物理手柄和重启后的最近使用按报告中的最小顺序由用户实机验收。
