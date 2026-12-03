# 近期 beta CI 校验失败排查

2026-12-03 完成排查。最近三次 `release/test` 的 macOS ARM64 与 Windows x64 均在 `Validate frontend and release contracts` 的 Vitest 用例失败，后续 Rust 校验、安装包构建和发布保持 skipped。

| 日期（北京时间） | 运行 | 源提交 | 结果 | 测试错误 |
| --- | --- | --- | --- | --- |
| 2026-12-02 | [beta #47](https://github.com/xuasir/xbxrc/actions/runs/46853350009) | `98d563a7` | failure | 1项/平台 |
| 2026-12-01 | [beta #46](https://github.com/xuasir/xbxrc/actions/runs/46623294363) | `41a36123` | failure | 7项/平台 |
| 2026-11-26 | [beta #45](https://github.com/xuasir/xbxrc/actions/runs/45837455657) | `41dfc65f` | failure | 1项/平台 |
| 2026-11-24 | [beta #44](https://github.com/xuasir/xbxrc/actions/runs/45369927280) | `a98e5457` | success | 成功基线 |

## 原因与修复

- 共同失败：`sharpening-math.test.ts:124` 读取 `Renderers.ts` 并检查 shader 调参常量。`d6cf6f6a`（11月26日）将 shader 移到 `webgl-frame-processor.ts`，该测试路径遗漏同步，产生 `CAS_GAIN_MAX.toFixed(4)` 断言失败。本轮改动一个读取路径，保留原有常量连接与噪声/过冲回归断言。
- 12月1日额外失败：`renderer-scheduling.test.ts` 的两种 renderer × 三种供给故障用例共6项缺少 `document.addEventListener` 模拟。`98d563a7`（12月2日）已补齐页面事件与反馈资格接口模拟；本轮复用现有修复进行验证。
- 发行工作流和触发配置保持现状；main 开发构建继续暂停。建议将本轮测试修复同步到 `release/test` 后执行下一次 beta CI。

## 最小验收

原测试单次复现：1项失败、15项通过；修复后仅执行锐化与 renderer scheduling 两个文件，122项通过。`pnpm lint:fix` 与 `git diff --check` 通过，20份原有已修改文件的源码哈希核对完成，账本采用局部新增任务行。

[远端任务与错误注解](ci-runs.json)保存运行时间、提交、平台、失败步骤和错误首行；[验收摘要](validation.json)记录命令、耗时与源码指纹。完整日志下载接口返回 HTTP 403；本次失败依据 GitHub 公共 jobs 和 Check Run annotations 确认。验证范围为本地定向冒烟，后续远端构建待同步后取证。

本轮临时根：`/private/tmp/xbxrc-ci-20261203-r1`；清理结果见 [cleanup.json](cleanup.json)。

后续用户要求整理整个桌面CI测试集合，源码读取断言已迁为实际WebGL输出与具名uniform验证；最终实现和完整覆盖验收见 [测试整理](../2026-12-03-desktop-ci-test-audit/README.md)。
