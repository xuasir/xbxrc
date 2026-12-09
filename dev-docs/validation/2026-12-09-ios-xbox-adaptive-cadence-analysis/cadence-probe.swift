import Foundation
enum StreamingFrameInterpolationMode: String, Sendable, Equatable {
    case fps30To60 = "30to60"
    case fps60To120 = "60to120"

    var isHighFrameRate: Bool { self == .fps60To120 }
    var requiredDisplayRefreshHz: Int { self == .fps60To120 ? 120 : 60 }
    var title: String { self == .fps60To120 ? "60 → 120 FPS" : "30 → 60 FPS" }
}
struct StreamingFrameInterpolationCadence: Sendable {
    private var activeMode: StreamingFrameInterpolationMode?
    private var matchingStreak = 0
    private var jitterMissStreak = 0

    mutating func observe(
        previous: UInt32, current: UInt32, arrivalIntervalMs: Double, maxDisplayRefreshHz: Int
    ) -> StreamingFrameInterpolationMode? {
        let ticks = current &- previous
        let candidate: StreamingFrameInterpolationMode?
        // 90 kHz RTP 时钟：~30 FPS 对应 ~3000 ticks（33.3ms），~60 FPS 对应 ~1500 ticks（16.7ms）。
        if (2_400...3_600).contains(ticks) {
            candidate = .fps30To60
        } else if (1_100...1_900).contains(ticks) {
            candidate = .fps60To120
        } else {
            candidate = nil
        }

        guard let candidate, maxDisplayRefreshHz >= candidate.requiredDisplayRefreshHz else {
            // 仅在连续两次非目标间隔（或刷新率不足）时重置，避免单次网络丢帧打断连续插帧。
            if candidate == nil, activeMode != nil, jitterMissStreak == 0,
                arrivalIntervalMs > 4, arrivalIntervalMs < 90
            {
                jitterMissStreak = 1
                return nil
            }
            activeMode = nil
            matchingStreak = 0
            jitterMissStreak = 0
            return nil
        }

        let expectedMs = Double(ticks) / 90.0
        let toleranceMs = candidate.isHighFrameRate ? 11.0 : 18.0
        let arrivalInRange = abs(arrivalIntervalMs - expectedMs) <= toleranceMs

        if activeMode != candidate {
            activeMode = candidate
            matchingStreak = arrivalInRange ? 1 : 0
            jitterMissStreak = 0
            return nil
        }

        if arrivalInRange {
            matchingStreak = min(3, matchingStreak + 1)
            jitterMissStreak = 0
            return matchingStreak >= 3 ? candidate : nil
        }

        // 已进入稳态时，容忍偶发单帧到达微抖动（保持 activeMode，但当前抖动帧本身跳过插帧）。
        if matchingStreak >= 3 && jitterMissStreak == 0 && arrivalIntervalMs > 2 && arrivalIntervalMs < 85 {
            jitterMissStreak = 1
            return nil
        }
        matchingStreak = 0
        jitterMissStreak = 0
        return nil
    }
}

struct TickArrival {
    let ticks: UInt32
    let arrivalMs: Double
}
func state(_ cadence: StreamingFrameInterpolationCadence) -> [String: String] {
    Dictionary(uniqueKeysWithValues: Mirror(reflecting: cadence).children.compactMap {
        guard let label = $0.label else { return nil }
        return (label, String(describing: $0.value))
    })
}
func run(_ name: String, pattern: [TickArrival], samples: Int = 300, warmup: Int = 0,
         baseTicks: UInt32 = 3000, hz: Int = 120) -> [String: Any] {
    var cadence = StreamingFrameInterpolationCadence()
    var ts: UInt32 = UInt32.max - 1500
    for _ in 0..<warmup {
        let p = ts
        ts &+= baseTicks
        _ = cadence.observe(previous: p, current: ts, arrivalIntervalMs: Double(baseTicks)/90,
                            maxDisplayRefreshHz: hz)
    }
    var accepted = 0
    var acceptedByMode: [String: Int] = [:]
    var evidence: [[String: Any]] = []
    for i in 0..<samples {
        let sample = pattern[i % pattern.count]
        let p = ts
        ts &+= sample.ticks
        let result = cadence.observe(previous: p, current: ts,
                                     arrivalIntervalMs: sample.arrivalMs, maxDisplayRefreshHz: hz)
        if let result {
            accepted += 1
            acceptedByMode[result.rawValue, default: 0] += 1
        }
        if i<8 {
            evidence.append(["index": i, "rtpDeltaTicks": sample.ticks,
                "arrivalDeltaMs": sample.arrivalMs, "acceptedMode": result?.rawValue ?? "none",
                "stateAfter": state(cadence)])
        }
    }
    return ["name": name, "samples": samples, "warmupSamples": warmup,
            "maxDisplayRefreshHz": hz, "pattern": pattern.map {["ticks": $0.ticks, "arrivalMs": $0.arrivalMs]},
            "averageRTPFPS": Double(pattern.count)*90000/Double(pattern.map {$0.ticks}.reduce(0,+)),
            "averageDeliveryFPS": Double(pattern.count)*1000/pattern.map {$0.arrivalMs}.reduce(0,+),
            "accepted": accepted, "skipped": samples-accepted,
            "acceptedByMode": acceptedByMode, "firstEightTransitions": evidence]
}
let stable30 = TickArrival(ticks: 3000, arrivalMs: 1000.0/30)
let stable60 = TickArrival(ticks: 1500, arrivalMs: 1000.0/60)
var periodic = Array(repeating: stable30, count: 40)
periodic[0] = .init(ticks: 3000, arrivalMs: 1)
periodic[1] = .init(ticks: 3000, arrivalMs: 2000.0/30-1)
let reports: [[String: Any]] = [
    run("stable30", pattern: [stable30]),
    run("stable60", pattern: [stable60], baseTicks: 1500),
    run("mild30Jitter", pattern: [.init(ticks: 3000, arrivalMs: 25),
                                .init(ticks: 3000, arrivalMs: 2000.0/30-25)]),
    run("batched30Cold", pattern: [.init(ticks: 3000, arrivalMs: 1),
                                  .init(ticks: 3000, arrivalMs: 2000.0/30-1)]),
    run("batched30AfterStable", pattern: [.init(ticks: 3000, arrivalMs: 1),
                                         .init(ticks: 3000, arrivalMs: 2000.0/30-1)], warmup: 12),
    run("nearThreshold30", pattern: [.init(ticks: 3000, arrivalMs: 14),
                                     .init(ticks: 3000, arrivalMs: 2000.0/30-14)], warmup: 12),
    run("batched60AfterStable", pattern: [.init(ticks: 1500, arrivalMs: 1),
                                         .init(ticks: 1500, arrivalMs: 2000.0/60-1)],
        warmup: 12, baseTicks: 1500),
    run("singleSourceGapEveryFour60", pattern: [stable60,
        .init(ticks: 3000, arrivalMs: 1000.0/30), stable60, stable60],
        warmup: 12, baseTicks: 1500),
    run("oneBatchPairEvery40At30", pattern: periodic, samples: 400, warmup: 12),
    run("timestampIrregularMean30", pattern: [.init(ticks: 1500, arrivalMs: 1000.0/60),
                                              .init(ticks: 4500, arrivalMs: 50)], warmup: 12),
    run("displayCapability60On60", pattern: [stable60], baseTicks: 1500, hz: 60)
]
func accepted(_ name: String) -> Int { reports.first {$0["name"] as? String == name}!["accepted"] as! Int }
precondition(accepted("stable30") == 298 && accepted("stable60") == 298)
precondition(accepted("mild30Jitter") == 298)
precondition(accepted("batched30Cold") == 0 && accepted("batched30AfterStable") == 0)
precondition(accepted("nearThreshold30") == 0 && accepted("batched60AfterStable") == 0)
precondition(accepted("singleSourceGapEveryFour60") < accepted("stable60"))
precondition(accepted("displayCapability60On60") == 0)
let data = try JSONSerialization.data(withJSONObject: reports, options: [.sortedKeys,.prettyPrinted])
print(String(data: data, encoding: .utf8)!)
