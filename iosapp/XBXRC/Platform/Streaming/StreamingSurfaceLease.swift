import Foundation
import QuartzCore

/// 轨道绑定独占生产租约；呈现重置继续消费同一轨道的新帧。
final class StreamingVideoIngressLease: Sendable {
    private let fence = StreamingExecutionFence()
    var isValid: Bool { fence.accepts(0) }
    func invalidate() { fence.advance() }
}

/// 图层树与配置归 MainActor；RenderQueue 仅通过有效租约获取和呈现 drawable。
struct PresentationSurfaceLease: @unchecked Sendable {
    let layer: CAMetalLayer
    let revision: UInt64
    let pixelSize: CGSize
    let fence: StreamingExecutionFence
    let fenceRevision: UInt64
    var attachedToWindow = true
    var maximumFramesPerSecond = 60
    var displayClock: StreamingDisplayClockBridge? = nil

    var isValid: Bool { fence.accepts(fenceRevision) }
    var isDrawableReady: Bool { isValid && attachedToWindow }
}

struct RuntimeObservationSnapshot: Sendable {
    let scope: StreamExecutionScope
    let sampledAtMs: Double
    let active: Bool
    let surfaceReady: Bool
    let health: StreamingDisplayHealthSnapshot
}

enum StreamingPresentationResetOutcome: Equatable, Sendable {
    case acknowledged, superseded, failed
}

struct StreamingFrameTraceFact: Sendable {
    let event: String
    let context: StreamingPresentationTraceContext
    let frameID: UInt64
    let atMs: Double
    var count: Int64 = 0
    var timestampSource: String = "renderQueue"
    var durationMs: Double? = nil
    var reason: String? = nil
}

/// 会话直接读取累计事实；诊断与 UI 的调度分别消费这个快照。
final class StreamingPresentationSession: Sendable {
    private let lock = NSLock()
    private nonisolated(unsafe) var observation: RuntimeObservationSnapshot?
    private nonisolated(unsafe) var resetHandler:
        (@Sendable (StreamExecutionScope, UInt64) async -> StreamingPresentationResetOutcome)?
    private nonisolated(unsafe) var facts = StreamingBoundedRing<StreamingFrameTraceFact>(
        capacity: 64)
    private nonisolated(unsafe) var droppedFacts: UInt64 = 0
    private nonisolated(unsafe) var resetActionID: UInt64?
    private nonisolated(unsafe) var nextRenderEpoch: UInt64 = 0
    // 120 FPS 下可覆盖完整的 RTC 统计窗（最长 1.5 秒）及回调交接。
    private nonisolated(unsafe) var originalTimings = StreamingBoundedRing<StreamingOriginalDisplayTiming>(
        capacity: 240)
    private nonisolated(unsafe) var timingStartMs: Double = 0

    var snapshot: RuntimeObservationSnapshot? { lock.withLock { observation } }

    func reserveRenderEpoch() -> UInt64 {
        lock.withLock {
            nextRenderEpoch &+= 1
            return nextRenderEpoch
        }
    }

    func bind(
        scope: StreamExecutionScope, active: Bool, surfaceReady: Bool,
        reset:
            @escaping @Sendable (StreamExecutionScope, UInt64) async ->
            StreamingPresentationResetOutcome
    ) {
        lock.withLock {
            resetHandler = reset
            let now = StreamingFrameFeedbackClock.nowMilliseconds
            if observation?.scope.presentation != scope.presentation
                || observation?.scope.renderEpoch != scope.renderEpoch
                || observation?.scope.surfaceRevision != scope.surfaceRevision
                || observation?.active != active || observation?.surfaceReady != surfaceReady {
                resetOriginalTimings(at: now)
            }
            observation = .init(
                scope: scope, sampledAtMs: now,
                active: active, surfaceReady: surfaceReady, health: observation?.health ?? .zero)
        }
    }

    func publish(
        scope: StreamExecutionScope, health: StreamingDisplayHealthSnapshot,
        original: StreamingOriginalDisplayTiming? = nil
    ) {
        lock.withLock {
            guard let current = observation, current.scope == scope else { return }
            if let original, current.active, current.surfaceReady,
                health.presentationTimestampSource == "drawablePresented", original.presentedAtMs > timingStartMs {
                if let evicted = originalTimings.append(original) {
                    timingStartMs = max(timingStartMs, evicted.presentedAtMs)
                }
            }
            if current.health.renderEpoch == scope.renderEpoch,
                health.sampledAtMs < current.health.sampledAtMs
                    || health.submitCount < current.health.submitCount
                    || health.presentCount < current.health.presentCount
            {
                return
            }
            observation = .init(
                scope: scope, sampledAtMs: StreamingFrameFeedbackClock.nowMilliseconds,
                active: current.active, surfaceReady: current.surfaceReady, health: health)
        }
    }

    func setActive(_ active: Bool) {
        lock.withLock {
            guard let current = observation else { return }
            let now = StreamingFrameFeedbackClock.nowMilliseconds
            if active != current.active { resetOriginalTimings(at: now) }
            observation = .init(
                scope: current.scope, sampledAtMs: now,
                active: active, surfaceReady: current.surfaceReady, health: current.health)
        }
    }

    func setSurfaceReady(_ ready: Bool) {
        lock.withLock {
            guard let current = observation else { return }
            let now = StreamingFrameFeedbackClock.nowMilliseconds
            if ready != current.surfaceReady { resetOriginalTimings(at: now) }
            observation = .init(
                scope: current.scope, sampledAtMs: now,
                active: current.active, surfaceReady: ready, health: current.health)
        }
    }

    private func resetOriginalTimings(at now: Double) {
        originalTimings.removeAll()
        timingStartMs = now
    }

    func localVideoLatency(for stats: StreamingPeerStats, context: StreamingPresentationTraceContext)
        -> StreamingLocalVideoLatency?
    {
        guard let end = stats.observedAtMilliseconds, end.isFinite,
            let duration = stats.videoTiming.windowMilliseconds, duration.isFinite, duration > 0,
            let buffer = stats.videoTiming.jitterBufferMilliseconds, buffer.isFinite, buffer >= 0
        else { return nil }
        let start = end - duration
        return lock.withLock {
            guard let current = observation, current.active, current.surfaceReady,
                current.scope.presentation == context,
                current.health.presentationTimestampSource == "drawablePresented",
                current.health.renderEpoch == current.scope.renderEpoch,
                current.health.surfaceRevision == current.scope.surfaceRevision,
                start >= timingStartMs
            else { return nil }
            // 用 RTC 窗口筛选实际呈现时刻，两端使用同一本机单调时钟。
            var total = 0.0
            var count = 0
            originalTimings.forEach { timing in
                if timing.presentedAtMs > start && timing.presentedAtMs <= end {
                    total += timing.decodeToPresentMs
                    count += 1
                }
            }
            guard count > 0 else { return nil }
            return .init(
                startMs: start, endMs: end, renderEpoch: current.scope.renderEpoch,
                surfaceRevision: current.scope.surfaceRevision, jitterBufferMeanMs: buffer,
                decodeToPresentMeanMs: total / Double(count), originalSampleCount: count)
        }
    }

    func reset(expected scope: StreamExecutionScope, actionID: UInt64) async
        -> StreamingPresentationResetOutcome
    {
        let handler = lock.withLock {
            guard observation?.scope == scope else {
                return nil
                    as (
                        @Sendable (StreamExecutionScope, UInt64) async ->
                            StreamingPresentationResetOutcome
                    )?
            }
            resetActionID = actionID
            return resetHandler
        }
        let result = await handler?(scope, actionID) ?? .superseded
        return lock.withLock {
            guard resetActionID == actionID else { return .superseded }
            resetActionID = nil
            return result
        }
    }

    func acceptsReset(_ actionID: UInt64) -> Bool { lock.withLock { resetActionID == actionID } }
    func cancelReset(_ actionID: UInt64) {
        lock.withLock { if resetActionID == actionID { resetActionID = nil } }
    }

    func record(_ fact: StreamingFrameTraceFact) {
        lock.withLock { if facts.append(fact) != nil { droppedFacts &+= 1 } }
    }

    func takeFacts() -> (facts: [StreamingFrameTraceFact], dropped: UInt64) {
        lock.withLock {
            let batch = facts.values()
            facts.removeAll()
            let discarded = droppedFacts
            droppedFacts = 0
            return (batch, discarded)
        }
    }
}
