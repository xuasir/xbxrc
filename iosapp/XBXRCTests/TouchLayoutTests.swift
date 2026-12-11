import UIKit
import XCTest

@testable import XBXRC

@MainActor
final class TouchLayoutTests: XCTestCase {
  private func engine(_ name: String = "generic", index: Int = 0) throws -> TouchInputAccumulator {
    let input = TouchInputAccumulator()
    input.setViewport(size: CGSize(width: 800, height: 420))
    input.load(try TouchLayoutCatalog.read(name)[index])
    return input
  }

  private func socket(_ input: TouchInputAccumulator, action: TouchAction) throws
    -> TouchControlSocket
  {
    try XCTUnwrap(input.sockets.first { $0.control.action == action })
  }

  private func sample(_ id: Int, _ phase: TouchPointerPhase, _ point: CGPoint)
    -> TouchPointerSample
  {
    .init(id: id, phase: phase, position: point)
  }

  func testRealLayoutsAndCapabilityReports() throws {
    XCTAssertEqual(try TouchLayoutCatalog.read("forza-layouts").count, 2)
    for choice in try TouchLayoutCatalog.builtIn() {
      XCTAssertTrue(
        choice.layout.report.isSupported, "\(choice.id): \(choice.layout.report.issues)")
    }
    let halo = try TouchLayoutCatalog.read("halo-layouts")
    XCTAssertFalse(halo.isEmpty)
    XCTAssertTrue(halo.allSatisfy { $0.report.isRunnable })
    XCTAssertTrue(halo.contains { !$0.report.isFullyCompatible })
    XCTAssertTrue(halo.flatMap { $0.report.issues }.contains { $0.path.contains("axis") })
  }

  func testClusterNullInheritanceAndBlankReplacement() throws {
    let button = TouchJSON.object(["type": .string("button"), "action": .string("gamepadA")])
    let cluster = TouchJSON.array([button, .null])
    XCTAssertEqual(
      TouchLayoutResolver.mergeSlots([cluster, button], [.null, .null]), [cluster, button])
    XCTAssertEqual(
      TouchLayoutResolver.mergeSlots([button], [.object(["type": .string("blank")])]),
      [.object(["type": .string("blank")])])
    let input = try engine("forza-layouts")
    XCTAssertNotNil(input.sockets.first { $0.id == "left/outer/2/1" })
    XCTAssertNotNil(input.sockets.first { $0.id == "left/outer/4/0" })
    XCTAssertNil(input.sockets.first { $0.id == "left/outer/1" })
  }

  func testEveryVisibleControlCenterHitsItsControlAcrossSizes() throws {
    let input = try engine()
    for choice in try TouchLayoutCatalog.builtIn() {
      input.load(choice.layout)
      for size in [
        CGSize(width: 393, height: 610), CGSize(width: 734, height: 215),
        CGSize(width: 1024, height: 1120), CGSize(width: 1280, height: 800),
      ] {
        input.setViewport(size: size)
        for socket in input.sockets {
          XCTAssertEqual(
            TouchLayoutGeometry.hitTest(socket.center, sockets: input.sockets)?.id,
            socket.id, "\(choice.id) \(size) \(socket.id)")
          XCTAssertTrue(
            CGRect(origin: .zero, size: size).contains(socket.frame),
            "\(choice.id) \(size) \(socket.id) \(socket.frame)")
        }
      }
    }
  }

  func testTwoPointersSharingOneButtonReleaseIndependently() throws {
    let input = try engine()
    let button = try socket(input, action: .gamepad("gamepadA"))
    input.process([sample(1, .began, button.center), sample(2, .began, button.center)])
    XCTAssertEqual(input.gamepad.buttonMask, 16)
    input.process([sample(1, .ended, button.center)])
    XCTAssertEqual(input.gamepad.buttonMask, 16)
    input.process([sample(2, .ended, button.center)])
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testDifferentControlsSharingOneActionReleaseIndependently() throws {
    let input = try engine("forza-layouts")
    let gas = try XCTUnwrap(input.sockets.first { $0.id == "right/inner/0" })
    let handbrake = try socket(input, action: .gamepad("gamepadA"))
    let pull = CGPoint(x: gas.center.x, y: gas.center.y - gas.unitSize)
    input.process([
      sample(1, .began, gas.center), sample(1, .moved, pull),
      sample(2, .began, handbrake.center),
    ])
    XCTAssertEqual(input.gamepad.buttonMask & 16, 16)
    XCTAssertEqual(input.gamepad.rightTrigger, 1)
    input.process([sample(2, .ended, handbrake.center)])
    XCTAssertEqual(input.gamepad.buttonMask & 16, 16)
    input.process([sample(1, .ended, pull)])
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testShortTapKeepsBothEdgesWithinOneBatch() throws {
    let input = try engine()
    let button = try socket(input, action: .gamepad("gamepadA"))
    var frame: TouchInputFrame?
    input.onInput = { frame = $0 }
    input.process([sample(1, .began, button.center), sample(1, .ended, button.center)])
    XCTAssertEqual(frame?.events.map(\.phase), [.began, .ended])
    XCTAssertEqual(frame?.transitions.map(\.buttonMask), [16, 0])
    XCTAssertEqual(frame?.gamepad, .neutral)
  }

  func testSimultaneousStickButtonAndTrigger() throws {
    let input = try engine()
    let stick = try XCTUnwrap(input.sockets.first { $0.id == "left/inner/0" })
    let a = try socket(input, action: .gamepad("gamepadA"))
    let trigger = try socket(input, action: .gamepad("rightTrigger"))
    input.process([
      sample(1, .began, stick.center), sample(2, .began, a.center),
      sample(3, .began, trigger.center),
      sample(1, .moved, CGPoint(x: stick.center.x + 100, y: stick.center.y - 100)),
    ])
    XCTAssertEqual(input.gamepad.buttonMask & 16, 16)
    XCTAssertEqual(input.gamepad.rightTrigger, 1)
    XCTAssertEqual(input.gamepad.leftThumbX, 0.7071, accuracy: 0.001)
    XCTAssertEqual(input.gamepad.leftThumbY, 0.7071, accuracy: 0.001)
    input.process([sample(2, .ended, a.center)])
    XCTAssertGreaterThan(input.gamepad.leftThumbX, 0)
    XCTAssertEqual(input.gamepad.rightTrigger, 1)
    input.cancelAll()
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testOrdinaryButtonRollsOverAndReleasesOutside() throws {
    let input = try engine()
    let a = try socket(input, action: .gamepad("gamepadA"))
    let b = try socket(input, action: .gamepad("gamepadB"))
    input.process([sample(1, .began, a.center), sample(1, .moved, b.center)])
    XCTAssertEqual(input.gamepad.buttonMask, 32)
    input.process([sample(1, .moved, CGPoint(x: 400, y: 30))])
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testForzaLayerCancelsReplacedControlAndRestoresBase() throws {
    let input = try engine("forza-layouts")
    let layer = try socket(input, action: .layer("dPadDisplay"))
    let gas = try XCTUnwrap(input.sockets.first { $0.id == "right/inner/0" })
    input.process([sample(1, .began, gas.center), sample(2, .began, layer.center)])
    XCTAssertEqual(input.activeLayers, ["dPadDisplay"])
    XCTAssertEqual(input.gamepad.rightTrigger, 0)
    let pad = try XCTUnwrap(input.sockets.first { $0.id == "right/inner/0" })
    XCTAssertEqual(pad.control.kind, .directionalPad)
    let up = CGPoint(x: pad.center.x, y: pad.center.y - pad.collisionRadius / 2)
    input.process([sample(3, .began, up)])
    XCTAssertEqual(input.gamepad.buttonMask & 256, 256)
    input.process([sample(2, .ended, layer.center)])
    XCTAssertTrue(input.activeLayers.isEmpty)
    XCTAssertEqual(input.gamepad, .neutral)
    XCTAssertEqual(input.sockets.first { $0.id == "right/inner/0" }?.control.kind, .button)
  }

  func testLayerHasMultipleIndependentSources() throws {
    let input = try engine("forza-layouts")
    let button = try socket(input, action: .layer("dPadDisplay"))
    input.process([
      sample(1, .began, button.center), sample(2, .began, button.center),
      sample(1, .ended, button.center),
    ])
    XCTAssertEqual(input.activeLayers, ["dPadDisplay"])
    input.process([sample(2, .ended, button.center)])
    XCTAssertTrue(input.activeLayers.isEmpty)
  }

  func testThrottleStickyAndBrakeRelease() throws {
    let input = try engine("forza-layouts", index: 1)
    let pedal = try XCTUnwrap(input.sockets.first { $0.control.kind == .throttle })
    let up = CGPoint(x: pedal.center.x, y: pedal.center.y - pedal.collisionRadius * 0.8)
    input.process([
      sample(1, .began, pedal.center), sample(1, .moved, up), sample(1, .ended, up),
    ])
    XCTAssertEqual(input.gamepad.rightTrigger, 0.8, accuracy: 0.001)
    XCTAssertEqual(input.gamepad.leftTrigger, 0)
    let down = CGPoint(x: pedal.center.x, y: pedal.center.y + pedal.collisionRadius * 1.6)
    input.process([sample(2, .began, pedal.center), sample(2, .moved, down)])
    XCTAssertEqual(input.gamepad.rightTrigger, 0)
    XCTAssertGreaterThan(input.gamepad.leftTrigger, 0.7)
    input.process([sample(2, .ended, down)])
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testLayoutViewportAndBackgroundCancelEverything() throws {
    let input = try engine("forza-layouts", index: 1)
    let pedal = try XCTUnwrap(input.sockets.first { $0.control.kind == .throttle })
    let up = CGPoint(x: pedal.center.x, y: pedal.center.y - pedal.collisionRadius)
    for reason in ["background", "pageClosed", "layoutChanged"] {
      input.process([sample(1, .began, pedal.center), sample(1, .moved, up)])
      input.cancelAll(reason: reason)
      XCTAssertEqual(input.gamepad, .neutral)
      XCTAssertTrue(input.runtimes.values.allSatisfy { !$0.isActive })
    }
    input.process([
      sample(1, .began, pedal.center), sample(1, .moved, up), sample(1, .ended, up),
    ])
    input.setViewport(size: CGSize(width: 420, height: 800))
    XCTAssertEqual(input.gamepad, .neutral)
    input.load(try TouchLayoutCatalog.read("generic")[0])
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testInvalidCoordinatesAreDiscardedAndPressureIsFinite() throws {
    let input = try engine()
    let a = try socket(input, action: .gamepad("gamepadA"))
    var frame: TouchInputFrame?
    input.onInput = { frame = $0 }
    input.process([
      sample(1, .began, CGPoint(x: CGFloat.nan, y: 0)),
      .init(id: 2, phase: .began, position: a.center, pressure: .infinity),
    ])
    XCTAssertEqual(frame?.pointerCount, 1)
    XCTAssertEqual(frame?.events.first?.pressure, 0)
  }

  func testRecorderExportsEdgesAndNeutralReset() throws {
    let recorder = TouchLayoutRecorder()
    recorder.input.setViewport(size: CGSize(width: 800, height: 420))
    let a = try socket(recorder.input, action: .gamepad("gamepadA"))
    recorder.input.process([sample(1, .began, a.center), sample(1, .ended, a.center)])
    let root = try XCTUnwrap(
      JSONSerialization.jsonObject(with: recorder.export()) as? [String: Any])
    XCTAssertEqual(root["version"] as? Int, 2)
    XCTAssertEqual(root["clock"] as? String, "systemUptimeSeconds")
    XCTAssertNotNil(root["sampling"])
    XCTAssertGreaterThan((root["frames"] as? [Any])?.count ?? 0, 0)
    recorder.refreshPresentation()
    XCTAssertTrue(recorder.recentEvents.contains { $0.contains("A ended") })
    recorder.clear()
    XCTAssertEqual(recorder.latest?.gamepad, .neutral)
    XCTAssertEqual(recorder.frames.count, 1)
  }

  func testAbsoluteJoystickAndExclusivePointer() throws {
    let input = try engine("forza-layouts")
    let stick = try XCTUnwrap(input.sockets.first { $0.id == "left/outer/2/1" })
    let right = CGPoint(x: stick.center.x + stick.unitSize * 0.2, y: stick.center.y)
    input.process([sample(1, .began, right), sample(2, .began, stick.center)])
    XCTAssertGreaterThan(input.gamepad.rightThumbX, 0.1)
    XCTAssertEqual(input.runtimes[stick.id]?.pointers.count, 1)
    input.process([sample(2, .ended, stick.center)])
    XCTAssertGreaterThan(input.gamepad.rightThumbX, 0.1)
    input.process([sample(1, .ended, right)])
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testCapabilityReportIncludesBehaviorsAndUnknownAxisPath() throws {
    let forza = try XCTUnwrap(TouchLayoutCatalog.read("forza-layouts").last)
    XCTAssertTrue(forza.report.behaviors.contains("sticky"))
    XCTAssertTrue(forza.report.behaviors.contains("layer"))
    XCTAssertTrue(forza.report.behaviors.contains("cluster"))
    let data = Data(
      #"{"content":{"left":{"inner":[{"type":"joystick","axis":{"input":"axisXY","output":"leftTrigger","unknownField":1}}]}}}"#
        .utf8)
    let report = try XCTUnwrap(TouchLayoutNormalizer.decode(data).first?.report)
    XCTAssertTrue(report.isRunnable)
    XCTAssertTrue(report.usesStandardFallback == true)
    XCTAssertTrue(
      report.issues.contains { $0.path == "/content/left/inner/0/axis/unknownField" })
  }

  func testTogglePersistsUntilNextTapAndCancelReleasesIt() throws {
    let data = Data(
      #"{"content":{"left":{"inner":[{"type":"button","action":"gamepadA","toggle":true}]}}}"#
        .utf8)
    let layout = try XCTUnwrap(TouchLayoutNormalizer.decode(data).first)
    let input = try engine()
    input.load(layout)
    let a = try socket(input, action: .gamepad("gamepadA"))
    input.process([sample(1, .began, a.center), sample(1, .ended, a.center)])
    XCTAssertEqual(input.gamepad.buttonMask, 16)
    input.process([sample(2, .began, a.center), sample(2, .ended, a.center)])
    XCTAssertEqual(input.gamepad, .neutral)
    input.process([sample(3, .began, a.center), sample(3, .ended, a.center)])
    input.cancelAll()
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testSurfaceRendersTransparentLayersAndCancelPublishesNeutral() throws {
    let input = try engine()
    let surface = TouchLayoutSurfaceView(input: input)
    surface.frame = CGRect(x: 0, y: 0, width: 800, height: 420)
    surface.layoutIfNeeded()
    surface.requestRender()
    XCTAssertTrue(surface.isMultipleTouchEnabled)
    XCTAssertFalse(surface.isOpaque)
    XCTAssertEqual(surface.layer.sublayers?.count, input.sockets.count)
    let format = UIGraphicsImageRendererFormat()
    format.opaque = false
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: surface.bounds.size, format: format).image {
      surface.layer.render(in: $0.cgContext)
    }
    let cgImage = try XCTUnwrap(image.cgImage)
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = try XCTUnwrap(
      CGContext(
        data: &pixel, width: 1, height: 1,
        bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(cgImage, in: CGRect(x: -400, y: -210, width: 800, height: 420))
    XCTAssertEqual(pixel[3], 0, "画面中心保持透明")
    let attachment = XCTAttachment(image: image)
    attachment.name = "generic-transparent-surface"
    attachment.lifetime = .keepAlways
    add(attachment)
    let a = try socket(input, action: .gamepad("gamepadA"))
    input.process([sample(1, .began, a.center)])
    surface.cancel(reason: "background")
    XCTAssertEqual(input.gamepad, .neutral)
    surface.stop()
  }

  func testShortTapFeedbackSurvivesNeutralInputUntilMinimumDuration() throws {
    let input = try engine()
    let a = try socket(input, action: .gamepad("gamepadA"))
    var latest: TouchInputFrame?
    input.onInput = { latest = $0 }
    input.process([sample(1, .began, a.center), sample(1, .ended, a.center)])
    var feedback = TouchPressFeedback()
    let frame = try XCTUnwrap(latest)
    XCTAssertEqual(feedback.update(frame, now: 10), [a.id])
    XCTAssertEqual(input.gamepad, .neutral)
    XCTAssertTrue(feedback.isHighlighted(a.id, now: 10.05))
    XCTAssertTrue(feedback.needsDisplayFrame(now: 10.05))
    XCTAssertFalse(feedback.isHighlighted(a.id, now: 10.15))
    XCTAssertFalse(feedback.needsDisplayFrame(now: 10.15))
  }

  func testHeldFeedbackPersistsAndCancellationClearsIt() throws {
    let input = try engine()
    let a = try socket(input, action: .gamepad("gamepadA"))
    var latest: TouchInputFrame?
    input.onInput = { latest = $0 }
    var feedback = TouchPressFeedback()
    input.process([sample(1, .began, a.center)])
    _ = feedback.update(try XCTUnwrap(latest), now: 10)
    XCTAssertTrue(feedback.isHighlighted(a.id, now: 20))
    XCTAssertFalse(feedback.needsDisplayFrame(now: 20))
    input.process([sample(1, .ended, a.center)])
    _ = feedback.update(try XCTUnwrap(latest), now: 20)
    XCTAssertFalse(feedback.isHighlighted(a.id, now: 20))
    input.process([sample(2, .began, a.center), sample(2, .ended, a.center)])
    _ = feedback.update(try XCTUnwrap(latest), now: 30)
    input.cancelAll(reason: "background")
    _ = feedback.update(try XCTUnwrap(latest), now: 30.01)
    XCTAssertFalse(feedback.isHighlighted(a.id, now: 30.01))
    XCTAssertFalse(feedback.needsDisplayFrame(now: 30.01))
  }

  func testShortTapAndHeldPressDrawVisibleFeedbackAndKeepInputReleaseImmediate() throws {
    let input = try engine()
    let surface = TouchLayoutSurfaceView(input: input)
    surface.frame = CGRect(x: 0, y: 0, width: 800, height: 420)
    surface.layoutIfNeeded()
    surface.controlOpacity = 0.2
    surface.requestRender()
    let a = try socket(input, action: .gamepad("gamepadA"))
    let probe = CGPoint(x: a.center.x - a.diameter * 0.2, y: a.center.y - a.diameter * 0.2)
    let idle = renderSurface(surface)
    var presses = 0
    surface.onPress = { presses += 1 }
    input.process([sample(1, .began, a.center)])
    let held = renderSurface(surface)
    XCTAssertGreaterThan(try alpha(held, at: probe), try alpha(idle, at: probe) + 25)
    XCTAssertEqual(input.gamepad.buttonMask, 16)
    surface.cancel(reason: "reset")
    input.process([sample(2, .began, a.center), sample(2, .ended, a.center)])
    let tapped = renderSurface(surface)
    XCTAssertEqual(input.gamepad, .neutral)
    XCTAssertGreaterThan(try alpha(tapped, at: probe), try alpha(idle, at: probe) + 25)
    XCTAssertEqual(presses, 2)
    surface.cancel(reason: "background")
    XCTAssertEqual(try alpha(renderSurface(surface), at: probe), try alpha(idle, at: probe))
    for (name, image) in [
      ("feedback-idle", idle), ("feedback-held", held), ("feedback-short-tap", tapped),
    ] {
      let attachment = XCTAttachment(image: image)
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    surface.stop()
  }

  func testCoalescedHistoryUsesOriginalIdentityAndKeepsTerminalOnce() throws {
    let input = try engine()
    let a = try socket(input, action: .gamepad("gamepadA"))
    let base = ProcessInfo.processInfo.systemUptime - 1
    let current = TouchPointerSample(
      id: 7, phase: .ended, position: a.center,
      sourceTimestamp: base + 0.03)
    let history = [0.02, 0.01, 0.03].map {
      TouchPointerSample(
        id: 999, phase: .ended, position: a.center,
        sourceTimestamp: base + $0)
    }
    let batch = TouchSampleBatch.coalescing(current: current, history: history)
    XCTAssertEqual(batch.map(\.id), [7, 7, 7])
    XCTAssertEqual(batch.map(\.phase), [.moved, .moved, .ended])
    XCTAssertEqual(batch.map(\.isCoalesced), [true, true, false])
    XCTAssertEqual(
      batch.compactMap(\.sourceTimestamp), [base + 0.01, base + 0.02, base + 0.03])
    input.process([.init(id: 7, phase: .began, position: a.center, sourceTimestamp: base)])
    var frame: TouchInputFrame?
    input.onInput = { frame = $0 }
    input.process(batch)
    XCTAssertEqual(frame?.events.map(\.phase), [.moved, .moved, .ended])
    XCTAssertEqual(input.gamepad, .neutral)
    XCTAssertEqual(input.diagnostics.summary.coalescedSamples, 2)
    let began = TouchPointerSample(
      id: 8, phase: .began, position: a.center, sourceTimestamp: base)
    XCTAssertEqual(TouchSampleBatch.coalescing(current: began, history: history).count, 1)
  }

  func testDuplicateAndStaleMovesAreCountedAndAbnormalTerminalReleases() throws {
    let input = try engine()
    let a = try socket(input, action: .gamepad("gamepadA"))
    let base = ProcessInfo.processInfo.systemUptime - 1
    var frame: TouchInputFrame?
    input.onInput = { frame = $0 }
    input.process([
      .init(id: 1, phase: .began, position: a.center, sourceTimestamp: base),
      .init(id: 1, phase: .moved, position: a.center, sourceTimestamp: base + 0.02),
      .init(id: 1, phase: .moved, position: .zero, sourceTimestamp: base + 0.02),
      .init(id: 1, phase: .moved, position: .zero, sourceTimestamp: base + 0.01),
      .init(
        id: 1, phase: .ended, position: CGPoint(x: CGFloat.nan, y: 0),
        sourceTimestamp: .nan),
    ])
    XCTAssertEqual(frame?.events.map(\.phase), [.began, .moved, .ended])
    XCTAssertEqual(frame?.transitions.map(\.buttonMask), [16, 0])
    XCTAssertEqual(input.gamepad, .neutral)
    let stats = input.diagnostics.summary
    XCTAssertEqual(stats.duplicateSamples, 1)
    XCTAssertEqual(stats.outOfOrderSamples, 1)
    XCTAssertEqual(stats.invalidSamples, 2)
    XCTAssertEqual(stats.beganCount, 1)
    XCTAssertEqual(stats.endedCount, 1)
    input.process([
      .init(id: 2, phase: .began, position: a.center, sourceTimestamp: base + 0.02),
      .init(id: 2, phase: .cancelled, position: a.center, sourceTimestamp: base + 0.01),
    ])
    XCTAssertEqual(input.gamepad, .neutral)
    XCTAssertEqual(input.diagnostics.summary.cancelledCount, 1)
  }

  func testSourceTimingAndCallbackTimingRemainIndependentForMultiplePointers() throws {
    for hz in [60, 120, 240] {
      var now: TimeInterval = 100
      let input = TouchInputAccumulator(clock: { now + 0.0002 })
      input.setViewport(size: CGSize(width: 800, height: 420))
      input.load(try TouchLayoutCatalog.read("generic")[0])
      input.resetDiagnostics()
      let stick = try XCTUnwrap(input.sockets.first { $0.id == "left/inner/0" })
      let a = try socket(input, action: .gamepad("gamepadA"))
      input.process(
        [
          .init(id: 1, phase: .began, position: stick.center, sourceTimestamp: 100),
          .init(id: 2, phase: .began, position: a.center, sourceTimestamp: 100),
        ], timestamp: now)
      let perCallback = hz / 60
      for callback in 1...60 {
        now = 100 + Double(callback) / 60 + 0.001
        var batch: [TouchPointerSample] = []
        for offset in 1...perCallback {
          let index = (callback - 1) * perCallback + offset
          let source = 100 + Double(index) / Double(hz)
          for (id, position) in [(1, stick.center), (2, a.center)] {
            batch.append(
              .init(
                id: id, phase: .moved, position: position,
                sourceTimestamp: source, isCoalesced: offset < perCallback))
          }
        }
        input.process(batch, timestamp: now)
      }
      let stats = input.diagnostics.summary
      XCTAssertEqual(stats.movementIntervals.frequencyHz, Double(hz), accuracy: 0.00001)
      XCTAssertEqual(stats.pointers.count, 2)
      for pointer in stats.pointers {
        XCTAssertEqual(pointer.movementIntervals.frequencyHz, Double(hz), accuracy: 0.00001)
      }
      XCTAssertEqual(stats.callbackIntervals.frequencyHz, 60, accuracy: 0.1)
      XCTAssertEqual(stats.acceptedSamples, hz * 2 + 2)
      XCTAssertEqual(stats.coalescedSamples, (hz - 60) * 2)
      XCTAssertEqual(
        stats.movementIntervals.p99Milliseconds, 1000 / Double(hz), accuracy: 0.001)
      XCTAssertGreaterThan(
        stats.sourceToState.meanMilliseconds, stats.sourceToReceipt.meanMilliseconds)
      input.cancelAll(reason: "background")
      XCTAssertEqual(input.gamepad, .neutral)
      XCTAssertEqual(input.diagnostics.summary.cancelledCount, 2)
      XCTAssertEqual(input.diagnostics.summary.synthesizedCancelCount, 2)
      XCTAssertEqual(input.diagnostics.summary.acceptedSamples, hz * 2 + 2)
    }
  }

  func testRecorderRetainsOrderedEdgesAtCapacityAndDefersPresentation() throws {
    let recorder = TouchLayoutRecorder()
    recorder.input.setViewport(size: CGSize(width: 800, height: 420))
    recorder.clear()
    let a = try socket(recorder.input, action: .gamepad("gamepadA"))
    let previousPresentations = recorder.presentationCount
    for id in 1...2300 {
      recorder.input.process([sample(id, .began, a.center), sample(id, .ended, a.center)])
    }
    XCTAssertEqual(recorder.presentationCount, previousPresentations)
    XCTAssertEqual(recorder.frames.count, TouchLayoutRecorder.maximumFrames)
    XCTAssertEqual(recorder.frames.first?.events.first?.pointerID, 253)
    XCTAssertEqual(recorder.frames.last?.events.map(\.phase), [.began, .ended])
    XCTAssertEqual(recorder.frames.last?.transitions.map(\.buttonMask), [16, 0])
    recorder.refreshPresentation()
    XCTAssertEqual(recorder.evictedFrameCount, 253)
    XCTAssertEqual(recorder.retainedFrameCount, 2048)
    XCTAssertEqual(recorder.sampling?.beganCount, 2300)
    XCTAssertEqual(recorder.sampling?.endedCount, 2300)
    XCTAssertEqual(recorder.sampling?.pointers.count, 12)
    let root = try XCTUnwrap(
      JSONSerialization.jsonObject(with: recorder.export()) as? [String: Any])
    XCTAssertEqual(root["evictedFrames"] as? Int, 253)
    XCTAssertEqual(root["metricWindowCapacity"] as? Int, 4096)
    let last = try XCTUnwrap((root["frames"] as? [[String: Any]])?.last)
    XCTAssertEqual((last["transitionTimestamps"] as? [Double])?.count, 2)
    recorder.clear()
    XCTAssertEqual(recorder.evictedFrameCount, 0)
    XCTAssertEqual(recorder.input.gamepad, .neutral)
  }

  func testTimingWindowBoundsAndNearestRankPercentiles() {
    var window = TouchTimingWindow()
    for index in 1...5000 { window.record(Double(index) / 1000) }
    let summary = window.summary
    XCTAssertEqual(summary.totalCount, 5000)
    XCTAssertEqual(summary.windowCount, 4096)
    XCTAssertEqual(summary.maximumMilliseconds, 5000)
    XCTAssertEqual(summary.p95Milliseconds, 4796)
    XCTAssertEqual(summary.p99Milliseconds, 4960)
    var ring = TouchRingBuffer<Int>(capacity: 3)
    for index in 1...5 { ring.append(index) }
    XCTAssertEqual(ring.elements, [3, 4, 5])
    XCTAssertEqual(ring.evictedCount, 2)
  }

  func testHighRateStickThrottleAndShortTapReplayPreservesEdges() throws {
    struct Result: Encodable {
      let sourceHz: Int
      let callbacks: Int
      let offeredSamples: Int
      let beganEdges: Int
      let terminalEdges: Int
      let elapsedMilliseconds: Double
      let processing: TouchTimingSummary
    }
    var results: [Result] = []
    for hz in [60, 120, 240] {
      let input = try engine("forza-layouts", index: 1)
      let stick = try XCTUnwrap(input.sockets.first { $0.control.kind == .joystick })
      let pedal = try XCTUnwrap(input.sockets.first { $0.control.kind == .throttle })
      let a = try socket(input, action: .gamepad("gamepadA"))
      var begins = 0
      var terminals = 0
      var samples = 0
      input.onInput = { frame in
        begins += frame.events.filter { $0.phase == .began }.count
        terminals +=
          frame.events.filter { $0.phase == .ended || $0.phase == .cancelled }.count
        samples += frame.events.count
        XCTAssertEqual(frame.transitions.count, frame.transitionTimestamps.count)
      }
      input.resetDiagnostics()
      let start = ProcessInfo.processInfo.systemUptime
      input.process([sample(1, .began, stick.center), sample(2, .began, pedal.center)])
      let perCallback = hz / 60
      for callback in 1...600 {
        var batch: [TouchPointerSample] = []
        for offset in 1...perCallback {
          let index = (callback - 1) * perCallback + offset
          let fraction = Double(index % 60) / 60
          batch.append(
            sample(
              1, .moved,
              CGPoint(
                x: stick.center.x + cos(fraction * .pi * 2) * 30,
                y: stick.center.y + sin(fraction * .pi * 2) * 30)))
          batch.append(
            sample(
              2, .moved,
              CGPoint(
                x: pedal.center.x,
                y: pedal.center.y - pedal.collisionRadius * fraction)))
        }
        batch.append(sample(callback + 2, .began, a.center))
        batch.append(sample(callback + 2, .ended, a.center))
        input.process(batch)
        XCTAssertGreaterThanOrEqual(input.gamepad.rightTrigger, 0)
        XCTAssertLessThanOrEqual(input.gamepad.rightTrigger, 1)
      }
      input.cancelAll(reason: "background")
      let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
      let stats = input.diagnostics.summary
      XCTAssertEqual(begins, 602)
      XCTAssertEqual(terminals, begins)
      XCTAssertEqual(samples, hz * 10 * 2 + 1204)
      XCTAssertEqual(input.gamepad, .neutral)
      XCTAssertEqual(
        stats.invalidSamples + stats.duplicateSamples + stats.outOfOrderSamples, 0)
      XCTAssertLessThan(
        stats.processing.p99Milliseconds, 8,
        "处理 P99 应低于现有 8ms 输入轮询预算")
      results.append(
        .init(
          sourceHz: hz, callbacks: stats.callbackCount,
          offeredSamples: stats.offeredSamples, beganEdges: begins,
          terminalEdges: terminals,
          elapsedMilliseconds: elapsed, processing: stats.processing))
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let attachment = XCTAttachment(
      data: try encoder.encode(results), uniformTypeIdentifier: "public.json")
    attachment.name = "sampling-pressure-replay"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private static let originalDrivingJSON = #"""
    {"$schema":"https://raw.githubusercontent.com/microsoft/xbox-game-streaming-tools/master/touch-adaptation-kit/schemas/layout/v3.1/layout.json","content":{"left":{"inner":[{"type":"joystick","axis":{"input":"axisX","output":"leftJoystickX","deadzone":{"threshold":0.1}},"styles":{"default":{"knob":{"faceImage":{"type":"icon","value":"steering"}}},"idle":{"outline":{"stroke":{"color":"#fff","opacity":0,"type":"solid"}}}}}]},"right":{"inner":[{"type":"button","action":"rightTrigger","styles":{"default":{"faceImage":{"type":"icon","value":"gasPedal"}}}}],"outer":[[{"type":"button","action":"gamepadA","styles":{"default":{"faceImage":{"type":"icon","value":"handbrake2"}}}},null],{"type":"button","action":"gamepadB","styles":{"default":{"faceImage":{"type":"icon","value":"close"}}}},[{"type":"button","action":"leftTrigger","styles":{"default":{"faceImage":{"type":"icon","value":"brakePedal"}}}},null],{"type":"button","action":"gamepadX","styles":{"default":{"faceImage":{"type":"icon","value":"interact"}}}}]},"upper":{"right":[{"type":"button","action":"menu"}]},"lower":{"center":{"type":"button","action":"rightBumper","styles":{"default":{"faceImage":{"type":"icon","value":"switchCamera"}}}}}}}
    """#
  private static let originalFightingJSON = #"""
    {"$schema":"https://raw.githubusercontent.com/microsoft/xbox-game-streaming-tools/master/touch-adaptation-kit/schemas/layout/v3.1/layout.json","content":{"left":{"inner":[{"type":"directionalPad","scale":2}]},"right":{"inner":[{"type":"arcadeButtons","lightPunch":{"action":"gamepadX","styles":{"default":{"faceImage":{"type":"icon","value":"lightPunch"}}}},"mediumPunch":{"action":"gamepadY","styles":{"default":{"faceImage":{"type":"icon","value":"mediumPunch"}}}},"heavyPunch":{"action":"rightBumper","styles":{"default":{"faceImage":{"type":"icon","value":"heavyPunch"}}}},"lightKick":{"action":"gamepadA","styles":{"default":{"faceImage":{"type":"icon","value":"lightKick"}}}},"mediumKick":{"action":"gamepadB","styles":{"default":{"faceImage":{"type":"icon","value":"mediumKick"}}}},"heavyKick":{"action":"leftBumper","styles":{"default":{"faceImage":{"type":"icon","value":"heavyKick"}}}}}]},"upper":{"right":[{"type":"button","action":"menu"}]}}}
    """#

  private func customEngine(_ control: [String: Any]) throws -> TouchInputAccumulator {
    let data = try JSONSerialization.data(withJSONObject: [
      "$schema": "https://schema.play.xbox.com/layout/v4.1/layout.json",
      "content": ["right": ["inner": [control]]],
    ])
    let layout = try XCTUnwrap(TouchLayoutNormalizer.decode(data).first)
    XCTAssertTrue(layout.report.isSupported, "\(layout.report.issues)")
    let input = TouchInputAccumulator()
    input.setViewport(size: CGSize(width: 800, height: 420))
    input.load(layout)
    return input
  }

  func testMicrosoftVPrefixedOriginalLayoutsPassCapabilityChecks() throws {
    for original in [Self.originalDrivingJSON, Self.originalFightingJSON] {
      let layout = try XCTUnwrap(TouchLayoutNormalizer.decode(Data(original.utf8)).first)
      XCTAssertTrue(layout.report.isSupported, "\(layout.report.issues)")
      let future = original.replacingOccurrences(of: "/v3.1/", with: "/v5.0/")
      let unsupported = try XCTUnwrap(TouchLayoutNormalizer.decode(Data(future.utf8)).first)
      XCTAssertTrue(unsupported.report.isRunnable)
      XCTAssertFalse(unsupported.report.isFullyCompatible)
      XCTAssertTrue(unsupported.report.issues.contains { $0.path == "/$schema" })
    }
  }

  func testTouchpadVelocityExpiresWhileActionsRemainHeld() throws {
    let input = try customEngine([
      "type": "touchpad", "renderAsButton": true,
      "action": ["gamepadX", "rightTrigger"],
      "axis": ["input": "axisXY", "output": "rightJoystick", "sensitivity": 2],
    ])
    let pad = try XCTUnwrap(input.sockets.first)
    let moved = CGPoint(x: pad.center.x + 5, y: pad.center.y - 2.5)
    input.process(
      [
        .init(id: 1, phase: .began, position: pad.center, sourceTimestamp: 100),
        .init(id: 1, phase: .moved, position: moved, sourceTimestamp: 100.01),
      ], timestamp: 100.01)
    XCTAssertEqual(input.gamepad.rightThumbX, 1, accuracy: 0.001)
    XCTAssertEqual(input.gamepad.rightThumbY, 0.5, accuracy: 0.001)
    XCTAssertEqual(input.gamepad.buttonMask, 64)
    XCTAssertEqual(input.gamepad.rightTrigger, 1)
    XCTAssertTrue(input.needsTimeUpdate)
    input.advance(at: 100.029)
    XCTAssertGreaterThan(input.gamepad.rightThumbX, 0)
    input.advance(at: 100.031)
    XCTAssertEqual(input.gamepad.rightThumbX, 0)
    XCTAssertEqual(input.gamepad.rightThumbY, 0)
    XCTAssertEqual(input.gamepad.buttonMask, 64)
    XCTAssertEqual(input.gamepad.rightTrigger, 1)
    XCTAssertFalse(input.needsTimeUpdate)
    let resumed = CGPoint(x: moved.x + 1, y: moved.y)
    input.process(
      [.init(id: 1, phase: .moved, position: resumed, sourceTimestamp: 100.11)],
      timestamp: 100.11)
    XCTAssertEqual(input.gamepad.rightThumbX, 0.1, accuracy: 0.001)
    XCTAssertEqual(input.gamepad.rightThumbY, 0)
    XCTAssertTrue(input.needsTimeUpdate)
    input.process([sample(1, .ended, resumed)], timestamp: 100.12)
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testTouchpadZeroElapsedTimeAndLayoutReplacementReleaseInput() throws {
    let input = try customEngine([
      "type": "touchpad", "action": "gamepadA",
      "axis": [
        ["input": "axisX", "output": "rightJoystickX"],
        ["input": "axisY", "output": "rightJoystickY"],
      ],
    ])
    let pad = try XCTUnwrap(input.sockets.first)
    let moved = CGPoint(x: pad.center.x + 0.5, y: pad.center.y + 0.25)
    input.process([sample(1, .began, pad.center), sample(1, .moved, moved)], timestamp: 200)
    XCTAssertEqual(input.gamepad.rightThumbX, 0.5, accuracy: 0.001)
    XCTAssertEqual(input.gamepad.rightThumbY, -0.25, accuracy: 0.001)
    XCTAssertEqual(input.gamepad.buttonMask, 16)
    input.load(try TouchLayoutCatalog.read("generic")[0])
    XCTAssertEqual(input.gamepad, .neutral)
    XCTAssertFalse(input.needsTimeUpdate)
    input.advance(at: 201)
    XCTAssertEqual(input.gamepad, .neutral)
    XCTAssertTrue(input.runtimes.values.allSatisfy { $0.pointers.isEmpty })
  }

  func testButtonStyleFollowsTogglePullAndDisabledState() throws {
    let input = try customEngine([
      "type": "button", "action": "gamepadA", "pullAction": "gamepadX", "toggle": true,
      "styles": [
        "default": ["background": ["type": "color", "value": "#fff"]],
        "activated": ["background": ["value": "#000"]],
        "toggled": ["background": ["value": "#0f0"]],
        "pulled": ["background": ["value": "#00f"]],
        "disabled": ["background": ["value": "#888"]],
      ],
    ])
    let button = try XCTUnwrap(input.sockets.first)
    func background() -> String? {
      button.control.visualStyle(runtime: input.runtimes[button.id])["background"]?["value"]?
        .string
    }
    XCTAssertEqual(background(), "#fff")
    input.process([sample(1, .began, button.center)])
    XCTAssertEqual(background(), "#000")
    input.process([sample(1, .ended, button.center)])
    XCTAssertEqual(background(), "#0f0")
    input.process([
      sample(2, .began, button.center),
      sample(2, .moved, CGPoint(x: button.center.x, y: button.center.y - button.unitSize)),
    ])
    XCTAssertEqual(background(), "#00f")
    var properties = try XCTUnwrap(button.control.properties.object)
    properties["enabled"] = .bool(false)
    let disabled = TouchControl(id: button.id, kind: .button, properties: .object(properties))
    XCTAssertEqual(
      disabled.visualStyle(runtime: input.runtimes[button.id])["background"]?["value"]?
        .string,
      "#888")
    input.cancelAll()
    XCTAssertEqual(input.gamepad, .neutral)
    XCTAssertEqual(background(), "#fff")
  }

  func testArcadeOriginalSupportsBetweenButtonRowCombosAndIndependentRelease() throws {
    let layout = try XCTUnwrap(
      TouchLayoutNormalizer.decode(Data(Self.originalFightingJSON.utf8)).first)
    let input = TouchInputAccumulator()
    input.setViewport(size: CGSize(width: 800, height: 420))
    input.load(layout)
    let arcade = try XCTUnwrap(input.sockets.first { $0.control.kind == .arcadeButtons })
    let buttons = TouchArcadeGeometry.buttons(in: arcade)
    XCTAssertEqual(buttons.count, 6)
    let x = try XCTUnwrap(buttons.first { $0.id.hasSuffix("lightPunch") })
    let y = try XCTUnwrap(buttons.first { $0.id.hasSuffix("mediumPunch") })
    let between = CGPoint(x: (x.center.x + y.center.x) / 2, y: x.center.y)
    input.process([sample(1, .began, between)])
    XCTAssertEqual(input.gamepad.buttonMask, 64 | 128)
    input.process([sample(2, .began, y.center), sample(1, .ended, between)])
    XCTAssertEqual(input.gamepad.buttonMask, 128)
    let row = CGPoint(x: arcade.center.x, y: arcade.center.y - arcade.collisionRadius * 0.85)
    input.process([sample(3, .began, row), sample(2, .ended, y.center)])
    XCTAssertEqual(input.gamepad.buttonMask, 64 | 128 | 8192)
    input.process([sample(3, .ended, row)])
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testEightArcadeButtonsKeepHiddenButtonOutOfCombos() throws {
    let input = try customEngine([
      "type": "arcadeButtons",
      "lightPunch": ["action": "gamepadX", "visible": false],
      "mediumPunch": ["action": "gamepadY"],
      "heavyPunch": ["action": "rightBumper"],
      "specialPunch": ["action": ["leftThumb", "rightThumb"]],
      "lightKick": ["action": "gamepadA"],
      "mediumKick": ["action": "gamepadB"],
      "heavyKick": ["action": "leftBumper"],
      "specialKick": ["action": "leftTrigger"],
    ])
    let arcade = try XCTUnwrap(input.sockets.first)
    XCTAssertEqual(TouchArcadeGeometry.buttons(in: arcade).count, 7)
    let row = CGPoint(x: arcade.center.x, y: arcade.center.y - arcade.collisionRadius * 0.85)
    input.process([sample(1, .began, row)])
    XCTAssertEqual(input.gamepad.buttonMask, 128 | 8192 | 16384 | 32768)
    input.cancelAll(reason: "background")
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testDirectionalPadUsesDeclaredDeadzoneAndNeighboringDirections() throws {
    let input = try customEngine([
      "type": "directionalPad", "deadzone": 0.5,
      "interaction": ["activationType": "allowNeighboring"],
    ])
    let pad = try XCTUnwrap(input.sockets.first)
    let near = CGPoint(x: pad.center.x + pad.collisionRadius * 0.4, y: pad.center.y)
    input.process([sample(1, .began, near)])
    XCTAssertEqual(input.gamepad, .neutral)
    let diagonal = CGPoint(
      x: pad.center.x + pad.collisionRadius * 0.45,
      y: pad.center.y - pad.collisionRadius * 0.45)
    input.process([sample(1, .moved, diagonal)])
    XCTAssertEqual(input.gamepad.buttonMask, 256 | 2048)
    input.process([sample(1, .cancelled, diagonal)])
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testResponseCurvesStayFiniteAndFollowAxisMapping() throws {
    for kind in ["circular", "circular-inverse"] {
      let curve = try XCTUnwrap(
        TouchResponseCurve.parse(
          .object([
            "type": .string(kind), "range": .array([.number(0), .number(1)]),
          ])))
      XCTAssertEqual(curve.apply(0), 0)
      XCTAssertEqual(curve.apply(1), 1, accuracy: 0.000001)
      XCTAssertEqual(curve.apply(-1), -1, accuracy: 0.000001)
      XCTAssertEqual(curve.apply(-0.5), -curve.apply(0.5), accuracy: 0.000001)
      let expected = kind == "circular" ? 1 - sqrt(0.5) : sqrt(0.5)
      XCTAssertEqual(curve.apply(0.5), expected, accuracy: 0.000001)
      var previous = -1.0
      for step in -100...100 {
        let value = curve.apply(Double(step) / 100)
        XCTAssertTrue(value.isFinite)
        XCTAssertGreaterThanOrEqual(value, previous - 0.000001)
        previous = value
      }
      let input = try customEngine([
        "type": "joystick", "relative": false, "expand": false,
        "axis": [
          "input": "axisX", "output": "leftJoystickX",
          "responseCurve": ["type": kind, "range": [0, 1]],
        ],
      ])
      let stick = try XCTUnwrap(input.sockets.first)
      let half = CGPoint(x: stick.center.x + stick.unitSize / 4, y: stick.center.y)
      input.process([sample(1, .began, half)])
      XCTAssertEqual(input.gamepad.leftThumbX, Float(expected), accuracy: 0.00001)
      input.cancelAll()
      XCTAssertEqual(input.gamepad, .neutral)
    }
    let zeroRange = try XCTUnwrap(
      TouchResponseCurve.parse(
        .object([
          "type": .string("circular-inverse"), "range": .array([.number(0), .number(0)]),
        ])))
    XCTAssertEqual(zeroRange.apply(0.5), 0.5)
    XCTAssertEqual(zeroRange.apply(.infinity), 0)
  }

  func testHorizontalJoystickIgnoresVerticalMovementForItsActionThreshold() throws {
    let input = try customEngine([
      "type": "joystick", "action": "gamepadB", "actionThreshold": 0.5,
      "axis": ["input": "axisX", "output": "leftJoystickX"],
    ])
    let stick = try XCTUnwrap(input.sockets.first)
    let vertical = CGPoint(x: stick.center.x, y: stick.center.y - 100)
    input.process([sample(1, .began, stick.center), sample(1, .moved, vertical)])
    XCTAssertEqual(input.gamepad, .neutral)
    let horizontal = CGPoint(x: stick.center.x + 100, y: vertical.y)
    input.process([sample(1, .moved, horizontal)])
    XCTAssertEqual(input.gamepad.leftThumbX, 1)
    XCTAssertEqual(input.gamepad.leftThumbY, 0)
    XCTAssertEqual(input.gamepad.buttonMask, 32)
    input.cancelAll()
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testInvalidNewControlFieldsStillBlockSaving() throws {
    for control: [String: Any] in [
      ["type": "directionalPad", "deadzone": 2],
      ["type": "directionalPad", "interaction": ["activationType": 7]],
      [
        "type": "touchpad", "renderAsButton": 1,
        "axis": ["input": "axisXY", "output": "rightJoystick"],
      ],
      [
        "type": "joystick",
        "axis": [
          "input": "axisXY", "output": "leftJoystick",
          "responseCurve": ["type": "circular", "range": [0, 1], "extra": 1],
        ],
      ],
    ] {
      let data = try JSONSerialization.data(withJSONObject: [
        "content": ["right": ["inner": [control]]]
      ])
      let layout = try XCTUnwrap(TouchLayoutNormalizer.decode(data).first)
      XCTAssertTrue(layout.report.isRunnable, "\(control)")
      XCTAssertFalse(layout.report.isFullyCompatible, "\(control)")
    }
  }

  func testArcadeDrawingsExposeEachRealButtonAndTouchpadCornersHit() throws {
    let layout = try XCTUnwrap(
      TouchLayoutNormalizer.decode(Data(Self.originalFightingJSON.utf8)).first)
    let input = TouchInputAccumulator()
    input.load(layout)
    let surface = TouchLayoutSurfaceView(input: input)
    surface.frame = CGRect(x: 0, y: 0, width: 800, height: 420)
    surface.layoutIfNeeded()
    let arcade = try XCTUnwrap(input.sockets.first { $0.control.kind == .arcadeButtons })
    let buttons = TouchArcadeGeometry.buttons(in: arcade)
    let elements = (surface.accessibilityElements ?? []).compactMap {
      $0 as? UIAccessibilityElement
    }
    for button in buttons {
      XCTAssertTrue(
        elements.contains { $0.accessibilityIdentifier == "touch-control-" + button.id })
    }
    let picture = XCTAttachment(image: renderSurface(surface))
    picture.name = "official-arcade-buttons"
    picture.lifetime = .keepAlways
    add(picture)
    surface.stop()

    let padInput = try customEngine([
      "type": "touchpad", "axis": ["input": "axisXY", "output": "rightJoystick"],
    ])
    let pad = try XCTUnwrap(padInput.sockets.first)
    let corner = CGPoint(
      x: pad.center.x + pad.collisionRadius * 0.8,
      y: pad.center.y + pad.collisionRadius * 0.8)
    XCTAssertTrue(pad.contains(corner))
    padInput.process([sample(1, .began, corner)])
    XCTAssertTrue(try XCTUnwrap(padInput.runtimes[pad.id]).isActive)
    padInput.cancelAll()
  }

  private func renderSurface(_ surface: UIView) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.opaque = false
    format.scale = 1
    return UIGraphicsImageRenderer(size: surface.bounds.size, format: format).image {
      surface.layer.render(in: $0.cgContext)
    }
  }

  func testForzaCameraHasPressFeedbackWithTransparentDefaultOutline() throws {
    let input = try engine("forza-layouts")
    let surface = TouchLayoutSurfaceView(input: input)
    surface.frame = CGRect(x: 0, y: 0, width: 800, height: 420)
    surface.layoutIfNeeded()
    let camera = try XCTUnwrap(input.sockets.first { $0.id == "left/outer/2/1" })
    let probe = CGPoint(
      x: camera.center.x - camera.diameter * 0.1,
      y: camera.center.y - camera.diameter * 0.1)
    let idle = renderSurface(surface)
    input.process([sample(1, .began, camera.center)])
    let pressed = renderSurface(surface)
    XCTAssertGreaterThan(try alpha(pressed, at: probe), try alpha(idle, at: probe) + 25)
    surface.cancel(reason: "background")
    XCTAssertEqual(input.gamepad, .neutral)
    surface.stop()
  }

  private func alpha(_ image: UIImage, at point: CGPoint) throws -> Int {
    let pixelImage = try XCTUnwrap(
      image.cgImage?.cropping(to: CGRect(x: point.x, y: point.y, width: 1, height: 1)))
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = try XCTUnwrap(
      CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8,
        bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(pixelImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return Int(pixel[3])
  }
}

extension TouchLayoutTests {
  private func fusionEngine() throws -> TouchInputAccumulator {
    let input = TouchInputAccumulator()
    input.setViewport(size: CGSize(width: 844, height: 390))
    input.load(try TouchLayoutCatalog.preset(.fusion))
    return input
  }

  private func regionPoint(_ input: TouchInputAccumulator, id: String) throws -> CGPoint {
    let region = try XCTUnwrap(input.sockets.first { $0.id == id }?.inputRegion)
    for y in stride(from: region.minY + 20, to: region.maxY - 20, by: 20) {
      for x in stride(from: region.minX + 20, to: region.maxX - 20, by: 20) {
        let point = CGPoint(x: x, y: y)
        if TouchLayoutGeometry.hitTest(point, sockets: input.sockets)?.id == id {
          return point
        }
      }
    }
    XCTFail("区域缺少独立落指点: \(id)")
    throw TouchLayoutError.invalid("没有区域空白")
  }

  func testFusionAllFifteenButtonsAndBothAxesInEitherOrder() throws {
    let input = try fusionEngine()
    let buttons = input.sockets.filter { $0.control.kind == .button }
    XCTAssertEqual(buttons.count, 15)
    let actions = buttons.compactMap { button -> String? in
      guard case .gamepad(let name) = button.control.action else { return nil }
      return name
    }
    XCTAssertEqual(
      Set(actions),
      Set(TouchGamepadMapping.masks.keys).subtracting(["leftThumb", "rightThumb"])
        .union(["leftTrigger", "rightTrigger"]))
    XCTAssertTrue(input.isFusion)
    let left = try regionPoint(input, id: "left/inner/0")
    let right = try regionPoint(input, id: "right/inner/0")
    let leftMoved = CGPoint(x: left.x + 20, y: left.y - 10)
    let rightMoved = CGPoint(x: right.x + 4, y: right.y - 2)
    for button in buttons {
      let expected = TouchGamepadMapping.state(contributions: [
        try XCTUnwrap(input.runtimes[button.id]).socket.control.action.map { action in
          var contribution = TouchInputContribution()
          contribution.add(action)
          return contribution
        } ?? TouchInputContribution()
      ])
      for axesFirst in [false, true] {
        input.cancelAll(reason: "testReset")
        let axisBegin = [sample(1, .began, left), sample(2, .began, right)]
        input.process(axesFirst ? axisBegin : [sample(3, .began, button.center)], timestamp: 100)
        input.process(axesFirst ? [sample(3, .began, button.center)] : axisBegin, timestamp: 100)
        input.process(
          [sample(1, .moved, leftMoved), sample(2, .moved, rightMoved)], timestamp: 100.01)
        XCTAssertGreaterThan(input.gamepad.leftThumbX, 0, button.id)
        XCTAssertGreaterThan(input.gamepad.rightThumbX, 0, button.id)
        XCTAssertEqual(input.gamepad.buttonMask, expected.buttonMask, button.id)
        XCTAssertEqual(input.gamepad.leftTrigger, expected.leftTrigger, button.id)
        XCTAssertEqual(input.gamepad.rightTrigger, expected.rightTrigger, button.id)
        // 释放游戏键不释放左右区域，释放一侧不释放另一侧。
        input.process([sample(3, .ended, button.center)], timestamp: 100.011)
        XCTAssertEqual(input.gamepad.buttonMask, 0)
        XCTAssertEqual(input.gamepad.leftTrigger, 0)
        XCTAssertEqual(input.gamepad.rightTrigger, 0)
        XCTAssertGreaterThan(input.gamepad.leftThumbX, 0)
        XCTAssertGreaterThan(input.gamepad.rightThumbX, 0)
        input.process([sample(1, .ended, leftMoved)], timestamp: 100.012)
        XCTAssertEqual(input.gamepad.leftThumbX, 0)
        XCTAssertGreaterThan(input.gamepad.rightThumbX, 0)
        input.process([sample(2, .ended, rightMoved)], timestamp: 100.013)
        XCTAssertEqual(input.gamepad, .neutral)
      }
    }
  }

  func testFusionPointerLockExclusiveAxesAndNoLateAttachment() throws {
    let input = try fusionEngine()
    let left = try regionPoint(input, id: "left/inner/0")
    let right = try regionPoint(input, id: "right/inner/0")
    let a = try socket(input, action: .gamepad("gamepadA"))
    let blank = CGPoint(x: 422, y: 190)
    XCTAssertNil(TouchLayoutGeometry.hitTest(blank, sockets: input.sockets))
    input.process([sample(1, .began, left), sample(2, .began, left), sample(3, .began, blank)])
    XCTAssertEqual(input.runtimes["left/inner/0"]?.pointers.count, 1)
    input.process([sample(1, .ended, left), sample(2, .moved, left), sample(3, .moved, a.center)])
    XCTAssertTrue(try XCTUnwrap(input.runtimes["left/inner/0"]).pointers.isEmpty)
    XCTAssertEqual(input.gamepad, .neutral, "第二轴指和空白起始指不自动接管")
    input.cancelAll(reason: "testReset")
    input.process([sample(1, .began, left), sample(2, .began, a.center)])
    input.process([sample(1, .moved, a.center), sample(2, .moved, right)])
    XCTAssertEqual(input.runtimes["left/inner/0"]?.feedbackPosition, a.center)
    XCTAssertTrue(try XCTUnwrap(input.runtimes["right/inner/0"]).pointers.isEmpty)
    XCTAssertEqual(input.gamepad.buttonMask, 16, "按钮拖入区域仍保持原动作")
    input.process([sample(2, .ended, right)])
    XCTAssertEqual(input.gamepad.buttonMask, 0, "区域滑过按钮不转交")
    XCTAssertGreaterThan(input.gamepad.leftThumbX, 0)
    input.cancelAll(reason: "menu")
    XCTAssertEqual(input.gamepad, .neutral)
    XCTAssertTrue(input.runtimes.values.allSatisfy { $0.pointers.isEmpty })
  }

  func testFusionSameButtonMultiplePointersReleaseLocally() throws {
    let input = try fusionEngine()
    let a = try socket(input, action: .gamepad("gamepadA"))
    input.process([sample(1, .began, a.center), sample(2, .began, a.center)])
    XCTAssertEqual(input.gamepad.buttonMask, 16)
    input.process([sample(1, .ended, a.center)])
    XCTAssertEqual(input.gamepad.buttonMask, 16)
    input.process([sample(2, .cancelled, a.center)])
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testFusionPolicyBelongsToLoadedPreset() throws {
    let input = try fusionEngine()
    input.setConfiguration(.init())
    XCTAssertTrue(input.isFusion)
    XCTAssertEqual(input.sockets.compactMap(\.inputRegion).count, 2)
    let standard = try TouchLayoutCatalog.standard()
    let foreignLayout = TouchLayout(
      id: TouchLayoutBase.fusion.id, name: standard.name, author: standard.author,
      content: standard.content, report: standard.report,
      compiledControls: standard.compiledControls)
    input.load(foreignLayout)
    input.setConfiguration(.init(base: .fusion))
    XCTAssertFalse(input.isFusion)
    XCTAssertTrue(input.sockets.compactMap(\.inputRegion).isEmpty)
  }

  func testFusionBothSticksKeepFixedOriginAndSustainedDeflection() throws {
    let input = try fusionEngine()
    let left = try regionPoint(input, id: "left/inner/0")
    let right = try regionPoint(input, id: "right/inner/0")
    XCTAssertEqual(input.runtimes["right/inner/0"]?.socket.control.kind, .joystick)
    input.process([sample(1, .began, left), sample(2, .began, right)], timestamp: 100)
    XCTAssertEqual(input.gamepad, .neutral)
    input.process([
      sample(1, .moved, CGPoint(x: left.x + 2, y: left.y + 2)),
      sample(2, .moved, CGPoint(x: right.x - 3, y: right.y)),
    ], timestamp: 100.001)
    XCTAssertEqual(input.gamepad, .neutral, "两侧 8% 径向死区吸收落指抖动")
    let far = CGPoint(x: left.x + 300, y: left.y)
    input.process([sample(1, .moved, far)], timestamp: 100.01)
    XCTAssertEqual(input.gamepad.leftThumbX, 1)
    input.process([sample(1, .moved, left)], timestamp: 100.02)
    XCTAssertEqual(input.gamepad.leftThumbX, 0, "离开区域再返回原点不积分漂移")
    let moved = CGPoint(x: right.x + 21, y: right.y - 10.5)
    input.process([sample(2, .moved, moved)], timestamp: 100.03)
    let held = input.gamepad
    XCTAssertEqual(held.rightThumbX, 0.5, accuracy: 0.001)
    XCTAssertEqual(held.rightThumbY, 0.25, accuracy: 0.001)
    for timestamp in [100.051, 101, 160] {
      input.advance(at: timestamp)
      XCTAssertEqual(input.gamepad, held, "静止拖住持续保留右摇杆偏移")
    }
    input.process([sample(2, .moved, moved)], timestamp: 160.01)
    XCTAssertEqual(input.gamepad, held, "同位置回调保持偏移")
    XCTAssertEqual(input.runtimes["right/inner/0"]?.feedbackPosition, moved)
    input.process([sample(2, .moved, CGPoint(x: right.x + 300, y: right.y))], timestamp: 160.02)
    XCTAssertEqual(input.gamepad.rightThumbX, 1, "跨出右侧区域持续归属右摇杆")
    input.process([sample(2, .moved, right)], timestamp: 160.03)
    XCTAssertEqual(input.gamepad, .neutral, "回到落指原点准确回中")
    input.process([sample(2, .moved, moved)], timestamp: 160.04)
    input.setViewport(size: CGSize(width: 390, height: 422))
    XCTAssertEqual(input.gamepad, .neutral)
    XCTAssertNil(input.runtimes["right/inner/0"]?.feedbackPosition)
  }

  func testFusionRightStickReleaseAndCancellationPreserveOtherInputs() throws {
    let input = try fusionEngine()
    let left = try regionPoint(input, id: "left/inner/0")
    let right = try regionPoint(input, id: "right/inner/0")
    let rt = try socket(input, action: .gamepad("rightTrigger"))
    let leftMoved = CGPoint(x: left.x + 21, y: left.y)
    let rightMoved = CGPoint(x: right.x - 21, y: right.y + 10.5)
    for phase in [TouchPointerPhase.ended, .cancelled] {
      input.cancelAll(reason: "testReset")
      input.process(
        [
          sample(1, .began, left), sample(2, .began, right), sample(3, .began, rt.center),
        ], timestamp: 200)
      input.process(
        [
          sample(1, .moved, leftMoved), sample(2, .moved, rightMoved),
        ], timestamp: 200.01)
      let held = input.gamepad
      input.advance(at: 260)
      XCTAssertEqual(input.gamepad, held, "双摇杆和 RT 静止保持 60 秒")
      XCTAssertEqual(input.gamepad.rightThumbX, -0.5, accuracy: 0.001)
      XCTAssertEqual(input.gamepad.rightThumbY, -0.25, accuracy: 0.001)
      input.process([sample(2, phase, rightMoved)], timestamp: 260.01)
      XCTAssertEqual(input.gamepad.rightThumbX, 0)
      XCTAssertEqual(input.gamepad.rightThumbY, 0)
      XCTAssertEqual(input.gamepad.leftThumbX, 0.5, accuracy: 0.001)
      XCTAssertEqual(input.gamepad.rightTrigger, 1)
      XCTAssertNil(input.runtimes["right/inner/0"]?.feedbackPosition)
      input.cancelAll(reason: "menu")
      XCTAssertEqual(input.gamepad, .neutral)
    }
  }

  func testFusionDoubleTapHoldsBothStickButtonsWithAxesAndReleasesLocally() throws {
    let input = try fusionEngine()
    let left = try regionPoint(input, id: "left/inner/0")
    let right = try regionPoint(input, id: "right/inner/0")
    let rt = try socket(input, action: .gamepad("rightTrigger"))
    input.process([sample(1, .began, left), sample(2, .began, right)], timestamp: 100)
    input.process([sample(1, .ended, left), sample(2, .ended, right)], timestamp: 100.05)
    XCTAssertEqual(input.gamepad, .neutral)
    input.process(
      [
        sample(3, .began, left), sample(4, .began, right), sample(5, .began, rt.center),
      ], timestamp: 100.2)
    XCTAssertEqual(input.gamepad.buttonMask, 49_152)
    let leftMoved = CGPoint(x: left.x + 21, y: left.y)
    let rightMoved = CGPoint(x: right.x - 21, y: right.y)
    input.process(
      [
        sample(3, .moved, leftMoved), sample(4, .moved, rightMoved),
      ], timestamp: 100.21)
    input.advance(at: 160)
    XCTAssertEqual(input.gamepad.buttonMask, 49_152)
    XCTAssertEqual(input.gamepad.leftThumbX, 0.5, accuracy: 0.001)
    XCTAssertEqual(input.gamepad.rightThumbX, -0.5, accuracy: 0.001)
    XCTAssertEqual(input.gamepad.rightTrigger, 1)
    input.process([sample(3, .ended, leftMoved)], timestamp: 160.01)
    XCTAssertEqual(input.gamepad.buttonMask, 32_768)
    XCTAssertEqual(input.gamepad.leftThumbX, 0)
    XCTAssertEqual(input.gamepad.rightThumbX, -0.5, accuracy: 0.001)
    input.process([sample(4, .cancelled, rightMoved)], timestamp: 160.02)
    XCTAssertEqual(input.gamepad.buttonMask, 0)
    XCTAssertEqual(input.gamepad.rightThumbX, 0)
    XCTAssertEqual(input.gamepad.rightTrigger, 1)
    input.cancelAll(reason: "menu")
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testFusionDoubleTapRejectsDragLongTapDistanceDelayAndCancellation() throws {
    for scenario in ["drag", "longTap", "distance", "delay", "cancelled", "menu", "otherSide"] {
      let input = try fusionEngine()
      let left = try regionPoint(input, id: "left/inner/0")
      input.process([sample(1, .began, left)], timestamp: 100)
      if scenario == "drag" {
        input.process([sample(1, .moved, CGPoint(x: left.x + 20, y: left.y))], timestamp: 100.02)
        input.process([sample(1, .moved, left)], timestamp: 100.03)
      }
      input.process(
        [sample(1, scenario == "cancelled" ? .cancelled : .ended, left)],
        timestamp: scenario == "longTap" ? 100.5 : 100.05)
      if scenario == "menu" { input.cancelAll(reason: "menu") }
      let next =
        scenario == "distance"
        ? CGPoint(x: left.x + 50, y: left.y)
        : (scenario == "otherSide" ? try regionPoint(input, id: "right/inner/0") : left)
      input.process(
        [sample(2, .began, next)],
        timestamp: ["longTap", "delay"].contains(scenario) ? 100.7 : 100.2)
      XCTAssertEqual(input.gamepad.buttonMask, 0, scenario)
    }
  }

  func testFusionQuickDoubleTapPreservesPressReleaseEdgesAndExclusivePointer() throws {
    let input = try fusionEngine()
    let left = try regionPoint(input, id: "left/inner/0")
    input.process([sample(1, .began, left)], timestamp: 100)
    input.process([sample(1, .ended, left)], timestamp: 100.05)
    var frames: [TouchInputFrame] = []
    input.onInput = { frames.append($0) }
    input.process([sample(2, .began, left), sample(2, .ended, left)], timestamp: 100.2)
    XCTAssertEqual(frames.last?.transitions.map(\.buttonMask), [16_384, 0])
    input.process([sample(3, .began, left)], timestamp: 100.25)
    XCTAssertEqual(input.gamepad.buttonMask, 0, "第三次落指开始新的双击序列")
    input.process([sample(4, .began, left), sample(3, .ended, left)], timestamp: 100.3)
    input.process([sample(4, .moved, left)], timestamp: 100.35)
    XCTAssertEqual(input.gamepad.buttonMask, 0, "第二根手指沿既有独占规则保持未归属")
    XCTAssertTrue(try XCTUnwrap(input.runtimes["left/inner/0"]).pointers.isEmpty)
    let standard = try customEngine([
      "type": "joystick", "relative": true,
      "axis": ["input": "axisXY", "output": "leftJoystick"],
    ])
    let point = try XCTUnwrap(standard.sockets.first).center
    standard.process([sample(1, .began, point)], timestamp: 200)
    standard.process([sample(1, .ended, point)], timestamp: 200.05)
    standard.process([sample(2, .began, point)], timestamp: 200.2)
    XCTAssertEqual(standard.gamepad.buttonMask, 0)
  }

  func testFusionLearningHintsFollowBothSimulatedSticks() throws {
    for (id, side, press) in [("left/inner/0", "左侧", "L3"), ("right/inner/0", "右侧", "R3")] {
      let input = try fusionEngine()
      let control = try XCTUnwrap(input.sockets.first { $0.id == id }?.control)
      let point = try regionPoint(input, id: id)
      func hint() -> String {
        TouchFusionLearningHints.region(control, runtime: input.runtimes[id])
      }
      XCTAssertTrue(hint().contains(side) && hint().contains("双击 " + press))
      input.process([sample(1, .began, point)], timestamp: 100)
      XCTAssertTrue(hint().contains("准备"))
      input.process([sample(1, .moved, CGPoint(x: point.x + 22, y: point.y))], timestamp: 100.02)
      XCTAssertTrue(hint().contains("回原点或松手回中"))
      input.process([sample(1, .ended, point)], timestamp: 100.05)
      XCTAssertTrue(hint().contains("双击 " + press))
      input.process([sample(2, .began, point)], timestamp: 101)
      input.process([sample(2, .ended, point)], timestamp: 101.05)
      input.process([sample(3, .began, point)], timestamp: 101.2)
      XCTAssertTrue(hint().contains(press + " 已按下"))
      input.process([sample(3, .moved, CGPoint(x: point.x + 22, y: point.y))], timestamp: 101.21)
      XCTAssertTrue(hint().contains(press + " + "))
      input.cancelAll(reason: "previewClosed")
      XCTAssertTrue(hint().contains("双击 " + press))
    }
  }

  func testFusionLearningSurfaceKeepsHintFixedAndLimitsItToTrial() throws {
    let input = try fusionEngine()
    let surface = TouchLayoutSurfaceView(input: input)
    surface.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
    surface.requestRender()
    func labels() -> [CALayer] {
      (surface.layer.sublayers ?? []).flatMap { $0.sublayers ?? [] }
        .filter { $0.name == "touch-learning-hint" && !$0.isHidden }
    }
    XCTAssertTrue(labels().isEmpty)
    surface.showsLearningHints = true
    surface.requestRender()
    XCTAssertEqual(labels().count, 2)
    let leftLabel = try XCTUnwrap(
      labels().compactMap { $0 as? CATextLayer }.first {
        ($0.string as? String)?.contains("左侧") == true
      })
    let initial = leftLabel.convert(leftLabel.bounds, to: surface.layer)
    let point = try regionPoint(input, id: "left/inner/0")
    input.process([sample(1, .began, point)], timestamp: ProcessInfo.processInfo.systemUptime)
    input.process(
      [sample(1, .moved, CGPoint(x: point.x + 22, y: point.y))],
      timestamp: ProcessInfo.processInfo.systemUptime)
    XCTAssertEqual(leftLabel.convert(leftLabel.bounds, to: surface.layer), initial)
    XCTAssertTrue((leftLabel.string as? String)?.contains("移动中") == true)
    surface.showsLearningHints = false
    surface.requestRender()
    XCTAssertTrue(labels().isEmpty)
    surface.showsLearningHints = true
    surface.onMoveControl = { _, _, _, _ in }
    surface.requestRender()
    XCTAssertTrue(labels().isEmpty)
    surface.stop()
  }

  func testFusionButtonsKeepXboxColorsAndRoundOutlines() throws {
    let input = try fusionEngine()
    let surface = TouchLayoutSurfaceView(input: input)
    surface.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
    surface.layoutIfNeeded()
    defer { surface.stop() }
    let palette = try XCTUnwrap(input.layout?.colorPalette)
    for action in [
      "dPadUp", "dPadDown", "dPadLeft", "dPadRight",
      "gamepadA", "gamepadB", "gamepadX", "gamepadY",
    ] {
      let button = try socket(input, action: .gamepad(action))
      let root = try XCTUnwrap(surface.layer.sublayers?.first { $0.name == button.id })
      let outline = try XCTUnwrap(root.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
      XCTAssertEqual(outline.path, UIBezierPath(ovalIn: root.bounds.insetBy(dx: 1, dy: 1)).cgPath)
      XCTAssertEqual(outline.lineWidth, 0.7)
      if action.hasPrefix("gamepad") {
        let letter = String(action.suffix(1))
        let label = try XCTUnwrap(root.sublayers?.compactMap { $0 as? CATextLayer }.first {
          !$0.isHidden && $0.string as? String == letter
        })
        let color = try XCTUnwrap(
          TouchStylePalette.color("colors/system_actionColor" + letter, palette: palette))
        XCTAssertEqual(label.foregroundColor, color.cgColor)
      }
    }
  }

  private func snapshotFusion(_ name: String, surface: TouchLayoutSurfaceView) {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: surface.bounds.size, format: format).image {
      UIColor(AppThemePalette.canvas).resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark)).setFill()
      $0.fill(surface.bounds)
      surface.layer.render(in: $0.cgContext)
    }
    let attachment = XCTAttachment(image: image)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testFusionSurfaceFollowsBothPointersAndPassesGameBlank() throws {
    let input = try fusionEngine()
    let surface = TouchLayoutSurfaceView(input: input)
    surface.capturesEmptySpace = false
    surface.controlOpacity = Float(MobilePreferences().touchPreset(.fusion).appearance.opacity)
    surface.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
    surface.layoutIfNeeded()
    defer { surface.stop() }
    let left = try regionPoint(input, id: "left/inner/0")
    let right = try regionPoint(input, id: "right/inner/0")
    XCTAssertTrue(surface.point(inside: left, with: nil))
    XCTAssertFalse(surface.point(inside: CGPoint(x: 422, y: 190), with: nil))
    func layer(_ name: String) throws -> CALayer {
      try XCTUnwrap(surface.layer.sublayers?.first { $0.name == name })
    }
    let regions = input.sockets.filter { $0.inputRegion != nil }
    XCTAssertEqual(regions.count, 2)
    for socket in regions {
      XCTAssertTrue(try layer(socket.id).isHidden)
    }
    snapshotFusion("fusion-landscape-idle", surface: surface)
    input.process([sample(1, .began, left), sample(2, .began, right)], timestamp: 100)
    let leftMoved = CGPoint(x: left.x + 20, y: left.y - 8)
    let rightMoved = CGPoint(x: right.x - 8, y: right.y + 4)
    input.process([sample(1, .moved, leftMoved), sample(2, .moved, rightMoved)], timestamp: 100.01)
    surface.requestRender()
    for (id, point) in [("left/inner/0", leftMoved), ("right/inner/0", rightMoved)] {
      let contact = try layer(id)
      XCTAssertEqual(contact.bounds.size, CGSize(width: 36, height: 36))
      XCTAssertEqual(contact.position, point)
      XCTAssertFalse(contact.isHidden)
      XCTAssertEqual(contact.sublayers?.filter { !$0.isHidden }.count, 1, "只显示触点圆")
      XCTAssertGreaterThanOrEqual(contact.opacity, 0.85)
      XCTAssertGreaterThan(contact.zPosition, try layer("right/outer/3").zPosition)
    }
    snapshotFusion("fusion-native-landscape-both-axes", surface: surface)
    input.process([sample(1, .ended, leftMoved)], timestamp: 100.02)
    XCTAssertTrue(try layer("left/inner/0").isHidden)
    XCTAssertFalse(try layer("right/inner/0").isHidden)
    surface.cancel(reason: "menu")
    XCTAssertEqual(input.gamepad, .neutral)
    for socket in regions { XCTAssertTrue(try layer(socket.id).isHidden) }
    input.process([sample(1, .began, left), sample(2, .began, right)], timestamp: 101)
    input.process([sample(1, .ended, left), sample(2, .ended, right)], timestamp: 101.05)
    input.process([sample(1, .began, left), sample(2, .began, right)], timestamp: 101.2)
    for (id, title) in [("left/inner/0", "L3"), ("right/inner/0", "R3")] {
      let contact = try layer(id)
      let label = try XCTUnwrap(
        contact.sublayers?.compactMap { $0 as? CATextLayer }.first { !$0.isHidden })
      XCTAssertEqual(label.string as? String, title)
    }
    surface.cancel(reason: "menu")
    surface.frame.size = CGSize(width: 320, height: 284)
    surface.layoutIfNeeded()
    snapshotFusion("fusion-compact-idle", surface: surface)
    input.load(try TouchLayoutCatalog.standard())
    XCTAssertFalse(try layer("left/inner/0").isHidden)
  }

  func testFusionSystemButtonsHideAndWakeWithoutSendingTheRevealTouch() async throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
    let input = try fusionEngine()
    let surface = TouchLayoutSurfaceView(input: input)
    surface.frame = window.bounds
    surface.capturesEmptySpace = false
    window.addSubview(surface)
    defer { surface.removeFromSuperview() }
    surface.layoutIfNeeded()
    surface.render()
    let menu = try socket(input, action: .gamepad("menu"))
    let guide = try socket(input, action: .gamepad("guide"))
    let a = try socket(input, action: .gamepad("gamepadA"))
    let gap = CGPoint(x: (menu.hitFrame.maxX + guide.hitFrame.minX) / 2, y: menu.center.y)
    let systemLayers = (surface.layer.sublayers ?? []).filter { $0.name?.hasPrefix("upper/right/") == true }
    func send(_ samples: TouchPointerSample...) {
      surface.processTouches(samples, timestamp: ProcessInfo.processInfo.systemUptime)
    }
    XCTAssertEqual(systemLayers.count, 3)
    XCTAssertTrue(systemLayers.allSatisfy { !$0.isHidden })
    try await Task.sleep(for: .seconds(2))
    XCTAssertTrue(systemLayers.allSatisfy { !$0.isHidden })
    try await Task.sleep(for: .milliseconds(1200))
    surface.render()
    XCTAssertTrue(systemLayers.allSatisfy(\.isHidden))
    snapshotFusion("fusion-three-seconds", surface: surface)
    XCTAssertTrue(surface.point(inside: gap, with: nil))
    XCTAssertFalse(surface.point(inside: CGPoint(x: surface.bounds.midX, y: gap.y), with: nil))
    send(sample(1, .began, a.center), sample(2, .began, menu.center))
    send(sample(2, .moved, guide.center), sample(2, .ended, guide.center))
    XCTAssertEqual(input.gamepad.buttonMask, 16, "唤回手指完整消费，同时按住的 A 继续生效")
    surface.render()
    XCTAssertTrue(systemLayers.allSatisfy { !$0.isHidden })
    send(sample(3, .began, menu.center))
    XCTAssertEqual(input.gamepad.buttonMask, 16 | 4)
    try await Task.sleep(for: .milliseconds(3150))
    surface.render()
    XCTAssertTrue(systemLayers.allSatisfy { !$0.isHidden }, "按住系统键期间保持显示")
    send(sample(3, .ended, menu.center), sample(1, .ended, a.center))
    surface.render()
    try await Task.sleep(for: .milliseconds(3150))
    surface.render()
    XCTAssertTrue(systemLayers.allSatisfy(\.isHidden))
    send(sample(4, .began, gap), sample(4, .ended, gap))
    surface.render()
    XCTAssertTrue(systemLayers.allSatisfy { !$0.isHidden })
    XCTAssertEqual(input.gamepad, .neutral)
  }

  func testFusionEditorCapturesCanvasWithoutSelectingRegionBlank() throws {
    let input = try fusionEngine()
    let surface = TouchLayoutSurfaceView(input: input)
    surface.onMoveControl = { _, _, _, _ in }
    surface.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
    surface.layoutIfNeeded()
    defer { surface.stop() }
    let left = try regionPoint(input, id: "left/inner/0")
    XCTAssertTrue(surface.point(inside: left, with: nil), "编辑画布捕获空白")
    XCTAssertNil(
      TouchLayoutGeometry.hitTest(left, sockets: input.sockets, includeRegions: false),
      "区域背景不能替编辑控件参与选择")
    surface.capturesEmptySpace = false
    XCTAssertFalse(surface.point(inside: left, with: nil))
    let a = try socket(input, action: .gamepad("gamepadA"))
    XCTAssertTrue(surface.point(inside: a.center, with: nil))
    XCTAssertEqual(
      TouchLayoutGeometry.hitTest(a.center, sockets: input.sockets, includeRegions: false)?.id, a.id
    )
    for zone in input.sockets where zone.inputRegion != nil {
      XCTAssertFalse(zone.contains(zone.center, includeRegion: false))
      XCTAssertTrue(try XCTUnwrap(surface.layer.sublayers?.first { $0.name == zone.id }).isHidden)
      let elements = surface.accessibilityElements as? [UIAccessibilityElement] ?? []
      XCTAssertFalse(elements.contains { $0.accessibilityIdentifier == "touch-control-" + zone.id })
    }
    XCTAssertEqual(input.gamepad, .neutral)
  }
}
