# 原生画面增强设置梳理：最小验收

日期：2026-12-12。类型：单窗口方向梳理。基线：native 工作区 `codex/macos-hybrid-present`，HEAD `bd09e4dc` 与读取时已有开发修改。

## 交付

- [设置方案](../../../docs/isu/2026-12-12-native-streaming-effects-settings.md)：问题、约束、三种方向、推荐分组、FG 高级参数、运行状态与后续任务。
- 交互示意保留在本聊天的持久化展示目录：`/Users/guo.xu/.codex/visualizations/2026/12/12/01a26a7e-d63b-79b2-88a7-29063a84852c/native-streaming-effects.html`。

## 本轮验证

一次最小验收：文档本地链接与源码锚点核对；交互示意 9 项静态结构 / 模拟 DOM 冒烟通过，覆盖初始折叠、SR 更新、FG 开关与展开、标称等待、60 Hz 等待、应用取消、原画恢复与记忆、默认保存以及原生入口边界。`git diff --check` 通过。

验证范围为方向文档和交互示意。浏览器实际布局、手柄焦点、真实原生效果与物理上屏由后续工程和实机任务验收。

## 源码锚点

- `src/components/settings/SettingDisplayOptionsSheet.vue`：SR、FG、前瞻与工作分辨率的共享弹层；兼容入口及全部效果禁用状态。
- `src/shared/config/render-controls.ts`：独立控制值、摘要、完整配置 patch、均衡 / 自动参数默认。
- `src/streaming/runtime/native-runtime.ts`：原生效果转换、配置生成的摘要、实际 FG / SR 诊断来源。
- `src-tauri/src/mods/native_video/types.rs`：原生 SR 后端偏好、FG 1 / 2 / 3 目标时隙。
- `src-tauri/src/mods/native_video/core/frame_generation.rs`：30→60 / 60→120 与固定等待公式。
- `src-tauri/src/mods/native_video/core/render_plan.rs`：SR 真实放大条件与预算。

## 收尾

业务源码由现有开发状态保留。本轮创建 1 份 ISU、此证据摘要及聊天展示内容，全部为持久化交付；临时目录、脚本文件、截图、日志、构建与测试产物均为 0，清理量 0。本轮命令均已结束。
