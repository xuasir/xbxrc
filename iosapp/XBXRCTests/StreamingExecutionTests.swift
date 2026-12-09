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
    func testFrameInterpolationResolutionPreferenceAndOpticalFlowTrace() throws {
        var picture = try JSONDecoder().decode(
            MobilePicturePreferences.self,
            from: Data(
                "{\"frameInterpolation\":true,\"superResolution\":true,\"debanding\":true}".utf8))
        XCTAssertTrue(picture.frameInterpolation)
        XCTAssertTrue(picture.superResolution)
        XCTAssertTrue(picture.debanding)
        XCTAssertEqual(picture.frameInterpolationResolution, .p720)
        picture.frameInterpolationResolution = .p540
        let restored = try JSONDecoder().decode(
            MobilePicturePreferences.self, from: JSONEncoder().encode(picture))
        XCTAssertEqual(restored, picture)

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

    func testInterpolationTimelineUsesDisplayPhaseAndRTPFor30And60() {
        var timeline = StreamingFrameInterpolationTimeline()
        let first = timeline.schedule(
            previousID: 1, sourceID: 2, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 100, displayAnchorMs: 90)
        XCTAssertEqual(first.originalAtMs, 140, accuracy: 0.001)
        XCTAssertEqual(first.generatedAtMs, 123.333333, accuracy: 0.001)
        XCTAssertTrue(first.reanchored)
        let second = timeline.schedule(
            previousID: 2, sourceID: 3, mode: .fps30To60, ticks: 3_000,
            arrivalMs: 135, displayAnchorMs: 123.333333)
        XCTAssertFalse(second.reanchored)
        XCTAssertEqual(second.originalAtMs - first.originalAtMs, 100.0 / 3, accuracy: 0.001)
        XCTAssertEqual(second.generatedAtMs - first.originalAtMs, 50.0 / 3, accuracy: 0.001)
        XCTAssertLessThan(second.originalAtMs - 135, 50)

        // 60->120 模式：前瞻有界在 1.5 * 16.67ms = 25ms 内，中间帧位于 +8.33ms。
        var timeline60 = StreamingFrameInterpolationTimeline()
        let p1 = timeline60.schedule(
            previousID: 10, sourceID: 11, mode: .fps60To120, ticks: 1_500,
            arrivalMs: 200, displayAnchorMs: 195)
        XCTAssertEqual(p1.originalAtMs - p1.generatedAtMs, 25.0 / 3, accuracy: 0.001)
        XCTAssertLessThanOrEqual(p1.originalAtMs - 200, 25.001)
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

    func testInterpolationReanchoredPairUsesCommittedOriginalMidpoint() {
        for mode in [StreamingFrameInterpolationMode.fps30To60, .fps60To120] {
            var timeline = StreamingFrameInterpolationTimeline()
            let ticks: UInt32 = mode.isHighFrameRate ? 1_500 : 3_000
            let interval = Double(ticks) / 90
            let first = timeline.schedule(
                previousID: 1, sourceID: 2, mode: mode, ticks: ticks, arrivalMs: 100,
                presentationAdvanceMs: 16)
            let submitted = StreamingFrameInterpolationOriginalSubmission(
                id: 2, targetMs: first.originalAtMs)
            let plan = timeline.schedule(
                previousID: 2, sourceID: 3, mode: mode, ticks: ticks,
                arrivalMs: 100 + interval * 0.2, presentationAdvanceMs: 16,
                previousOriginal: submitted)
            // 原固定半间隔把候选放到已提交原帧之前；重锚使用实际目标中点。
            XCTAssertLessThan(plan.originalAtMs - interval / 2, submitted.targetMs)
            XCTAssertGreaterThan(plan.generatedAtMs, submitted.targetMs)
            XCTAssertLessThan(plan.generatedAtMs, plan.originalAtMs)
            XCTAssertEqual(
                plan.generatedAtMs, (submitted.targetMs + plan.originalAtMs) / 2, accuracy: 0.001)
            XCTAssertNil(
                StreamingFrameInterpolationPairing(
                    previousID: 2, submitted: submitted,
                    generatedTargetMs: plan.generatedAtMs).rejection)
            XCTAssertLessThanOrEqual(
                plan.originalAtMs - (100 + interval * 0.2), interval * 1.5 + 0.001)
        }
    }

    func testInterpolationMidpointKeepsIdentityAndCapacityGates() {
        var timeline = StreamingFrameInterpolationTimeline()
        let plan = timeline.schedule(
            previousID: 3, sourceID: 4, mode: .fps30To60, ticks: 3_000, arrivalMs: 100,
            previousOriginal: .init(id: 2, targetMs: 110))
        XCTAssertEqual(plan.originalAtMs - plan.generatedAtMs, 50.0 / 3, accuracy: 0.001)
        XCTAssertEqual(
            StreamingFrameInterpolationPairing(
                previousID: 3, submitted: .init(id: 2, targetMs: 110),
                generatedTargetMs: plan.generatedAtMs).rejection, .previousOriginalIdentityMismatch)
        let full = timeline.schedule(
            previousID: 4, sourceID: 5, mode: .fps30To60, ticks: 3_000, arrivalMs: 101,
            previousOriginal: .init(id: 4, targetMs: 200))
        XCTAssertLessThanOrEqual(full.originalAtMs, 151.001)
        XCTAssertEqual(
            StreamingFrameInterpolationPairing(
                previousID: 4, submitted: .init(id: 4, targetMs: 200),
                generatedTargetMs: full.generatedAtMs).rejection, .previousOriginalTargetUnordered)
    }

    func testInterpolationMeasuredBudgetReducesLookaheadWithUsableDeadline() {
        for mode in [StreamingFrameInterpolationMode.fps30To60, .fps60To120] {
            let ticks: UInt32 = mode.isHighFrameRate ? 1_500 : 3_000
            let advance = mode.isHighFrameRate ? 6.0 : 12.0
            let budget = mode.isHighFrameRate ? 2.0 : 4.0
            var baseline = StreamingFrameInterpolationTimeline()
            let old = baseline.schedule(
                previousID: 1, sourceID: 2, mode: mode, ticks: ticks,
                arrivalMs: 100, presentationAdvanceMs: advance)
            var measured = StreamingFrameInterpolationTimeline()
            let plan = measured.schedule(
                previousID: 1, sourceID: 2, mode: mode, ticks: ticks, arrivalMs: 100,
                presentationAdvanceMs: advance, generationBudgetMs: budget)
            let deadline = StreamingFrameInterpolationDeadline(
                sourceID: 2, targetPresentAtMs: plan.generatedAtMs, mode: mode,
                presentationAdvanceMs: plan.presentationAdvanceMs)
            XCTAssertLessThan(plan.originalAtMs, old.originalAtMs)
            XCTAssertGreaterThan(deadline.atMs - 100, budget)
            XCTAssertLessThanOrEqual(plan.originalAtMs - 100, Double(ticks) / 90 * 1.5)
        }
    }

    func testInterpolationOriginalSubmitWindowSurvivesBurstDelivery() {
        for mode in [StreamingFrameInterpolationMode.fps30To60, .fps60To120] {
            var timeline = StreamingFrameInterpolationTimeline()
            let ticks: UInt32 = mode.isHighFrameRate ? 1_500 : 3_000
            let interval = Double(ticks) / 90
            var arrival = 100.0
            for index in 1...120 {
                arrival += index.isMultiple(of: 2) ? interval * 2 - 1 : 1
                let plan = timeline.schedule(
                    previousID: UInt64(index), sourceID: UInt64(index + 1), mode: mode,
                    ticks: ticks, arrivalMs: arrival, presentationAdvanceMs: 16)
                XCTAssertLessThanOrEqual(plan.originalAtMs - arrival, interval * 1.5 + 0.001)
                XCTAssertLessThanOrEqual(
                    plan.originalAtMs
                        - StreamingFrameInterpolationTimeline.originalSubmitLeadMs(for: interval)
                        - arrival, 0.001)
                XCTAssertGreaterThan(plan.generatedAtMs - plan.presentationAdvanceMs, arrival)
                XCTAssertLessThanOrEqual(plan.presentationAdvanceMs, interval / 2)
            }
        }
    }

    func testInterpolationPresentationClockLearnsSharedDelayAndRejectsLongTail() {
        var clock = StreamingFrameInterpolationPresentationClock()
        for index in 0..<12 {
            let requested = Double(index) * 33
            clock.observe(requestedAtMs: requested, presentedAtMs: requested + 16)
        }
        XCTAssertEqual(clock.sampleCount, 8)
        XCTAssertEqual(clock.advanceMs(for: .fps30To60), 16, accuracy: 0.001)
        XCTAssertEqual(clock.advanceMs(for: .fps60To120), 100.0 / 12, accuracy: 0.001)
        clock.observe(requestedAtMs: 400, presentedAtMs: 900)
        clock.observe(requestedAtMs: 10, presentedAtMs: 26)
        clock.observe(requestedAtMs: .nan, presentedAtMs: 1_000)
        XCTAssertEqual(clock.sampleCount, 8)
        XCTAssertEqual(clock.advanceMs, 16, accuracy: 0.001)
    }

    func testInterpolationCalibratedRequestHasRealProcessingDeadline() {
        for mode in [StreamingFrameInterpolationMode.fps30To60, .fps60To120] {
            var clock = StreamingFrameInterpolationPresentationClock()
            let delay = mode.isHighFrameRate ? 6.0 : 16.0
            for index in 0..<3 {
                let requested = Double(index) * 100
                clock.observe(requestedAtMs: requested, presentedAtMs: requested + delay)
            }
            var timeline = StreamingFrameInterpolationTimeline()
            let ticks: UInt32 = mode.isHighFrameRate ? 1_500 : 3_000
            let plan = timeline.schedule(
                previousID: 1, sourceID: 2, mode: mode, ticks: ticks, arrivalMs: 400,
                presentationAdvanceMs: clock.advanceMs(for: mode))
            let request = plan.generatedAtMs - plan.presentationAdvanceMs
            let deadline = StreamingFrameInterpolationDeadline(
                sourceID: 2, targetPresentAtMs: plan.generatedAtMs, mode: mode,
                presentationAdvanceMs: plan.presentationAdvanceMs)
            XCTAssertGreaterThan(deadline.atMs - 400, 5)
            XCTAssertTrue(deadline.allows(2, nowMs: 405))
            XCTAssertFalse(deadline.allows(2, nowMs: request))
            XCTAssertFalse(deadline.allows(3, nowMs: 405))
            XCTAssertEqual(request + delay, plan.generatedAtMs, accuracy: 0.001)
        }
    }

    func testInterpolationTelemetrySharesClockAndResetsWithSurface() throws {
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
        XCTAssertEqual(telemetry.frameInterpolationPresentationAdvance(mode: .fps30To60), 16)
        let snapshot = telemetry.currentSnapshot()
        XCTAssertEqual(snapshot.drawablePresentCount, 2)
        XCTAssertEqual(snapshot.generatedDrawablePresentCount, 1)
        XCTAssertEqual(snapshot.lastDisplayedFrameID, 2)
        XCTAssertEqual(snapshot.frameInterpolation?.presentationClockSampleCount, 3)
        telemetry.setPresentationScope(
            epoch: 1, surfaceRevision: 3, active: true, surfaceReady: true)
        XCTAssertEqual(telemetry.frameInterpolationPresentationAdvance(mode: .fps30To60), 0)
        XCTAssertNil(telemetry.currentSnapshot().frameInterpolation)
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
            sourceID: 5, targetPresentAtMs: 117, mode: .fps30To60)
        XCTAssertTrue(deadline30.allows(5, nowMs: 114))
        XCTAssertFalse(deadline30.allows(6, nowMs: 114))
        XCTAssertFalse(deadline30.allows(nil, nowMs: 114))
        XCTAssertFalse(deadline30.allows(5, nowMs: 114.6))

        let deadline60 = StreamingFrameInterpolationDeadline(
            sourceID: 8, targetPresentAtMs: 200, mode: .fps60To120)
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
