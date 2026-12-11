import Foundation

/// 串流控制中心由独立按钮、控制器与可访问性动作呼出。
enum StreamingControlsRevealSource: String, Sendable {
    case button
    case controller
    case accessibility
}
