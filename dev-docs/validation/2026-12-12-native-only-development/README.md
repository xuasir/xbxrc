# native 单引擎迁移验收证据

- [结构化摘要](summary.json)：原基线、分支/worktree、身份、检查与保留路径。
- [清理记录](cleanup.json)：旧 Browser 缓存体积、磁盘可用空间变化。
- [前端最终定向测试](frontend-retest.txt)：5 文件/71 项通过。
- [前端初轮诊断](frontend-tests.txt)：82 文件中 mock 权威/trace 配额的 12 项失败；修复说明见[报告](../../../docs/reports/2026-12-12-native-only-development.md)。
- [lint](lint.txt)、[类型检查](typecheck.txt)、[生产构建](frontend-build.txt)。
- [默认原生应用编译](cargo-check.txt)、[实际原生链接冒烟](rust-smoke.txt)。
- [发行模拟门禁](release-tests.txt)、[SDK 核验](sdk-check.txt)、[生命周期](lifecycle.txt)。
- [Tauri 缓存定向清理](cache-rebuild.txt)：移除迁移后含旧权限路径的缓存，随后重建通过。

源码边界确认 Browser player/runtime/gamepad、hybrid 覆盖配置和 Browser beta/stable 工作流已清理；Git 仅保留主目录 native worktree。两份 YAML 解析通过。原生日志保存于主目录 runtime-logs，冲突索引原件位于 migrated-native-worktree；本轮临时目录清理，原生开发缓存保留。

该证据覆盖工程、来源和构建合同；实机串流及实际安装更新由用户验收。
