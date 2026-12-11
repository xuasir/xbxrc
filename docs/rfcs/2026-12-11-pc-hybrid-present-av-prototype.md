# macOS 混合串流原帧上屏与声画同步原型

2026-12-11 · Apple Silicon，macOS 26.0 起

**B 从串流建立时起独占视频。** 在标准 WebRTC Peer 生成 offer 之前，将视频接收器绑定到编码帧 Worker。第一张具备 SPS/PPS 的 H.264 IDR 直接进入 VideoToolbox。浏览器负责 WebRTC、Opus 播放、输入、Xbox DataChannel 和 Vue 界面。A 是独立启动的 Browser 基线。两个配置均使用本地 Native WIP 身份。[前期评估](../isu/2026-12-11-pc-browser-native-media-handoff.md) · [发行边界](2026-11-02-main-rust-release-isolation.md)

## 视频、音频和反馈

| 环节 | B 的约定 |
| --- | --- |
| 入口与恢复 | Worker 独占读取接收器的 readable。启动只接受带有效参数集的 IDR，随后依次提交原帧。坏帧、队列过载、SSRC 更换或用户重试均在当前 Peer 请求关键帧，丢弃失效参考链。持续无帧、硬解或呈现故障走现有错误界面。 |
| 跨界成本 | 每个完整压缩帧一次 Tauri 二进制请求，附 epoch、SSRC、原始 32 位 RTP 和入口时间。Worker 与页面以转移所有权交付 ArrayBuffer。串行 VT 请求归还额度，冷启动最多 8 个、稳态最多 3 个未确认请求。可见帧每帧一次呈现回执。 |
| 解码与呈现 | 强制 VideoToolbox 硬解，Core Image 持有 NV12 IOSurface 引用，Metal 在 GPU 上等比绘制。CAMetalLayer 提供三个 drawable，最多两帧在途，另保留一个最新候选。显示目标比提交时间晚时最多额外等待一个 60 Hz 周期。按提交顺序发回回执，GPU 成功且 drawable 的 presentedTime 为正时产生呈现事实。 |
| 窗口和功能范围 | WKWebView 在原生视图上层接收焦点、菜单和手柄交互，视频视图随窗口布局。本轮试验配置为全窗口 Contain、SDR、原画。超分、帧生成、原生截图及更多画面设置另行验证。 |
| 声画时钟 | 首个有效视频帧以本地入口定相。利用 Opus 48 kHz、视频 90 kHz 的相对 RTP 和浏览器音轨交付时刻推进目标。两条 RTP 独立处理 32 位回绕。音频锚过期使用当前入口，设备、流或相位变化触发重锚。用五次往返中的最低 RTT 映射 JS 和原生单调时钟。 |
| Xbox 反馈 | 实际呈现的原帧以原始 RTP 填入 serverDataKey。入口时间是完整压缩帧到达的代理。送解、解码完成及呈现分别取 VT / Metal 对应时刻。沿用原有 Input Worker、合批与发送年龄观测，跳过 drawable 和重复回执均不产生新反馈。 |

时钟可控制帧间节奏，设备实际发声延迟和两条媒体的初始相位需外部测量。单向压缩帧 IPC、原生解码及上屏的成本分别用 ingress → decodeStart、decodeStart → decoded、decoded → submitted、submitted → presented 计算。以 A/A 波动和覆帧率解释结果。[播放桥](../../src/player/infra/render/mac-hybrid/session.ts) · [原生显示](../../src-tauri/src/mods/native_video/macos.m)

## 同源对照

用同一份 2560×1440、60 FPS 的 H.264 / 48 kHz Opus 样片分别运行 A1、B、A2。样片包含 24 位帧号、固定识别条和每秒一次同 PTS 闪光与声脉冲。每段发送器从同一文件开头读取，协商期间可能错过片头，按实际收到的 IDR 记录启动。素材前 8 秒用于进入稳态，之后计量 30 秒共 1,800 张源帧。B 从文件开始就采用原生视频。记录文件 SHA-256，按各次发送端实测 RTP 基点和源帧号匹配。A 记录 rVFC 的预计时刻，B 记录 Metal 系统呈现时刻，两个软件观测点分别标注。[夹具](../../dev-docs/validation/2026-12-11-pc-hybrid-present-av-prototype/fixture/)

固定 60 Hz、SDR、音频输出、窗口尺寸和电源模式。将源参考屏和 Mac 屏帧号置于相机同一扫描位置，参考端静音，同时采集 Mac 的出光和扬声器声音。用已知光声脉冲校准采集设备固定延迟与漂移。逐源帧记可见、缺失、不可判读，另记网络 RTT/jitter/loss、NACK/PLI、关键帧恢复、有效接收、解码、稳态呈现供给及 submit→present 长尾。

| 验收项 | 开测前约定 |
| --- | --- |
| 样本归属 | 三段各能解释至少 99% 的期望帧，包含确认缺失。至少 25 组共同可读声画事件。 |
| 同帧准时性 | 以参考屏出现时刻加 A1 预热窗光学帧龄中位数为共同期限。在三段共同可见帧计算正向晚到量。B 的 P95 比两次 A 中较好值至少下降半个显示周期，降幅超过采集不确定度及 A1/A2 差。覆盖率下降和漏刷率增加均在 0.5 个百分点以内，光学帧龄中位数保持在较好 A 加测量误差以内。 |
| 声画同步 | 每次计算屏幕闪光减去扬声器脉冲起始时刻并扣除设备校准偏差。B 的绝对偏差 P95 加不确定度 ≤ 2 个源帧周期，对同一事件与两次 A 中点的差值绝对值 P95 加不确定度 ≤ 1 个源帧周期。 |
| Xbox 实机 | xHome 串流约 1 分钟，确认第一张原生画面、声音、按键操作、菜单再回到游戏与退出。查呈现、反馈积压、过期、发送年龄和恢复，真实游戏的主观观察单独记录。 |

获得同帧和声画实测后决定是否进入单项 GPU 效果实验。高波动、配对不足或缺外部采集时，保留软件时序和缺口。[实施与复测入口](../reports/2026-12-11-pc-hybrid-present-av-prototype.md)
