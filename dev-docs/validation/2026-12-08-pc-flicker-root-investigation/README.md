# 高频全屏花帧深入取证

[调查报告与修复边界](../../../docs/reports/2026-12-08-pc-flicker-root-investigation.md)。当前结论为已确认Windows低延迟D3D资源选择风险并完成局部修复；用户实机坏帧因果待修复版对照。

- [RGBA实验页](probe.html)与[128帧结果](rgba-browser-result.json)：实际共享WebGL核心，main/Worker、锐化0/3。
- [NV12实验页](hardware-probe.html)、[基线结果](nv12-browser-result.json)、[修复版冒烟](nv12-fixed-browser-result.json)：H264解码输出直接转移实际Render Worker，快速供给与异步PBO截图。
- [Chromium固定源码清单](chromium-source-manifest.json)与[关键摘录](chromium-resource-evidence.md)：公开上游资源选择链、属性返回资格、D3D允许撕裂的呈现。
- [验收与清理记录](checks.json)：lint、123项现有回归、实际GPU冒烟、浏览器恢复与临时清理。

实验页从仓库Vite服务加载TypeScript源码，使用页面按钮运行。原源代码对照时需使用原提交 `14f8ad3a`；当前工作树的共享WebGL核心已经请求 `desynchronized=false`。

Mac synthetic PASS覆盖本地格式、上传、shader和资源释放。Windows D3D共享资源、物理上屏和用户花帧频率继续由设备验证。

接续复查： [设置历史](round2-history.json) · [合法故障分支的实际日志准入](round2-producer-audit.json) · [本轮验收](round2-checks.json)。

第三轮补齐逐帧时间戳计数和健康行预算修复。当轮加入的主线程 WebGL 诊断选项已撤下。[第三轮证据与验收](round3-checks.json)

实验页的「运行同帧缓冲故障对照」覆盖源帧混入旧像素和上传失败保留旧纹理两类注入。结果按同一帧的导入前与 WebGL 读回记录。[实验页](probe.html) · [缓冲实验结果](buffer-probe-result.json)

接续集成：476 模块及三个 Worker 构建、237 处导航覆盖、30 分钟生产日志预算与成本测试 2 项通过，本次业务源码新增改动 0。[接续验收与清理](round4-checks.json)

Windows WebView2 核查沿 D3D 解码表面、SharedImage 访问、Viz 资源提交和 DirectComposition 分别取证。[源码证据](chromium-resource-evidence.md) · [日志与验收](windows-webview2-checks.json)

结论复核覆盖 6 份 Windows 归档、串流内兜底的播放器与媒体流归属，以及 D3D 解码表面归还的同步保护。[结论验证记录](conclusion-checks.json)

NV12 实验页在原始解码帧检查后增加一张内存参考帧。两路使用同一 WebGL 核心和 PBO 读回，保留独立提交序号。实验结果附带原帧限帧及截图重绘的资格。[同帧 NV12 检查](hardware-probe.html) · [参考帧结果](nv12-reference-result.json)
