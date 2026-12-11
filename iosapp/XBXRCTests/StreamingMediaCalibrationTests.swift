import AVFoundation
import CoreVideo
import Foundation
@preconcurrency import WebRTC
import XCTest
import simd

@testable import XBXRC

final class StreamingMediaCalibrationTests: XCTestCase {
    func testAudioFastCatchupReachesNativePeerAndKeepsDefaultADM() throws {
        RTCInitializeSSL()
        let configuration = RTCConfiguration()
        let maxPackets = configuration.audioJitterBufferMaxPackets
        StreamingAudioReceiveConfiguration.apply(to: configuration)
        let factory = RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(),
            decoderFactory: RTCDefaultVideoDecoderFactory())
        let peer = try XCTUnwrap(
            factory.peerConnection(
                with: configuration,
                constraints: RTCMediaConstraints(
                    mandatoryConstraints: nil, optionalConstraints: nil),
                delegate: nil))
        defer { peer.close() }
        XCTAssertTrue(peer.configuration.audioJitterBufferFastAccelerate)
        XCTAssertEqual(peer.configuration.audioJitterBufferMaxPackets, maxPackets)
        XCTAssertEqual(
            StreamingAudioReceiveConfiguration.tracePayload(configuration: peer.configuration)[
                "audioJitterBufferFastAccelerate"], .bool(true))
        let audio = StreamingAudioLifecycleCoordinator.makeConfiguration(for: .receiveOnly)
        XCTAssertEqual(audio.ioBufferDuration, 0.020, accuracy: 0.000001)
        XCTAssertEqual(audio.outputNumberOfChannels, 1)
        XCTAssertEqual(audio.sampleRate, 48000)
    }

    func testAudioPlayoutWeightsCompleteWindowAndKeepsPacketRecoverySigned() throws {
        var tracker = StreamingAudioPlayoutTracker()
        let first = StreamingAudioPlayoutCounters(values: [
            "totalSamplesReceived": NSNumber(value: 1000), "concealedSamples": NSNumber(value: 20),
            "removedSamplesForAcceleration": NSNumber(value: 10),
            "insertedSamplesForDeceleration": NSNumber(value: 5), "packetsLost": NSNumber(value: 3),
        ])
        _ = tracker.observe(streams: ["audio": first], atMilliseconds: 1000)
        let second = StreamingAudioPlayoutCounters(values: [
            "totalSamplesReceived": NSNumber(value: 49000),
            "concealedSamples": NSNumber(value: 500),
            "removedSamplesForAcceleration": NSNumber(value: 970),
            "insertedSamplesForDeceleration": NSNumber(value: 245),
            "packetsLost": NSNumber(value: 2),
        ])
        let sample = tracker.observe(streams: ["audio": second], atMilliseconds: 2000)
        XCTAssertEqual(sample.windowMilliseconds, 1000)
        XCTAssertEqual(sample.deltas["packetsLost"], -1)
        XCTAssertEqual(sample.deltas["removedSamplesForAcceleration"], 960)
        let trace = sample.tracePayload()
        XCTAssertEqual(trace["audioConcealedRatio"], .double(0.01))
        XCTAssertEqual(trace["audioAccelerationRatio"], .double(0.02))
        XCTAssertEqual(trace["audioDecelerationRatio"], .double(0.005))
        XCTAssertEqual(trace["audioPacketsDiscarded"], .null)
        XCTAssertEqual(trace["audioPacketsLostDelta"], .integer(-1))
    }

    func testAudioPlayoutWeightsStreamsAndResetsReplacementGapAndRollback() throws {
        var tracker = StreamingAudioPlayoutTracker()
        let empty = StreamingAudioPlayoutCounters(values: [
            "totalSamplesReceived": NSNumber(value: 0), "concealedSamples": NSNumber(value: 0),
        ])
        _ = tracker.observe(streams: ["a": empty, "b": empty], atMilliseconds: 1000)
        let a = StreamingAudioPlayoutCounters(values: [
            "totalSamplesReceived": NSNumber(value: 100), "concealedSamples": NSNumber(value: 10),
        ])
        let b = StreamingAudioPlayoutCounters(values: [
            "totalSamplesReceived": NSNumber(value: 900), "concealedSamples": NSNumber(value: 0),
        ])
        let weighted = tracker.observe(streams: ["a": a, "b": b], atMilliseconds: 2000)
        XCTAssertEqual(weighted.tracePayload()["audioConcealedRatio"], .double(0.01))
        let replacement = tracker.observe(streams: ["c": a], atMilliseconds: 3000)
        XCTAssertNil(replacement.windowMilliseconds)
        XCTAssertTrue(replacement.deltas.isEmpty)
        XCTAssertEqual(replacement.totals["concealedSamples"], 10)
        let rollback = tracker.observe(streams: ["c": empty], atMilliseconds: 4000)
        XCTAssertNil(rollback.deltas["concealedSamples"])
        XCTAssertEqual(rollback.tracePayload()["audioConcealedRatio"], .null)
        let gap = tracker.observe(streams: ["c": a], atMilliseconds: 6000)
        XCTAssertNil(gap.windowMilliseconds)
        XCTAssertTrue(gap.deltas.isEmpty)
    }

    func testAudioPlayoutMissingSilentAndOverflowCountersStayUnknown() {
        var tracker = StreamingAudioPlayoutTracker()
        let sample = StreamingAudioPlayoutCounters(values: [
            "totalSamplesReceived": NSNumber(value: 0), "concealedSamples": NSNumber(value: 0),
            "packetsReceived": NSNumber(value: Int64.max), "jitter": NSNumber(value: Double.nan),
            "packetsDiscarded": NSNumber(value: -1),
        ])
        _ = tracker.observe(streams: ["a": sample, "b": sample], atMilliseconds: 1000)
        let unchanged = tracker.observe(streams: ["a": sample, "b": sample], atMilliseconds: 2000)
        XCTAssertEqual(unchanged.tracePayload()["audioConcealedRatio"], .null)
        XCTAssertNil(unchanged.totals["packetsReceived"])
        XCTAssertEqual(unchanged.deltas["packetsReceived"], 0)
        XCTAssertNil(unchanged.totals["packetsDiscarded"])
        XCTAssertNil(unchanged.jitterMilliseconds)
        let missing = tracker.observe(streams: ["a": .init(values: [:])], atMilliseconds: 3000)
        XCTAssertTrue(missing.totals.isEmpty)
        XCTAssertEqual(missing.tracePayload()["audioAccelerationRatio"], .null)
        XCTAssertNil(tracker.observe(streams: [:], atMilliseconds: .nan).windowMilliseconds)
    }

    func testSDKPlayoutClocksPreserveNTPMillisecondsAndSignedEstimate() {
        var clocks = StreamingSDKPlayoutClocks()
        clocks.observe(
            kind: "audio",
            values: ["estimatedPlayoutTimestamp": NSNumber(value: 4_000_000_000_000.0)])
        clocks.observe(
            kind: "video",
            values: ["estimatedPlayoutTimestamp": NSNumber(value: 4_000_000_000_120.0)])
        let trace = clocks.tracePayload()
        XCTAssertEqual(trace["audioEstimatedPlayoutTimestampMs"], .double(4_000_000_000_000))
        XCTAssertEqual(trace["sdkAudioMinusVideoPlayoutMs"], .double(-120))
        XCTAssertEqual(trace["sdkPlayoutClockState"], .string("bothObserved"))
        XCTAssertEqual(
            trace["sdkPlayoutClockReference"], .string("libwebrtcEstimatedMediaNtpMilliseconds"))
    }

    func testSDKPlayoutClocksMissingInvalidAndMultipleStreamsStayExplicit() {
        var clocks = StreamingSDKPlayoutClocks()
        clocks.observe(kind: "audio", values: ["estimatedPlayoutTimestamp": NSNumber(value: 0)])
        clocks.observe(
            kind: "video", values: ["estimatedPlayoutTimestamp": NSNumber(value: Double.infinity)])
        XCTAssertEqual(clocks.tracePayload()["sdkPlayoutClockState"], .string("unavailable"))
        XCTAssertEqual(clocks.tracePayload()["sdkAudioMinusVideoPlayoutMs"], .null)
        clocks = .init()
        clocks.observe(kind: "audio", values: ["estimatedPlayoutTimestamp": NSNumber(value: 1000)])
        XCTAssertEqual(clocks.tracePayload()["sdkPlayoutClockState"], .string("audioOnly"))
        clocks.observe(kind: "audio", values: ["estimatedPlayoutTimestamp": NSNumber(value: 1001)])
        clocks.observe(kind: "video", values: ["estimatedPlayoutTimestamp": NSNumber(value: 1100)])
        XCTAssertEqual(clocks.tracePayload()["sdkPlayoutClockState"], .string("ambiguousStreams"))
        XCTAssertEqual(clocks.tracePayload()["audioEstimatedPlayoutTimestampMs"], .null)
        XCTAssertEqual(clocks.tracePayload()["sdkAudioMinusVideoPlayoutMs"], .null)
    }

    func testTimingUsesWindowDeltasForBufferTargetMinimumAndDecode() throws {
        var tracker = StreamingMediaTimingTracker()
        let first = StreamingMediaTimingCounters(
            jitterBufferDelaySeconds: 10, jitterBufferEmittedCount: 1000,
            jitterBufferTargetDelaySeconds: 12, jitterBufferMinimumDelaySeconds: 6,
            totalDecodeTimeSeconds: 2, framesDecoded: 1000)
        let second = StreamingMediaTimingCounters(
            jitterBufferDelaySeconds: 10.3, jitterBufferEmittedCount: 1060,
            jitterBufferTargetDelaySeconds: 12.6, jitterBufferMinimumDelaySeconds: 6.18,
            totalDecodeTimeSeconds: 2.06, framesDecoded: 1060)
        XCTAssertNil(
            tracker.observe(streams: ["video": first], atMilliseconds: 1000).decodeMilliseconds)
        let sample = tracker.observe(streams: ["video": second], atMilliseconds: 2000)
        XCTAssertEqual(try XCTUnwrap(sample.jitterBufferMilliseconds), 5, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(sample.jitterBufferTargetMilliseconds), 10, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(sample.jitterBufferMinimumMilliseconds), 3, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(sample.decodeMilliseconds), 1, accuracy: 0.0001)
        XCTAssertEqual(sample.windowMilliseconds, 1000)
        XCTAssertEqual(sample.totals.jitterBufferEmittedCount, 1060)
    }

    func testTimingResetsEachStreamAndWeightsByEmittedFrames() throws {
        var tracker = StreamingMediaTimingTracker()
        let empty = StreamingMediaTimingCounters(
            jitterBufferDelaySeconds: 0, jitterBufferEmittedCount: 0)
        _ = tracker.observe(streams: ["a": empty, "b": empty], atMilliseconds: 1000)
        let a = StreamingMediaTimingCounters(
            jitterBufferDelaySeconds: 0.02, jitterBufferEmittedCount: 10)
        let b = StreamingMediaTimingCounters(
            jitterBufferDelaySeconds: 0.16, jitterBufferEmittedCount: 20)
        let weighted = tracker.observe(streams: ["a": a, "b": b], atMilliseconds: 2000)
        XCTAssertEqual(try XCTUnwrap(weighted.jitterBufferMilliseconds), 6, accuracy: 0.0001)
        XCTAssertNil(
            tracker.observe(streams: ["replacement": b], atMilliseconds: 3000)
                .jitterBufferMilliseconds)
        XCTAssertNil(
            tracker.observe(streams: ["replacement": empty], atMilliseconds: 4000)
                .jitterBufferMilliseconds)
        let resumed = tracker.observe(streams: ["replacement": a], atMilliseconds: 5000)
        XCTAssertEqual(try XCTUnwrap(resumed.jitterBufferMilliseconds), 2, accuracy: 0.0001)
    }

    func testTimingKeepsMissingSilentInvalidAndInterruptedIntervalsUnknown() {
        var tracker = StreamingMediaTimingTracker()
        let empty = StreamingMediaTimingCounters(
            jitterBufferDelaySeconds: 0, jitterBufferEmittedCount: 0)
        _ = tracker.observe(streams: ["video": empty], atMilliseconds: 1000)
        XCTAssertNil(
            tracker.observe(streams: ["video": empty], atMilliseconds: 2000)
                .jitterBufferMilliseconds)
        let invalid = StreamingMediaTimingCounters(
            jitterBufferDelaySeconds: .nan, jitterBufferEmittedCount: 60)
        let sample = tracker.observe(streams: ["video": invalid], atMilliseconds: 3000)
        XCTAssertNil(sample.totals.jitterBufferDelaySeconds)
        XCTAssertNil(sample.jitterBufferMilliseconds)
        XCTAssertEqual(sample.tracePayload()["jitterBufferTargetMs"], .null)
        XCTAssertNil(
            tracker.observe(streams: ["video": empty], atMilliseconds: 5000).windowMilliseconds)
        XCTAssertNil(tracker.observe(streams: [:], atMilliseconds: 6000).totals.framesDecoded)
    }

    func testLocalVideoLatencyUsesOnlyPairedOriginalsPresentedInTheRTCWindow() throws {
        let session = StreamingPresentationSession()
        let context = StreamingPresentationTraceContext(attemptID: "local", generation: 1, peerEpoch: 1)
        var scope = StreamExecutionScope(presentation: context, renderEpoch: 1, surfaceRevision: 1)
        var health = StreamingDisplayHealthSnapshot.zero
        health.presentationTimestampSource = "drawablePresented"
        health.renderEpoch = scope.renderEpoch
        health.surfaceRevision = scope.surfaceRevision
        health.surfaceReady = true
        func bind() {
            session.bind(scope: scope, active: true, surfaceReady: true) { _, _ in .acknowledged }
        }
        bind()
        let start = StreamingFrameFeedbackClock.nowMilliseconds + 100
        func original(at offset: Double, age: Double) {
            let end = start + offset
            let frame = StreamingVideoFrameTiming(
                decodeSubmittedAtMs: end - age, decodedAtMs: end - 5, deliveredAtMs: end - 3)
            session.publish(
                scope: scope, health: health,
                original: .init(frame: frame, submittedAtMs: end - 2, presentedAtMs: end))
        }
        var stats = StreamingPeerStats(
            inboundVideoBytes: 1, inboundAudioBytes: 0, framesDecoded: 2, framesDropped: 0,
            packetsLost: 0, roundTripTimeSeconds: nil)
        stats.observedAtMilliseconds = start + 1_000
        stats.videoTiming = .init(windowMilliseconds: 1_000, jitterBufferMilliseconds: 8)
        func estimate() -> StreamingLocalVideoLatency? {
            session.localVideoLatency(for: stats, context: context)
        }
        original(at: 0, age: 200)  // 左边界属于上一窗。
        original(at: 400, age: 20)
        health.videoPipeline.playoutEpoch += 1
        scope.configurationRevision += 1
        bind()
        original(at: 600, age: 2)  // 解码提交晚于完成。
        health.generatedDrawablePresentCount += 1
        session.publish(scope: scope, health: health)
        original(at: 1_000, age: 60)
        original(at: 1_001, age: 150)
        let measured = try XCTUnwrap(estimate())
        XCTAssertEqual(measured.originalSampleCount, 2)
        XCTAssertEqual(measured.decodeToPresentMeanMs, 40, accuracy: 0.00001)
        XCTAssertEqual(measured.estimatedMeanMs, 48, accuracy: 0.00001)
        XCTAssertEqual(measured.tracePayload()["originalSampleCount"], .integer(2))
        stats.videoTiming.jitterBufferMilliseconds = nil
        XCTAssertNil(estimate())
        stats.videoTiming.jitterBufferMilliseconds = 8
        health.presentationTimestampSource = "gpuProxy"
        session.publish(scope: scope, health: health)
        XCTAssertNil(estimate())
        health.presentationTimestampSource = "drawablePresented"
        scope.surfaceRevision += 1
        health.surfaceRevision = scope.surfaceRevision
        bind()
        session.publish(scope: scope, health: health)
        XCTAssertNil(estimate())
        original(at: 800, age: 100)
        XCTAssertEqual(estimate()?.originalSampleCount, 1)
        session.setActive(false)
        session.setActive(true)
        XCTAssertNil(estimate())
    }

    func testYUVRangePreservesExactBlackAndWhiteForAllMatrices() {
        for matrix in [
            kCVImageBufferYCbCrMatrix_ITU_R_601_4,
            kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVImageBufferYCbCrMatrix_ITU_R_2020,
        ] {
            for fullRange in [true, false] {
                let color = StreamingVideoColorConfiguration(
                    width: 1920, height: 1080, fullRange: fullRange,
                    matrixAttachment: matrix as String)
                let conversion = color.conversion
                let levels: [(Float, Float)] = [
                    (fullRange ? 0 : 16.0 / 255.0, 0), (fullRange ? 1 : 235.0 / 255.0, 1),
                ]
                for (luma, expected) in levels {
                    let rgb =
                        conversion.matrix
                        * (SIMD3<Float>(luma, 128.0 / 255.0, 128.0 / 255.0) + conversion.offset)
                    for component in [rgb.x, rgb.y, rgb.z] {
                        XCTAssertEqual(component, expected, accuracy: 0.00001)
                    }
                }
            }
        }
    }

    func testBT709AndBT2020RedUseSourceCoefficients() {
        let sources: [(CFString, Float, Float)] = [
            (kCVImageBufferYCbCrMatrix_ITU_R_709_2, 0.2126, 0.0722),
            (kCVImageBufferYCbCrMatrix_ITU_R_2020, 0.2627, 0.0593),
        ]
        for (attachment, red, blue) in sources {
            let color = StreamingVideoColorConfiguration(
                width: 1920, height: 1080, fullRange: true, matrixAttachment: attachment as String)
            let cb = -red / (2 * (1 - blue))
            let yuv = SIMD3<Float>(red, cb + 128.0 / 255.0, 0.5 + 128.0 / 255.0)
            let conversion = color.conversion
            let rgb = conversion.matrix * (yuv + conversion.offset)
            XCTAssertEqual(rgb.x, 1, accuracy: 0.00001)
            XCTAssertEqual(rgb.y, 0, accuracy: 0.00001)
            XCTAssertEqual(rgb.z, 0, accuracy: 0.00001)
        }
    }

    func testPixelBufferMetadataOverridesResolutionAndSurvivesMailbox() throws {
        var buffer: CVPixelBuffer?
        XCTAssertEqual(
            CVPixelBufferCreate(
                kCFAllocatorDefault, 1280, 720,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buffer), kCVReturnSuccess)
        let pixelBuffer = try XCTUnwrap(buffer)
        CVBufferSetAttachment(
            pixelBuffer, kCVImageBufferYCbCrMatrixKey,
            kCVImageBufferYCbCrMatrix_ITU_R_601_4, .shouldPropagate)
        CVBufferSetAttachment(
            pixelBuffer, kCVImageBufferColorPrimariesKey,
            kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(
            pixelBuffer, kCVImageBufferTransferFunctionKey,
            kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        let mailbox = StreamingLatestFrameMailbox()
        let frame = mailbox.makeFrame(
            storage: .pixelBuffer(pixelBuffer), width: 1280, height: 720,
            rotationDegrees: 0, isFullRange: false, traceContext: nil)
        XCTAssertEqual(frame.colorConfiguration.matrix, .bt601)
        XCTAssertEqual(frame.colorConfiguration.matrixSource, "pixelBufferAttachment")
        XCTAssertEqual(
            frame.colorConfiguration.primaries, kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
        XCTAssertEqual(
            frame.colorConfiguration.transferFunction, kCVImageBufferTransferFunction_sRGB as String
        )
        XCTAssertNotNil(frame.colorConfiguration.makeOutputColorSpace())
        XCTAssertEqual(
            StreamingVideoColorConfiguration(width: 1920, height: 1080, fullRange: false).matrix,
            .bt709)
        XCTAssertEqual(
            StreamingVideoColorConfiguration(width: 720, height: 480, fullRange: false).matrix,
            .bt601)
    }

    func testAudioPreferencesKeepDefaultADMFormatAcrossStereoAndRoutes() {
        let defaults = RTCAudioSessionConfiguration()
        XCTAssertEqual(defaults.inputNumberOfChannels, 1)
        XCTAssertEqual(defaults.outputNumberOfChannels, 1)
        XCTAssertEqual(defaults.ioBufferDuration, 0.020, accuracy: 0.000001)
        let speaker = StreamingAudioOutputPreferences(
            stereoAudio: true, maximumChannels: 2,
            outputPortTypes: [AVAudioSession.Port.builtInSpeaker.rawValue])
        XCTAssertEqual(speaker.negotiatedChannels, 2)
        XCTAssertEqual(speaker.preferredChannels, defaults.outputNumberOfChannels)
        XCTAssertEqual(speaker.sampleRate, defaults.sampleRate)
        XCTAssertEqual(speaker.ioBufferDuration, defaults.ioBufferDuration)
        XCTAssertEqual(
            StreamingAudioOutputPreferences(stereoAudio: true, maximumChannels: 1)
                .preferredChannels, 1)
        XCTAssertEqual(
            StreamingAudioOutputPreferences(stereoAudio: false, maximumChannels: 2)
                .preferredChannels, 1)
        XCTAssertEqual(
            StreamingAudioOutputPreferences(
                stereoAudio: true, negotiatedChannels: 1, maximumChannels: 2
            ).preferredChannels, 1)
        let hfp = StreamingAudioOutputPreferences(
            stereoAudio: true, maximumChannels: 2,
            outputPortTypes: [AVAudioSession.Port.bluetoothHFP.rawValue])
        let a2dp = StreamingAudioOutputPreferences(
            stereoAudio: true, maximumChannels: 2,
            outputPortTypes: [AVAudioSession.Port.bluetoothA2DP.rawValue])
        XCTAssertEqual(hfp.preferredChannels, 1)
        XCTAssertEqual(hfp.ioBufferDuration, defaults.ioBufferDuration)
        XCTAssertEqual(a2dp.preferredChannels, defaults.outputNumberOfChannels)
        XCTAssertEqual(a2dp.ioBufferDuration, defaults.ioBufferDuration)
    }

    func testAudioConfigurationsKeepDefaultPCMAndBufferWithStereoNegotiation() {
        let defaults = RTCAudioSessionConfiguration()
        let listen = StreamingAudioLifecycleCoordinator.makeConfiguration(
            for: .receiveOnly, stereoAudio: true, maximumOutputChannels: 2)
        let voice = StreamingAudioLifecycleCoordinator.makeConfiguration(
            for: .sendReceive, stereoAudio: true, negotiatedOutputChannels: 1,
            maximumOutputChannels: 2)
        XCTAssertEqual(listen.outputNumberOfChannels, defaults.outputNumberOfChannels)
        XCTAssertEqual(voice.outputNumberOfChannels, 1)
        XCTAssertEqual(listen.inputNumberOfChannels, 1)
        XCTAssertEqual(listen.mode, AVAudioSession.Mode.voiceChat.rawValue)
        XCTAssertEqual(listen.sampleRate, defaults.sampleRate)
        XCTAssertEqual(listen.ioBufferDuration, defaults.ioBufferDuration)
        XCTAssertEqual(voice.sampleRate, defaults.sampleRate)
        XCTAssertEqual(voice.ioBufferDuration, defaults.ioBufferDuration)
        XCTAssertTrue(listen.categoryOptions.contains(.allowBluetoothHFP))
        XCTAssertTrue(voice.categoryOptions.contains(.allowBluetoothHFP))
    }

    func testNativeNegotiationAndHealthyRouteOnlyUpdateObservations() async throws {
        let recorder = StreamingAudioRegressionEventRecorder()
        let routeObserved = expectation(description: "健康路由只更新音频观测")
        let coordinator = StreamingAudioLifecycleCoordinator { event, payload in
            recorder.record(event, payload: payload)
            if event == "audioRouteChanged",
                payload["routeChangeReason"] == .string("wakeFromSleep")
            {
                routeObserved.fulfill()
            }
        }
        try coordinator.start(audioDirection: .receiveOnly, stereoAudio: true)
        defer { coordinator.stop() }
        let session = RTCAudioSession.sharedInstance()
        let initial = RTCAudioSessionConfiguration.webRTC()
        XCTAssertEqual(initial.outputNumberOfChannels, 1)
        XCTAssertEqual(initial.inputNumberOfChannels, 1)
        XCTAssertEqual(initial.ioBufferDuration, 0.020, accuracy: 0.000001)
        XCTAssertFalse(session.currentRoute.outputs.isEmpty)
        let activationCount = recorder.count("audioSessionActivationStarted")
        for channels in [2, 1, 2] {
            coordinator.updateNegotiatedOutputChannels(channels)
            XCTAssertTrue(RTCAudioSessionConfiguration.webRTC() === initial)
            let payload = try XCTUnwrap(recorder.latest("audioOutputObserved"))
            XCTAssertEqual(payload["negotiatedOutputChannels"], .integer(Int64(channels)))
            XCTAssertEqual(payload["nativePlayoutChannels"], .integer(1))
            XCTAssertEqual(payload["requestedIOBufferDurationMs"], .double(20))
            XCTAssertTrue(session.isAudioEnabled)
        }
        coordinator.audioSessionDidChangeRoute(
            session, reason: .wakeFromSleep, previousRoute: session.currentRoute)
        await fulfillment(of: [routeObserved], timeout: 2)
        // sync 观测同时作为队列屏障，确保路由事件及后续观测处理完成。
        coordinator.updateNegotiatedOutputChannels(2)
        XCTAssertTrue(RTCAudioSessionConfiguration.webRTC() === initial)
        XCTAssertEqual(recorder.count("audioSessionActivationStarted"), activationCount)
        XCTAssertTrue(session.isAudioEnabled)
    }

    func testAudioNegotiationUsesSenderStereoAndScopesPayloadToAudio() {
        let sdp = """
            v=0
            m=video 9 RTP/SAVPF 111
            a=rtpmap:111 H264/90000
            m=audio 9 RTP/SAVPF 111
            a=rtpmap:111 opus/48000/2
            a=fmtp:111 stereo=0;sprop-stereo=1
            """
        XCTAssertEqual(
            StreamingAudioOutputPreferences.negotiatedChannels(in: sdp, stereoRequested: true), 2)
        XCTAssertEqual(
            StreamingAudioOutputPreferences.negotiatedChannels(in: sdp, stereoRequested: false), 1)
        XCTAssertEqual(
            StreamingAudioOutputPreferences.negotiatedChannels(
                in: sdp.replacingOccurrences(of: "sprop-stereo=1", with: "sprop-stereo=0"),
                stereoRequested: true), 1)
        XCTAssertNil(
            StreamingAudioOutputPreferences.negotiatedChannels(
                in: "m=audio 0 RTP/SAVPF 111\na=rtpmap:111 opus/48000/2", stereoRequested: true))
    }
}

private final class StreamingAudioRegressionEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [(String, [String: IOSRuntimeTraceValue])] = []

    func record(_ event: String, payload: [String: IOSRuntimeTraceValue]) {
        lock.lock()
        defer { lock.unlock() }
        events.append((event, payload))
    }

    func count(_ event: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return events.filter { $0.0 == event }.count
    }

    func latest(_ event: String) -> [String: IOSRuntimeTraceValue]? {
        lock.lock()
        defer { lock.unlock() }
        return events.last { $0.0 == event }?.1
    }
}
