# native 单引擎开发与工作区迁移报告

已将原生开发迁回主目录的 `native` 分支，删除旧工作区与 PC Browser 运行实现，统一默认原生构建及既有 Native WIP 发行链路。

- [执行 RFC](../rfcs/2026-12-12-native-only-development.md)
- [验收证据](../../dev-docs/validation/2026-12-12-native-only-development/README.md)

## 交付

原工作区的源码、文档及验证成果均已包含于 `e67c5553`，tracked/untracked 工作树干净；本地 `codex/macos-hybrid-present` 重命名为 `native` 并解除旧 upstream，旧 worktree 删除后主目录切换。`main` 保持原提交 `b374d765`。32 份原生运行日志逐文件 SHA-256 核对后保留在主目录，索引冲突原件保存于 `runtime-logs/migrated-native-worktree`。

PC 固定使用 Native RTC、原生视频与 Native GamepadBackend。删除 Browser player、WebRTC/data channel、WebGL/worker、Browser 后端及专属恢复、脚本和测试；公共串流类型迁至 `src/streaming/media.ts` 与 `native-video.ts`。引擎切换设置移除，旧配置随规范化清理；手柄权威映射以 `authoritativeFromBackend` 合同声明，原生后端保持显式权威。原生 host 保留完整 TURN 投影，Rust 负责实际 ICE/TURN；详情面板使用原生诊断数据。

Cargo 默认 `pure-native` 聚合 native-video、native-gamepad 与 native-rtc-libwebrtc，构建目录统一 `target/native`。使用 `pnpm dev:native` / `pnpm build:native` 准备 SDK 并开发或构建。应用沿用 `xbxrc Native WIP`、`com.xuasir.xbxrc.native-wip` 与 `xbxrc-native-wip` 资产前缀；主配置直接承载身份，旧 hybrid 覆盖配置及环境脚本删除。

发行入口为 `release/native-wip`，来源限定 `origin/native`，预览版本保持 `X.Y.Z-native-wip.<run>`；更新固定至现有 native-wip rolling release。Browser beta/stable 工作流在此分支清除，默认开发 push、PR 与手动触发入口保持暂停。iOS、共享领域合同、历史 trace 格式及取证资料继续保留。

## 验证

- `pnpm lint:fix`、`pnpm typecheck`、Vite 生产构建通过。
- 前端完整集合执行一轮（82 文件，550 通过/12 失败）；修正 mock 权威声明和三来源 trace 配额后，仅复验受影响范围，最终 5 文件/71 项通过。初轮诊断与最终结果均归档。
- `cargo fmt --all`、默认 `cargo check -p xbxrc --bin xbxrc --locked --offline`、默认原生特性的实际链接测试 1/1 通过。
- 生命周期 4/4、发行门禁及模拟管线 5/5、libwebrtc SDK 校验、两份 workflow YAML、源码裁剪和唯一 worktree 边界通过。

迁移缓存中保存的旧 Tauri 权限文件路径导致首次编译失败，定向清理相关 Tauri 包后重建通过。移除设置键时出现的 Rust 固定数组长度错误已修正。原生编译保留基线数据查询模块的 3 条未使用代码告警。

## 清理与验收边界

清理前已确认构建、测试和相关应用进程结束。旧 `target/browser` 约 15.10 GiB 产物已移除，磁盘可用空间增加约 13.43 GiB；本轮 `/private/tmp/xbxrc-native-only` 脚本和日志在证据归档后清理。原生日志、`target/native`、`target/webrtc-prebuilt` 与既有 iOS 缓存保留。

本轮交付本地提交与工程冒烟。macOS/Windows 实际登录、串流、手柄与安装更新继续由用户手动验收；真实发行沿既有 `release-desktop` 流程执行。后续开发使用主目录 `native` 与 `pnpm dev:native`。
