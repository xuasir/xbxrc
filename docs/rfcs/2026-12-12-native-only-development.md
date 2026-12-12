# native 单引擎开发与工作区迁移 RFC

## Status

- Completion: 已完成
- Current State: completed
- Owner: 主窗口（单窗口执行）
- Last Updated: 2026-12-12
- Authorization: 用户明确要求提交 native 工作区、分支改名 native、删除工作区、主目录切换并清理 Browser 版本、脚本与发行链路。

## Background

原生开发位于 `codex/macos-hybrid-present`，最新已提交基线 `e67c5553`。现有代码同时装配 Browser 与 Native，发行配置仍指向 Browser，原生使用额外 hybrid 配置覆盖身份。

## Goal

主目录在 `native` 分支开发，PC 串流与手柄直接装配原生实现；脚本、更新与发行入口统一匹配原生源码。沿用现有 `xbxrc Native WIP` / `com.xuasir.xbxrc.native-wip` 包身份和 `native-wip` 更新通道。

## Scope

- Git：核对全部提交、重命名本地分支、迁移日志/缓存、移除旧 worktree、切换主目录。
- PC：删除 Browser RTC、媒体渲染、Browser Gamepad 后端及专属设置/测试/诊断，保留 Vue UI、几何导航、Rust 公共领域与原生运行时。
- 发行：复用既有 Native WIP 身份、release/native-wip 和 rolling tag，统一默认构建特性与预编译 SDK 准备。
- 保留 iOS、公共 Xbox 协议、认证浏览器窗口与历史取证文档。
- 本轮交付本地提交与静态/编译冒烟；发行推送及实机串流由后续明确指令执行。

## Plan

1. 保存基线并迁移工作区。
2. 固定 Native 运行时与手柄装配，删除 Browser 专属实现与入口。
3. 统一 Cargo、脚本、包配置、发行门禁与 workflow，更新当前开发约定。
4. 执行一次最小冒烟，归档证据与报告，清理临时产物并提交。

## Validation

- [x] 旧工作区与主目录 tracked/untracked 工作树均干净，基线已提交。
- [x] 分支 native、主目录 checkout、唯一工作区核对。
- [x] 前端 lint:fix、typecheck、生产构建与必要定向测试。
- [x] cargo fmt、默认原生应用编译冒烟。
- [x] Native 发行身份/来源/脚本门禁。
- [x] 临时清理、最终提交与证据归档。

## Risks

Browser 专属类型与公共 UI 曾共用 player 导出，清理需要保留公共合同并重新校验导入闭包。原生 SDK 链接依赖两端预编译包，Windows 实机链接与音视频验收另行记录。

## Progress

- [x] M1：`e67c5553` 全部已提交；本地分支重命名 native 并解除旧 upstream；主目录已切换。
- [x] M1：32 份运行日志逐文件 SHA-256 校验后保留于主目录 runtime-logs；构建缓存迁移 target/native，SDK 迁移 target/webrtc-prebuilt；旧工作区已移除。
- [x] M2：单引擎与 Browser 清理。
- [x] M3：原生发行与开发约定。
- [x] M4：最小验证、清理、报告、提交。

## Execution Notes

- M2：删除 Browser player、WebRTC、WebGL/worker、Browser Gamepad 及专属恢复/测试，公共 DTO 迁至 streaming；原生工厂固定装配，完整 TURN 投影交给 Rust。
- M3：默认 pure-native 聚合 native-video/native-gamepad/libwebrtc；主配置沿用 Native WIP 身份，release/native-wip、版本、SDK 与更新通道统一，当前指南同步。
- M4：lint/typecheck/生产构建、默认原生编译与链接测试、71 项最终定向前端测试、4 项生命周期、5 项发行门禁与 YAML/源码边界通过。
- 缓存迁移的旧 Tauri 权限路径已定向重建；初轮前端 mock/配额失败已按受影响范围修复。必要摘要与诊断已归档。
- 清理：旧 Browser 缓存删除，磁盘可用空间增加约 13.43 GiB；原生日志、target/native 和 SDK 保留。本轮临时目录清理完成后提交。
- [交付报告](../reports/2026-12-12-native-only-development.md) · [验收证据](../../dev-docs/validation/2026-12-12-native-only-development/README.md)。
