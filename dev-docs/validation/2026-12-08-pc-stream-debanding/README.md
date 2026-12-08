# PC Browser 去色带冒烟

2026-12-08 在 `release/test` 工作区验证。

- 前端 10 文件 276 项通过，覆盖旧偏好、两处画质配置、手柄焦点、会话保存及恢复默认、WebGL2 与兼容策略、主线程和 Worker 渲染生命周期。
- Rust 4 项通过，覆盖旧配置默认关闭、组合配置、串流参数和安全导出。完成 `pnpm lint:fix`、`pnpm typecheck`、`cargo fmt` 和 Vite 生产构建。
- 无界面 Chromium 的 ANGLE SwiftShader 编译并运行实际 WebGL2 着色器。64×24 的 RGBA8 输入含八阶暗部条带和硬边缘，覆盖普通绘制、缩放加锐化和超分组合。三组均逐像素恢复关闭态，开启后相同内容在相邻帧的输出一致，硬边缘最大变化为 1 个 8-bit 色阶。普通绘制的暗部边界绝对色差总和由 168 降到 97。[读回数据](pixels.json)

首轮前端测试的固定 uniform 查询次数需要包含新增开关，调整为验证新增 uniform 与更新时复用缓存后通过。默认沙箱内 Chrome 启动时收到 SIGABRT，随后用隔离的本地 profile 完成像素检查。画质及 GPU 开销以 Windows 实机同场景验证为准。

已确认构建和验证结束并清理 `/private/tmp/xbxrc-pc-debanding.COCTjW`，移除测试浏览器 profile、构建和一次性脚本共约 20.12 MiB。核验目录已移除，可用空间 25.48 GiB，保留测试摘要和像素读回数据。
