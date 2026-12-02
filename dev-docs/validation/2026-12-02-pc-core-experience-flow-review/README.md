# PC 核心体验流程分析验证

- 日期：2026-12-02。
- 基线：`main`，`5e887ac3` 与当前工作区。
- 交付：[核心体验分析](../../../docs/isu/2026-12-02-pc-core-experience-flow-review.md)。
- 执行范围：源码与既有 RFC/报告核对，单次定向冒烟，文档链接检查。

## 源码核对

| 环节 | 核对范围 | 结论 |
| --- | --- | --- |
| 启动/登录 | router、Login、云卡片与详情播放、串流 relogin | 默认主机入口；云播放登录路径缺少 redirect；串流 relogin 已保留原目标 |
| 主机选择 | Home、HostsStore、useHosts、useConsole | 能力约束和成功快照复用已存在；禁用原因和失败后的处理入口可优化 |
| 云目录 | XCloud、CloudGameDetail、目录完成报告 | 收藏、最近游玩、卡片播放、浏览返回恢复已交付 |
| 首帧/恢复 | view-state、Stream、runtime-host、browser-runtime、no-frame-warning | connected 与有效呈现分列；等待提示衔接可优化；错误分类接续已有审计 |
| 退出 | session 路由、execution 清理、菜单动作 | 返回目标固定为所属列表；来源上下文和动作后果可优化 |
| 设置/输入 | 设置 schema、控制器页面、快捷键编辑、InputRoute | 使用已有设置和输入合同扩展轻量引导 |

## 最小冒烟

单次执行：

```sh
pnpm test src/pages/login-recovery.test.ts src/pages/home/hosts-store.test.ts src/pages/library/use-console.test.ts src/streaming/execution/view-state.test.ts
```

结果：**4 文件、19 项通过**，Vitest 报告耗时 198ms。覆盖登录错误分流、主机快照时效/错误保留/账户隔离、设备上下文与迟到响应、执行终态与真实远端终态。

这些测试验证分析涉及的现有基础行为。新增体验方向的实现验收按分析中的候选任务出口执行；实机操作耗时与手感由后续同版本样本确认。

## 收尾

- 本轮保留分析文档与本验证摘要。
- 本轮一次性脚本通过标准输入执行，临时文件清单为零；测试过程已经结束。
- 36 个本地文档链接通过检查，两份本轮文档的行尾空白与末尾换行检查通过。
- 工作区与 `/private/tmp` 所在卷可用空间约 71 GiB；本轮临时产物为零，共享构建与测试缓存保留。
