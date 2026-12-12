import CoreVideo
import Foundation
@preconcurrency import Metal
import XCTest

@testable import XBXRC

private final class ExecutionValueBox<Value: Sendable>: Sendable {
    private let lock = NSLock()
    private nonisolated(unsafe) var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func update(_ body: (inout Value) -> Void) { lock.withLock { body(&value) } }
}

private final class InputWireRecorder: Sendable {
    private let lock = NSLock()
    private nonisolated(unsafe) var accepted: [Data] = []
    private nonisolated(unsafe) var failedA = false
    private nonisolated(unsafe) var aAttempts = 0
    private let completed: @Sendable () -> Void

    init(completed: @escaping @Sendable () -> Void) { self.completed = completed }
    func send(_ data: Data) -> Bool {
        let result: (accepted: Bool, complete: Bool) = lock.withLock {
            let mask = data.count >= 18 ? UInt16(data[16]) | UInt16(data[17]) << 8 : 0
            if mask == 16 {
                aAttempts += 1
                if !failedA {
                    failedA = true
                    return (false, false)
                }
            }
            accepted.append(data)
            return (true, accepted.count == 3)
        }
        if result.complete { completed() }
        return result.accepted
    }
    var packets: [Data] { lock.withLock { accepted } }
    var failedPressRetried: Bool { lock.withLock { aAttempts == 2 } }
}

@MainActor
final class StreamingExecutionTests: XCTestCase {
    private func warmPipeline(
        _ scheduler: inout StreamingPresentationScheduler, refreshHz: Int = 120,
        baseAgeMs: Double = 32
    ) throws {
        for index in 0..<8 {
            let arrival = 10 + Double(index) * 35
            _ = scheduler.updateDisplay(
                .init(
                    epoch: 1, sampledAtMs: arrival,
                    nextDisplayAtMs: arrival + 1_000 / Double(refreshHz),
                    intervalMs: 1_000 / Double(refreshHz),
                    sampleCount: 8, maximumHz: 120), at: arrival, profile: .balanced)
            let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
            let ticket = try XCTUnwrap(
                scheduler.commit(
                    reservation, kind: .original,
                    sourceID: UInt64(10_000 + index),
                    timing: .init(
                        targetMs: arrival + baseAgeMs, requestedMs: arrival + baseAgeMs - 18),
                    submittedMs: arrival, deliveredAtMs: arrival, baselineEligible: true))
            scheduler.completed(ticket, succeeded: true, atMs: arrival + 2)
            scheduler.presented(ticket, atMs: arrival + baseAgeMs)
        }
    }

    func testPipelineRetiredEpochReleasesResourcesAndIsolatesCosts() throws {
        var scheduler = StreamingPresentationScheduler()
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let old = try XCTUnwrap(
            scheduler.commit(
                reservation, kind: .original, sourceID: 1,
                timing: .init(targetMs: 130, requestedMs: 112), submittedMs: 100,
                deliveredAtMs: 100, baselineEligible: true))
        scheduler.updateFormat(epoch: 2)
        XCTAssertFalse(scheduler.acceptsCost(old))
        scheduler.completed(old, succeeded: true, atMs: 105)
        XCTAssertTrue(scheduler.presented(old, atMs: 130))
        XCTAssertEqual(scheduler.snapshot, .init())
        XCTAssertFalse(scheduler.hasBaseline)
        XCTAssertEqual(scheduler.pipelineSnapshot.retiredBudgetPresentCount, 1)
        XCTAssertEqual(scheduler.pipelineSnapshot.baselineSampleCount, 0)
        XCTAssertEqual(scheduler.clock.sampleCount, 0)
    }

    func testPipelineClockFreshnessPreservesBaselineAndPresentationTicket() throws {
        var scheduler = StreamingPresentationScheduler()
        try warmPipeline(&scheduler)
        let clock = StreamingDisplayClockSnapshot(
            epoch: 1, sampledAtMs: 500, nextDisplayAtMs: 508.333,
            intervalMs: 8.333, sampleCount: 8, maximumHz: 120)
        XCTAssertFalse(scheduler.updateDisplay(clock, at: 500, profile: .balanced))
        let budgetEpoch = scheduler.pipelineSnapshot.budgetEpoch
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let ticket = try XCTUnwrap(
            scheduler.commit(
                reservation, kind: .original, sourceID: 1,
                timing: .init(targetMs: 532, requestedMs: 514), submittedMs: 500,
                deliveredAtMs: 500, baselineEligible: true))
        scheduler.completed(ticket, succeeded: true, atMs: 502)
        XCTAssertFalse(scheduler.updateDisplay(clock, at: 800, profile: .balanced))
        XCTAssertEqual(scheduler.actualRefreshHz, 0)
        XCTAssertEqual(scheduler.pipelineSnapshot.confirmedRefreshHz, 120)
        XCTAssertEqual(scheduler.pipelineSnapshot.clockSampleAgeMs, 300)
        XCTAssertEqual(scheduler.pipelineSnapshot.budgetEpoch, budgetEpoch)
        XCTAssertTrue(scheduler.hasBaseline)
        _ = scheduler.schedule(
            sourceID: 2, timestamp: 3_000, mode: .fps30To60,
            arrivalMs: 800, generationBudgetMs: 8, originalGpuBudgetMs: 2)
        XCTAssertFalse(scheduler.canStartGeneration)
        XCTAssertEqual(scheduler.pipelineSnapshot.state, "clock-unavailable")
        XCTAssertEqual(scheduler.originalWaitMs(for: 2, nowMs: 800), 0)
        XCTAssertTrue(scheduler.presented(ticket, atMs: 532))
        XCTAssertTrue(scheduler.acceptsCost(ticket))
        XCTAssertEqual(scheduler.snapshot, .init())
        var recovered = clock
        recovered.sampledAtMs = 810
        XCTAssertFalse(scheduler.updateDisplay(recovered, at: 810, profile: .balanced))
        _ = scheduler.schedule(
            sourceID: 3, timestamp: 6_000, mode: .fps30To60,
            arrivalMs: 810, generationBudgetMs: 8, originalGpuBudgetMs: 2)
        XCTAssertTrue(scheduler.hasOriginalPlan(3))
        XCTAssertEqual(scheduler.pipelineSnapshot.baselineFrozenAgeMs, 32)
        XCTAssertEqual(scheduler.pipelineSnapshot.baselineSampleCount, 8)
        XCTAssertEqual(scheduler.pipelineSnapshot.budgetEpoch, budgetEpoch)
    }

    func testPipelineConfirmedRefreshAndProfileRetireBudgetPreservingActualPresent() throws {
        for changeProfile in [false, true] {
            var scheduler = StreamingPresentationScheduler()
            try warmPipeline(&scheduler)
            let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
            let ticket = try XCTUnwrap(
                scheduler.commit(
                    reservation, kind: .original, sourceID: 1,
                    timing: .init(targetMs: 532, requestedMs: 514), submittedMs: 500,
                    deliveredAtMs: 500, baselineEligible: true))
            let budgetEpoch = scheduler.pipelineSnapshot.budgetEpoch
            let lastClientAge = scheduler.pipelineSnapshot.clientAgeMs
            XCTAssertTrue(
                scheduler.updateDisplay(
                    .init(
                        epoch: 1, sampledAtMs: 510, nextDisplayAtMs: 526.667,
                        intervalMs: changeProfile ? 8.333 : 16.667,
                        sampleCount: 8, maximumHz: 120),
                    at: 510, profile: changeProfile ? .smooth : .balanced))
            XCTAssertGreaterThan(scheduler.pipelineSnapshot.budgetEpoch, budgetEpoch)
            XCTAssertFalse(scheduler.acceptsCost(ticket))
            scheduler.completed(ticket, succeeded: true, atMs: 502)
            XCTAssertTrue(scheduler.presented(ticket, atMs: 534))
            XCTAssertEqual(scheduler.pipelineSnapshot.retiredBudgetPresentCount, 1)
            XCTAssertEqual(scheduler.pipelineSnapshot.baselineSampleCount, 0)
            XCTAssertEqual(scheduler.clock.sampleCount, 0)
            XCTAssertEqual(scheduler.pipelineSnapshot.clientAgeMs, lastClientAge)
            XCTAssertEqual(scheduler.snapshot, .init())
            XCTAssertFalse(scheduler.presented(ticket, atMs: 532))
        }
    }

    func testPipelineRetiredScopeAndInvalidTimeHaveSeparateCounters() throws {
        var scheduler = StreamingPresentationScheduler()
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let ticket = try XCTUnwrap(
            scheduler.commit(
                reservation, kind: .original, sourceID: 1,
                timing: .init(targetMs: 30, requestedMs: 12), submittedMs: 2))
        scheduler.reset()
        XCTAssertFalse(scheduler.presented(ticket, atMs: 30))
        scheduler.completed(ticket, succeeded: true, atMs: 4)
        XCTAssertEqual(scheduler.pipelineSnapshot.retiredScopePresentCount, 1)
        XCTAssertEqual(scheduler.pipelineSnapshot.invalidPresentationTimeCount, 0)
        let current = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let invalid = try XCTUnwrap(
            scheduler.commit(
                current, kind: .original, sourceID: 2,
                timing: .init(targetMs: 60, requestedMs: 42), submittedMs: 32))
        scheduler.completed(invalid, succeeded: true, atMs: 34)
        XCTAssertFalse(scheduler.presented(invalid, atMs: nil))
        XCTAssertEqual(scheduler.pipelineSnapshot.invalidPresentationTimeCount, 1)
        XCTAssertEqual(scheduler.snapshot, .init())
    }

    func testPipelineFormatChangeRenewsAcquiredDrawableWithoutRetry() throws {
        var scheduler = StreamingPresentationScheduler()
        let old = try XCTUnwrap(scheduler.reserveDrawable(capacity: 2))
        scheduler.updateFormat(epoch: 2)
        let current = try XCTUnwrap(scheduler.renewAcquisition(old))
        XCTAssertEqual(current.identifier, old.identifier)
        XCTAssertNotEqual(current.generation, old.generation)
        let ticket = try XCTUnwrap(
            scheduler.commit(
                current, kind: .original, sourceID: 2,
                timing: .init(targetMs: 10, requestedMs: 10), submittedMs: 1))
        scheduler.completed(ticket, succeeded: true, atMs: 3)
        scheduler.presented(ticket, atMs: 10)
        XCTAssertEqual(scheduler.snapshot, .init())
        scheduler.updateOriginalPolicy(generationConfigured: false, spatialConfigured: true)
        XCTAssertEqual(scheduler.pipelineSnapshot.state, "spatial-only")
        XCTAssertEqual(scheduler.pipelineSnapshot.clientAgeCapMs, 50)
    }

    func testPipelineDisplayClockUsesActualRateAndExpires() {
        let bridge = StreamingDisplayClockBridge()
        bridge.reset(maximumHz: 120)
        for index in 0..<3 {
            bridge.observe(
                timestampMs: 100 + Double(index) * 8.333, targetMs: 108.333 + Double(index) * 8.333)
        }
        XCTAssertEqual(bridge.snapshot.refreshHz(at: 125), 120)
        let epoch = bridge.snapshot.epoch
        for index in 0..<3 {
            bridge.observe(
                timestampMs: 150 + Double(index) * 16.667,
                targetMs: 166.667 + Double(index) * 16.667)
        }
        XCTAssertEqual(bridge.snapshot.refreshHz(at: 190), 60)
        XCTAssertGreaterThan(bridge.snapshot.epoch, epoch)
        XCTAssertEqual(bridge.snapshot.refreshHz(at: 500), 0)
    }

    func testPipelineCostWindowBoundsAndExpiresSamples() {
        var costs = StreamingPipelineCostWindow()
        for index in 0..<200 { costs.observe(3, at: Double(index) * 10) }
        costs.observe(.infinity, at: 2_000)
        XCTAssertEqual(costs.count, 32)
        XCTAssertEqual(costs.estimate(at: 2_000, initial: 8), 3)
        XCTAssertEqual(costs.estimate(at: 4_000, initial: 8), 8)
    }

    func testPipelineClockFreshnessUsesCallbackReceiptWithFuturePhysicalTimestamp() {
        let bridge = StreamingDisplayClockBridge()
        bridge.reset(maximumHz: 120)
        for index in 0..<3 {
            let received = 1_000 + Double(index) * 8.333
            bridge.observe(
                timestampMs: received + 0.819, targetMs: received + 9.152,
                receivedAtMs: received)
        }
        let snapshot = bridge.snapshot
        XCTAssertEqual(snapshot.refreshHz(at: snapshot.freshnessAtMs), 120)
        XCTAssertGreaterThan(snapshot.sampledAtMs, snapshot.freshnessAtMs)
        XCTAssertEqual(snapshot.refreshHz(at: snapshot.freshnessAtMs + 251), 0)
        XCTAssertEqual(snapshot.refreshHz(at: snapshot.freshnessAtMs - 1), 0)
    }

    func testPipelineCandidateCostEpochAndWorkSizeRejectOldEvidence() throws {
        var scheduler = StreamingPresentationScheduler()
        let old = StreamingPresentationScheduler.CandidateReceipt(
            budgetEpoch: scheduler.pipelineSnapshot.budgetEpoch, sourceID: 1,
            workHeight: scheduler.pipelineSnapshot.workHeight, maximumCostMs: 4)
        scheduler.updateFormat(epoch: 2)
        scheduler.observeCandidate(
            .init(receipt: old, ms: 1, gpuMs: 0.5, atMs: 100, reusedPyramid: true))
        let wrongSize = StreamingPresentationScheduler.CandidateReceipt(
            budgetEpoch: scheduler.pipelineSnapshot.budgetEpoch, sourceID: 1,
            workHeight: 540, maximumCostMs: 4)
        scheduler.observeCandidate(
            .init(receipt: wrongSize, ms: 1, gpuMs: 0.5, atMs: 100, reusedPyramid: true))
        XCTAssertEqual(scheduler.pipelineSnapshot.candidateCostDiscardCount, 2)
        XCTAssertEqual(scheduler.pipelineSnapshot.candidateWarmSampleCount, 0)
    }

    func testReviewPresentationClockLearnsEitherCallbackOrder() throws {
        var gpuFirst = StreamingPresentationScheduler()
        var displayFirst = StreamingPresentationScheduler()
        for index in 0..<3 {
            let at = 100 + Double(index) * 35
            for order in 0..<2 {
                var scheduler = order == 0 ? gpuFirst : displayFirst
                _ = scheduler.updateDisplay(
                    .init(
                        epoch: 1, sampledAtMs: at, nextDisplayAtMs: at + 8.333,
                        intervalMs: 8.333, sampleCount: 8, maximumHz: 120),
                    at: at, profile: .balanced)
                let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
                let ticket = try XCTUnwrap(
                    scheduler.commit(
                        reservation, kind: .original, sourceID: UInt64(index),
                        timing: .init(targetMs: at + 10, requestedMs: at), submittedMs: at))
                if order == 0 {
                    scheduler.completed(ticket, succeeded: true, atMs: at + 2)
                    XCTAssertTrue(scheduler.presented(ticket, atMs: at + 10))
                    gpuFirst = scheduler
                } else {
                    XCTAssertTrue(scheduler.presented(ticket, atMs: at + 10))
                    scheduler.completed(ticket, succeeded: true, atMs: at + 2)
                    displayFirst = scheduler
                }
                XCTAssertEqual(scheduler.snapshot, .init())
            }
        }
        XCTAssertEqual(gpuFirst.clock.sampleCount, 3)
        XCTAssertEqual(displayFirst.clock.sampleCount, 3)
        XCTAssertEqual(displayFirst.clock.advanceMs, gpuFirst.clock.advanceMs)
    }

    func testPipelineGovernorUsesWindowsAndThermalMemoryLimits() {
        var governor = StreamingEnhancementGovernor()
        XCTAssertEqual(governor.automaticWorkResolution, .p1080)
        for second in 0..<4 {
            governor.update(at: 100 + Double(second) * 1_000, thermalLevel: 0)
            for _ in 0..<60 { governor.observe(overBudget: true) }
        }
        XCTAssertEqual(governor.level, 1)
        XCTAssertFalse(governor.allowsGeneratedSR)
        governor.update(at: 4_100, thermalLevel: 1)
        XCTAssertEqual(governor.automaticWorkResolution, .p720)
        governor.update(at: 5_100, thermalLevel: 2)
        XCTAssertFalse(governor.mayGenerate(at: 5_100))
        governor.memoryPressure(at: 5_100)
        governor.update(at: 6_100, thermalLevel: 0)
        XCTAssertFalse(governor.mayGenerate(at: 6_100))
        XCTAssertTrue(governor.mayGenerate(at: 8_200))
        XCTAssertEqual(governor.automaticWorkResolution, .p540)
    }

    func testPipelineSpatialMemoryIncludesRetiredLeases() {
        let memory = StreamingSpatialMemoryBudget(capacity: 100)
        var original: StreamingSpatialMemoryLease? = memory.reserve(60)
        var generated: StreamingSpatialMemoryLease? = memory.reserve(40)
        XCTAssertNotNil(original)
        XCTAssertNotNil(generated)
        XCTAssertNil(memory.reserve(1))
        XCTAssertEqual(memory.allocatedBytes, 100)
        original = nil
        XCTAssertEqual(memory.allocatedBytes, 40)
        generated = nil
        XCTAssertEqual(memory.allocatedBytes, 0)
    }

    func testPipelineLatencyPolicyPersistenceAndBudget() throws {
        let legacy = try JSONDecoder().decode(MobilePicturePreferences.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.enhancementLatencyPolicy, .balanced)
        var value = legacy
        value.enhancementLatencyPolicy = .smooth
        XCTAssertEqual(
            try JSONDecoder().decode(
                MobilePicturePreferences.self, from: JSONEncoder().encode(value)),
            value)
        for fps in [60, 120] {
            for (index, policy) in MobileEnhancementLatencyPolicy.allCases.enumerated() {
                XCTAssertEqual(policy.fixedLookaheadMs(targetFPS: fps), Double(index + 1) * 1_000 / Double(fps), accuracy: 0.0001)
            }
        }
    }

    func testFrameInterpolationResolutionPreferenceAndOpticalFlowTrace() throws {
        var picture = try JSONDecoder().decode(
            MobilePicturePreferences.self,
            from: Data(
                "{\"frameInterpolation\":true,\"superResolution\":true,\"debanding\":true}".utf8))
        XCTAssertTrue(picture.frameInterpolation)
        XCTAssertTrue(picture.superResolution)
        XCTAssertTrue(picture.debanding)
        XCTAssertEqual(picture.frameInterpolationResolution, .p720)
        for option in MobileFrameInterpolationResolution.allCases {
            let saved = Data("{\"frameInterpolationResolution\":\(option.rawValue)}".utf8)
            let restored = try JSONDecoder().decode(MobilePicturePreferences.self, from: saved)
            XCTAssertEqual(restored.frameInterpolationResolution, option)
            picture.frameInterpolationResolution = option
            XCTAssertEqual(
                try JSONDecoder().decode(MobilePicturePreferences.self, from: JSONEncoder().encode(picture)),
                picture)
        }

        var trace = StreamingFrameInterpolationTrace()
        trace.record(.modeChanged(.fps60To120))
        trace.record(.generatedSuperResolutionDegraded(true))
        XCTAssertEqual(trace.snapshot.tracePayload()["engine"], .string("metalOpticalFlow"))
        XCTAssertEqual(trace.snapshot.tracePayload()["activeMode"], .string("60to120"))
        XCTAssertEqual(
            trace.snapshot.tracePayload()["generatedSuperResolutionDegraded"], .bool(true))

        var preparation = StreamingFrameInterpolationTrace.Preparation(
            width: 2_560, height: 1_440, workWidth: 1_280, workHeight: 720,
            pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        preparation.stage = .ready
        trace.record(.prepared(preparation))
        trace.record(.processingFailed(code: 10, domain: "StreamingOpticalFlowFrame"))
        XCTAssertEqual(
            preparation.tracePayload()["motionSource"],
            .string("nv12PyramidBidirectionalOpticalFlow"))
        XCTAssertEqual(preparation.tracePayload()["workWidth"], .integer(1_280))
        XCTAssertEqual(preparation.tracePayload()["workHeight"], .integer(720))
        XCTAssertEqual(
            trace.snapshot.tracePayload()["lastProcessingError"],
            .object([
                "code": .integer(10), "domain": .string("StreamingOpticalFlowFrame"),
            ]))
    }

    func testFrameInterpolationSupportsHighResSourcesAndClampsWorkResolution() {
        XCTAssertTrue(StreamingFrameInterpolationPolicy.accepts(width: 1_280, height: 720))
        XCTAssertTrue(StreamingFrameInterpolationPolicy.accepts(width: 1_920, height: 1_080))
        XCTAssertTrue(StreamingFrameInterpolationPolicy.accepts(width: 2_560, height: 1_440))
        XCTAssertFalse(StreamingFrameInterpolationPolicy.accepts(width: 1_281, height: 720))
        XCTAssertFalse(StreamingFrameInterpolationPolicy.accepts(width: 160, height: 90))

        XCTAssertEqual(
            StreamingFrameInterpolationPolicy.workSize(
                sourceWidth: 2_560, sourceHeight: 1_440, preference: .p720),
            SIMD2(1_280, 720))
        XCTAssertEqual(
            StreamingFrameInterpolationPolicy.workSize(
                sourceWidth: 1_920, sourceHeight: 1_080, preference: .p540),
            SIMD2(960, 540))
        XCTAssertEqual(
            StreamingFrameInterpolationPolicy.workSize(
                sourceWidth: 1_920, sourceHeight: 1_080, preference: .p1080),
            SIMD2(1_920, 1_080))
        // 源分辨率低于用户设定档位时保持源尺寸，不反向放大。
        XCTAssertEqual(
            StreamingFrameInterpolationPolicy.workSize(
                sourceWidth: 1_280, sourceHeight: 720, preference: .p1080),
            SIMD2(1_280, 720))
    }

    func testFrameInterpolationCadenceKeepsRTPModeDuringBatchDeliveryAndRefreshChanges() {
        for ticks: UInt32 in [3_000, 1_500] {
            var cadence = StreamingFrameInterpolationCadence()
            var timestamp = UInt32.max - 1_500
            var accepted = 0
            for index in 0..<300 {
                let previous = timestamp
                timestamp &+= ticks
                let interval = index.isMultiple(of: 2) ? 1.0 : Double(ticks) / 45.0 - 1
                if cadence.observe(
                    previous: previous, current: timestamp,
                    arrivalIntervalMs: interval, maxDisplayRefreshHz: 120) != nil
                {
                    accepted += 1
                }
            }
            XCTAssertEqual(accepted, 298)
            XCTAssertTrue(cadence.observation.deliveryIrregular)
            let mode = ticks == 3_000 ? StreamingFrameInterpolationMode.fps30To60 : .fps60To120
            XCTAssertEqual(cadence.observation.sourceMode, mode)
            let previous = timestamp
            timestamp &+= ticks
            let result = cadence.observe(
                previous: previous, current: timestamp,
                arrivalIntervalMs: 60, maxDisplayRefreshHz: 60)
            XCTAssertEqual(result, ticks == 3_000 ? mode : nil)
            if ticks == 1_500 {
                XCTAssertEqual(cadence.observation.reason, .displayRateInsufficient)
                XCTAssertEqual(
                    cadence.observe(
                        previous: timestamp, current: timestamp &+ ticks,
                        arrivalIntervalMs: 1, maxDisplayRefreshHz: 120), mode)
            }
        }
    }

    func testFrameInterpolationCadencePreservesModeAcrossGapsAndConfirmsSustainedSwitch() {
        var cadence = StreamingFrameInterpolationCadence()
        var timestamp: UInt32 = 0
        func advance(_ ticks: UInt32) -> StreamingFrameInterpolationMode? {
            let previous = timestamp
            timestamp &+= ticks
            return cadence.observe(
                previous: previous, current: timestamp,
                arrivalIntervalMs: Double(ticks) / 90, maxDisplayRefreshHz: 120)
        }
        for _ in 0..<8 { _ = advance(1_500) }
        XCTAssertNil(advance(3_000))
        XCTAssertEqual(cadence.observation.sourceMode, .fps60To120)
        XCTAssertEqual(cadence.observation.reason, .sourceGap)
        XCTAssertEqual(advance(1_500), .fps60To120)
        for _ in 0..<8 { _ = advance(1_500) }
        for _ in 0..<5 { XCTAssertNil(advance(3_000)) }
        XCTAssertEqual(advance(3_000), .fps30To60)
        for _ in 0..<8 { _ = advance(3_000) }
        for _ in 0..<5 { XCTAssertNil(advance(1_500)) }
        XCTAssertEqual(advance(1_500), .fps60To120)
    }

    func testFrameInterpolationCadenceRebaselinesDiscontinuityAndPreservesDuplicateHistory() {
        var cadence = StreamingFrameInterpolationCadence()
        var timestamp: UInt32 = UInt32.max - 1_500
        for _ in 0..<3 {
            let previous = timestamp
            timestamp &+= 3_000
            _ = cadence.observe(
                previous: previous, current: timestamp,
                arrivalIntervalMs: 33, maxDisplayRefreshHz: 60)
        }
        XCTAssertEqual(cadence.observation.sourceMode, .fps30To60)
        XCTAssertNil(
            cadence.observe(
                previous: timestamp, current: timestamp,
                arrivalIntervalMs: 1, maxDisplayRefreshHz: 60))
        XCTAssertEqual(cadence.observation.reason, .clockDuplicate)
        XCTAssertEqual(cadence.observation.sourceMode, .fps30To60)
        XCTAssertEqual(
            cadence.observe(
                previous: timestamp, current: timestamp &+ 3_000,
                arrivalIntervalMs: 1, maxDisplayRefreshHz: 60), .fps30To60)
        XCTAssertNil(
            cadence.observe(
                previous: timestamp, current: timestamp &- 1,
                arrivalIntervalMs: 33, maxDisplayRefreshHz: 60))
        XCTAssertEqual(cadence.observation.reason, .clockDiscontinuity)
        XCTAssertNil(cadence.observation.sourceMode)
        XCTAssertEqual(cadence.observation.votes30, 0)
    }

    func testInterpolationTraceSeparatesSourceHistoryCadenceAndWorkBudget() throws {
        var cadence = StreamingFrameInterpolationCadence()
        var trace = StreamingFrameInterpolationTrace()
        for index in 0..<4 {
            _ = cadence.observe(
                previous: UInt32(index * 3_000), current: UInt32((index + 1) * 3_000),
                arrivalIntervalMs: 1, maxDisplayRefreshHz: 60)
            trace.record(.cadenceObserved(cadence.observation))
        }
        trace.record(
            .sourceChanged(
                .init(
                    width: 1_280, height: 720,
                    workWidth: 1_280, workHeight: 720, pixelFormatCode: 875_704_422,
                    rotationDegrees: 0)))
        trace.record(.skipped(.historyChanged))
        XCTAssertEqual(trace.snapshot.activeMode, .fps30To60)
        XCTAssertEqual(trace.snapshot.cadenceObservationCount, 4)
        XCTAssertEqual(trace.snapshot.cadenceEligibleCount, 2)
        XCTAssertEqual(trace.snapshot.cadenceRejected[.modeLearning], 2)
        XCTAssertEqual(trace.snapshot.deliveryIrregularCount, 4)
        XCTAssertEqual(trace.snapshot.currentSource?.height, 720)
        XCTAssertEqual(trace.snapshot.sourceChangeCount, 1)
        XCTAssertEqual(trace.timingSamples()[.deliveryInterval], [1, 1, 1, 1])
        trace.record(.timing(.candidateTotal, 12))
        trace.record(
            .prepared(
                .init(
                    width: 1_920, height: 1_080,
                    workWidth: 1_920, workHeight: 1_080, pixelFormat: 875_704_422)))
        XCTAssertNil(trace.timingSamples()[.candidateTotal])
        XCTAssertEqual(trace.snapshot.timingRevision, 1)
        let required = StreamingFrameInterpolationBudget.requiredMilliseconds(
            workHeight: 1_080, candidateP95Ms: 4, drawableAcquireP95Ms: 2)
        XCTAssertEqual(required, 6.25)
        trace.record(.budgetConsidered(.init(remainingMs: 5, requiredMs: required)))
        trace.record(.skipped(.budgetInsufficient))
        XCTAssertEqual(trace.snapshot.skipped[.budgetInsufficient], 1)
        XCTAssertEqual(trace.snapshot.lastBudget?.remainingMs, 5)
        XCTAssertEqual(trace.snapshot.tracePayload()["sourceChangeCount"], .integer(1))
        XCTAssertNotNil(trace.snapshot.tracePayload()["cadence"])
        XCTAssertNotNil(trace.snapshot.tracePayload()["candidateBudget"])
        trace.record(.timing(.candidateTotal, 20), atMs: 100)
        trace.snapshot.timings[.candidateTotal] = .init([20])
        trace.record(.timing(.drawableAcquire, 2), atMs: 900)
        trace.snapshot.timings[.drawableAcquire] = .init([2])
        trace.expireStaleBudgetSamples(atMs: 1_101)
        XCTAssertNil(trace.timingSamples()[.candidateTotal])
        XCTAssertNil(trace.snapshot.timings[.candidateTotal])
        XCTAssertEqual(trace.snapshot.timings[.drawableAcquire]?.p95Ms, 2)
        XCTAssertEqual(trace.snapshot.timingRevision, 2)
        trace.expireStaleBudgetSamples(atMs: 1_901)
        XCTAssertNil(trace.timingSamples()[.drawableAcquire])
        XCTAssertNil(trace.snapshot.timings[.drawableAcquire])
        XCTAssertEqual(
            StreamingFrameInterpolationBudget.requiredMilliseconds(
                workHeight: 1_080, candidateP95Ms: nil, drawableAcquireP95Ms: nil), 6.25)
        trace.record(.cadenceReset)
        XCTAssertNil(trace.snapshot.activeMode)
        XCTAssertNil(trace.snapshot.cadenceObservation)
        XCTAssertNil(trace.snapshot.lastBudget)
        XCTAssertEqual(trace.snapshot.cadenceObservationCount, 4)
    }

    func testInterpolationPairingRequiresSubmittedIdentityAndOrderedTarget() {
        let missing = StreamingFrameInterpolationPairing(
            previousID: 3, submitted: nil, generatedTargetMs: 120)
        XCTAssertEqual(missing.rejection, .previousOriginalIdentityMismatch)
        let replaced = StreamingFrameInterpolationPairing(
            previousID: 3, submitted: .init(id: 2, targetMs: 100), generatedTargetMs: 120)
        XCTAssertEqual(replaced.rejection, .previousOriginalIdentityMismatch)
        let unordered = StreamingFrameInterpolationPairing(
            previousID: 3, submitted: .init(id: 3, targetMs: 120), generatedTargetMs: 120)
        XCTAssertEqual(unordered.rejection, .previousOriginalTargetUnordered)
        let admitted = StreamingFrameInterpolationPairing(
            previousID: 3, submitted: .init(id: 3, targetMs: 100), generatedTargetMs: 120)
        XCTAssertNil(admitted.rejection)
    }

    func testInterpolationPresentationClockLearnsSharedDelayAndRejectsLongTail() {
        var clock = StreamingFrameInterpolationPresentationClock()
        for index in 0..<12 {
            let requested = Double(index) * 33
            clock.observe(requestedAtMs: requested, presentedAtMs: requested + 16)
        }
        XCTAssertEqual(clock.sampleCount, 8)
        XCTAssertEqual(clock.advanceMs(for: .fps30To60), 16, accuracy: 0.001)
        XCTAssertEqual(clock.advanceMs(for: .fps60To120), 16, accuracy: 0.001)
        clock.observe(requestedAtMs: 400, presentedAtMs: 900)
        clock.observe(requestedAtMs: 10, presentedAtMs: 26)
        clock.observe(requestedAtMs: .nan, presentedAtMs: 1_000)
        XCTAssertEqual(clock.sampleCount, 8)
        XCTAssertEqual(clock.advanceMs, 16, accuracy: 0.001)
    }

    func testInterpolationTelemetryProjectsClockAndResetsWithSurface() throws {
        let telemetry = StreamingDisplayTelemetry()
        let scope = StreamExecutionScope(renderEpoch: 1, surfaceRevision: 2)
        telemetry.setPresentationScope(
            epoch: 1, surfaceRevision: 2, active: true, surfaceReady: true)
        telemetry.recordFrameInterpolation(.attempted, scope: scope)
        _ = telemetry.recordDrawablePresent(
            submittedAt: 70, presentedAt: 100, frameID: 1, targetAtMs: 100, requestedAtMs: 84)
        telemetry.recordFrameInterpolation(
            .presented(
                .init(
                    sourceFrameID: 2, targetAtMs: 117, submittedAtMs: 99,
                    presentedAtMs: 117, requestedAtMs: 101)), scope: scope)
        _ = telemetry.recordDrawablePresent(
            submittedAt: 102, presentedAt: 133, frameID: 2, targetAtMs: 133, requestedAtMs: 117)
        telemetry.recordFrameInterpolation(
            .presentationClock(advanceMs: 16, sampleCount: 3), scope: scope)
        let snapshot = telemetry.currentSnapshot()
        XCTAssertEqual(snapshot.drawablePresentCount, 2)
        XCTAssertEqual(snapshot.generatedDrawablePresentCount, 1)
        XCTAssertEqual(snapshot.lastDisplayedFrameID, 2)
        XCTAssertEqual(snapshot.frameInterpolation?.presentationClockSampleCount, 3)
        telemetry.setPresentationScope(
            epoch: 1, surfaceRevision: 3, active: true, surfaceReady: true)
        XCTAssertNil(telemetry.currentSnapshot().frameInterpolation)
    }

    func testFixedPlayoutPaysTargetSlotsAndPreservesRTPThroughBurstAndWrap() {
        for mode in [StreamingFrameInterpolationMode.fps30To60, .fps60To120] {
            let step = 1_000 / Double(mode.requiredDisplayRefreshHz)
            let ticks: UInt32 = mode.isHighFrameRate ? 1_500 : 3_000
            for policy in MobileEnhancementLatencyPolicy.allCases {
                var timeline = StreamingFrameInterpolationTimeline()
                let base = UInt32.max - ticks
                let hold = policy.fixedLookaheadMs(targetFPS: mode.requiredDisplayRefreshHz)
                for n in 0..<120 {
                    let jitter = n.isMultiple(of: 2) ? 0.0 : -0.75 * step
                    let arrival = Double(n) * 2 * step + jitter
                    let plan = timeline.schedule(
                        sourceID: UInt64(n + 1),
                        timestamp: base &+ (UInt32(n) * ticks), mode: mode,
                        arrivalMs: arrival, directEarliestMs: arrival + 25, holdMs: hold,
                        earliestRequestMs: arrival + 2, lastCommittedTargetMs: nil,
                        latestTargetMs: arrival + 25 + hold + step + 1_000 / 120,
                        display: .init(intervalMs: 1_000 / 120), presentationAdvanceMs: 0)
                    let expected = 25 + hold + Double(n) * 2 * step
                    XCTAssertEqual(plan.originalAtMs, expected, accuracy: 0.001)
                    XCTAssertEqual(plan.generatedAtMs, expected - step, accuracy: 0.001)
                    XCTAssertEqual(plan.reanchored, n == 0)
                }
            }
        }
    }

    func testFixedPlayoutComputesBeforeAAndRetiresOnlyMissedSlot() throws {
        var scheduler = StreamingPresentationScheduler()
        let tick = 1_000.0 / 120
        _ = scheduler.updateDisplay(
            .init(
                epoch: 1, sampledAtMs: 100,
                nextDisplayAtMs: 100 + tick, intervalMs: tick, sampleCount: 3, maximumHz: 120),
            at: 100, profile: .balanced)
        func plan(_ n: Int, _ at: Double) throws -> StreamingFrameInterpolationTimeline.Plan {
            try XCTUnwrap(
                scheduler.schedule(
                    sourceID: UInt64(n), timestamp: UInt32(3_000 * n),
                    mode: .fps30To60, arrivalMs: at, generationBudgetMs: 2, originalGpuBudgetMs: 2))
        }
        let a = try plan(1, 100)
        let b = try plan(2, 133)
        XCTAssertFalse(scheduler.canReplaceExpiredOriginal(1, with: 2, at: a.originalRequestAtMs + 1))
        XCTAssertTrue(scheduler.canReplaceExpiredOriginal(1, with: 2, at: b.originalRequestAtMs))
        XCTAssertFalse(scheduler.hasBaseline)
        XCTAssertEqual(a.originalAtMs, 158.333, accuracy: 0.001)
        XCTAssertEqual(b.generatedAtMs, 175, accuracy: 0.001)
        XCTAssertEqual(b.originalAtMs, 191.667, accuracy: 0.001)
        let candidate = try XCTUnwrap(scheduler.startCandidate(sourceID: 2, at: 133))
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let g = StreamingPresentationScheduler.Timing(
            targetMs: b.generatedAtMs, requestedMs: b.generatedRequestAtMs)
        XCTAssertNil(
            scheduler.commit(
                reservation, kind: .generated, sourceID: 2, timing: g, submittedMs: 138))
        let original = try XCTUnwrap(
            scheduler.commit(
                reservation, kind: .original, sourceID: 1,
                timing: scheduler.originalTiming(for: 1, nowMs: 150), submittedMs: 150))
        scheduler.completed(original, succeeded: true, atMs: 152)
        let resource = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        var onTime = scheduler
        XCTAssertNotNil(
            onTime.commit(resource, kind: .generated, sourceID: 2, timing: g, submittedMs: 170))
        let deadline = scheduler.generatedDeadline(for: b).atMs
        XCTAssertNil(
            scheduler.commit(
                resource, kind: .generated, sourceID: 2, timing: g, submittedMs: deadline))
        scheduler.cancelGeneration(for: 2, reason: "deadline")
        scheduler.cancelGeneration(for: 2, reason: "candidate-unavailable")
        XCTAssertEqual(scheduler.pipelineSnapshot.skippedSlotReason, "deadline")
        XCTAssertFalse(scheduler.acceptsCandidatePresentation(candidate))
        XCTAssertGreaterThan(scheduler.originalWaitMs(for: 2, nowMs: deadline), 0)
        XCTAssertEqual(scheduler.originalTiming(for: 2, nowMs: deadline).targetMs, b.originalAtMs)
        scheduler.updateFormat(epoch: 2)
        let c = try plan(3, 166.667)
        XCTAssertFalse(c.reanchored)
        XCTAssertEqual(c.generatedAtMs, 208.333, accuracy: 0.001)
        XCTAssertEqual(c.originalAtMs, 225, accuracy: 0.001)
        scheduler.observeCandidate(
            .init(
                receipt: candidate, ms: 20, gpuMs: 2, atMs: 180,
                succeeded: false, outputAvailable: false))
        XCTAssertTrue(scheduler.canStartGeneration)
    }

    func testFixedPlayoutRecoversColdThenWarmWithinAbsoluteDeadlines() throws {
        var scheduler = StreamingPresentationScheduler()
        func clock(
            _ at: Double, _ hz: Int = 120, _ policy: MobileEnhancementLatencyPolicy = .balanced
        ) {
            let tick = 1_000 / Double(hz)
            _ = scheduler.updateDisplay(
                .init(
                    epoch: 1, sampledAtMs: at, nextDisplayAtMs: at + tick,
                    intervalMs: tick, sampleCount: 4, maximumHz: 120), at: at, profile: policy,
                resolution: .automatic)
        }
        func offer(_ n: Int, _ at: Double, _ warm: Bool = false) {
            scheduler.schedule(
                sourceID: UInt64(n), timestamp: UInt32(n * 1_500),
                mode: .fps60To120, arrivalMs: at, generationBudgetMs: 2,
                originalGpuBudgetMs: 2, reusingPyramid: warm)
        }
        clock(100)
        scheduler.observeCandidate(45, gpuMs: 19, at: 100)
        clock(1_500)
        scheduler.updateEnvironment(at: 1_500, thermalLevel: 0)
        XCTAssertEqual(scheduler.workResolution, .p540)
        offer(1, 1_500)
        clock(1_516.667)
        offer(2, 1_516.667)
        XCTAssertEqual(scheduler.pipelineSnapshot.candidateEvidence, "stale")
        let cold = try XCTUnwrap(scheduler.startCandidate(sourceID: 2))
        scheduler.observeCandidate(.init(receipt: cold, ms: 5, gpuMs: 2, atMs: 1_522))
        clock(1_533.333)
        offer(3, 1_533.333, true)
        XCTAssertNotNil(scheduler.startCandidate(sourceID: 3))
        XCTAssertEqual(scheduler.pipelineSnapshot.additionalHoldMs, 1_000 / 60, accuracy: 0.001)
        scheduler.observeCandidate(35, gpuMs: 20, at: 1_534)
        clock(1_550)
        offer(4, 1_550)
        XCTAssertFalse(scheduler.canStartGeneration)
        XCTAssertEqual(scheduler.pipelineSnapshot.admissionReason, "gpu-throughput")
        scheduler.updateEnvironment(at: 1_551, thermalLevel: 2)
        XCTAssertFalse(scheduler.canUsePlayout)
        XCTAssertEqual(scheduler.originalWaitMs(for: 4, nowMs: 1_551), 0)
        scheduler.updateEnvironment(at: 1_552, thermalLevel: 0)
        scheduler.memoryPressure(at: 1_552)
        clock(1_600)
        offer(5, 1_600)
        XCTAssertEqual(scheduler.pipelineSnapshot.admissionReason, "memoryCooldown")
        clock(4_600, 60)
        offer(6, 4_600)
        XCTAssertEqual(scheduler.pipelineSnapshot.admissionReason, "display-limited")
    }

    func testManualInterpolationResolutionSurvivesReanchorAndMissedSlot() throws {
        for resolution in [MobileFrameInterpolationResolution.p540, .p720, .p1080] {
            var scheduler = StreamingPresentationScheduler()
            func clock(_ at: Double, thermalLevel: Int = 0) {
                _ = scheduler.updateDisplay(
                    .init(epoch: 1, sampledAtMs: at, nextDisplayAtMs: at + 8.333,
                        intervalMs: 8.333, sampleCount: 4, maximumHz: 120),
                    at: at, profile: .lowLatency, resolution: resolution)
                scheduler.updateEnvironment(at: at, thermalLevel: thermalLevel)
            }
            func offer(_ id: UInt64, rtp: UInt32, at: Double) -> StreamingFrameInterpolationTimeline.Plan? {
                scheduler.schedule(sourceID: id, timestamp: rtp, mode: .fps30To60,
                    arrivalMs: at, generationBudgetMs: 4, originalGpuBudgetMs: 2)
            }
            clock(100)
            XCTAssertEqual(scheduler.workResolution, resolution)
            scheduler.updateWorkHeight(resolution.maxHeight)
            _ = try XCTUnwrap(offer(1, rtp: 0, at: 100))
            clock(550)
            let anchor = try XCTUnwrap(offer(2, rtp: 3_000, at: 550))
            XCTAssertTrue(anchor.reanchored)
            XCTAssertEqual(scheduler.pipelineSnapshot.phaseBehindReanchorCount, 1)
            XCTAssertEqual(scheduler.workResolution, resolution)
            clock(583.333, thermalLevel: 1)
            let next = try XCTUnwrap(offer(3, rtp: 6_000, at: 583.333))
            let deadline = scheduler.generatedDeadline(for: next).atMs
            XCTAssertNil(scheduler.startCandidate(sourceID: 3, at: deadline))
            XCTAssertTrue(scheduler.hasOriginalPlan(3))
            XCTAssertEqual(scheduler.workResolution, resolution)
            XCTAssertEqual(scheduler.pipelineSnapshot.tracePayload()["resolutionPreference"],
                .string("\(resolution.rawValue)p"))
            scheduler.observeCandidate(40, gpuMs: 35, at: 590)
            clock(616.667)
            _ = offer(4, rtp: 9_000, at: 616.667)
            clock(700)
            XCTAssertNil(offer(5, rtp: 15_000, at: 700))
            XCTAssertEqual(scheduler.pipelineSnapshot.admissionReason, "gpu-throughput")
            XCTAssertEqual(scheduler.originalWaitMs(for: 5, nowMs: 700), 0)
            XCTAssertEqual(scheduler.workResolution, resolution)
        }
    }

    func testFixedPlayoutSustainsOrderedTicketsAcrossBothCadences() throws {
        for mode in [StreamingFrameInterpolationMode.fps30To60, .fps60To120] {
            var scheduler = StreamingPresentationScheduler()
            let sourceInterval = 2_000 / Double(mode.requiredDisplayRefreshHz)
            let tick = 1_000.0 / 120
            var previous: StreamingPresentationScheduler.Ticket?
            var generated = 0
            for i in 0..<120 {
                let id = UInt64(i + 1)
                let at = 100 + Double(i) * sourceInterval
                _ = scheduler.updateDisplay(
                    .init(
                        epoch: 1, sampledAtMs: at, nextDisplayAtMs: at + tick,
                        intervalMs: tick, sampleCount: 4, maximumHz: 120), at: at,
                    profile: .balanced)
                let plan = try XCTUnwrap(
                    scheduler.schedule(
                        sourceID: id,
                        timestamp: UInt32(i * (mode.isHighFrameRate ? 1_500 : 3_000)),
                        mode: mode, arrivalMs: at, generationBudgetMs: 2, originalGpuBudgetMs: 2))
                if let previous {
                    XCTAssertNotNil(scheduler.startCandidate(sourceID: id, at: at))
                    let g = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
                    let submit = scheduler.generatedDeadline(for: plan).atMs - 1
                    let ticket = try XCTUnwrap(
                        scheduler.commit(
                            g, kind: .generated, sourceID: id,
                            timing: .init(
                                targetMs: plan.generatedAtMs, requestedMs: plan.generatedRequestAtMs
                            ),
                            submittedMs: submit))
                    XCTAssertGreaterThan(ticket.requestedMs, previous.requestedMs)
                    scheduler.completed(ticket, succeeded: true, atMs: submit + 0.5)
                    scheduler.presented(ticket, atMs: ticket.targetMs)
                    generated += 1
                }
                let original = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
                let submit = plan.originalRequestAtMs - 3
                let ticket = try XCTUnwrap(
                    scheduler.commit(
                        original, kind: .original, sourceID: id,
                        timing: scheduler.originalTiming(for: id, nowMs: submit),
                        submittedMs: submit))
                scheduler.completed(ticket, succeeded: true, atMs: submit + 1)
                scheduler.presented(ticket, atMs: plan.originalAtMs)
                previous = ticket
            }
            XCTAssertEqual(generated, 119)
            XCTAssertEqual(scheduler.snapshot, .init())
        }
    }

    func testFixedPlayoutResumesOriginalCadenceAfterPhaseJumps() throws {
        typealias Plan = StreamingFrameInterpolationTimeline.Plan
        let tick = 1_000.0 / 120
        for mode in [StreamingFrameInterpolationMode.fps30To60, .fps60To120] {
            let fps = mode.requiredDisplayRefreshHz / 2
            let period = 1_000 / Double(fps)
            let ticks = UInt32(90_000 / fps)
            for mediaAhead in [true, false] {
                var scheduler = StreamingPresentationScheduler()
                // RTP 在一次交付间隔内多走 450 ms，或交付停顿 450 ms 而 RTP 只走一帧。
                let restart = mediaAhead ? 100 + period : 550.0
                let secondRTP: UInt32 = mediaAhead ? 40_500 : ticks
                var inputs = [(rtp: UInt32(0), at: 100.0)]
                for i in 0...fps {
                    inputs.append((secondRTP + UInt32(i) * ticks, restart + Double(i) * period))
                }
                var next = 0
                var originals: [Plan] = []
                var candidate: (id: UInt64, ready: Double)?
                var inFlight: [StreamingPresentationScheduler.Ticket] = []
                var originalTimes: [Double] = []
                var firstOriginalPresented = false
                var generated = 0
                // 交付、候选计算、GPU 完成和物理刷新共用一个向前推进的时钟。
                for ms in 100...Int(restart + 1_100) {
                    let now = Double(ms)
                    for ticket in inFlight where ticket.submittedMs + 1 <= now {
                        scheduler.completed(ticket, succeeded: true, atMs: ticket.submittedMs + 1)
                    }
                    while let ticket = inFlight.first, let target = ticket.targetMs, target <= now {
                        XCTAssertTrue(scheduler.presented(ticket, atMs: target))
                        if ticket.sourceID >= 2 {
                            if ticket.kind == .original { originalTimes.append(target) } else { generated += 1 }
                        } else if ticket.kind == .original {
                            firstOriginalPresented = true
                        }
                        inFlight.removeFirst()
                    }
                    if next < inputs.count, inputs[next].at <= now, originals.count < 2, candidate == nil {
                        let input = inputs[next]
                        let id = UInt64(next + 1)
                        let phase = (floor(now / tick) + 1) * tick
                        _ = scheduler.updateDisplay(
                            .init(epoch: 1, sampledAtMs: now, nextDisplayAtMs: phase,
                                intervalMs: tick, sampleCount: 4, maximumHz: 120),
                            at: now, profile: .balanced)
                        let plan = try XCTUnwrap(scheduler.schedule(
                            sourceID: id, timestamp: input.rtp, mode: mode, arrivalMs: input.at,
                            generationBudgetMs: 2, originalGpuBudgetMs: 2))
                        XCTAssertLessThanOrEqual(plan.originalAtMs - input.at, scheduler.pipelineSnapshot.clientAgeCapMs)
                        XCTAssertGreaterThan(plan.originalRequestAtMs, now)
                        if plan.reanchored { originals.removeAll { !scheduler.hasOriginalPlan($0.sourceID) } }
                        originals.append(plan)
                        if scheduler.startCandidate(sourceID: id, at: now) != nil { candidate = (id, now + 2) }
                        next += 1
                    }
                    guard let head = originals.first else { continue }
                    let id = head.sourceID
                    let timing: StreamingPresentationScheduler.Timing
                    let kind: StreamingPresentationScheduler.Kind
                    if let work = candidate, work.id == id {
                        guard work.ready <= now, scheduler.generatedWaitMs(for: id, nowMs: now) == 0 else { continue }
                        kind = .generated
                        timing = .init(targetMs: head.generatedAtMs, requestedMs: head.generatedRequestAtMs)
                        candidate = nil
                    } else {
                        guard scheduler.originalWaitMs(for: id, nowMs: now) == 0 else { continue }
                        kind = .original
                        timing = scheduler.originalTiming(for: id, nowMs: now)
                        originals.removeFirst()
                    }
                    let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
                    let ticket = try XCTUnwrap(scheduler.commit(
                        reservation, kind: kind, sourceID: id, timing: timing, submittedMs: now))
                    if let previous = inFlight.last { XCTAssertGreaterThan(ticket.requestedMs, previous.requestedMs) }
                    inFlight.append(ticket)
                }
                XCTAssertEqual(scheduler.pipelineSnapshot.phaseAheadReanchorCount, mediaAhead ? 1 : 0)
                XCTAssertEqual(scheduler.pipelineSnapshot.phaseBehindReanchorCount, mediaAhead ? 0 : 1)
                XCTAssertTrue(firstOriginalPresented)
                XCTAssertEqual(originalTimes.count, fps + 1)
                XCTAssertEqual(generated, fps)
                let elapsed = try XCTUnwrap(originalTimes.last) - XCTUnwrap(originalTimes.first)
                XCTAssertEqual(elapsed, 1_000, accuracy: tick + 0.001)
                XCTAssertEqual(scheduler.snapshot, .init())
            }
        }
    }

    func testFixedPlayoutLateOriginalUsesNextSlotWithoutPayingHoldTwice() throws {
        var scheduler = StreamingPresentationScheduler()
        let tick = 1_000.0 / 120
        _ = scheduler.updateDisplay(
            .init(epoch: 1, sampledAtMs: 400, nextDisplayAtMs: 400 + tick,
                intervalMs: tick, sampleCount: 4, maximumHz: 120), at: 400, profile: .balanced)
        let first = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let prior = try XCTUnwrap(scheduler.commit(first, kind: .original, sourceID: 1,
            timing: .init(targetMs: 425, requestedMs: 420), submittedMs: 390))
        scheduler.completed(prior, succeeded: true, atMs: 391)
        let plan = try XCTUnwrap(scheduler.schedule(sourceID: 2, timestamp: 3_000,
            mode: .fps30To60, arrivalMs: 130, generationBudgetMs: 2, originalGpuBudgetMs: 2))
        XCTAssertGreaterThan(plan.originalAtMs, 425)
        XCTAssertLessThanOrEqual(plan.originalAtMs, 425 + tick + 0.001)
        XCTAssertTrue(scheduler.presented(prior, atMs: 425))
        let late = plan.originalRequestAtMs + 35
        let resource = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        XCTAssertNil(scheduler.commit(resource, kind: .original, sourceID: 2,
            timing: .init(targetMs: plan.originalAtMs, requestedMs: plan.originalRequestAtMs), submittedMs: late))
        let timing = scheduler.originalTiming(for: 2, nowMs: late)
        XCTAssertGreaterThan(timing.requestedMs, late)
        XCTAssertLessThanOrEqual(timing.requestedMs, late + 2 + tick)
        let saved = try XCTUnwrap(scheduler.commit(resource, kind: .original, sourceID: 2,
            timing: timing, submittedMs: late, deliveredAtMs: 130))
        scheduler.completed(saved, succeeded: true, atMs: late + 1)
        XCTAssertTrue(scheduler.presented(saved, atMs: saved.targetMs))
        XCTAssertEqual(scheduler.pipelineSnapshot.lateOriginalSubmitCount, 1)
        XCTAssertEqual(scheduler.snapshot, .init())
    }

    func testFixedPlayoutIngressSharesFourCreditsAndKeepsNextPair() throws {
        let slot = StreamingLatestIngressSlot<UInt32>()
        slot.setPaired(true)
        let ticket = try XCTUnwrap(slot.submit(1, scheduledAtMs: 100, timestamp: 1))
        _ = slot.submit(3, scheduledAtMs: 101, timestamp: 3)
        _ = slot.submit(2, scheduledAtMs: 102, timestamp: 2)
        let a = try XCTUnwrap(slot.take(ticket))
        let b = try XCTUnwrap(slot.take(ticket))
        XCTAssertEqual([a.value, b.value], [1, 2])
        XCTAssertNil(slot.finishDelivery(ticket, canContinue: false))
        _ = slot.submit(4, scheduledAtMs: 103, timestamp: 4)
        var dropped: UInt32?
        let wake = try XCTUnwrap(slot.submit(5, scheduledAtMs: 104, timestamp: 5) { rtp, reason in
            dropped = rtp
            XCTAssertEqual(reason, .playoutWindowFull)
        })
        XCTAssertEqual(dropped, 3)
        XCTAssertNil(slot.takePending())
        XCTAssertNil(slot.drain(wake, canConsume: { false }, consume: { _ in XCTFail() }))
        // 渲染器仍持有 1/2。持续过载后入口可以恢复到最新一对。
        let nextWake = try XCTUnwrap(slot.submit(6, scheduledAtMs: 105, timestamp: 6))
        for n: UInt32 in 7...20 {
            XCTAssertNil(slot.submit(n, scheduledAtMs: 100 + Double(n), timestamp: n))
        }
        XCTAssertEqual(slot.pendingCount, 2)
        a.credit?.finish()
        XCTAssertEqual(slot.take(nextWake)?.value, 19)
        XCTAssertEqual(slot.take(nextWake)?.value, 20)
        b.credit?.finish()
        _ = slot.submit(2, scheduledAtMs: 121, timestamp: 2) { _, reason in
            XCTAssertEqual(reason, .playoutSourceOrder)
        }
        XCTAssertNil(slot.take(nextWake))
    }

    func testFixedPlayoutMetricsUseOneDrawableWindowAndInvalidateBoundaries() throws {
        typealias Boundary = StreamingPlayoutWindow.Boundary
        func boundary(
            _ at: Double, _ originals: Int64, _ generated: Int64,
            _ epoch: UInt64 = 1, _ observable: Bool = true
        ) -> Boundary {
            .init(
                atMs: at, session: nil, renderEpoch: 1, surface: 1, playoutEpoch: epoch,
                originals: originals, generated: generated, observable: observable)
        }
        let start = boundary(1_000, 2, 0)
        func window(_ end: Boundary, ages: [Double] = []) -> StreamingPlayoutWindow? {
            .init(start: start, end: end, lookaheadMs: 1_000 / 30, ages: ages)
        }
        let output = try XCTUnwrap(window(boundary(2_000, 32, 28), ages: [60, 50, 58]))
        XCTAssertEqual(output.originalFPS, 30)
        XCTAssertEqual(output.outputFPS, 58)
        XCTAssertEqual(output.sampleCount, 3)
        XCTAssertEqual(output.p50Ms, 58)
        XCTAssertEqual(output.p95Ms, 60)
        XCTAssertEqual(output.p99Ms, 60)
        XCTAssertEqual(output.tracePayload()["outputFPS"], .double(58))
        XCTAssertEqual(window(boundary(2_000, 32, 0))?.outputFPS, 30)
        XCTAssertEqual(window(boundary(2_000, 2, 0))?.outputFPS, 0)
        XCTAssertNil(window(boundary(2_000, 2, 0))?.p50Ms)
        XCTAssertNil(window(boundary(2_000, 1, 0)))
        XCTAssertNil(window(boundary(2_000, 2, 0, 2)))
        XCTAssertNil(window(boundary(2_000, 2, 0, 1, false)))
        XCTAssertNil(window(boundary(4_001, 2, 0)))
        XCTAssertNil(StreamingPlayoutWindow(start: nil, end: start, lookaheadMs: 0, ages: []))
    }

    func testPresentationSchedulerSeparatesGpuAndDrawableCapacity() throws {
        var scheduler = StreamingPresentationScheduler()
        let first = try XCTUnwrap(scheduler.reserveDrawable(capacity: 2))
        let ticket = try XCTUnwrap(
            scheduler.commit(
                first, kind: .original, sourceID: 1,
                timing: .init(targetMs: 30, requestedMs: 12), submittedMs: 2))
        let acquiring = try XCTUnwrap(scheduler.reserveDrawable(capacity: 2))
        XCTAssertNil(scheduler.reserveDrawable(capacity: 2))
        scheduler.completed(ticket, succeeded: true)
        XCTAssertEqual(scheduler.snapshot.originalGpuInFlight, 0)
        XCTAssertEqual(scheduler.snapshot.drawableReservations, 2)
        scheduler.presented(ticket, atMs: 30)
        XCTAssertEqual(scheduler.snapshot.drawableReservations, 1)
        scheduler.cancelAcquisition(acquiring)
        XCTAssertEqual(scheduler.snapshot, .init())
    }

    func testPresentationSchedulerReservesOriginalOpportunityAtCapacity() throws {
        var scheduler = StreamingPresentationScheduler()
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 2))
        let original = try XCTUnwrap(
            scheduler.commit(
                reservation, kind: .original, sourceID: 1,
                timing: .init(targetMs: 130, requestedMs: 112), submittedMs: 100))
        scheduler.completed(original, succeeded: true)
        let candidate = try XCTUnwrap(scheduler.reserveDrawable(capacity: 2))
        XCTAssertFalse(scheduler.allowsGenerated(using: candidate))
        XCTAssertNil(
            scheduler.commit(
                candidate, kind: .generated, sourceID: 2,
                timing: .init(targetMs: 138, requestedMs: 120),
                submittedMs: 117))
        XCTAssertNotNil(
            scheduler.commit(
                candidate, kind: .original, sourceID: 2,
                timing: scheduler.originalTiming(for: 2, nowMs: 117), submittedMs: 117))
        XCTAssertEqual(scheduler.snapshot.drawableReservations, 2)
        XCTAssertEqual(scheduler.lastOriginalSubmission?.id, 2)
    }

    func testPresentationSchedulerPresentedBeforeCompletionAndFailure() throws {
        var scheduler = StreamingPresentationScheduler()
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let ticket = try XCTUnwrap(
            scheduler.commit(
                reservation, kind: .original, sourceID: 1,
                timing: .init(targetMs: 30, requestedMs: 12), submittedMs: 2))
        scheduler.presented(ticket, atMs: 30)
        XCTAssertEqual(scheduler.snapshot.drawableReservations, 0)
        XCTAssertEqual(scheduler.snapshot.originalGpuInFlight, 1)
        scheduler.completed(ticket, succeeded: true)
        scheduler.completed(ticket, succeeded: true)
        XCTAssertEqual(scheduler.snapshot, .init())
        let failed = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let failedTicket = try XCTUnwrap(
            scheduler.commit(
                failed, kind: .original, sourceID: 2,
                timing: .init(targetMs: 60, requestedMs: 42), submittedMs: 32))
        scheduler.completed(failedTicket, succeeded: false)
        XCTAssertNil(scheduler.lastOriginalSubmission)
        XCTAssertFalse(scheduler.presented(failedTicket, atMs: 60))
        XCTAssertEqual(scheduler.snapshot, .init())
    }

    func testPresentationSchedulerResetKeepsOldResourcesAndIsolatesClock() throws {
        var scheduler = StreamingPresentationScheduler()
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 2))
        let old = try XCTUnwrap(
            scheduler.commit(
                reservation, kind: .original, sourceID: 1,
                timing: .init(targetMs: 30, requestedMs: 12), submittedMs: 2))
        scheduler.reset()
        XCTAssertEqual(scheduler.snapshot.retiredDrawableReservations, 1)
        let current = try XCTUnwrap(scheduler.reserveDrawable(capacity: 2))
        let new = try XCTUnwrap(
            scheduler.commit(
                current, kind: .original, sourceID: 2,
                timing: scheduler.originalTiming(for: 2, nowMs: 15), submittedMs: 15))
        scheduler.completed(old, succeeded: false)
        XCTAssertFalse(scheduler.presented(old, atMs: 30))
        XCTAssertEqual(scheduler.lastOriginalSubmission?.id, 2)
        XCTAssertEqual(scheduler.clock.sampleCount, 0)
        XCTAssertEqual(scheduler.snapshot.originalGpuInFlight, 1)
        scheduler.presented(new, atMs: 32)
        scheduler.completed(new, succeeded: true)
        XCTAssertEqual(scheduler.snapshot, .init())
    }

    func testPresentationSchedulerRequestOrderAndImmutableTicket() throws {
        var scheduler = StreamingPresentationScheduler()
        let first = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        let original = try XCTUnwrap(
            scheduler.commit(
                first, kind: .original, sourceID: 1,
                timing: .init(targetMs: 120, requestedMs: 102), submittedMs: 95))
        let reservation = try XCTUnwrap(scheduler.reserveDrawable(capacity: 3))
        XCTAssertNil(
            scheduler.commit(
                reservation, kind: .generated, sourceID: 2,
                timing: .init(targetMs: 130, requestedMs: 101), submittedMs: 111))
        scheduler.beginSource()
        XCTAssertNil(
            scheduler.commit(
                reservation, kind: .generated, sourceID: 2,
                timing: .init(targetMs: 130, requestedMs: 121), submittedMs: 111))
        let next = scheduler.originalTiming(for: 3, nowMs: 100)
        XCTAssertGreaterThan(next.requestedMs, original.requestedMs)
        XCTAssertEqual(original.targetMs, 120)
        XCTAssertEqual(original.requestedMs, 102)
        scheduler.cancelAcquisition(reservation)
    }

    func testInterpolationPairingChecksActualRequestOrder() {
        let pairing = StreamingFrameInterpolationPairing(
            previousID: 1, submitted: .init(id: 1, targetMs: 100, requestedMs: 92),
            generatedTargetMs: 110, generatedRequestedMs: 91)
        XCTAssertEqual(pairing.rejection, .previousOriginalRequestUnordered)
    }

    func testInterpolationTraceCarriesPairingAndRequestedPresentation() throws {
        var trace = StreamingFrameInterpolationTrace()
        let pairing = StreamingFrameInterpolationPairing(
            previousID: 3, submitted: .init(id: 3, targetMs: 100), generatedTargetMs: 120)
        trace.record(.pairingChecked(pairing))
        trace.record(.presentationClock(advanceMs: 16, sampleCount: 8))
        trace.record(
            .originalPresentation(
                .init(
                    sourceFrameID: 3, targetAtMs: 100, submittedAtMs: 70,
                    presentedAtMs: 100, requestedAtMs: 84)))
        trace.record(
            .presented(
                .init(
                    sourceFrameID: 4, targetAtMs: 120, submittedAtMs: 100,
                    presentedAtMs: 120, requestedAtMs: 104)))
        XCTAssertEqual(trace.snapshot.lastPairing, pairing)
        XCTAssertEqual(trace.snapshot.presentationClockSampleCount, 8)
        XCTAssertEqual(trace.snapshot.lastOriginalPresentation?.requestedAtMs, 84)
        XCTAssertEqual(trace.snapshot.lastPresentation?.requestedAtMs, 104)
        XCTAssertEqual(trace.snapshot.onTimePresentCount, 1)
        XCTAssertEqual(
            trace.snapshot.tracePayload()["estimatedRequestToPresentDelayMs"], .double(16))
    }

    func testInterpolationTraceMeasuresOpticalFlowStagesAndSceneCut() throws {
        var trace = StreamingFrameInterpolationTrace()
        trace.record(.pyramidReused(false))
        trace.record(.pyramidReused(true))
        trace.record(.timing(.pyramidGPU, 0.25))
        trace.record(.timing(.opticalFlowGPU, 0.92))
        trace.record(.timing(.warpGPU, 0.78))
        trace.record(.timing(.totalGPU, 1.95))
        trace.record(.discarded(.sceneCut))
        trace.record(.displayed(.original, atMs: 100, targetMs: 99))
        trace.record(
            .presented(
                .init(
                    sourceFrameID: 2, targetAtMs: 116.667,
                    submittedAtMs: 110, presentedAtMs: 116.667)))
        trace.record(.displayed(.original, atMs: 133.334, targetMs: 133.334))
        XCTAssertEqual(trace.snapshot.pyramidRebuildCount, 1)
        XCTAssertEqual(trace.snapshot.pyramidReuseCount, 1)
        XCTAssertEqual(trace.snapshot.discarded[.sceneCut], 1)
        XCTAssertEqual(trace.snapshot.onTimePresentCount, 1)
        let samples = trace.timingSamples()
        XCTAssertEqual(samples[.totalGPU], [1.95])
        XCTAssertEqual(try XCTUnwrap(samples[.allDisplayInterval]?.last), 16.667, accuracy: 0.001)
    }

    func testGeneratedPresentationLeavesOriginalFrameEvidenceUntouched() throws {
        let telemetry = StreamingDisplayTelemetry()
        let scope = StreamExecutionScope(renderEpoch: 1, surfaceRevision: 2)
        telemetry.setPresentationScope(
            epoch: 1, surfaceRevision: 2, active: true, surfaceReady: true)
        _ = telemetry.recordSubmit(identifier: 3, timestampMilliseconds: 50)
        _ = telemetry.recordDrawablePresent(submittedAt: 50, presentedAt: 64, frameID: 3)
        for _ in 0..<4 { telemetry.recordFrameInterpolation(.attempted, scope: scope) }
        telemetry.recordFrameInterpolation(.discarded(.deadline), scope: scope)
        telemetry.recordFrameInterpolation(.discarded(.newerOriginal), scope: scope)
        for _ in 0..<2 {
            telemetry.recordFrameInterpolation(.ready(4), scope: scope)
            telemetry.recordFrameInterpolation(.submitted, scope: scope)
        }
        telemetry.recordFrameInterpolation(
            .presented(
                .init(
                    sourceFrameID: 4, targetAtMs: 80, submittedAtMs: 74, presentedAtMs: 80.5)),
            scope: scope)
        telemetry.recordFrameInterpolation(
            .presented(
                .init(
                    sourceFrameID: 7, targetAtMs: 109, submittedAtMs: 104, presentedAtMs: 112)),
            scope: scope)
        for index in 0..<130 {
            telemetry.recordFrameInterpolation(
                .timing(.totalGPU, Double(index) / 20), scope: scope)
        }

        let snapshot = telemetry.snapshot(at: 1_000)
        XCTAssertEqual(snapshot.generatedDrawablePresentCount, 2)
        XCTAssertEqual(snapshot.submitCount, 1)
        XCTAssertEqual(snapshot.drawablePresentCount, 1)
        XCTAssertEqual(snapshot.lastDisplayedFrameID, 3)

        let interpolation = try XCTUnwrap(snapshot.frameInterpolation)
        XCTAssertEqual(interpolation.attemptedCount, 4)
        XCTAssertEqual(interpolation.discarded, [.deadline: 1, .newerOriginal: 1])
        XCTAssertEqual(interpolation.submittedCount, 2)
        XCTAssertEqual(interpolation.presentedCount, 2)
        XCTAssertEqual(interpolation.onTimePresentCount, 1)
        XCTAssertEqual(interpolation.timings[.totalGPU]?.sampleCount, 120)
        XCTAssertEqual(interpolation.timings[.totalGPU]?.p99Ms, 6.4)
        XCTAssertEqual(interpolation.tracePayload()["onTimeOfAttemptRatio"], .double(0.25))
    }

    func testFrameInterpolationRejectsNewerCandidatesAndExpiredWork() {
        let deadline30 = StreamingFrameInterpolationDeadline(
            sourceID: 5, atMs: 114.5)
        XCTAssertTrue(deadline30.allows(5, nowMs: 114))
        XCTAssertFalse(deadline30.allows(6, nowMs: 114))
        XCTAssertFalse(deadline30.allows(nil, nowMs: 114))
        XCTAssertFalse(deadline30.allows(5, nowMs: 114.6))

        let deadline60 = StreamingFrameInterpolationDeadline(
            sourceID: 8, atMs: 198.2)
        XCTAssertTrue(deadline60.allows(8, nowMs: 198))
        XCTAssertFalse(deadline60.allows(8, nowMs: 198.3))
    }

    #if !targetEnvironment(simulator)
        func testGeneratedSuperResolutionGuardDegradesAndRecoversIn120HzMode() {
            var guardState = StreamingGeneratedSuperResolutionGuard()
            // 30->60 永不降级
            XCTAssertFalse(
                guardState.observe(
                    mode: .fps30To60, superResolutionEnabled: true,
                    overBudget: true, fastHeadroom: false))
            XCTAssertFalse(guardState.isDegraded)
            // 60->120 连续 2 次超预算触发仅中间帧超分降级
            XCTAssertFalse(
                guardState.observe(
                    mode: .fps60To120, superResolutionEnabled: true,
                    overBudget: true, fastHeadroom: false))
            XCTAssertTrue(
                guardState.observe(
                    mode: .fps60To120, superResolutionEnabled: true,
                    overBudget: true, fastHeadroom: false))
            XCTAssertTrue(guardState.isDegraded)
            // 连续 90 帧充裕后自动恢复
            for _ in 0..<89 {
                XCTAssertFalse(
                    guardState.observe(
                        mode: .fps60To120, superResolutionEnabled: true,
                        overBudget: false, fastHeadroom: true))
            }
            XCTAssertTrue(
                guardState.observe(
                    mode: .fps60To120, superResolutionEnabled: true,
                    overBudget: false, fastHeadroom: true))
            XCTAssertFalse(guardState.isDegraded)
        }
    #endif

    private func core() -> StreamInputCore {
        var core = StreamInputCore()
        core.configure(
            .init(revision: 1, preferences: .init(), controllerID: nil, layoutKey: ""), at: 0)
        core.accepted(core.candidate(at: 0))
        return core
    }

    private func batch(
        _ states: [IOSStreamGamepadState], at: Double = 10, epoch: UInt64 = 0, sequence: UInt64 = 1
    ) -> InputSampleBatch {
        .init(
            sourceID: "touch", sequence: sequence, inputEpoch: epoch,
            transitions: states.map {
                .init(state: $0, collectedAtMs: at, sourceActive: $0 != .neutral)
            },
            finalState: states.last ?? .neutral, sourceActive: (states.last ?? .neutral) != .neutral
        )
    }

    func testShortPressRemainsPendingUntilEachSendIsAccepted() {
        var core = core()
        core.consumeTouch(batch([.init(buttonMask: 16), .neutral]), at: 10)
        let down = core.candidate(at: 10)
        XCTAssertEqual(down.state.buttonMask, 16)
        XCTAssertEqual(core.candidate(at: 18).state.buttonMask, 16)
        core.accepted(down)
        let up = core.candidate(at: 18)
        XCTAssertEqual(up.state, .neutral)
        core.accepted(up)
        XCTAssertEqual(core.snapshot.acceptedEdges, 2)
    }

    func testSourcePriorityAndSuppressionFencePreserveFinalNeutral() {
        var core = core()
        core.sampleController(.init(raw: .init(buttonMask: 32), connected: true), at: 1)
        core.accepted(core.candidate(at: 1))
        core.consumeTouch(batch([.init(buttonMask: 16)]), at: 10)
        XCTAssertEqual(core.snapshot.state.buttonMask, 32)
        core.sampleController(.init(connected: true), at: 11)
        XCTAssertEqual(core.candidate(at: 11).state.buttonMask, 16)
        core.barrier(epoch: 1, suppressed: true, reason: "menu")
        core.consumeTouch(batch([.init(buttonMask: 16)], epoch: 0, sequence: 2), at: 12)
        XCTAssertTrue(core.candidate(at: 12).barrier)
        XCTAssertEqual(core.candidate(at: 12).state, .neutral)
    }

    func testCapacityAndAgeLimitsRetirePendingEdgesThroughNeutral() {
        var capacity = core()
        let states = (0..<129).map {
            $0.isMultiple(of: 2) ? IOSStreamGamepadState(buttonMask: 16) : .neutral
        }
        capacity.consumeTouch(batch(states), at: 10)
        XCTAssertTrue(capacity.candidate(at: 10).barrier)
        XCTAssertEqual(capacity.snapshot.discardedEdges, 128)
        XCTAssertEqual(capacity.snapshot.pendingEdges, 0)
        var aged = core()
        aged.consumeTouch(batch([.init(buttonMask: 16)]), at: 10)
        XCTAssertTrue(aged.candidate(at: 75).barrier)
        XCTAssertEqual(aged.snapshot.barrierReason, "digitalEdgeExpired")
    }

    func testAnalogUpdatesUseLatestValueWithoutAddingDigitalEdges() {
        var core = core()
        core.consumeTouch(batch([.init(leftThumbX: 0.3), .init(leftThumbX: 0.8)]), at: 10)
        XCTAssertEqual(core.snapshot.pendingEdges, 0)
        XCTAssertGreaterThan(core.candidate(at: 10).state.leftThumbX, 0.5)
    }

    func testTouchBindingSendsDownUpAndRetriesFailedSendDuringMainActorWork() async {
        let delivered = expectation(description: "neutral, down, up accepted")
        let recorder = InputWireRecorder { delivered.fulfill() }
        let worker = StreamingInputWorker(feedback: nil, eventSink: { _ in })
        let input = StreamInputSession(controller: { nil })
        worker.attach(InputChannelLease(send: { recorder.send($0) }))
        input.bindWorker(worker)
        worker.start()
        let at = StreamingFrameFeedbackClock.nowMilliseconds / 1_000
        input.submitTouchLayoutFrame(
            .init(
                layoutID: "smoke", sequence: 1, timestamp: at,
                stateCompletedTimestamp: at, processingDuration: 0, reason: "pointer", events: [],
                transitions: [
                    .init(.init(buttonMask: 16), sourceActive: true),
                    .init(.neutral, sourceActive: false),
                ],
                transitionTimestamps: [at, at], activeControlIDs: [], activeLayerIDs: [],
                pointerCount: 0, gamepad: .neutral))
        blockMainThread()
        let result = await XCTWaiter.fulfillment(of: [delivered], timeout: 2)
        input.unbindWorker(worker)
        worker.stop()
        XCTAssertEqual(result, .completed)
        let packets = Array(recorder.packets.prefix(3))
        XCTAssertEqual(packets.map { UInt16($0[16]) | UInt16($0[17]) << 8 }, [0, 16, 0])
        XCTAssertTrue(recorder.failedPressRetried)
        let sequences = packets.map { packet in
            (0..<4).reduce(UInt32(0)) { $0 | UInt32(packet[2 + $1]) << (8 * $1) }
        }
        XCTAssertEqual(sequences, [1, 2, 3])
    }

    func testDrawableWaitDrainChoosesNewestIngressAndRetiresOldTicket() {
        let slot = StreamingLatestIngressSlot<Int>()
        let oldTicket = slot.submit(1)!
        _ = slot.submit(2)
        let latest = slot.takePending()
        XCTAssertEqual(latest?.value, 2)
        XCTAssertEqual(latest?.replacedCount, 1)
        var delivered: [Int] = []
        _ = slot.drain(oldTicket) { delivered.append($0.value) }
        XCTAssertTrue(delivered.isEmpty)
    }

    func testOldGpuCompletionReleasesItsTicketAndPreservesNewInflight() {
        var buffer: CVPixelBuffer?
        XCTAssertEqual(
            CVPixelBufferCreate(nil, 4, 4, kCVPixelFormatType_32BGRA, nil, &buffer),
            kCVReturnSuccess)
        let mailbox = StreamingLatestFrameMailbox()
        let context = StreamingPresentationTraceContext(
            attemptID: "smoke", generation: 1, peerEpoch: 1)
        func frame() -> StreamingDecodedFrameRef {
            mailbox.makeFrame(
                storage: .pixelBuffer(buffer!), width: 4, height: 4, rotationDegrees: 0,
                isFullRange: false, traceContext: context)
        }
        let old = frame()
        _ = mailbox.submit(old)
        _ = mailbox.beginRender()
        mailbox.clearCandidates()
        let next = frame()
        _ = mailbox.submit(next)
        XCTAssertTrue(mailbox.beginRender().drawableBusy)
        _ = mailbox.finishRender(identifier: old.identifier, requeueAsLatest: false)
        XCTAssertEqual(mailbox.beginRender().frame?.identifier, next.identifier)
        _ = mailbox.finishRender(identifier: old.identifier, requeueAsLatest: false)
        XCTAssertTrue(mailbox.snapshotDrawableBusy())
        _ = mailbox.finishRender(identifier: next.identifier, requeueAsLatest: false)
        XCTAssertEqual(mailbox.retainedFrameCount(including: nil), 0)
    }

    func testPrecompiledPipelineCacheAndGpuWorkProgressDuringMainActorWork() async {
        guard let device = MTLCreateSystemDefaultDevice() else {
            XCTFail("Metal device unavailable")
            return
        }
        let cache = StreamingRenderResourceCache()
        let warmed = expectation(description: "pipeline warmup")
        let warmCount = ExecutionValueBox<(Int64, Int64)>((0, 0))
        cache.queue.async {
            _ = cache.resources(on: device)
            warmCount.update { $0 = (cache.counts.loaded, cache.counts.created) }
            warmed.fulfill()
        }
        let warmResult = await XCTWaiter.fulfillment(of: [warmed], timeout: 3)
        XCTAssertEqual(warmResult, .completed)
        XCTAssertEqual(warmCount.get().0, 1)
        XCTAssertEqual(warmCount.get().1, 3)
        let completed = expectation(description: "GPU completion")
        let encoded = ExecutionValueBox(false)
        let output = ExecutionValueBox<[UInt8]>([])
        cache.queue.async {
            guard let first = cache.resources(on: device), let second = cache.resources(on: device),
                first.nv12 === second.nv12,
                let buffer = device.makeBuffer(length: 16, options: .storageModeShared),
                let command = second.commandQueue.makeCommandBuffer(),
                let encoder = command.makeBlitCommandEncoder()
            else {
                completed.fulfill()
                return
            }
            encoder.fill(buffer: buffer, range: 0..<16, value: 9)
            encoder.endEncoding()
            encoded.update { $0 = true }
            command.addCompletedHandler { _ in
                output.update {
                    $0 = Array(
                        UnsafeBufferPointer(
                            start: buffer.contents().assumingMemoryBound(to: UInt8.self), count: 16)
                    )
                }
                completed.fulfill()
            }
            command.commit()
        }
        blockMainThread()
        XCTAssertTrue(encoded.get())
        let gpuResult = await XCTWaiter.fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(gpuResult, .completed)
        XCTAssertEqual(output.get(), Array(repeating: 9, count: 16))
    }

    func testResetTimeoutFenceRejectsLateAcknowledgement() async {
        let session = StreamingPresentationSession()
        let scope = StreamExecutionScope(renderEpoch: 1)
        session.bind(scope: scope, active: true, surfaceReady: true) { _, _ in
            try? await Task.sleep(for: .milliseconds(40))
            return .acknowledged
        }
        let started = Task { await session.reset(expected: scope, actionID: 1) }
        try? await Task.sleep(for: .milliseconds(10))
        session.cancelReset(1)
        let acknowledged = await started.value
        XCTAssertEqual(acknowledged, .superseded)
    }

    private func blockMainThread() { Thread.sleep(forTimeInterval: 0.05) }
}
