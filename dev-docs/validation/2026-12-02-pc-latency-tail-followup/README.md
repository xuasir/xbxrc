# PC 空设备与媒体交付长尾验收

2026-12-02，主窗口单窗口执行。新日志基线为98d563a7、1440p60、USM锐度3、46.872秒，输入排空max1ms且反馈过期/期限违约0；空设备仍高频读取、帧预算缺少duration来源、音频最低缓冲维持高位。[RFC](../../../docs/rfcs/2026-12-02-pc-latency-tail-followup.md) · [Report](../../../docs/reports/2026-12-02-pc-latency-tail-followup.md) · [基线日志分析](../2026-12-02-pc-log-review-1796204585244/README.md)。

## 工程证据

| 项目 | 最小验证结果 |
| --- | --- |
| 空设备读取 | 960ms内初读加9次探测，共10次getGamepads；连接事件即时交付按下，4ms后交付释放，断开切回100ms，stop回收监听与timer且迟到事件无效 |
| 事件缺失 | 100ms探测发现实体设备，此后4ms交付新按键 |
| 帧预算 | 有效timestamp优先；0/NaN timestamp以6个稳定duration得到约33.33ms；缺失/非法时长、来源切换及时间跳变恢复50ms并重新取证 |
| 已解码交付 | 真实Reader→Observer中40ms旧帧关闭并ACK，新帧正常交付，duration缺失时40ms帧按50ms预算交付；9个消息、8帧交付、1帧stale drop、时钟非法0 |
| 音频观察 | 一般5秒回退、高minimum观察至15秒上限后neutral并恢复；晚到改善improved、concealment恶化degraded并恢复，完成后保持每代次一次尝试 |

## 最小验证与清理

- [frontend-tests.log](frontend-tests.log)：7文件97项通过。范围为browser-backend、input-controller、frame-delivery-budget、decoded-video-frame-reader、render-worker-frame-source、audio-buffer-target、audio-playback。
- [rust-tests.log](rust-tests.log)：session::recovery::定向41项通过，包含8项音频及现有网络/显示/身份/动作监督回归。命令使用offline/locked，复用现有Browser编译缓存。
- [fmt.log](fmt.log)、[lint.log](lint.log)、[typecheck.log](typecheck.log)：cargo fmt、pnpm lint:fix、pnpm typecheck通过。首轮[lint诊断](lint-initial-diagnostic.log)记录新增夹具两处一行多语句，修正后通过；前端/Rust测试各执行一轮。
- [manifest.json](manifest.json)记录8个变更源码/测试的SHA256、最终命令状态、测试计数和证据指纹。[checks.json](checks.json)记录JSON/链接/diff检查、8文件索引保护及临时清理结果。

本轮临时根为/private/tmp/xbxrc-pc-latency-tail-20261202-r1-1vmekr3e；最终证据复制后清理该根，保留仓库证据与共享依赖/编译缓存。源码和暂存范围按本轮8文件核对，其他并行修改由原任务维护。

## 实机接续

以新构建、同档位至少60秒连续前台串流取证。空设备场景确认读取约10Hz；连接实体手柄确认短按/释放和实际响应。duration可用且稳定时确认deliveryBudgetMs约33.33ms，否则按50ms缺证预算记录；同时检查stale drops、received/decode/submit delta和steady supply。音频检查minimum/target、实际buffer、concealment及最长15秒效果闭环，验证宿主最低缓冲的实际适应结果。网络健康、恢复链、media supply、submit/present长尾和冻结继续联合复盘。
