import Foundation
enum MobileColorPreset: String, CaseIterable, Identifiable {
    case standard, clear, soft
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: "标准"
        case .clear: "清晰"
        case .soft: "柔和"
        }
    }
    var values: (Double, Double, Double) {
        switch self {
        case .standard: (100, 100, 100)
        case .clear: (105, 105, 100)
        case .soft: (96, 96, 102)
        }
    }
}

enum MobileFrameInterpolationBackend: String, Codable, CaseIterable, Identifiable, Sendable {
    case metalFX, rifeMetal
    var id: String { rawValue }
    var title: String {
        switch self {
        case .metalFX: "MetalFX（Metal 4）"
        case .rifeMetal: "RIFE Metal"
        }
    }
    var traceCode: String { self == .metalFX ? "metalFXMetal4" : "rifeMetal" }
}

struct MobilePicturePreferences: Codable, Equatable, Sendable {
    var compatibilityMode = false
    var superResolution = false
    var debanding = false
    var frameInterpolation = false
    var frameInterpolationBackend = MobileFrameInterpolationBackend.metalFX
    var sharpness = 0
    var saturation = 100.0
    var contrast = 100.0
    var brightness = 100.0

    var colorPreset: MobileColorPreset? {
        MobileColorPreset.allCases.first {
            let v = $0.values
            return saturation == v.0 && contrast == v.1 && brightness == v.2
        }
    }

    mutating func apply(_ preset: MobileColorPreset) {
        (saturation, contrast, brightness) = preset.values
    }

    func normalized() -> Self {
        var value = self
        value.sharpness = sharpness <= 0 ? 0 : sharpness <= 2 ? 1 : 3
        value.saturation = Self.color(saturation)
        value.contrast = Self.color(contrast)
        value.brightness = Self.color(brightness)
        return value
    }

    private static func color(_ value: Double) -> Double {
        value.isFinite ? min(200, max(0, value.rounded())) : 100
    }
}

extension MobilePicturePreferences {
    init(from decoder: any Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        compatibilityMode = try values.decodeIfPresent(Bool.self, forKey: .compatibilityMode)
            ?? compatibilityMode
        superResolution = try values.decodeIfPresent(Bool.self, forKey: .superResolution)
            ?? superResolution
        debanding = try values.decodeIfPresent(Bool.self, forKey: .debanding) ?? debanding
        frameInterpolation = try values.decodeIfPresent(Bool.self, forKey: .frameInterpolation)
            ?? frameInterpolation
        frameInterpolationBackend = try values.decodeIfPresent(
            MobileFrameInterpolationBackend.self, forKey: .frameInterpolationBackend)
            ?? frameInterpolationBackend
        sharpness = try values.decodeIfPresent(Int.self, forKey: .sharpness) ?? sharpness
        saturation = try values.decodeIfPresent(Double.self, forKey: .saturation) ?? saturation
        contrast = try values.decodeIfPresent(Double.self, forKey: .contrast) ?? contrast
        brightness = try values.decodeIfPresent(Double.self, forKey: .brightness) ?? brightness
    }
}


enum IOSRuntimeTraceValue: Codable, Equatable, Sendable {
    case string(String)
    case integer(Int64)
    case double(Double)
    case bool(Bool)
    case array([IOSRuntimeTraceValue])
    case object([String: IOSRuntimeTraceValue])
    case null

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([IOSRuntimeTraceValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: IOSRuntimeTraceValue].self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

extension IOSRuntimeTraceValue: ExpressibleByStringLiteral {
    init(stringLiteral value: String) {
        self = .string(value)
    }
}

extension IOSRuntimeTraceValue: ExpressibleByIntegerLiteral {
    init(integerLiteral value: Int64) {
        self = .integer(value)
    }
}

extension IOSRuntimeTraceValue: ExpressibleByFloatLiteral {
    init(floatLiteral value: Double) {
        self = .double(value)
    }
}

extension IOSRuntimeTraceValue: ExpressibleByBooleanLiteral {
    init(booleanLiteral value: Bool) {
        self = .bool(value)
    }
}


struct StreamingBoundedRing<Element: Sendable>: Sendable {
    private var storage: [Element?]
    private var head = 0
    private(set) var count = 0
    let capacity: Int

    init(capacity: Int) {
        self.capacity = max(1, capacity)
        storage = Array(repeating: nil, count: max(1, capacity))
    }

    var first: Element? { count > 0 ? storage[head] : nil }
    var last: Element? { count > 0 ? storage[(head + count - 1) % capacity] : nil }

    @discardableResult
    mutating func append(_ value: Element) -> Element? {
        let discarded = count == capacity ? removeFirst() : nil
        storage[(head + count) % capacity] = value
        count += 1
        return discarded
    }

    @discardableResult
    mutating func removeFirst() -> Element? {
        guard count > 0 else { return nil }
        let value = storage[head]
        storage[head] = nil
        head = (head + 1) % capacity
        count -= 1
        return value
    }

    mutating func removeAll() {
        while count > 0 { removeFirst() }
        head = 0
    }

    func values(maximumCount: Int = .max) -> [Element] {
        (0..<min(count, maximumCount)).compactMap { storage[(head + $0) % capacity] }
    }

    func forEach(maximumCount: Int = .max, _ consume: (Element) -> Void) {
        for index in 0..<min(count, maximumCount) {
            if let value = storage[(head + index) % capacity] { consume(value) }
        }
    }
}

enum StreamingFrameInterpolationPolicy {
    static let sourceSize = SIMD2<Int>(1280, 720)
    static let outputSize = SIMD2<Int>(1920, 1080)

    static func accepts(width: Int, height: Int) -> Bool {
        SIMD2(width, height) == sourceSize
    }

    static func enhancementSize(
        width: Int, height: Int, enabled: Bool, compatibilityMode: Bool
    ) -> SIMD2<Int>? {
        enabled && !compatibilityMode && accepts(width: width, height: height) ? outputSize : nil
    }
}

struct StreamingFrameInterpolationCadence {
    private var matchingIntervals = 0

    mutating func observe(previous: UInt32, current: UInt32, arrivalIntervalMs: Double) -> Bool {
        let ticks = current &- previous
        // 视频 RTP 时钟为 90 kHz。连续三段接近 30 FPS，避开 60 FPS 的偶发缺帧。
        guard (2_700...3_300).contains(ticks),
            abs(arrivalIntervalMs - Double(ticks) / 90) <= 12
        else {
            matchingIntervals = 0
            return false
        }
        matchingIntervals = min(3, matchingIntervals + 1)
        return matchingIntervals == 3
    }
}

struct StreamingFrameInterpolationDeadline: Sendable {
    let sourceID: UInt64
    let atMs: Double

    init(sourceID: UInt64, arrivalMs: Double) {
        self.sourceID = sourceID
        atMs = arrivalMs + 14
    }

    func allows(_ candidateID: UInt64?, nowMs: Double) -> Bool {
        candidateID == sourceID && nowMs < atMs
    }
}


import Foundation

struct StreamingFrameInterpolationTrace: Sendable {
    enum Reason: String, Sendable {
        case unsupportedDevice, displayUnavailable, sourceFormat, sourceSize, cadence, processorBusy
        case warmingUp, processorUnavailable, previousOriginalUnavailable, renderBusy
        case deadline, newerOriginal, processorResources, processorError, renderUnavailable
        case scopeChanged
    }

    enum Stage: String, Sendable {
        case processingQueue, colorConversion, motionEstimation, rifeProcessing, metalFXProcessing, outputCopy, sourceToReady
        case drawableAcquire, submitToPresent, targetOffset
    }

    struct Presentation: Equatable, Sendable {
        static let toleranceMs = 1.0

        let sourceFrameID: UInt64
        let targetAtMs: Double
        let submittedAtMs: Double
        let presentedAtMs: Double

        var offsetMs: Double { presentedAtMs - targetAtMs }
    }

    struct Preparation: Equatable, Sendable {
        enum Stage: String, Sendable {
            case configuration, sourcePixelFormat, pixelBufferPool, modelLoading, metal4Resources, warmingUp, ready
        }

        let width: Int
        let height: Int
        let pixelFormat: UInt32
        var backend = MobileFrameInterpolationBackend.rifeMetal
        var stage = Stage.configuration
        var supportedPixelFormats: [UInt32]?
        var maximumDimension: Int?
        var maximumPixelCount: Int?
        var statusCode: Int64?
        var errorDomain: String?

        func tracePayload() -> [String: IOSRuntimeTraceValue] {
            var payload: [String: IOSRuntimeTraceValue] = [
                "backend": .string(backend.traceCode),
                "qualityTier": .string(backend == .metalFX ? "native" : "balanced"),
                "motionSource": .string(backend == .metalFX ? "imagePyramidBlockMatching" : "rifeModel"),
                "depthSource": .string(backend == .metalFX ? "experimentalFlatPlane" : "unused"),
                "interpolationPhase": .double(0.5),
                "generatedPixelFormat": .string("BGRA"),
                "stage": .string(stage.rawValue),
                "sourceWidth": .integer(Int64(width)),
                "sourceHeight": .integer(Int64(height)),
                "sourceFourCC": .string(Self.fourCC(pixelFormat)),
                "sourcePixelFormatCode": .integer(Int64(pixelFormat)),
            ]
            if let supportedPixelFormats {
                payload["supportedSourceFourCCs"] = .array(
                    supportedPixelFormats.prefix(16).map { .string(Self.fourCC($0)) })
            }
            if let maximumDimension { payload["maximumDimension"] = .integer(Int64(maximumDimension)) }
            if let maximumPixelCount { payload["maximumPixelCount"] = .integer(Int64(maximumPixelCount)) }
            if let statusCode { payload["statusCode"] = .integer(statusCode) }
            if let errorDomain { payload["errorDomain"] = .string(errorDomain) }
            return payload
        }

        private static func fourCC(_ code: UInt32) -> String {
            let bytes = [
                UInt8(truncatingIfNeeded: code >> 24), UInt8(truncatingIfNeeded: code >> 16),
                UInt8(truncatingIfNeeded: code >> 8), UInt8(truncatingIfNeeded: code),
            ]
            guard bytes.allSatisfy({ (0x20...0x7e).contains($0) }) else {
                return String(format: "0x%08X", code)
            }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    enum Event: Sendable {
        case backendSelected(MobileFrameInterpolationBackend)
        case processingFailed(code: Int64, domain: String)
        case skipped(Reason), discarded(Reason)
        case attempted, submitted, drawableUnavailable, gpuFailure, missingPresentationTime
        case prepared(Preparation)
        case ready(Double)
        case timing(Stage, Double)
        case presented(Presentation)
    }

    struct Timing: Equatable, Sendable {
        let sampleCount: Int
        let p95Ms: Double
        let p99Ms: Double

        init?(_ samples: [Double]) {
            let ordered = samples.sorted()
            guard !ordered.isEmpty else { return nil }
            sampleCount = ordered.count
            p95Ms = ordered[Int(ceil(Double(ordered.count) * 0.95)) - 1]
            p99Ms = ordered[Int(ceil(Double(ordered.count) * 0.99)) - 1]
        }
    }

    struct Snapshot: Equatable, Sendable {
        var attemptedCount: Int64 = 0
        var readyCount: Int64 = 0
        var submittedCount: Int64 = 0
        var presentedCount: Int64 = 0
        var onTimePresentCount: Int64 = 0
        var drawableUnavailableCount: Int64 = 0
        var gpuFailureCount: Int64 = 0
        var missingPresentationTimeCount: Int64 = 0
        var skipped: [Reason: Int64] = [:]
        var discarded: [Reason: Int64] = [:]
        var timings: [Stage: Timing] = [:]
        var lastPresentation: Presentation?
        var lastPreparation: Preparation?
        var preparationCount: Int64 = 0
        var backend = MobileFrameInterpolationBackend.rifeMetal
        var lastProcessingErrorCode: Int64?
        var lastProcessingErrorDomain: String?

        func tracePayload() -> [String: IOSRuntimeTraceValue] {
            func counts(_ values: [Reason: Int64]) -> IOSRuntimeTraceValue {
                .object(Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, .integer($0.value)) }))
            }

            var payload: [String: IOSRuntimeTraceValue] = [
                "backend": .string(backend.traceCode),
                "sourceRequirement": .string("1280x720@approximately30FPS"),
                "attemptedCount": .integer(attemptedCount),
                "readyCount": .integer(readyCount),
                "submittedCount": .integer(submittedCount),
                "presentedCount": .integer(presentedCount),
                "onTimePresentCount": .integer(onTimePresentCount),
                "onTimeOfAttemptRatio": attemptedCount > 0
                    ? .double(Double(onTimePresentCount) / Double(attemptedCount)) : .null,
                "drawableUnavailableCount": .integer(drawableUnavailableCount),
                "gpuFailureCount": .integer(gpuFailureCount),
                "missingPresentationTimeCount": .integer(missingPresentationTimeCount),
                "skippedByReason": counts(skipped),
                "discardedBeforeSubmitByReason": counts(discarded),
                "targetSource": .string("previousOriginalPresentPlusNominal60HzInterval"),
                "onTimeToleranceMs": .double(Presentation.toleranceMs),
                "timings": .object(Dictionary(uniqueKeysWithValues: timings.map { stage, timing in
                    (
                        stage.rawValue,
                        .object([
                            "sampleCount": .integer(Int64(timing.sampleCount)),
                            "p95Ms": .double(timing.p95Ms),
                            "p99Ms": .double(timing.p99Ms),
                        ])
                    )
                })),
            ]
            if let lastPresentation {
                payload["lastPresentation"] = .object([
                    "sourceFrameId": .integer(Int64(clamping: lastPresentation.sourceFrameID)),
                    "targetAtMonotonicMs": .double(lastPresentation.targetAtMs),
                    "submittedAtMonotonicMs": .double(lastPresentation.submittedAtMs),
                    "presentedAtMonotonicMs": .double(lastPresentation.presentedAtMs),
                    "targetOffsetMs": .double(lastPresentation.offsetMs),
                ])
            }
            if let lastProcessingErrorCode, let lastProcessingErrorDomain {
                payload["lastProcessingError"] = .object([
                    "code": .integer(lastProcessingErrorCode), "domain": .string(lastProcessingErrorDomain),
                ])
            }
            if let lastPreparation {
                payload["lastPreparation"] = .object(lastPreparation.tracePayload())
                payload["preparationCount"] = .integer(preparationCount)
            }
            return payload
        }
    }

    var snapshot = Snapshot()
    private var samples: [Stage: StreamingBoundedRing<Double>] = [:]

    mutating func record(_ event: Event) {
        switch event {
        case .backendSelected(let backend): snapshot.backend = backend
        case .processingFailed(let code, let domain):
            snapshot.lastProcessingErrorCode = code
            snapshot.lastProcessingErrorDomain = domain
        case .skipped(let reason): snapshot.skipped[reason, default: 0] += 1
        case .discarded(let reason): snapshot.discarded[reason, default: 0] += 1
        case .attempted: snapshot.attemptedCount += 1
        case .prepared(let result):
            snapshot.preparationCount += 1
            snapshot.lastPreparation = result
            snapshot.backend = result.backend
        case .ready(let ageMs):
            snapshot.readyCount += 1
            recordTiming(.sourceToReady, ageMs)
        case .submitted: snapshot.submittedCount += 1
        case .drawableUnavailable: snapshot.drawableUnavailableCount += 1
        case .gpuFailure: snapshot.gpuFailureCount += 1
        case .missingPresentationTime: snapshot.missingPresentationTimeCount += 1
        case .timing(let stage, let ms): recordTiming(stage, ms)
        case .presented(let sample):
            snapshot.presentedCount += 1
            if sample.offsetMs <= Presentation.toleranceMs { snapshot.onTimePresentCount += 1 }
            if sample.presentedAtMs >= (snapshot.lastPresentation?.presentedAtMs ?? 0) {
                snapshot.lastPresentation = sample
            }
            recordTiming(.submitToPresent, sample.presentedAtMs - sample.submittedAtMs)
            recordTiming(.targetOffset, sample.offsetMs)
        }
    }

    private mutating func recordTiming(_ stage: Stage, _ ms: Double) {
        guard ms.isFinite, stage == .targetOffset || ms >= 0 else { return }
        samples[stage, default: .init(capacity: 120)].append(ms)
    }

    func timingSamples() -> [Stage: [Double]] { samples.mapValues { $0.values() } }
}


let old = try JSONDecoder().decode(MobilePicturePreferences.self, from: Data("{\"frameInterpolation\":true,\"superResolution\":false}".utf8))
precondition(old.frameInterpolation && old.frameInterpolationBackend == .metalFX && !old.superResolution)
var picture=old;picture.frameInterpolationBackend = .rifeMetal
let restored = try JSONDecoder().decode(MobilePicturePreferences.self,from:JSONEncoder().encode(picture))
precondition(restored == picture)
var t=StreamingFrameInterpolationTrace();t.record(.backendSelected(.metalFX))
precondition(t.snapshot.tracePayload()["backend"] == .string("metalFXMetal4"))
var p=StreamingFrameInterpolationTrace.Preparation(width:1280,height:720,pixelFormat:0x34323066,backend:.metalFX)
p.stage = .metal4Resources;t.record(.prepared(p));t.record(.processingFailed(code:7,domain:"StreamingMetal4Frame"))
precondition(p.tracePayload()["qualityTier"] == .string("native"))
precondition(p.tracePayload()["motionSource"] == .string("imagePyramidBlockMatching"))
precondition(p.tracePayload()["depthSource"] == .string("experimentalFlatPlane"))
precondition(t.snapshot.tracePayload()["lastProcessingError"] == .object(["code":.integer(7),"domain":.string("StreamingMetal4Frame")]))
t.record(.timing(.motionEstimation,2));t.record(.timing(.metalFXProcessing,4));t.record(.timing(.outputCopy,1))
precondition(t.timingSamples()[.metalFXProcessing] == [4])
precondition(StreamingFrameInterpolationPolicy.enhancementSize(width:1280,height:720,enabled:true,compatibilityMode:false) == SIMD2(1920,1080))
precondition(StreamingFrameInterpolationPolicy.enhancementSize(width:1280,height:720,enabled:true,compatibilityMode:true) == nil)
let d=StreamingFrameInterpolationDeadline(sourceID:5,arrivalMs:100)
precondition(d.allows(5,nowMs:113) && !d.allows(6,nowMs:113) && !d.allows(5,nowMs:114))
print("PASS: original JSON migration to MetalFX, RIFE persistence, native trace/planar-depth metadata, timing/error payload, fixed 1080p/compatibility/deadline")
