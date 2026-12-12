# PC 原生审查结果合理性复核

2026-12-12（Asia/Shanghai）。主窗口单窗口定向源码复核，基线 `native` / `6c3ff78abfd2e5b7ec8f64e530de4124f3e3e0b5`。结论：核心整改方向成立，部分平台风险定性与重连因果需要校准，FG 资源/探测方案应按实际执行资格设计。

## 当前源码确认

| 事项 | 证据 | 结论 |
| --- | --- | --- |
| L2 执行 | [service.rs](../../../src-tauri/src/mods/native_rtc/service.rs)：1318–1342 只发送关键帧请求与 notify_video_decoder_error | 局部显示重建执行缺口成立 |
| stats 与原帧守恒 | [coordinator.rs](../../../src-tauri/src/mods/native_rtc/coordinator.rs)：174–180 混合原/生成呈现，299–307 再除 emitted，430–450 代理 submit/GPU；[FFI](../../../crates/xbox-native-rtc/ffi/xbx_rtc_bridge.cpp)：1913–1948 已输出差分均值 | F03/F05 与 R2-7/R2-8 成立 |
| 提前完成回执 | coordinator.rs：523–530 预写 acknowledged，603–611 预写 applied；service.rs：1264–1292 SDK 成功仅记录 trace | 真正执行结果回灌缺口成立 |
| ICE 与反馈存活 | service.rs：632 drain 后失败只 warn，665–701 有限 poll；994 只入队，1021 随 input drain；[channels.rs](../../../crates/xbox-native-rtc/src/channels.rs)：485 发送前 drain | 候选保留/唤醒与反馈独立发送、失败后提交需要闭合 |
| 输入提交 | [input_bridge.rs](../../../src-tauri/src/mods/native_rtc/input_bridge.rs)：49–57 先提交状态，156 忽略发送结果；[macOS driver](../../../crates/ohmygamepad/src/driver/macos.rs)：78–85 ID 含列表 index | 成功提交与连接内设备 ID 需要修复 |
| Windows 构建 | [windows/mod.rs](../../../src-tauri/src/mods/native_video/windows/mod.rs)：17/230 使用 DEFAULT_SR_BUDGET_BYTES；全 native_video 搜索只有引用，公共预算常量为 DEFAULT_DESKTOP_TEXTURE_BUDGET_BYTES | 来源常量缺陷当前成立；实际 Windows 构建资格沿平台验收 |
| IDR 与节拍 | [decoder_vt.m](../../../src-tauri/src/mods/native_video/macos/decoder_vt.m)：79–80 每次 key 要求 SPS/PPS；[source_descriptor.rs](../../../src-tauri/src/mods/native_video/core/source_descriptor.rs)：80–90 60→30fps gap 持续阻止样本更新 | 参数集复用与节拍重学习缺陷成立 |
| 零预算与 FG 成本 | [metal_engine.m](../../../src-tauri/src/mods/native_video/macos/metal_engine.m)：229/372 零额度回默认；1234–1252 更新全局 last，1411 写入当前候选 | 硬预算与逐帧成本归属缺口成立 |
| runtime 与重载 | [native-runtime.ts](../../../src/streaming/runtime/native-runtime.ts)：550–558 catch 无当前代次保护，394–404 SR override；[lib.rs](../../../src-tauri/src/lib.rs)：188–196 只 reset video | 旧 launch 清理、SR 意图和重载 RTC 生命周期缺口成立 |

## 需要校准的定性与方案

1. **R3-2 的并发 UAF**：[MacOsBackend](../../../src-tauri/src/mods/native_video/macos/mod.rs) 已有 decode_lock，decode 持 session 读锁，close 取写锁。decoder_vt 的 VT decode flags 为 0，本机 SDK 明确此时完成与输出回调在函数返回前发生。当前路径已有同步保护；保留错误分类、异步 GPU 与确定退役评估。
2. **R3-4 的强引用环与旧 owner 覆盖**：[internal.h](../../../src-tauri/src/mods/native_video/macos/internal.h)：162 为 weak web；[surface_host.m](../../../src-tauri/src/mods/native_video/macos/surface_host.m)：260–269 继承背景，335–339 先校验 owner 再清理。原定性需转为待复现，并定位剩余强持有/异步退役路径。
3. **R5-1 的旧 sessionId 失效**：native_rtc service 的 close_session→stop_and_close 只关闭本地 Peer 和任务；[公共 StreamingService](../../../src-tauri/src/mods/streaming/service.rs)：946–959 有独立 SessionFlow.close_session。当前证据直接支持统一恢复 owner、restart 参数、取消与代次；同 ID 重协商合法性按服务端合同判断。
4. **R3-7 的线程安全断言**：本机 SDK 的 CVMetalTextureCache.h 未包含线程安全声明。独立 cache 可明确队列所有权与隔离；“跨队列必然 UB/崩溃”需要额外 API 或实测依据。
5. **R3-8 的双槽方案**：GPU 完成回调还涉及 CPU 读取 shared buffer，槽位数量与复用时点应覆盖实际全部在途租约。使用 frame/pair/epoch 绑定的 metrics token，保证 GPU 和 CPU 消费均已结束后复用。
6. **R3-11 的关 FG 方案**：有效模式、生产生成、恢复探测与预热分别设资格，保留既有 SourceOnly 恢复采样路径；下发 fg_enabled 前明确治理状态与探测预算。
7. **优先级与因果**：源报告 8 P0/19 P1/5 P2 是候选快照。Windows 符号、旧 launch 污染、重载残留与恢复执行有直接证据；平台 UAF、永久泄漏、必然远端降档按各自资格补证。四态、原生键盘和高级显示属于能力建设，按独立完成门交付。

## SDK 合同证据

读取本机 Xcode macOS SDK 的 VideoToolbox.framework/Headers/VTDecompressionSession.h：236–243 明确 flags 中 asynchronous/temporal 两标志均清除时，解码与输出回调在调用返回前完成。当前 decoder_vt.m 在 111–126 行传 decodeFlags=0。

读取同 SDK CoreVideo.framework/Headers/CVMetalTextureCache.h：线程安全关键词声明数为 0；此结果说明本次头文件核查的证据边界，线程安全结论需要额外权威来源。

## 六维结论与验证边界

| 维度 | 当前确认 | 行为资格 |
| --- | --- | --- |
| 网络健康 | ICE 候选上报失败后丢失，轮询退出后恢复缺口 | 实流 RTT/丢包/候选路径效果待平台验收 |
| 恢复链 | L2 执行与完成回执、锚点过早提交缺口 | 失效注入与 ReferenceChain/RecoveryLedger 闭环待实施 |
| media supply | 代理解码量与硬解事实混用，IDR 参数集边界 | 真正 decode→submit 供给需对应平台事实 |
| steady supply | 节拍降档样本更新被旧 gap 阈值阻断 | 同源 60→30fps 与实际长断供分别验收 |
| submit/present 长尾 | in-flight 缺回调时没有有界排空，统计使用代理事实 | 250ms 为候选值；系统实际呈现与延迟尾部待实机 |
| 帧供给 delta | 生成帧混入原帧呈现，FG 成本跨帧归属缺口 | 原帧/生成帧与 frame/pair/epoch 对齐验收 |

本轮采用定向源码与 SDK 合同核对，应用编译、测试与实流性能沿后续工程门执行。临时目录、脚本文件、构建和导出产物为零；业务源码与已有缓存保持。

## 共享工作区演进

复核收尾时共享工作区出现协议 crates 与窗口 streaming_desktop 的并行修改；本轮结论对应源码读取时实现，后续关闭资格在 M0 对账。本任务工具写入范围为 RFC、任务记录与证据文档，相关并行修改保留。
