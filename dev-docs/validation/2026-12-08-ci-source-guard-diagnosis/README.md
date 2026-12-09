# 最新 beta CI 来源校验失败诊断

2026-12-08，主窗口直接分析；范围为最新失败运行的原因定位。

- 运行：[Release beta](https://github.com/xuasir/xbxrc/actions/runs/48017954906)，北京时间 2026-12-08 16:16:01 开始，16:17:16 结束，结果 failure。
- 来源：`release/test`，提交 `005cbfb2c9e74e4fdcc9390c5c0890c0288adc74`，标题 `feat: 添加串流去色带和帧生成功能`。
- macOS job `147311560034` 与 Windows job `147311560476` 均在 `Verify Browser edition and source branch` 步骤失败，注释为退出码 1。后续测试、编译、安装包构建及发布跳过。
- GitHub refs API 确认：远端 `main` 为 `14f8ad3a323f577fb4df5864b2fcfd1ba088276b`，远端 `release/test` 为 `005cbfb2c9e74e4fdcc9390c5c0890c0288adc74`。本地提交历史显示后者比前者超前一个提交。

`scripts/release-edition.mjs:76` 要求发行提交属于 `origin/main` 的历史，执行 `git merge-base --is-ancestor HEAD origin/main`。最新发行提交比 main 超前一个提交，因此来源校验退出 1。

最小冒烟：在相同 HEAD 执行工作流原命令 `node scripts/check-release-edition.mjs browser --source-only`，退出 1，输出：

```text
Command failed: git -C /Users/guo.xu/Documents/code/games/xbxrc merge-base --is-ancestor HEAD origin/main
```

GitHub job 完整日志 API 返回 HTTP 403；诊断依据为远端运行/步骤/注释/分支 API、来源校验源码，以及相同提交的本地复现。

建议将 `005cbfb2` 同步到 main 后重跑这次 beta CI，沿用既有发行来源门禁及 main 开发构建暂停规则。本轮业务源码和远端分支保持原状态，仅归档诊断与更新任务账本；本轮临时产物 0。

## main 同步验收

用户随后明确要求同步到 main。确认 main 为目标提交的祖先后，执行普通快进推送 `git push origin 005cbfb2c9e74e4fdcc9390c5c0890c0288adc74:refs/heads/main`，结果为 `14f8ad3a..005cbfb2 -> main`。

本地 main 以预期旧值校验方式更新到相同提交；`git ls-remote` 验收远端 main 与 release/test 均为 `005cbfb2c9e74e4fdcc9390c5c0890c0288adc74`。原失败命令 `node scripts/check-release-edition.mjs browser --source-only` 退出 0，输出 Browser 身份及相同 sourceCommit。

当前工作区继续位于 release/test，现有未提交改动保持。main 的开发构建入口继续按既有暂停规则；本轮完成分支同步与一次来源冒烟，beta CI 接续重跑。本轮临时产物 0。
