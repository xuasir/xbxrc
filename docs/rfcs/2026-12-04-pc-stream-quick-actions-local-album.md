# PC 串流常驻快捷操作与本地相册 RFC

## Status

- Completion: 工程与最小自动验收已完成；实机验收待补
- Current State: validation-pending
- Owner: 主窗口直接执行（单窗口）
- Last Updated: 2026-12-04

## Background

用户要求 PC 串流页右上角常驻 Xbox 与截图按钮，支持触屏及手柄导航；截图保存到本地并通过现有相册查看；相册提供独立的下载保存与分享能力。

现有源码依据：

- `src/pages/Stream.vue` 左上菜单与左下诊断入口沿 chrome 自动隐藏；`useStreamExecution.actions.pressNexus()` 已通过当前 runtime host 输出 150ms Xbox / Nexus 按键。
- `actions.captureStreamRenderedFrame()` 已连接当前 Browser 渲染抓帧能力，既有画面对比导出含兼容播放的帧抓取回退。近期 Render Worker 单 PBO 异步截图保持复用。
- `src/pages/library/AlbumPanel.vue` 当前展示 Xbox 云端截图与录像，支持筛选、预览、翻页、资源刷新及另存为。
- `src-tauri/src/mods/data/services/media_save.rs` 当前重新查询签名地址、校验媒体并原子下载至系统保存窗口选定路径；应用本地媒体列表与文件分享入口需要补齐。
- 既有相册历史：`docs/rfcs/2026-11-05-pc-console-library-my-pages.md`；导航沿 `dev-docs/gamepad-navigation.md` 与公共 InputController 输入归属。

## Goal

1. 串流页右上角始终显示两个圆形图标按钮：Xbox 与截图；连接和首帧状态决定可用性。
2. Xbox 按钮输出现有 150ms Nexus 短按与 1000ms 长按，触屏、鼠标、手柄 A 共用动作入口。
3. 截图抓取游玩媒体画面，以 PNG 自动保存到本地并加入现有相册，反馈保存结果；来源游戏身份按现有可用数据记录。
4. 相册增加本地来源，与 Xbox 云端媒体共享预览、筛选和翻页。下载保存、文件分享分别呈现独立按钮和结果。

## Scope

执行范围：PC `main` 的 Vue + TypeScript 串流/相册，以及现有 Tauri + Rust 文件与系统能力。复用现有 renderer、Nexus、RPC 与几何导航。此次 iOS 文件沿当前工作区状态保留。

保存语义：建议使用系统图片目录下的 `XBXRC` 子目录保存原图与录像，元数据保存在应用数据目录；现有应用相册增加“本地”来源。相册中的“下载保存”将 Xbox 云端媒体下载并登记为本地媒体；本地媒体支持系统“另存为”导出副本。“分享”传递真实媒体文件到系统分享面板。

## Plan

### M1：本地媒体与文件操作

- 在现有 data 模块建立本地媒体存储服务，保持 Rust 负责路径、文件、索引及下载。
- 扩展当前 RPC 的本地列表、截图入库、下载入库、导出副本与分享方法；保留现有云端查询语义与分页合同。
- 图片目录按 Tauri 路径解析；文件名使用唯一标识，索引记录时间与稳定 ID、媒体类型、时间、可用游戏身份及来源。云端下载按来源身份去重。
- 相册本地资源通过受控 Tauri 文件读取/asset 协议提供；文件路径由 Rust 根据媒体 ID 解析，媒体响应复用现有类型/签名校验。
- 下载和截图先写临时文件，成功后提交文件及索引；失败或取消清理本次临时文件。元数据更新处理并发与恢复，避免文件/索引半成品进入列表。

### M2：串流右上角常驻操作

- 复用 `SpatialNavIconButton` / `Focusable` 和既有 Xbox 图标，添加截图图标及稳定导航 ID。
- 常驻按钮显隐独立于左上/左下 chrome 的自动隐藏；新按钮复用主题表面、焦点态、44px 以上触控区域与安全边距。
- 手柄沿当前串流菜单快捷键进入 UI 捕获模式；方向导航在关闭弹层后能访问常驻按钮，A 执行，B 回到游玩。临时捕获结束时释放输入、归还 focus sink。
- 常驻显示与 UI 捕获时机分别管理，按钮显示期间游玩输入继续按公共 InputController 路由。
- 截图调用当前 renderer 的抓帧接口，兼容播放沿既有媒体帧回退；PNG 只含游玩媒体内容。单次在途保护与页面/会话代次检查处理连点、断连和离页。

### M3：相册保存与分享

- 在现有 `AlbumPanel` 加入本地来源入口，复用预览、游戏过滤、时间排序、图像加载、视频播放与翻页。
- 云端媒体“下载保存”入本地相册，原图/原视频来自重新解析的服务地址；保存成功刷新本地列表。
- 本地媒体“另存为”调用系统保存窗口；“分享”调用系统文件分享面板。云端分享先下载为可用文件，再交给系统分享面板。
- macOS / Windows 系统分享适配置于现有 Tauri Rust 模块；平台能力差异通过明确结果反馈。分享结果表达面板交接或用户取消，实际接收应用交付由系统负责。
- 下载、导出、分享拥有各自动作和文案；预览切换、账号切换、取消或离页时按代次接受结果。只读本地相册沿本机文件事实提供。
- 中英文文案同步；必要时提供本地保存目录入口与媒体来源标记，便于找到文件。

## Validation

最小验收执行一轮，失败修复后仅复验受影响项：

- [x] 定向测试：本地索引/文件提交与失败清理、云端下载入库去重及保存/分享方法分离。
- [x] 定向测试：常驻按钮可聚焦、Nexus 短按、截图单飞、UI 捕获释放及会话离页结果保护。
- [x] `cargo fmt`、`pnpm lint:fix`、前端 typecheck、受影响 Rust 包最小编译/定向测试及前端打包。
- [x] 导航覆盖门禁与真实组件冒烟：右上两按钮、相册本地来源及独立保存/分享入口。
- [x] 最终测试摘要和必要截图归档 `dev-docs/validation/2026-12-04-pc-stream-quick-actions-local-album/`，按本轮创建清单清理临时产物。

真实串流、实体手柄、触屏及 macOS / Windows 系统分享面板由用户实机验收；macOS 最低 26.0 沿既定边界。

## Risks

- 常驻按钮与游玩输入归属容易耦合，实施必须覆盖捕获与归还，避免导航按键同时传到远端游戏。
- 录像下载体积较大，沿现有 2GB 上限与超时/格式校验；取消和失败文件清理需要覆盖异步边界。
- 系统分享依赖平台窗口与 UI 线程，macOS / Windows 适配需要按系统能力验证；本地机器可完成当前平台冒烟，另一个平台以编译合同和实机验收补证。
- Home 串流的游戏身份以当前实际数据为准，可先记录主机/游玩名称；Cloud 可记录已知标题身份。

## Progress

- [x] 现有串流、输入、相册及下载源码核对，方案就绪。
- [x] 用户确认实施；补充 Xbox 按钮支持短按与长按。
- [x] M1：本地媒体与文件操作。
- [x] M2：串流右上角常驻操作。
- [x] M3：相册保存与分享。
- [x] 最小验收、证据归档与临时清理，完成后写 Report。

## Execution Notes

- 2026-12-04 | planned：任务跨串流 UI、相册及 Rust 文件/系统接口，按 `task-run` 复杂任务路径落 RFC，待确认后进入实现。当前工作区的 iOS 主机页与任务账本已有修改，任务登记采用局部追加。

- 2026-12-04 | in-progress：用户确认“实施”，随后补充 Xbox 支持短按/长按。触屏/鼠标/手柄 A 按住 600ms 触发已有 1000ms Nexus 长按；短按松开后输出 150ms，自动归还游玩输入。

- 2026-12-04 | validation-pending：M1–M3 工程完成。Rust 每媒体元数据原子提交、稳定下载去重、受控 asset 本地预览、异步 PNG 保存与独立下载/导出/分享已接入；macOS NSSharingServicePicker、Windows DataTransferManager + AgileReference 沿现有 Tauri 层实现。原有云端查询分页与抓帧/Nexus 复用。
- 最终交互：右上 Xbox/截图常驻，选中外圈为圆形；菜单“快捷操作”进入几何导航，Xbox 输出或截图启动后立即归还游玩。B/Esc 取消导航。Xbox 600ms 手势阈值映射既有 150ms/1000ms 输出；Cloud/Home 均开放短按/长按。
- 验收：前端 7 文件 21 项、导航修正后受影响父 Scope 6 项、Rust data 77 项、lint/typecheck/fmt、470 模块打包与 236 处导航覆盖通过。Windows 分享源码完成 x86_64-pc-windows-msvc 原生 API 类型检查，Tauri hwnd 使用桩；完整 Windows 包与系统交互待实机。
- 收尾：临时 Windows 检查目录已精确清理，释放 76.87 MiB；源码、回归测试及最小摘要保留。[Report](../reports/2026-12-04-pc-stream-quick-actions-local-album.md) · [证据](../../dev-docs/validation/2026-12-04-pc-stream-quick-actions-local-album/README.md)。
- 2026-12-04 | 交互跟进：按用户复现修正圆形外圈，捕获阶段消费 Xbox 补发 click，移除父 focusin 捕获与“返回游玩”。真实页面与输入控制器的定向 13 项通过；lint/typecheck、235 处导航覆盖及 470 模块构建通过。实体手柄、触屏及真实串流沿实机验收动作补证。
