# PC 串流常驻快捷操作与本地相册交付

- 日期：2026-12-04
- 开发线：main
- 状态：工程与最小自动验收完成，真实串流和系统 UI 实机待验。
- [RFC](../rfcs/2026-12-04-pc-stream-quick-actions-local-album.md) · [验收证据](../../dev-docs/validation/2026-12-04-pc-stream-quick-actions-local-album/README.md)

## 用户可见变化

- 串流右上常驻 Xbox 与截图两个圆形按钮，复用主题、触控尺寸和几何焦点。连接状态控制 Xbox 可用性，首帧状态控制截图可用性。
- Xbox 触屏/鼠标/手柄 A 短按在释放时输出 150ms Nexus；按住 600ms 触发既有 1000ms Nexus 长按。Home/Cloud 均支持短按与长按。
- 手柄打开现有串流菜单后选择“快捷操作”，方向导航至右上按钮；B/Esc 取消导航，Xbox 输出或截图启动后立即归还游玩输入。右上快捷区只保留 Xbox 与截图按钮。
- 截图复用 renderer 抓帧和兼容播放回退，异步编码 PNG，只保存游玩媒体画面。截图自动落入系统“图片/XBXRC”，单次在途、断连/离页代次与结果提示已接入。
- 相册增加全部/本地/Xbox 云端来源，复用预览、游戏过滤、时间排序和翻页；云游戏启动入口携带可用 Xbox title ID，使截图可进入游戏相册。
- 云端媒体“下载保存”下载原图/原视频并进入本地相册；本地媒体“另存为”导出副本；两种来源独立提供“分享”。“打开保存目录”帮助用户找到文件。

## 原生存储与分享

本地文件使用唯一 ID 命名，图片目录存媒体，应用数据目录存每媒体元数据。元数据提交失败或异步任务取消时清理待提交文件；下载按账号、类型与云端媒体 ID 去重，延用 2GB 上限及响应类型/签名校验。截图与下载的写入职责分离，后台下载期间截图可独立入库。

本地预览使用现有 Tauri asset 协议，仅授权 Rust 根据媒体 ID 校验过的具体文件。原有云端查询和签名资源刷新继续沿 data 服务。

macOS 使用 NSSharingServicePicker；Windows 使用 DataTransferManager 的窗口互操作，后台解析 StorageFile 并用 AgileReference 处理 COM 线程交接。分享结果表示系统面板已经打开，目标应用的实际交付由系统完成。Linux 通过明确的平台能力提示引导另存为。

## 验收与边界

- 前端 7 文件 21 项通过，导航调整后父 Scope 6 项定向复验通过。
- Rust 数据模块 77 项通过，含本地原子入库与失败回滚、下载格式、失败与取消清理。
- pnpm lint:fix、typecheck、cargo fmt、470 模块打包、236 处导航覆盖通过。
- macOS 应用代码随单测完整编译；Windows 原生分享源码在 x86_64-pc-windows-msvc 目标类型检查通过，窗口 hwnd 由检查桩提供。
- 实体手柄、触屏、真实串流截图、完整 Windows 应用及两平台系统分享面板仍需实机验收，操作顺序见证据 README。

## 清理

本轮临时 Windows 检查目录 /private/tmp/xbxrc-pc-quick-actions-20261204.QR9dqR 已删除，释放 76.87 MiB，临时路径余量 0。保留生产源码、回归测试、必要证据、前端 dist 与开发编译缓存；当前工作区的 iOS 主机页修改保持原状态。

## 2026-12-04 交互跟进

用户复现截图显示 Xbox 选中外圈呈圆角矩形，触发后仍停留于快捷区。统一 chrome 的焦点半径为圆形；Xbox 在捕获阶段消费 pointerup 后补发的 click，避免 Focusable 再次聚焦。移除快捷区父容器的 focusin 捕获与“返回游玩”，所有成功启动的动作统一释放快捷区输入并移动至既有 focus sink。

真实 Stream.vue、Focusable、Scope 与 InputController 的回归验证覆盖触屏/导航短按和长按、补发 click 消费、持键隔离与下一次按键恢复，以及异步截图保存期间的串流归属。定向 3 文件共 13 项通过，lint、typecheck、235 处导航覆盖及 470 模块构建通过。首轮 3 项失败来自测试夹具的配置键和画布尺寸，修正后仅复验受影响页面的 7 项。证据见 [跟进记录](../../dev-docs/validation/2026-12-04-pc-stream-quick-actions-local-album/focus-handoff-followup.md)。

跟进临时目录 /private/tmp/xbxrc-quick-actions-focus-20261204.A7mUIW 已删除，清理 11000 字节；用户原截图与证据副本、最终源码、测试和构建输出保留。
