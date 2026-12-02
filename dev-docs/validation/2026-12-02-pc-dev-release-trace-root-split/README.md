# PC 开发与发行日志目录分流

2026-12-02。目录分流按 `debug_assertions` 编译条件装配，trace profile继续控制采样和文件预算。

| 构建 | trace目录 |
| --- | --- |
| debug / 默认 `pnpm tauri dev` | 当前编译checkout根目录下的 `runtime-logs/` |
| debug + `XBX_TRACE_MODE=production` | 同一项目 `runtime-logs/`，使用production采样预算 |
| release / `pnpm tauri dev --release` | Tauri `app_log_dir()/runtime-logs` |
| release路径解析失败 | 系统临时目录 `xbxrc/runtime-logs` |

开发构建通过 `CARGO_MANIFEST_DIR` 的父目录定位当前checkout，运行时工作目录变化与独立worktree各自得到对应项目目录。源码目录宏位于 `#[cfg(debug_assertions)]` 分支，发行目录由运行期路径提供。

初始化和 `trace_root_dir()` 默认值共用 `trace_path_policy`；现有开发工具“打开日志目录”、导出、保留策略和writer继续使用同一根目录。项目 `runtime-logs/` 已在 `.gitignore` 中。

## 最小验证

- `cargo fmt --all` 通过。
- 应用debug测试目标编译/链接通过；2项目录合同和1项真实Recorder后台写入/flush/JSON解析冒烟通过。
- 同一目录策略源码以 `rustc --test -C opt-level=2 -C debug-assertions=no` 编译，清除 `CARGO_MANIFEST_DIR` 环境变量；release运行期应用目录和临时回退2项通过。
- 本轮diff与文档检查通过；具体命令、测试日志、源码哈希与清理结果见 [manifest.json](manifest.json)、[checks.json](checks.json)。

验收覆盖目录策略的两种编译分支、debug应用目标装配及既有writer。实际应用启动与串流由用户重启开发版后手动验收；新trace将保存到当前项目 `runtime-logs/`。release完整发行构建按独立发版流程执行。

临时测试二进制和分析文件按本轮目录清理；最终测试摘要与源码指纹保留，共享Cargo缓存继续保留。
