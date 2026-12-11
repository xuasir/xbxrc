import Foundation

/// 固定字段白名单；SDK 缺失值保留未知，流标识仅用于本地窗口配对。
struct StreamingAudioPlayoutCounters: Equatable, Sendable {
    static let fields = [
        "packetsReceived", "packetsLost", "packetsDiscarded", "totalSamplesReceived",
        "concealedSamples", "silentConcealedSamples", "concealmentEvents",
        "removedSamplesForAcceleration", "insertedSamplesForDeceleration", "jitterBufferFlushes",
    ]

    var counts: [String: Int64] = [:]
    var jitterMilliseconds: Double?

    init(values: [String: NSObject]) {
        for field in Self.fields {
            guard let number = values[field] as? NSNumber,
                let count = Int64(number.stringValue), field == "packetsLost" || count >= 0
            else { continue }
            counts[field] = count
        }
        if let jitter = Self.finiteNonnegative(values["jitter"]) {
            jitterMilliseconds = jitter * 1_000
            if jitterMilliseconds?.isFinite != true { jitterMilliseconds = nil }
        }
    }

    static func finiteNonnegative(_ value: NSObject?) -> Double? {
        guard let value = (value as? NSNumber)?.doubleValue, value.isFinite, value >= 0 else {
            return nil
        }
        return value
    }
}

struct StreamingAudioPlayoutSnapshot: Equatable, Sendable {
    var streamCount = 0
    var windowMilliseconds: Double?
    var totals: [String: Int64] = [:]
    var deltas: [String: Int64] = [:]
    var jitterMilliseconds: Double?

    func tracePayload() -> [String: IOSRuntimeTraceValue] {
        var payload: [String: IOSRuntimeTraceValue] = [
            "audioStatisticsStreamCount": .integer(Int64(streamCount)),
            "audioStatisticsWindowMs": windowMilliseconds.map(IOSRuntimeTraceValue.double) ?? .null,
            "audioJitterMs": jitterMilliseconds.map(IOSRuntimeTraceValue.double) ?? .null,
        ]
        for field in StreamingAudioPlayoutCounters.fields {
            let key = "audio" + field.prefix(1).uppercased() + field.dropFirst()
            payload[key] = totals[field].map(IOSRuntimeTraceValue.integer) ?? .null
            payload[key + "Delta"] = deltas[field].map(IOSRuntimeTraceValue.integer) ?? .null
        }
        for (key, field) in [
            ("audioConcealedRatio", "concealedSamples"),
            ("audioAccelerationRatio", "removedSamplesForAcceleration"),
            ("audioDecelerationRatio", "insertedSamplesForDeceleration"),
        ] {
            if let samples = deltas["totalSamplesReceived"], samples > 0,
                let count = deltas[field], count >= 0
            {
                payload[key] = .double(Double(count) / Double(samples))
            } else {
                payload[key] = .null
            }
        }
        return payload
    }
}

struct StreamingAudioPlayoutTracker: Sendable {
    private var previous: (at: Double, streams: [String: StreamingAudioPlayoutCounters])?

    mutating func observe(
        streams: [String: StreamingAudioPlayoutCounters], atMilliseconds: Double
    ) -> StreamingAudioPlayoutSnapshot {
        guard atMilliseconds.isFinite, atMilliseconds >= 0 else {
            previous = nil
            return .init()
        }
        let baseline = previous
        previous = (atMilliseconds, streams)
        var snapshot = StreamingAudioPlayoutSnapshot(streamCount: streams.count)
        guard !streams.isEmpty else { return snapshot }
        let jitters = streams.values.compactMap(\.jitterMilliseconds)
        if jitters.count == streams.count { snapshot.jitterMilliseconds = jitters.max() }
        let paired =
            baseline.map { previous in
                atMilliseconds > previous.at && atMilliseconds - previous.at <= 1_500
                    && streams.count == previous.streams.count
                    && streams.keys.allSatisfy { previous.streams[$0] != nil }
            } ?? false
        if paired, let baseline { snapshot.windowMilliseconds = atMilliseconds - baseline.at }

        for field in StreamingAudioPlayoutCounters.fields {
            var total: Int64 = 0
            var delta: Int64 = 0
            var complete = true
            var deltaComplete = paired
            for (id, stream) in streams {
                guard let current = stream.counts[field] else {
                    complete = false
                    deltaComplete = false
                    continue
                }
                let sum = total.addingReportingOverflow(current)
                total = sum.partialValue
                complete = complete && !sum.overflow
                if let old = baseline?.streams[id]?.counts[field],
                    field == "packetsLost" || current >= old
                {
                    let change = current.subtractingReportingOverflow(old)
                    let sum = delta.addingReportingOverflow(change.partialValue)
                    delta = sum.partialValue
                    deltaComplete = deltaComplete && !change.overflow && !sum.overflow
                } else {
                    deltaComplete = false
                }
            }
            if complete { snapshot.totals[field] = total }
            if deltaComplete { snapshot.deltas[field] = delta }
        }
        return snapshot
    }
}

/// M137 原样导出估计的媒体播放 NTP 毫秒；此时钟独立于本地 Metal 实际呈现。
struct StreamingSDKPlayoutClocks: Equatable, Sendable {
    var audioStreamCount = 0
    var videoStreamCount = 0
    var audioTimestampMilliseconds: Double?
    var videoTimestampMilliseconds: Double?

    mutating func observe(kind: String, values: [String: NSObject]) {
        let observed = StreamingAudioPlayoutCounters.finiteNonnegative(
            values["estimatedPlayoutTimestamp"])
        let timestamp = observed.flatMap { $0 > 0 ? $0 : nil }
        if kind == "audio" {
            audioStreamCount += 1
            audioTimestampMilliseconds = audioStreamCount == 1 ? timestamp : nil
        } else if kind == "video" {
            videoStreamCount += 1
            videoTimestampMilliseconds = videoStreamCount == 1 ? timestamp : nil
        }
    }

    func tracePayload() -> [String: IOSRuntimeTraceValue] {
        let state: String
        if audioStreamCount > 1 || videoStreamCount > 1 {
            state = "ambiguousStreams"
        } else if audioTimestampMilliseconds != nil && videoTimestampMilliseconds != nil {
            state = "bothObserved"
        } else if audioTimestampMilliseconds != nil {
            state = "audioOnly"
        } else if videoTimestampMilliseconds != nil {
            state = "videoOnly"
        } else {
            state = "unavailable"
        }
        var offset: Double?
        if state == "bothObserved", let audioTimestampMilliseconds, let videoTimestampMilliseconds {
            let value = audioTimestampMilliseconds - videoTimestampMilliseconds
            if value.isFinite { offset = value }
        }
        return [
            "sdkPlayoutClockReference": .string("libwebrtcEstimatedMediaNtpMilliseconds"),
            "sdkPlayoutClockState": .string(state),
            "audioEstimatedPlayoutTimestampMs": audioTimestampMilliseconds.map(
                IOSRuntimeTraceValue.double) ?? .null,
            "videoEstimatedPlayoutTimestampMs": videoTimestampMilliseconds.map(
                IOSRuntimeTraceValue.double) ?? .null,
            "sdkAudioMinusVideoPlayoutMs": offset.map(IOSRuntimeTraceValue.double) ?? .null,
        ]
    }
}
