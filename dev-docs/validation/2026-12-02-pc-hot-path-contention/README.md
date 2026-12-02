# PC 应用侧热路径争用收敛验收

2026-12-02，按用户要求处理输入/反馈、Main 和 Render 的应用侧争用。截图退出优化范围，网络共享沿协议；Worker 和 Rust 监督继续使用当前装配。[RFC](../../../docs/rfcs/2026-12-02-pc-hot-path-contention.md) · [Report](../../../docs/reports/2026-12-02-pc-hot-path-contention.md)。

## 工程结果

| 项目 | 修前行为 | 修后验证 |
| --- | --- | --- |
| 反馈与按键预算 | 反馈可占满 input 软缓冲，未来按键需要等待余量 | 保留未来两包 78 字节及待发控制预算；30 帧反馈压力中，按下/释放保持顺序并及时发送，反馈多次 writable 有界排空 |
| Main→Input Worker 资格通知 | 每次采样重复发布相同 feedbackAvailable | 60 次重复资格调用发布 1 次状态通知；true→false 和重启重新发布各取得证据，逐帧有效反馈继续交付 |
| Main renderer 资源读取 | 同一次 snapshotResources 当前 renderer 读取 4 次 | 读取 1 次，observation 与资源列表计数一致；当前/待提交 renderer 每轮各读 1 次，下一轮取新值 |
| Render context 属性 | 100ms 快照重复查询固定属性 | 每个 setup 读 1 次，10 次重复观测保持缓存；loss 清空、restore 重读，销毁清空 |

输入过期/释放、反馈 16ms 发送预算和 100ms 过期规则持续生效。反馈只使用软预算剩余；已接受的可靠有序字节继续沿 Browser 队列年龄规则准入。资源复用绑定同一轮和 renderer 代次；context 缓存绑定 setup 代次，当前 context lost 状态仍由既有查询/事件报告。

## 最小验证

- 最终覆盖 9 文件、211 个不同用例：[tests.txt](tests.txt)。首轮其余 7 文件 76 项通过；受影响 2 文件 135 项复验通过，详见 [tests-repair.txt](tests-repair.txt)。
- [lint.txt](lint.txt)：pnpm lint:fix 通过；[typecheck.txt](typecheck.txt)：pnpm typecheck 通过。
- 首轮 [测试诊断](tests-initial-diagnostic.txt)：2 个新用例假定一次 writable 排空全部反馈，修正为遵守软预算的多次排空；6 个旧回退用例缺少当前播放生命周期的 DOM 事件与反馈资格接口，夹具已补齐。
- 首轮 [类型诊断](typecheck-initial-diagnostic.txt)：新增 context 用例补齐 WebGLFrameProcessor 的 HTMLCanvasElement 泛型。修正后类型检查通过。
- [checks.json](checks.json)、[manifest.json](manifest.json)记录证据哈希、暂存保护、范围及清理。所有命令结束，本轮临时目录创建 0、剩余 0；保留首轮失败诊断、最小最终证据与共享缓存。

最新实机日志为优化前基线。本轮覆盖预算、交付顺序、资源和代次正确性；实际响应延迟、反馈期限和帧间隔改善使用新构建同档位连续移动/短按/菜单操作验证。
