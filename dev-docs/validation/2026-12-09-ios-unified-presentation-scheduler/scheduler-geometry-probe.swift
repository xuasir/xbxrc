import Foundation

// 本轮证据：直接提取生产纯类型，执行连续源帧/已提交前原帧的时间预算探针。
enum StreamingFrameInterpolationMode: String, Sendable, Equatable {
    case fps30To60 = "30to60"
    case fps60To120 = "60to120"

    var isHighFrameRate: Bool { self == .fps60To120 }
    var requiredDisplayRefreshHz: Int { self == .fps60To120 ? 120 : 60 }
    var title: String { self == .fps60To120 ? "60 → 120 FPS" : "30 → 60 FPS" }
}

enum StreamingFrameInterpolationBudget {
    static let sampleMaxAgeMs = 1_000.0

    static func requiredMilliseconds(
        workHeight: Int, candidateP95Ms: Double?, drawableAcquireP95Ms: Double?
    ) -> Double {
        let initial = workHeight <= 540 ? 2.0 : workHeight <= 720 ? 3.5 : 5.5
        let processing = candidateP95Ms.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? initial
        let acquire = drawableAcquireP95Ms.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 0.5
        return processing + acquire + 0.25
    }
}

struct StreamingFrameInterpolationOriginalSubmission: Equatable, Sendable {
    let id: UInt64
    let targetMs: Double
}

struct StreamingFrameInterpolationPresentationClock: Sendable {
    private var samples: [Double] = []
    private var lastPresentedAtMs: Double = 0
    var sampleCount: Int { samples.count }

    var advanceMs: Double {
        guard samples.count >= 3 else { return 0 }
        let ordered = samples.sorted()
        return ordered[ordered.count / 2]
    }

    func advanceMs(for mode: StreamingFrameInterpolationMode) -> Double {
        min(advanceMs, mode.isHighFrameRate ? 100.0 / 12 : 100.0 / 6)
    }

    mutating func observe(requestedAtMs: Double, presentedAtMs: Double) {
        let delay = presentedAtMs - requestedAtMs
        guard requestedAtMs.isFinite, presentedAtMs.isFinite,
            presentedAtMs > lastPresentedAtMs, delay >= 0, delay <= 20
        else { return }
        lastPresentedAtMs = presentedAtMs
        if samples.count == 8 { samples.removeFirst() }
        samples.append(delay)
    }
}

struct StreamingFrameInterpolationTimeline: Sendable {
    struct Plan: Sendable {
        let sourceID: UInt64
        let mode: StreamingFrameInterpolationMode
        let originalAtMs: Double
        let generatedAtMs: Double
        let intervalMs: Double
        let reanchored: Bool
        let presentationAdvanceMs: Double
    }

    private var last: (id: UInt64, targetMs: Double, mode: StreamingFrameInterpolationMode)?

    static func generatedSubmitLeadMs(for mode: StreamingFrameInterpolationMode) -> Double {
        mode.isHighFrameRate ? 1.8 : 2.5
    }

    static func originalSubmitLeadMs(for intervalMs: Double) -> Double {
        intervalMs * 1.5
    }

    mutating func schedule(
        previousID: UInt64, sourceID: UInt64, mode: StreamingFrameInterpolationMode,
        ticks: UInt32, arrivalMs: Double, displayAnchorMs: Double? = nil,
        presentationAdvanceMs: Double = 0,
        previousOriginal: StreamingFrameInterpolationOriginalSubmission? = nil,
        generationBudgetMs: Double? = nil
    ) -> Plan {
        let interval = Double(ticks) / 90.0
        let advance =
            presentationAdvanceMs.isFinite
            ? min(20, interval / 2, max(0, presentationAdvanceMs)) : 0
        let half = interval / 2.0
        let processingLead = generationBudgetMs.flatMap { budget in
            budget.isFinite && budget >= 0
                ? budget + Self.generatedSubmitLeadMs(for: mode) + 1 : nil
        } ?? half
        // 实测处理/获取预算加1ms交付余量，原帧前瞻继续受1.5源间隔封顶。
        let earliest = arrivalMs + half + advance + processingLead
        let anchor =
            displayAnchorMs.map { phase in
                phase + ceil((earliest - phase) / half) * half
            } ?? earliest
        let predicted = last.flatMap {
            $0.id == previousID && $0.mode == mode ? $0.targetMs + interval : nil
        }
        let upper = arrivalMs + interval * 1.5
        let reanchorTolerance = mode.isHighFrameRate ? 7.0 : 12.0
        let reanchored =
            predicted == nil || abs(predicted! - anchor) > reanchorTolerance || predicted! > upper
        let target =
            reanchored ? min(upper, max(anchor, (last?.targetMs ?? 0) + half)) : predicted!
        let previousTarget = previousOriginal.flatMap { submission in
            submission.id == previousID && submission.targetMs.isFinite
                && submission.targetMs < target ? submission.targetMs : nil
        }
        // 重锚后的原帧间隔会变化；0.5插值对应两张实际排程原帧目标的中点。
        let generated = previousTarget.map { $0 + (target - $0) / 2 } ?? target - half
        last = (sourceID, target, mode)
        return .init(
            sourceID: sourceID, mode: mode, originalAtMs: target,
            generatedAtMs: generated, intervalMs: interval, reanchored: reanchored,
            presentationAdvanceMs: advance)
    }
}

struct StreamingFrameInterpolationDeadline: Sendable {
    let sourceID: UInt64
    let atMs: Double

    init(
        sourceID: UInt64, targetPresentAtMs: Double, mode: StreamingFrameInterpolationMode,
        presentationAdvanceMs: Double = 0
    ) {
        self.sourceID = sourceID
        atMs =
            targetPresentAtMs - presentationAdvanceMs
            - StreamingFrameInterpolationTimeline.generatedSubmitLeadMs(for: mode)
    }

    func allows(_ candidateID: UInt64?, nowMs: Double) -> Bool {
        candidateID == sourceID && nowMs < atMs
    }
}

struct ProbeRow: Codable {
    let name: String
    let sourceIntervalMs: Double
    let measuredRequestToPresentMs: Double
    let appliedAdvanceMs: Double
    let requiredMs: Double
    let dispatchDelayMs: Double
    let pairs: Int
    let admissible: Int
    let minRemainingMs: Double
    let maxRemainingMs: Double
}
func run(_ name: String, mode: StreamingFrameInterpolationMode, required: Double, dispatch: Double) -> ProbeRow {
    let ticks: UInt32 = mode.isHighFrameRate ? 1500 : 3000
    let interval = Double(ticks) / 90
    var clock = StreamingFrameInterpolationPresentationClock()
    for i in 0..<8 {
        let t = Double(i) * 100
        clock.observe(requestedAtMs: t, presentedAtMs: t + 18.52983333915472)
    }
    var timeline = StreamingFrameInterpolationTimeline()
    var previous: StreamingFrameInterpolationOriginalSubmission?
    var remaining: [Double] = []
    var accepted = 0
    for i in 0..<120 {
        let arrival = 1000 + Double(i) * interval
        let plan = timeline.schedule(
            previousID: UInt64(i + 1), sourceID: UInt64(i + 2), mode: mode,
            ticks: ticks, arrivalMs: arrival, presentationAdvanceMs: clock.advanceMs(for: mode),
            previousOriginal: previous, generationBudgetMs: required)
        let deadline = StreamingFrameInterpolationDeadline(
            sourceID: UInt64(i + 2), targetPresentAtMs: plan.generatedAtMs,
            mode: mode, presentationAdvanceMs: plan.presentationAdvanceMs)
        if i > 0 {
            let left = deadline.atMs - arrival - dispatch
            remaining.append(left)
            if left > required { accepted += 1 }
            precondition(previous!.targetMs < plan.generatedAtMs && plan.generatedAtMs < plan.originalAtMs)
        }
        previous = .init(id: UInt64(i + 2), targetMs: plan.originalAtMs)
    }
    return ProbeRow(name: name, sourceIntervalMs: interval,
                    measuredRequestToPresentMs: clock.advanceMs,
                    appliedAdvanceMs: clock.advanceMs(for: mode),
                    requiredMs: required, dispatchDelayMs: dispatch,
                    pairs: remaining.count, admissible: accepted,
                    minRemainingMs: remaining.min()!, maxRemainingMs: remaining.max()!)
}
let default1080 = StreamingFrameInterpolationBudget.requiredMilliseconds(
    workHeight: 1080, candidateP95Ms: nil, drawableAcquireP95Ms: nil)
let default720 = StreamingFrameInterpolationBudget.requiredMilliseconds(
    workHeight: 720, candidateP95Ms: nil, drawableAcquireP95Ms: nil)
let values = [
    run("60fps_1080_default_no_dispatch_delay", mode: .fps60To120, required: default1080, dispatch: 0),
    run("60fps_1080_default_0.4ms_dispatch_delay", mode: .fps60To120, required: default1080, dispatch: 0.4),
    run("60fps_1080_required10.394ms", mode: .fps60To120, required: 10.39370834082365, dispatch: 0),
    run("60fps_720_default_0.4ms_dispatch_delay", mode: .fps60To120, required: default720, dispatch: 0.4),
    run("30fps_1080_default_0.4ms_dispatch_delay", mode: .fps30To60, required: default1080, dispatch: 0.4),
]
precondition(values[0].admissible == 119)
precondition(values[1].admissible == 0)
precondition(values[2].admissible == 0)
precondition(values[3].admissible == 119)
precondition(values[4].admissible == 119)
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
print(String(data: try encoder.encode(values), encoding: .utf8)!)
