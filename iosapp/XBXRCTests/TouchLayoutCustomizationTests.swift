import UIKit
import XCTest

@testable import XBXRC

@MainActor
final class TouchLayoutCustomizationTests: XCTestCase {
    func testGameFavoriteAndAppearancePersistAndReconcileSavedIdentity() throws {
        let suite = "XBXRC.TouchFavorites.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let item = XboxSavedTouchLayout(
            id: "official:bundle:default", productId: "GAME", xboxTitleId: "1",
            gameName: "游戏", bundleId: "bundle", bundleVersion: "1", layoutId: "default",
            layoutName: "操作",
            isDefault: true, contentHash: "hash", revision: "rev", savedAtMs: 1, lastUsedAtMs: 0,
            byteCount: 1)
        let store = AppSettingsStore(defaults: defaults)
        store.mobile.setFavoriteTouchLayout(item)
        store.mobile.savedTouchAppearances[item.id] = .init(opacity: 0.4, scale: 1.2)
        let restored = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(restored.mobile.favoriteTouchLayout(for: "1", in: [item])?.id, item.id)
        XCTAssertNil(restored.mobile.favoriteTouchLayout(for: "2", in: [item]))
        XCTAssertEqual(restored.mobile.savedTouchAppearance(for: item.id).scale, 1.2)
        restored.mobile.reconcileSavedTouchLayouts([])
        XCTAssertTrue(restored.mobile.gameTouchLayoutIDs.isEmpty)
        XCTAssertTrue(restored.mobile.savedTouchAppearances.isEmpty)
    }

    func testDraftHistoryCoalescesDragAndRestoresOnlySelectedControl() {
        let a = "right/inner/1"
        let b = "left/outer/1"
        var draft = TouchLayoutTemplate(name: "我的布局")
        draft.setPosition(CGPoint(x: 0.8, y: 0.5), for: a, orientation: .portrait)
        draft.setPosition(CGPoint(x: 0.2, y: 0.5), for: b, orientation: .portrait)
        draft.setPosition(CGPoint(x: 0.7, y: 0.6), for: a, orientation: .landscape)
        var history = TouchLayoutEditHistory(draft)
        history.beginChange()
        for x in [0.7, 0.6, 0.5] {
            history.draft.setPosition(CGPoint(x: x, y: 0.5), for: a, orientation: .portrait)
        }
        history.endChange()
        XCTAssertTrue(history.canUndo)
        history.undo()
        XCTAssertEqual(history.draft, draft)
        XCTAssertFalse(history.canUndo)
        history.resetControl(a, orientation: .portrait)
        XCTAssertNil(history.draft.portrait[a])
        XCTAssertEqual(history.draft.portrait[b], draft.portrait[b])
        XCTAssertEqual(history.draft.landscape, draft.landscape)
        history.undo()
        XCTAssertFalse(history.hasChanges)
    }

    func testTemplatesPersistBothOrientationsAndIndependentAppearance() throws {
        let suite = "XBXRC.TouchTemplates.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppSettingsStore(defaults: defaults)
        var draft = TouchLayoutTemplate(name: "我的布局", appearance: .init(opacity: 0.4, scale: 1.3))
        draft.setPosition(CGPoint(x: 0.4, y: 0.3), for: "right/inner/1", orientation: .landscape)
        draft.setPosition(CGPoint(x: 0.6, y: 0.7), for: "right/inner/1", orientation: .portrait)
        XCTAssertTrue(store.mobile.saveTouchTemplate(draft))
        let restored = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(restored.mobile.selectedTouchTemplate, draft)
        XCTAssertEqual(
            restored.mobile.touchConfiguration(for: .landscape).positions["right/inner/1"]?.x, 0.4)
        XCTAssertEqual(
            restored.mobile.touchConfiguration(for: .portrait).positions["right/inner/1"]?.x, 0.6)
        restored.mobile.touchLayoutID = "classic"
        restored.mobile.saveTouchAppearance(.init(opacity: 0.8, scale: 0.9), for: "classic")
        restored.mobile.touchLayoutID = draft.id
        XCTAssertEqual(restored.mobile.selectedTouchAppearance, draft.appearance)
        restored.mobile.saveTouchAppearance(.init(opacity: 0.3, scale: 1.1), for: draft.id)
        let final = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(final.mobile.selectedTouchAppearance, .init(opacity: 0.3, scale: 1.1))
        XCTAssertEqual(final.mobile.touchPreset(.standard).appearance, .init(opacity: 0.8, scale: 0.9))
        XCTAssertEqual(final.mobile.touchPreset(.fusion).appearance, .init())
    }

    func testPresetSaveCopyAndRestoreKeepLayoutIdentities() throws {
        var preferences = MobilePreferences()
        preferences.touchOpacity = 0.45
        var fusion = preferences.touchPreset(.fusion)
        XCTAssertEqual(fusion.appearance.opacity, 0.45)
        fusion.appearance = .init(opacity: 0.8, scale: 1.2)
        fusion.setPosition(CGPoint(x: 0.2, y: 0.4), for: "left/inner/0", orientation: .landscape)
        fusion.setPosition(CGPoint(x: 0.4, y: 0.5), for: "left/inner/0", orientation: .portrait)
        XCTAssertTrue(preferences.saveTouchTemplate(fusion))
        preferences = try JSONDecoder().decode(
            MobilePreferences.self, from: JSONEncoder().encode(preferences)).normalized()
        XCTAssertEqual(preferences.touchLayoutID, TouchLayoutBase.fusion.id)
        XCTAssertEqual(preferences.selectedTouchLayout, fusion)
        XCTAssertTrue(preferences.touchLayoutTemplates.isEmpty)
        XCTAssertEqual(preferences.touchPreset(.standard).appearance.opacity, 0.45)

        var copy = fusion
        copy.name = "我的融合布局"
        copy.appearance.scale = 1.3
        XCTAssertTrue(preferences.saveTouchTemplate(copy, asNew: true))
        let savedCopy = try XCTUnwrap(preferences.selectedTouchTemplate)
        XCTAssertNotEqual(savedCopy.id, fusion.id)
        XCTAssertEqual(savedCopy.name, copy.name)
        XCTAssertEqual(savedCopy.appearance, copy.appearance)
        XCTAssertEqual(savedCopy.portrait, fusion.portrait)
        XCTAssertEqual(preferences.touchPreset(.fusion), fusion)

        var history = TouchLayoutEditHistory(fusion)
        history.restoreDefaults()
        XCTAssertTrue(history.draft.portrait.isEmpty && history.draft.landscape.isEmpty)
        XCTAssertEqual(history.draft.appearance, .init())
        XCTAssertEqual(preferences.touchPreset(.fusion), fusion)
        history.undo()
        XCTAssertEqual(history.draft, fusion)
        history.restoreDefaults()
        XCTAssertTrue(preferences.saveTouchTemplate(history.draft))
        XCTAssertEqual(preferences.selectedTouchLayout, history.draft)
        XCTAssertEqual(preferences.selectedTouchLayout.selection, .preset(.fusion))
        XCTAssertEqual(preferences.touchLayoutTemplates, [savedCopy])
    }

    func testUpdateCloneDeleteAndLimitPreserveSavedTemplate() {
        var preferences = MobilePreferences()
        var draft = TouchLayoutTemplate()
        XCTAssertTrue(preferences.saveTouchTemplate(draft))
        XCTAssertFalse(preferences.selectedTouchLayoutName.isEmpty)
        draft.name = "修改后的布局"
        draft.setPosition(CGPoint(x: 0.5, y: 0.4), for: "right/inner/1", orientation: .landscape)
        XCTAssertTrue(preferences.saveTouchTemplate(draft))
        XCTAssertEqual(preferences.touchLayoutTemplates.count, 1)
        XCTAssertTrue(preferences.saveTouchTemplate(draft, asNew: true))
        let cloneID = preferences.touchLayoutID
        XCTAssertNotEqual(cloneID, draft.id)
        XCTAssertEqual(preferences.selectedTouchTemplate?.landscape, draft.landscape)
        preferences.deleteTouchTemplate(cloneID)
        XCTAssertEqual(preferences.touchLayoutID, "classic")
        for _ in 1..<TouchLayoutTemplate.maximumCount {
            XCTAssertTrue(preferences.saveTouchTemplate(TouchLayoutTemplate()))
        }
        let full = preferences
        XCTAssertFalse(preferences.saveTouchTemplate(draft, asNew: true))
        XCTAssertEqual(preferences, full)
        XCTAssertTrue(preferences.saveTouchTemplate(draft))
        XCTAssertEqual(preferences.touchLayoutTemplates.count, 20)
        let preset = preferences.touchPreset(.standard)
        XCTAssertTrue(preferences.saveTouchTemplate(preset))
        XCTAssertFalse(preferences.saveTouchTemplate(preset, asNew: true))
        XCTAssertEqual(preferences.selectedTouchLayout, preset)
    }

    func testCorruptTemplateDoesNotDiscardOtherTemplatesOrOldSettings() throws {
        let template = TouchLayoutTemplate(name: "有效模板")
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(template))
        let data = try JSONSerialization.data(withJSONObject: [
            "touchOpacity": 0.4, "invertLeftY": true, "touchLayoutID": template.id,
            "touchLayoutTemplates": [object, ["id": "invalid"], NSNull()],
        ])
        let preferences = try JSONDecoder().decode(MobilePreferences.self, from: data).normalized()
        XCTAssertEqual(preferences.touchLayoutTemplates, [template])
        XCTAssertEqual(preferences.touchLayoutID, template.id)
        XCTAssertEqual(preferences.touchOpacity, 0.4)
        XCTAssertTrue(preferences.invertLeftY)
        let old = try JSONDecoder().decode(
            MobilePreferences.self,
            from: Data(#"{"touchLayoutID":"forza:layout-1","touchOpacity":0.35}"#.utf8)
        ).normalized()
        XCTAssertEqual(old.touchLayoutID, "classic")
        XCTAssertEqual(old.selectedTouchAppearance, .init(opacity: 0.35, scale: 1))
    }

    func testNormalizationFiltersUnknownControlsAndBoundsValues() throws {
        var template = TouchLayoutTemplate(name: "  " + String(repeating: "名", count: 45) + "  ")
        template.landscape = [
            "right/inner/1": TouchPoint(CGPoint(x: -1, y: 3)),
            "right/inner/2": TouchPoint(CGPoint(x: Double.nan, y: 0.3)),
            "unknown": TouchPoint(CGPoint(x: 0.5, y: 0.5)),
        ]
        template.appearance = .init(opacity: .nan, scale: 8)
        var preferences = MobilePreferences()
        preferences.touchLayoutID = template.id
        var unsupported = template
        unsupported.version = 99
        preferences.touchLayoutTemplates = [unsupported, template, template]
        let normalized = preferences.normalized()
        let restored = try XCTUnwrap(normalized.selectedTouchTemplate)
        XCTAssertEqual(normalized.touchLayoutTemplates.count, 1)
        XCTAssertEqual(restored.name.count, 40)
        XCTAssertEqual(restored.landscape, ["right/inner/1": TouchPoint(CGPoint(x: 0, y: 1))])
        XCTAssertEqual(restored.appearance, .init(opacity: 0.65, scale: 1.5))
        preferences.touchLayoutID = UUID().uuidString
        XCTAssertEqual(preferences.normalized().touchLayoutID, "classic")
    }

    func testConfiguredSocketsStayInViewportAndShareHitGeometryAcrossSizes() throws {
        let layout = try TouchLayoutCatalog.standard()
        for size in [
            CGSize(width: 390, height: 844), CGSize(width: 844, height: 390),
            CGSize(width: 834, height: 1194), CGSize(width: 1194, height: 834),
        ] {
            let viewport = StreamingTouchViewportPolicy.frame(in: size)
            for scale in [0.75, 1.0, 1.5] {
                let input = TouchInputAccumulator()
                input.load(layout)
                input.setConfiguration(
                    .init(
                        positions: ["right/inner/1": TouchPoint(CGPoint(x: 0.5, y: 0.2))],
                        scale: scale))
                input.setViewport(size: viewport.size)
                for socket in input.sockets {
                    XCTAssertTrue(
                        CGRect(origin: .zero, size: viewport.size).contains(socket.frame),
                        "\(size) \(socket.id)")
                    XCTAssertGreaterThanOrEqual(socket.collisionRadius, 22)
                    if size.height > size.width {
                        XCTAssertGreaterThanOrEqual(
                            socket.frame.minY + viewport.minY, size.height / 2)
                    }
                }
                let a = try XCTUnwrap(input.sockets.first { $0.id == "right/inner/1" })
                XCTAssertEqual(
                    TouchLayoutGeometry.hitTest(a.center, sockets: input.sockets)?.id, a.id)
                input.process([.init(id: 1, phase: .began, position: a.center)])
                XCTAssertEqual(input.gamepad.buttonMask, 16)
                input.process([.init(id: 1, phase: .ended, position: a.center)])
                XCTAssertEqual(input.gamepad, .neutral)
            }
        }
    }

    func testScalingChangesDrawingAndJoystickUnitAndConfigurationReleasesHeldInput() throws {
        let input = TouchInputAccumulator()
        input.load(try TouchLayoutCatalog.standard())
        input.setViewport(size: CGSize(width: 844, height: 390))
        input.setConfiguration(.init())
        let stick = try XCTUnwrap(input.sockets.first { $0.id == "left/inner/0" })
        let a = try XCTUnwrap(input.sockets.first { $0.id == "right/inner/1" })
        input.process([.init(id: 1, phase: .began, position: a.center)])
        XCTAssertEqual(input.gamepad.buttonMask, 16)
        var last: TouchInputFrame?
        input.onInput = { last = $0 }
        input.setConfiguration(.init(identity: UUID().uuidString, scale: 1.5))
        XCTAssertEqual(input.gamepad, .neutral)
        XCTAssertEqual(last?.pointerCount, 0)
        XCTAssertEqual(last?.reason, "configurationChanged")
        let scaled = try XCTUnwrap(input.sockets.first { $0.id == stick.id })
        XCTAssertEqual(scaled.diameter, stick.diameter * 1.5, accuracy: 0.001)
        XCTAssertEqual(scaled.unitSize, stick.unitSize * 1.5, accuracy: 0.001)
        input.process([
            .init(id: 1, phase: .moved, position: a.center),
            .init(id: 1, phase: .ended, position: a.center),
        ])
        XCTAssertEqual(input.gamepad, .neutral)
    }

    func testDraggedEdgePositionsClampWithLargeControlsAndInvalidValuesFallback() throws {
        let layout = try TouchLayoutCatalog.standard()
        let size = CGSize(width: 390, height: 422)
        let base = TouchLayoutGeometry.sockets(content: layout.content, size: size)
        for point in [CGPoint(x: -10, y: -10), CGPoint(x: 10, y: 10)] {
            let configuration = TouchLayoutConfiguration(
                positions: Dictionary(
                    uniqueKeysWithValues:
                        base.map { ($0.id, TouchPoint(point)) }), scale: 1.5)
            let sockets = TouchLayoutGeometry.configured(
                base, size: size, insets: .init(), configuration: configuration)
            for socket in sockets {
                XCTAssertTrue(CGRect(origin: .zero, size: size).contains(socket.frame))
            }
        }
        let defaultSockets = TouchLayoutGeometry.configured(
            base, size: size, insets: .init(), configuration: .init())
        let invalid = TouchLayoutGeometry.configured(
            base, size: size, insets: .init(),
            configuration: .init(
                positions: ["right/inner/1": TouchPoint(CGPoint(x: Double.nan, y: Double.nan))],
                scale: .nan))
        XCTAssertEqual(invalid, defaultSockets)
    }

    func testControlDrawingAndHitAreasAvoidSafeAreaAcrossViewportSizesAndScales() throws {
        let layout = try TouchLayoutCatalog.standard()
        for (size, windowInsets, surfaceInsets) in [
            (
                CGSize(width: 390, height: 844),
                UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0),
                TouchSurfaceInsets(bottom: 34)
            ),
            (
                CGSize(width: 844, height: 390),
                UIEdgeInsets(top: 0, left: 62, bottom: 21, right: 0),
                TouchSurfaceInsets(left: 62, bottom: 21)
            ),
            (
                CGSize(width: 844, height: 390),
                UIEdgeInsets(top: 0, left: 0, bottom: 21, right: 62),
                TouchSurfaceInsets(bottom: 21, right: 62)
            ),
            (
                CGSize(width: 1024, height: 768),
                UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0),
                TouchSurfaceInsets(top: 24, bottom: 20)
            ),
            (
                CGSize(width: 768, height: 1024),
                UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0),
                TouchSurfaceInsets(bottom: 20)
            ),
        ] {
            let viewport = StreamingTouchViewportPolicy.frame(in: size)
            let safe = CGRect(origin: .zero, size: size).inset(by: windowInsets)
            let base = TouchLayoutGeometry.sockets(
                content: layout.content, size: viewport.size, insets: surfaceInsets)
            for scale in [0.75, 1.0, 1.5] {
                for edge in [nil, CGPoint.zero, CGPoint(x: 1, y: 1)] as [CGPoint?] {
                    let positions =
                        edge.map { point in
                            Dictionary(
                                uniqueKeysWithValues: base.map { ($0.id, TouchPoint(point)) })
                        } ?? [:]
                    let sockets = TouchLayoutGeometry.configured(
                        base, size: viewport.size, insets: surfaceInsets,
                        configuration: .init(positions: positions, scale: scale))
                    for socket in sockets {
                        XCTAssertTrue(
                            safe.contains(
                                socket.frame.offsetBy(
                                    dx: viewport.minX, dy: viewport.minY)), "\(size) \(socket.id)")
                        let hit = CGRect(
                            x: socket.center.x - socket.collisionRadius + viewport.minX,
                            y: socket.center.y - socket.collisionRadius + viewport.minY,
                            width: socket.collisionRadius * 2, height: socket.collisionRadius * 2)
                        XCTAssertTrue(safe.contains(hit), "hit \(size) \(socket.id)")
                        XCTAssertGreaterThanOrEqual(hit.width, 44)
                    }
                }
            }
        }
    }

    func testNormalizedDragPositionRestoresPixelPositionWithSafeAreaInsets() throws {
        let layout = try TouchLayoutCatalog.standard()
        let size = CGSize(width: 844, height: 390)
        let insets = TouchSurfaceInsets(left: 62, bottom: 21)
        let available = TouchLayoutGeometry.availableRect(size: size, insets: insets)
        let point = CGPoint(
            x: available.minX + available.width * 0.68,
            y: available.minY + available.height * 0.31)
        let normalized = TouchLayoutGeometry.normalizedPosition(point, size: size, insets: insets)
        XCTAssertEqual(normalized.x, 0.68, accuracy: 0.000_001)
        XCTAssertEqual(normalized.y, 0.31, accuracy: 0.000_001)
        let base = TouchLayoutGeometry.sockets(content: layout.content, size: size, insets: insets)
        let restored = TouchLayoutGeometry.configured(
            base, size: size, insets: insets,
            configuration: .init(positions: ["right/inner/1": TouchPoint(normalized)]))
        let a = try XCTUnwrap(restored.first { $0.id == "right/inner/1" })
        XCTAssertEqual(a.center.x, point.x, accuracy: 0.000_001)
        XCTAssertEqual(a.center.y, point.y, accuracy: 0.000_001)
    }

    func testInsetChangesReleaseHeldInputAndUnchangedInsetsKeepInput() throws {
        let input = TouchInputAccumulator()
        input.load(try TouchLayoutCatalog.standard())
        input.setConfiguration(.init())
        let size = CGSize(width: 844, height: 390)
        input.setViewport(size: size, insets: .init(left: 62, bottom: 21))
        let a = try XCTUnwrap(input.sockets.first { $0.id == "right/inner/1" })
        input.process([.init(id: 1, phase: .began, position: a.center)])
        XCTAssertEqual(input.gamepad.buttonMask, 16)
        let nextInsets = TouchSurfaceInsets(bottom: 21, right: 62)
        input.setViewport(size: size, insets: nextInsets)
        XCTAssertEqual(input.gamepad, .neutral)
        XCTAssertTrue(input.runtimes.values.allSatisfy { !$0.isActive })
        let moved = try XCTUnwrap(input.sockets.first { $0.id == a.id })
        XCTAssertNotEqual(moved.center, a.center)
        input.process([.init(id: 2, phase: .began, position: moved.center)])
        input.setViewport(size: size, insets: nextInsets)
        XCTAssertEqual(input.gamepad.buttonMask, 16)
        input.process([.init(id: 2, phase: .ended, position: moved.center)])
        XCTAssertEqual(input.gamepad, .neutral)
    }

    func testSurfaceProjectsWindowSafetyIntoLowerHalfAndUpdatesFixedSizeInsets() throws {
        let window = TouchSafeAreaTestWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.testInsets = UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)
        let input = TouchInputAccumulator()
        input.load(try TouchLayoutCatalog.standard())
        input.setConfiguration(.init())
        let surface = TouchLayoutSurfaceView(input: input)
        surface.frame = CGRect(x: 0, y: 422, width: 390, height: 422)
        window.addSubview(surface)
        defer {
            surface.stop()
            surface.removeFromSuperview()
        }
        surface.layoutIfNeeded()
        surface.updateViewport()
        XCTAssertEqual(surface.bounds.size, CGSize(width: 390, height: 422))
        XCTAssertEqual(surface.viewportInsets, TouchSurfaceInsets(bottom: 34))
        let a = try XCTUnwrap(input.sockets.first { $0.id == "right/inner/1" })
        input.process([.init(id: 1, phase: .began, position: a.center)])
        XCTAssertEqual(input.gamepad.buttonMask, 16)
        window.testInsets.bottom = 20
        surface.safeAreaInsetsDidChange()
        XCTAssertEqual(surface.viewportInsets, TouchSurfaceInsets(bottom: 20))
        XCTAssertEqual(surface.bounds.size, CGSize(width: 390, height: 422))
        XCTAssertEqual(input.gamepad, .neutral)
        let safe = window.bounds.inset(by: window.testInsets)
        for socket in input.sockets {
            XCTAssertTrue(safe.contains(surface.convert(socket.frame, to: window)), socket.id)
        }
    }
}

@MainActor
private final class TouchSafeAreaTestWindow: UIWindow {
    var testInsets = UIEdgeInsets.zero
    override var safeAreaInsets: UIEdgeInsets { testInsets }
}

extension TouchLayoutCustomizationTests {
    func testFusionPresetAndTemplateBasePersistWithoutChangingLegacyBase() throws {
        let suite = "XBXRC.TouchFusion.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppSettingsStore(defaults: defaults)
        store.mobile.touchLayoutID = TouchLayoutBase.fusion.id
        let restored = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(restored.mobile.touchLayoutID, TouchLayoutBase.fusion.id)
        XCTAssertEqual(restored.mobile.selectedTouchBase, .fusion)
        XCTAssertEqual(restored.mobile.selectedTouchLayoutName, "触屏融合")
        var draft = TouchLayoutTemplate(name: "融合副本", base: .fusion)
        draft.setPosition(CGPoint(x: 0.25, y: 0.4), for: "left/inner/0", orientation: .landscape)
        XCTAssertTrue(restored.mobile.saveTouchTemplate(draft))
        let final = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(final.mobile.selectedTouchTemplate, draft)
        XCTAssertEqual(final.mobile.touchConfiguration(for: .landscape).base, .fusion)
        XCTAssertEqual(final.mobile.touchConfiguration(for: .portrait).base, .fusion)
        let selection = TouchLayoutSelection.preset(.fusion)
        XCTAssertEqual(TouchLayoutSelection.fromPersistentID(selection.persistentID), selection)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any])
        for base in [nil, "future-base"] as [String?] {
            object["base"] = base
            let old = try JSONDecoder().decode(
                TouchLayoutTemplate.self,
                from: JSONSerialization.data(withJSONObject: object))
            XCTAssertEqual(old.base, .standard, "未知或缺失基底不能从当前选择推断")
        }
        XCTAssertEqual(TouchLayoutTemplate().base, .standard)
        XCTAssertEqual(try TouchLayoutCatalog.standard().id, "generic")
        XCTAssertEqual(
            try TouchLayoutCatalog.builtIn().filter { $0.id == TouchLayoutBase.fusion.id }.count, 1)
    }

    func testFusionGeometryKeepsFifteenButtonsInsideSafeAreaWithoutOverlap() throws {
        let layout = try TouchLayoutCatalog.preset(.fusion)
        XCTAssertTrue(layout.report.isRunnable)
        let sizes = [
            CGSize(width: 568, height: 320), CGSize(width: 844, height: 390),
            CGSize(width: 932, height: 430), CGSize(width: 320, height: 284),
            CGSize(width: 390, height: 422), CGSize(width: 1194, height: 834),
            CGSize(width: 320, height: 236),
        ]
        for size in sizes {
            for insets in [
                TouchSurfaceInsets(), .init(left: 44, bottom: 21), .init(bottom: 21, right: 44),
            ] {
                for scale in [0.75, 1.0, 1.5] {
                    let input = TouchInputAccumulator()
                    input.load(layout)
                    input.setConfiguration(.init(scale: scale, base: .fusion))
                    input.setViewport(size: size, insets: insets)
                    let available = TouchLayoutGeometry.availableRect(size: size, insets: insets)
                    let buttons = input.sockets.filter { $0.control.kind == .button }
                    XCTAssertEqual(buttons.count, 15)
                    func center(_ action: String) throws -> CGPoint {
                        try XCTUnwrap(buttons.first { $0.control.action == .gamepad(action) }).center
                    }
                    let padWidth = try center("dPadRight").x - center("dPadLeft").x
                    let faceWidth = try center("gamepadB").x - center("gamepadX").x
                    XCTAssertEqual(padWidth, faceWidth, accuracy: 0.01)
                    if size.width >= 568 {
                        XCTAssertEqual(padWidth, try center("gamepadA").y - center("gamepadY").y, accuracy: 0.01)
                        let left = try XCTUnwrap(buttons.first { $0.control.action == .gamepad("leftTrigger") })
                        let right = try XCTUnwrap(buttons.first { $0.control.action == .gamepad("rightTrigger") })
                        XCTAssertGreaterThan(left.hitFrame.minX - available.minX, 18)
                        XCTAssertEqual(left.hitFrame.minX - available.minX,
                                       available.maxX - right.hitFrame.maxX, accuracy: 0.01)
                    }
                    for (top, bottom, left, right) in [
                        ("dPadUp", "dPadDown", "dPadLeft", "dPadRight"),
                        ("gamepadY", "gamepadA", "gamepadX", "gamepadB"),
                    ] {
                        let t = try center(top), b = try center(bottom)
                        let l = try center(left), r = try center(right)
                        XCTAssertEqual(t.x, b.x, accuracy: 0.01)
                        XCTAssertEqual(l.y, r.y, accuracy: 0.01)
                        XCTAssertEqual(t.x, (l.x + r.x) / 2, accuracy: 0.01)
                        XCTAssertEqual(l.y, (t.y + b.y) / 2, accuracy: 0.01)
                        XCTAssertLessThan(t.y, b.y)
                        XCTAssertLessThan(l.x, r.x)
                    }
                    for button in buttons {
                        XCTAssertGreaterThanOrEqual(button.hitFrame.width, 44)
                        XCTAssertGreaterThanOrEqual(button.hitFrame.height, 44)
                        XCTAssertTrue(available.contains(button.hitFrame), "\(size) \(button.id)")
                        let corner = CGPoint(
                            x: button.hitFrame.minX + 1, y: button.hitFrame.minY + 1)
                        XCTAssertEqual(
                            TouchLayoutGeometry.hitTest(corner, sockets: input.sockets)?.id,
                            button.id)
                    }
                    for (index, button) in buttons.enumerated() {
                        for other in buttons.dropFirst(index + 1) {
                            XCTAssertTrue(
                                button.hitFrame.intersection(other.hitFrame).isEmpty,
                                "\(size) \(scale) \(button.id) / \(other.id)")
                        }
                    }
                    let system = buttons.filter { $0.id.hasPrefix("upper/right/") }
                    XCTAssertEqual(system.count, 3)
                    XCTAssertTrue(
                        system.allSatisfy {
                            $0.center.x > available.midX && $0.center.y < available.midY
                        })
                    let regions = input.sockets.compactMap(\.inputRegion)
                    XCTAssertEqual(regions.count, 2)
                    XCTAssertFalse(regions[0].intersects(regions[1]))
                    XCTAssertTrue(regions.allSatisfy { available.contains($0) })
                    XCTAssertTrue(regions.allSatisfy { $0.width <= 260 })
                }
            }
        }
    }

    func testLegacyFusionMarkerPositionsLeaveTouchZonesAndButtonEditingIntact() throws {
        let layout = try TouchLayoutCatalog.preset(.fusion)
        let size = CGSize(width: 844, height: 390)
        let raw = TouchLayoutGeometry.sockets(content: layout.content, size: size)
        let original = TouchLayoutGeometry.configured(
            raw, size: size, insets: .init(),
            configuration: .init(base: .fusion))
        let moved = TouchLayoutGeometry.configured(
            raw, size: size, insets: .init(),
            configuration: .init(
                positions: ["left/inner/0": TouchPoint(CGPoint(x: 0.3, y: 0.4))], base: .fusion))
        let left = try XCTUnwrap(original.first { $0.id == "left/inner/0" })
        let edited = try XCTUnwrap(moved.first { $0.id == left.id })
        XCTAssertEqual(left, edited)
        var preferences = MobilePreferences()
        preferences.touchLayoutID = TouchLayoutBase.fusion.id
        let saved = preferences
        var history = TouchLayoutEditHistory(TouchLayoutTemplate(name: "融合副本", base: .fusion))
        history.beginChange()
        history.draft.setPosition(CGPoint(x: 0.3, y: 0.4), for: "left/outer/3", orientation: .landscape)
        history.endChange()
        XCTAssertTrue(history.hasChanges)
        XCTAssertEqual(preferences, saved, "编辑草稿退出不暗存")
        history.undo()
        XCTAssertFalse(history.hasChanges)
        XCTAssertEqual(history.draft.base, .fusion)
    }
}
