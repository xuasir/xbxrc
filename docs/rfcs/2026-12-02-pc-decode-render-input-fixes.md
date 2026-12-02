# PC 输入新鲜度、供给诊断与媒体长尾修复

- 日期：2026-12-02。
- 状态：Validation Pending；代码与定向冒烟完成，设备效果交由一轮手动短测验收。
- 前置：[分析](../isu/2026-12-02-pc-decode-render-input-optimization.md)。
- 范围：当前 main Browser 桌面版，沿现有 Rust 监督、InputCore、WebGL 核心及 MediaService 执行。

## 问题与目标

输入 Worker 心跳刷新旧状态时间，Main 停顿时持续发送旧按键；源节拍依赖 rVFC mediaTime，缺证时稳定 30fps 被目标 60fps 持续记为异常；音频高缓冲回落缺少监督；截图同步读回占用渲染线程；解码后交付使用固定 50ms 年龄预算。

目标为有界失活归零、可靠时间源互补、按阶段判断交付质量、音频缓冲动作与效果闭环、有界异步截图及可靠 cadence 下的旧帧释放。

## 实施合同

### M1 输入

- Worker 心跳保留最后一次 Main 发布的观察时间；真实新源消息续期。
- Core 分别判断源年龄与入队年龄；前台源预算250ms，keep-active后台预算2000ms，队列等待继续250ms。
- 源过期沿现有neutral/reset归零；新帧恢复，owner/设备/映射屏障与数字/扳机/归零保序继续复用。
- 键盘与虚拟输入采用Main逻辑源观察时间；物理sample时间单独保留。

### M2 帧率

- 有效mediaTime优先，90kHz RTP时间戳差分作为同一呈现观察内的互补来源；按32位回绕、有效时间差与呈现计数校验。
- RTP与呈现计数形成配对基线，补帧轮询保留原生基线，原生字段缺失重建基线；源时间连续证据中断1500ms后回到未知。
- 源缺证时保留sourceUnknown与配置目标；本地提交质量与实际入站/解码供给比较。
- 源目标差值作为供给事实，冻结、网络压力及本地交付失败各形成自己的异常条件。

### M3 音频

- 在既有Rust监督中增加音频实际/目标/最小缓冲观察和恢复阶段。
- 持续高缓冲且网络/媒体健康时，能力合格的audio receiver通过标准jitterBufferTarget请求低延迟目标；保留原值、读回结果、同代次一次动作和效果窗口。
- concealment增加、效果不足、可见性/采样资格失效时恢复原提示；音频同步与样本伸缩仍由WebRTC执行。
- 提示能力缺失时继续发布真实缓冲与阶段，避免无依据重建播放图。
- 动作完成绑定音频身份与代次，Browser完成事实只发送一次；音轨/统计身份切换与动作完成超时先恢复原值。恢复失败发布restoreFailed，关闭时由Transport保留的原接收器重试恢复。

### M4 截图

- 在同一WebGL核心内支持异步截图结果；Render Worker提交单PBO/fence读回，timeout=0有界轮询，随后取回像素。
- 默认framebuffer读回提交与绘制处于同turn；结果绑定请求、frameSequence、renderEpoch和scope。
- 批次取消、暂停、重绑、context故障和退出均释放读回资源；能力不足使用现有同步读回。
- 像素翻转采用一份数组内交换；截图成本与在途资源进入原renderer诊断。

### M5 帧年龄

- Reader时间与时钟不确定度继续决定交付年龄；可靠连续VideoFrame时间戳形成cadence后，预算采用两帧并钳制在20–50ms。
- 时间缺证、冷启动、切代次和异常时间差使用50ms原预算；新鲜候选继续即时提交。

## 影响文件与边界

输入位于src/player/app/input和infra/input；呈现、截图、交付位于src/player/app/media及infra/render；Browser装配位于src/streaming/runtime；公共监督位于crates/xbox-streaming/src/session/recovery；共享RPC与production trace使用现有合同。

本轮保存其他任务修改，仅对本任务相关模块实施。实际屏幕响应、目标WebView支持和听感采用用户一轮实机短测确认；解码运行时与设备默认档位沿现有选择。

## 验证与交付

- 一轮定向测试覆盖源失活/续期/后台、RTP回绕与未知源、音频动作/回退/身份、异步截图/取消/超时/资源、帧年龄/时钟。
- 前端pnpm lint:fix、typecheck及三个Worker的Vite构建；Rust cargo fmt及定向监督测试。
- 必要摘要、失败诊断与源码指纹归档；临时目录按本轮清单清理。
- 完成后Report记录代码结果与实机资格，账本进入Validation Pending。

## 执行结果

- M1–M5代码交付完成；输入、播放、截图、年龄预算及Browser装配定向验证共13文件150项通过。
- Rust恢复监督33项通过；生产trace预算2项通过；cargo fmt、pnpm lint:fix、typecheck和三个Worker的Vite装配完成。
- 代码及失败修复摘要归档到[证据](../../dev-docs/validation/2026-12-02-pc-decode-render-input-fixes/README.md)。[Report](../reports/2026-12-02-pc-decode-render-input-fixes.md)记录交付边界和实机验收步骤。
