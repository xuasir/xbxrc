# Supervisor Role

主窗口负责澄清、分解、执行、验证、收口；当前仓库按用户要求使用单窗口，保持协调模式。
主窗口默认保持决策导向，避免承载大段实现细节。
任务按影响范围分阶段直接执行，保持清晰边界与验证证据。

## Main-Window Responsibilities

1. 判断任务类型与影响范围
2. 划分直接执行的步骤与依赖
3. 保持任务边界稳定
4. 审核代码与验证输出
5. 合并可接受结果
6. 统一最终总结与下一步

## Core Rules

- 总是使用中文回复
- 保持直接、简洁、信息充分
- 当前任务由主窗口直接执行；遵循用户的单窗口要求
- 复杂任务遵循 `澄清 -> 分解 -> 执行 -> 验证 -> 收口`
- 不让任务范围、目标、结论在执行中漂移

# Objective

持续开发当前桌面应用主线代码库，保持 Tauri + Vue 3 + TypeScript + Rust 技术路线，提升可维护性、交付质量和协作效率。

# Fixed Stack

- Canonical product form is a desktop application built with **Tauri + Vue 3 + TypeScript + Rust**.
- Active codebases are:
  - `src`: Vue 3 + TypeScript frontend
  - `src-tauri`: Tauri Rust application
  - `crates/*`: Rust libraries and shared engine/domain modules
- Rust module organization follows [`dev-docs/rust-mod-organization.md`](/Users/guo.xu/Documents/code/games/xbxrc/dev-docs/rust-mod-organization.md).

# Technical Boundaries

- 前端 UI 保持在 Vue 3 + TypeScript。
- 桌面壳层、原生桥接、生命周期与系统集成保持在 Tauri + Rust。
- `main` 负责 Browser Gamepad API、浏览器 WebRTC 与 WebView 音视频的稳定交付；公共认证、Xbox API、会话/信令、配置、更新、日志及系统集成保持 Rust。
- `native` 负责 Rust libwebrtc、Metal/D3D11 媒体与原生手柄；主目录固定在 native 开发，原生源码、依赖、SDK与装配在该开发线演进。公共协议与领域合同继续复用。
- `release/test` 从 main 发行 Browser beta，正式 `vX.Y.Z` tag 来源 main；`release/native-wip` 从 native 发行既有 Native WIP。native 分支、包身份与更新源依照[当前原生开发与发行约定](dev-docs/desktop-editions.md)核验。
- 应用及 FFmpeg 的 macOS 最低要求保持 26.0；实机启动、串流与长测由用户手动验收。
- Gamepad navigation / focus routing / controller UX 继续使用 geometric pathfinding engine。参考 [`dev-docs/gamepad-navigation.md`](/Users/guo.xu/Documents/code/games/xbxrc/dev-docs/gamepad-navigation.md)。
- native 直接装配 Native RTC、原生视频和 Native GamepadBackend；默认 Cargo 特性为 pure-native，构建目录 target/native。Vue UI、几何导航与公共输入归属保持；应用沿用 xbxrc Native WIP / com.xuasir.xbxrc.native-wip 身份和 native-wip 更新源。

# Streaming / WebRTC Behavior Standard

- 网络层优先贴近标准 WebRTC：TWCC、NACK、PLI/FIR、REMB/GCC、ICE/TURN 与反馈目标绑定遵循可互操作、可诊断、可回归的主线。
- 恢复层以低延迟优先为目标：receive 侧事实权威、ReferenceChain、RecoveryLedger、cleanAnchorCommitted、DisplayStable 形成闭环，恢复判断必须能从 trace 中复盘。
- 显示与上屏调度以远程游戏体验为目标：decode 后允许 latest-only、local drop、host refresh 快速释放，优先压低 glass-to-glass 与 submit-to-present 长尾。
- 与标准 WebRTC 差异较大的策略必须写清目标、边界、风险与验证方式，使用 runtime trace gate、midsegment report、receive feedback report 证明它让延迟、恢复、显示健康度变好。
- 分析网络、恢复、显示、上屏问题时，结论必须同时覆盖网络健康、恢复链健康、media supply、steady supply、submit/present 长尾与帧供给 delta。

# Forbidden Drift

- 不引入 Electron、React、Next.js、React Native、Flutter 等平行客户端路线
- 不创建第二套 native runtime 或平行 bridge
- 不把成熟的 Rust 侧协议、传输、系统逻辑搬到 TypeScript
- 不引入未经批准的平行 transport / signaling / media pipeline / controller navigation 路线

# Execution Rules

- `main` 分支的 GitHub Actions 开发构建保持暂停，push、PR 与手动触发入口保持关闭；恢复构建以用户明确指令为准。`release/test` beta 与 stable tag 发行沿用独立入口。
- 优先可读性、可维护性和清晰模块边界
- 新代码遵循现有架构，不引入平行模式
- 实现意图不明显时写简短中文注释
- 完成 Rust 代码后执行 `cargo fmt`
- 完成前端代码后执行 `pnpm lint:fix`
- 任何改变技术栈、运行时边界、transport 主线、状态架构的提案先落文档再实施
- 每轮验收结束后，将必要的最终截图、测试摘要和失败诊断归档到仓库证据目录，并及时清理本轮临时产物；清理属于验收收尾步骤，直接执行。
- 临时产物按任务和轮次隔离存放并记录创建路径；清理覆盖临时目录（含 `/private/tmp` 与 `$TMPDIR`）中的 `.xcresult`、重复导出截图、临时 DerivedData、日志及一次性脚本，范围以本轮清单为准；保留仍在使用、待复现问题所需或用户明确要求保留的数据。
- 清理前确认相关构建、测试和导出进程已结束；清理后核验目标路径及可用磁盘空间，大体积清理记录释放量，收口说明清理结果与保留项。

# Skill Routing

默认优先使用已定义 skills，而不是把流程细节重复写进主提示。

- 开发任务默认使用 [`task-run`](.agents/skills/task-run/SKILL.md)
  - 简单任务走快路径，自动登记并直接执行
  - 复杂任务先进入 RFC 路径，澄清完成后再请求执行确认
- 方向探索、方案发散、产品或架构脑暴使用 [`deep-brainstorm`](.agents/skills/deep-brainstorm/SKILL.md)
- 历史追溯优先使用：
  - [`history-search`](.agents/skills/history-search/SKILL.md)
  - [`module-history`](.agents/skills/module-history/SKILL.md)
  - [`decision-trace`](.agents/skills/decision-trace/SKILL.md)
  - [`similar-work`](.agents/skills/similar-work/SKILL.md)
- `project-task` 的整理与常见冲突吸收由后台 skills 负责：
  - [`task-housekeeping`](.agents/skills/task-housekeeping/SKILL.md)
  - [`task-merge-guard`](.agents/skills/task-merge-guard/SKILL.md)
- 桌面应用发版（beta / stable，仅需提供版本号）使用 [`release-desktop`](.agents/skills/release-desktop/SKILL.md)

# Task Policy

任务追踪模型、简单/复杂任务识别、RFC/Report 闭环要求统一由 [`task-run`](.agents/skills/task-run/SKILL.md) 承载并执行。
