# beta #48 CI 校验修复

2026-12-03，北京时间 17:38:51 发起的 [beta #48](https://github.com/xuasir/xbxrc/actions/runs/47078088271) 使用 `release/test` 的 `fdf1666e`。macOS ARM64 与 Windows x64 均在前端校验的 Vitest 阶段出现两项相同错误，后续 Rust、构建和发布跳过。[远端错误](ci-run.json)保存公共 GitHub jobs 与 Check Run 注解。

## 原因与改动

- `InputDelivery.test.ts` 继续模拟旧的 `rpc.runtimeTrace.recordEvent`，输入生产代码已经通过 `recordStreamTrace` 进入批量运输。测试改为模拟当前日志入口，继续验证 250 次模拟摇杆采样产生 10 条节流日志及其采样身份、源时间与排队耗时。
- 音频优化为 `playbackObservationManifest.cadence` 增加 `decodedSupplyMs`；dev 回放的值为 1000。黄金基线更新两条 manifest 指纹，测试注释记录字段演进。逐条 JSON 指纹比较继续覆盖完整的 467 条记录。
- 独立重建两个 manifest 的 JSON，添加单个 `payload.cadence.decodedSupplyMs=1000` 字段即可精确复现各自新指纹；其余 465 条基线保持原值。生产源码、工作流与 main 开发构建触发配置保持现状。

## 验收

| 校验 | 结果 |
| --- | --- |
| CI 条件复现 | 两文件 6 项通过、2 项失败，与双平台远端注解一致 |
| `pnpm lint:fix` / `pnpm typecheck` | 通过 |
| `CI=true npm_package_version=0.1.0-beta.48 pnpm test` | 一轮全量，139 文件、1189 项通过 |
| manifest 字段增量与完整基线 | 两条单字段增量精确匹配；465 条原指纹保持 |
| 差异与证据检查 | 见 [验收摘要](validation.json) |

本地命令包装器在附加 `--reporter=dot` 时提前拒绝参数，随后采用 CI 原命令 `pnpm test`，测试执行一次。Windows 与 macOS 的远端整体发行验收接续修复同步后的 `release/test` CI。

本轮临时根 `/private/tmp/xbxrc-ci-beta48-20261203-r1`。保留错误注解、最小验收摘要和源码指纹；临时日志及原始 API 响应的清理结果见 [cleanup.json](cleanup.json)。
