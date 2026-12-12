import UIKit
import XCTest

@MainActor
final class TouchLayoutInteractionTests: XCTestCase {
  func testUnifiedLayoutUndoTrialAndSavedAppearanceSmoke() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
    ]
    app.launch()
    openTouchSettings(app)
    app.buttons["controller-touch-adjust"].tap()
    let a = app.buttons["touch-control-right/inner/1"]
    XCTAssertTrue(a.waitForExistence(timeout: 5))
    let initial = a.frame
    let start = a.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(forDuration: 0.3, thenDragTo: start.withOffset(CGVector(dx: -45, dy: -25)))
    XCTAssertLessThan(a.frame.midX, initial.midX - 25)
    app.buttons["touch-template-undo"].tap()
    XCTAssertEqual(a.frame.midX, initial.midX, accuracy: 3)
    start.press(forDuration: 0.3, thenDragTo: start.withOffset(CGVector(dx: -45, dy: -25)))
    let adjusted = a.frame
    app.buttons["touch-template-test-mode"].tap()
    let trialStart = a.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    trialStart.press(
      forDuration: 0.3, thenDragTo: trialStart.withOffset(CGVector(dx: 35, dy: 0)))
    XCTAssertEqual(a.frame.midX, adjusted.midX, accuracy: 3)
    save(app, "unified-layout-trial")
    app.buttons["touch-template-test-mode"].tap()
    app.buttons["touch-workspace-settings"].tap()
    app.sliders["touch-opacity"].adjust(toNormalizedSliderPosition: 0.4)
    let opacity = app.staticTexts["touch-opacity-value"].label
    app.buttons["touch-workspace-settings"].tap()
    app.buttons["touch-template-save"].tap()
    XCTAssertTrue(app.buttons["controller-touch-adjust"].waitForExistence(timeout: 5))
    app.terminate()
    app.launchArguments.append("--preserve-settings-ui-test")
    app.launch()
    openTouchSettings(app)
    app.buttons["controller-touch-adjust"].tap()
    XCTAssertTrue(a.waitForExistence(timeout: 5))
    XCTAssertEqual(a.frame.midX, adjusted.midX, accuracy: 3)
    app.buttons["touch-workspace-settings"].tap()
    XCTAssertEqual(app.staticTexts["touch-opacity-value"].label, opacity)
    save(app, "unified-layout-restored")
  }

  func testControllerPagesExposeTouchAndExternalGamepadControls() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
    ]
    app.launch()
    XCTAssertTrue(app.buttons["primary-navigation-controller"].waitForExistence(timeout: 10))
    app.buttons["primary-navigation-controller"].tap()
    let routes = ["connection", "touch", "sticks", "mapping", "vibration", "menu"]
    for route in routes {
      XCTAssertTrue(app.buttons["section-\(route)"].waitForExistence(timeout: 5))
    }
    XCTAssertFalse(app.buttons["section-keyboard"].exists)
    save(app, "controller-mobile-input-sections")
    for route in ["connection", "touch", "mapping", "menu"] {
      app.buttons["section-\(route)"].tap()
      XCTAssertTrue(app.staticTexts["current-page-title"].waitForExistence(timeout: 5))
      XCTAssertEqual(
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "键盘")).count, 0)
      save(app, "controller-mobile-input-\(route)")
      app.buttons["app-navigation-back"].tap()
      XCTAssertTrue(app.buttons["section-\(route)"].waitForExistence(timeout: 5))
    }
  }

  func testControllerFusionTrialShowsInlineLearningForItsRegions() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "-AppleLanguages", "(zh-Hans)",
      "-AppleLocale", "zh_CN",
    ]
    app.launch()
    openTouchSettings(app)
    app.buttons["controller-touch-layout"].tap()
    app.buttons["触屏融合"].tap()
    app.buttons["controller-touch-adjust"].tap()
    let left = app.staticTexts["touch-learning-left/inner/0"]
    let right = app.staticTexts["touch-learning-right/inner/0"]
    XCTAssertFalse(left.exists)
    app.buttons["touch-template-test-mode"].tap()
    XCTAssertTrue(left.waitForExistence(timeout: 5))
    XCTAssertTrue(right.exists)
    XCTAssertTrue(left.label.contains("移动") && left.label.contains("L3"))
    XCTAssertTrue(right.label.contains("视角") && right.label.contains("R3"))
    XCTAssertTrue(app.buttons["touch-control-left/inner/0"].exists)
    XCTAssertTrue(app.buttons["touch-control-right/inner/0"].exists)
    XCTAssertFalse(app.buttons["touch-control-left/outer/2"].exists)
    XCTAssertFalse(app.buttons["touch-control-right/outer/2"].exists)
    save(app, "controller-fusion-inline-learning")
    app.buttons["touch-template-test-mode"].tap()
    XCTAssertFalse(left.exists)
    XCTAssertFalse(right.exists)
  }

  func testInternalLayoutSelectionPressDragAndReset() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "--touch-playground-ui-test", "-AppleLanguages", "(zh-Hans)",
      "-AppleLocale", "zh_CN",
    ]
    app.launch()
    let picker = app.buttons["touch-layout-picker"]
    XCTAssertTrue(picker.waitForExistence(timeout: 5))
    let a = app.buttons["touch-control-right/inner/1"]
    XCTAssertTrue(a.waitForExistence(timeout: 5))
    a.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(app.staticTexts["touch-input-events"].label.contains("A ended"))
    save(app, "generic-portrait")
    XCUIDevice.shared.orientation = .landscapeLeft
    waitForOrientation(app, landscape: true)
    XCTAssertTrue(a.waitForExistence(timeout: 3))
    a.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(app.staticTexts["touch-input-events"].label.contains("A ended"))
    save(app, "generic-landscape")
    picker.tap()
    app.buttons["touch-layout-choice-forza:layout-1"].tap()
    let gas = app.buttons["touch-control-right/inner/0"]
    XCTAssertTrue(gas.waitForExistence(timeout: 3))
    gas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(app.staticTexts["touch-input-events"].label.contains("RT ended"))
    save(app, "forza-buttons-landscape")
    picker.tap()
    app.buttons["touch-layout-choice-forza:layout-1-throttle-pedal"].tap()
    let start = gas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let end = gas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
    start.press(forDuration: 0.1, thenDragTo: end)
    XCTAssertTrue(app.staticTexts["touch-input-events"].label.contains("油门 / 刹车 ended"))
    XCTAssertFalse(app.staticTexts["touch-input-axes"].label.hasSuffix("RT 0.00"))
    save(app, "forza-sticky-landscape")
    let stickyAxes = app.staticTexts["touch-input-axes"].label
    app.buttons["touch-playground-tools"].tap()
    app.buttons["显示记录"].tap()
    XCTAssertTrue(app.staticTexts["touch-input-event-list"].waitForExistence(timeout: 3))
    XCTAssertEqual(app.staticTexts["touch-input-axes"].label, stickyAxes)
    app.buttons["touch-playground-tools"].tap()
    app.buttons["收起记录"].tap()
    app.buttons["touch-playground-tools"].tap()
    app.buttons["采样诊断"].tap()
    XCTAssertTrue(app.navigationBars["采样诊断"].waitForExistence(timeout: 3))
    XCTAssertTrue(app.staticTexts["源移动采样"].exists)
    save(app, "sampling-report-landscape")
    app.buttons["完成"].tap()
    app.buttons["touch-playground-tools"].tap()
    app.buttons["清空输入"].tap()
    XCTAssertTrue(app.staticTexts["touch-input-axes"].label.hasSuffix("RT 0.00"))
    XCUIDevice.shared.orientation = .portrait
    waitForOrientation(app, landscape: false)
    save(app, "forza-pedal-portrait")
  }

  func testCustomTemplateDragSaveSwitchReloadAndVisualAdjustments() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
    ]
    app.launch()
    openTouchSettings(app)
    XCTAssertFalse(app.buttons["controller-touch-playground"].exists)
    XCTAssertTrue(app.buttons["controller-touch-adjust"].exists)
    save(app, "touch-template-settings")
    app.buttons["controller-touch-adjust"].tap()
    let a = app.buttons["touch-control-right/inner/1"]
    XCTAssertTrue(a.waitForExistence(timeout: 5))
    assertActualTouchViewport(app)
    XCTAssertFalse(app.buttons["primary-navigation-controller"].isHittable)
    let before = a.frame
    let start = a.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let end = start.withOffset(CGVector(dx: -55, dy: -30))
    start.press(forDuration: 0.3, thenDragTo: end)
    XCTAssertLessThan(a.frame.midX, before.midX - 30)
    save(app, "touch-template-dragged")
    let movedX = a.frame.midX
    app.buttons["touch-template-save"].tap()
    let picker = app.buttons["controller-touch-layout"]
    XCTAssertTrue(picker.waitForExistence(timeout: 5))
    XCTAssertEqual(picker.value as? String, "通用 Xbox")
    app.buttons["controller-touch-adjust"].tap()
    XCTAssertTrue(a.waitForExistence(timeout: 5))
    XCTAssertEqual(a.frame.midX, movedX, accuracy: 3)
    saveLayoutCopy(app)
    XCTAssertTrue(picker.waitForExistence(timeout: 5))
    XCTAssertEqual(picker.value as? String, "自定义布局 1")
    picker.tap()
    app.buttons["通用 Xbox"].tap()
    app.buttons["controller-touch-adjust"].tap()
    XCTAssertTrue(a.waitForExistence(timeout: 5))
    XCTAssertEqual(a.frame.midX, movedX, accuracy: 3)
    app.buttons["touch-template-actions"].tap()
    save(app, "touch-layout-actions")
    app.buttons["恢复默认"].tap()
    XCTAssertEqual(a.frame.midX, before.midX, accuracy: 3)
    app.buttons["touch-template-save"].tap()
    picker.tap()
    app.buttons["自定义布局 1"].tap()
    app.buttons["controller-touch-adjust"].tap()
    XCTAssertTrue(a.waitForExistence(timeout: 5))
    XCTAssertEqual(a.frame.midX, movedX, accuracy: 3)
    let originalWidth = a.frame.width
    app.buttons["touch-workspace-settings"].tap()
    let opacity = app.sliders["touch-opacity"]
    let size = app.sliders["touch-size"]
    XCTAssertTrue(size.waitForExistence(timeout: 5))
    opacity.adjust(toNormalizedSliderPosition: 0.3)
    size.adjust(toNormalizedSliderPosition: 0.9)
    let savedOpacity = app.staticTexts["touch-opacity-value"].label
    let savedSize = app.staticTexts["touch-size-value"].label
    XCTAssertGreaterThan(a.frame.width, originalWidth * 1.2)
    save(app, "touch-template-adjusted-preview")
    app.buttons["touch-workspace-settings"].tap()
    XCTAssertFalse(size.exists)
    assertActualTouchViewport(app)
    save(app, "touch-template-adjusted-full-viewport")
    app.buttons["touch-template-save"].tap()
    app.terminate()
    app.launchArguments.append("--preserve-settings-ui-test")
    app.launch()
    openTouchSettings(app)
    app.buttons["controller-touch-adjust"].tap()
    app.buttons["touch-workspace-settings"].tap()
    XCTAssertTrue(size.waitForExistence(timeout: 5))
    XCTAssertEqual(app.staticTexts["touch-opacity-value"].label, savedOpacity)
    XCTAssertEqual(app.staticTexts["touch-size-value"].label, savedSize)
    XCTAssertGreaterThan(a.frame.width, originalWidth * 1.2)
    save(app, "touch-template-restored-after-relaunch")
    size.adjust(toNormalizedSliderPosition: 0)
    app.buttons["touch-workspace-back"].tap()
    let discard = app.buttons["放弃调整"]
    XCTAssertTrue(discard.waitForExistence(timeout: 5))
    discard.tap()
    let adjust = app.buttons["controller-touch-adjust"]
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: adjust)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
    adjust.tap()
    app.buttons["touch-workspace-settings"].tap()
    XCTAssertTrue(size.waitForExistence(timeout: 5))
    XCTAssertEqual(app.staticTexts["touch-size-value"].label, savedSize)
    app.buttons["touch-appearance-reset"].tap()
    XCTAssertEqual(app.staticTexts["touch-size-value"].label, "100%")
    XCTAssertEqual(app.staticTexts["touch-opacity-value"].label, "65%")
  }

  func testPortraitLayoutEditorKeepsControlsInLowerHalfAndDiscardsDraft() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
    ]
    app.launch()
    openTouchSettings(app)
    app.buttons["controller-touch-adjust"].tap()
    let portrait = app.buttons["touch-preview-orientation-portrait"]
    XCTAssertTrue(portrait.waitForExistence(timeout: 5))
    if portrait.isEnabled { portrait.tap() }
    assertActualTouchViewport(app)
    let preview = app.otherElements["touch-layout-preview"]
    XCTAssertTrue(preview.exists)
    // 实际 UIKit 触摸面与串流共用窗口视口；竖屏保留在下半区。
    let region = preview.frame
    let window = app.windows.firstMatch.frame
    XCTAssertEqual(
      region.height, window.height > window.width ? window.height / 2 : window.height,
      accuracy: 3)
    let a = app.buttons["touch-control-right/inner/1"]
    XCTAssertTrue(a.exists)
    for id in ["right/inner/1", "left/outer/1", "upper/right/0", "lower/center"] {
      let control = app.buttons["touch-control-\(id)"]
      XCTAssertGreaterThanOrEqual(control.frame.minY, region.minY - 1, id)
      XCTAssertLessThanOrEqual(control.frame.maxY, region.maxY + 1, id)
    }
    save(app, "touch-template-portrait-lower-half")
    let landscape = app.buttons["touch-preview-orientation-landscape"]
    if portrait.isEnabled {
      let portraitX = a.frame.midX
      landscape.tap()
      waitForOrientation(app, landscape: true)
      assertActualTouchViewport(app)
      save(app, "touch-template-landscape-full-viewport")
      portrait.tap()
      waitForOrientation(app, landscape: false)
      assertActualTouchViewport(app)
      XCTAssertEqual(a.frame.midX, portraitX, accuracy: 3)
    } else {
      XCTAssertFalse(landscape.isEnabled)
      XCTAssertTrue(app.staticTexts["touch-workspace-orientation-guidance"].exists)
      XCUIDevice.shared.orientation = .landscapeLeft
      waitForOrientation(app, landscape: true)
      assertActualTouchViewport(app)
      XCTAssertTrue(landscape.isSelected)
      save(app, "touch-template-landscape-full-viewport")
      XCUIDevice.shared.orientation = .portrait
      waitForOrientation(app, landscape: false)
      assertActualTouchViewport(app)
      XCTAssertTrue(portrait.isSelected)
    }
    let originalX = a.frame.midX
    let start = a.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(forDuration: 0.3, thenDragTo: start.withOffset(CGVector(dx: -40, dy: -35)))
    XCTAssertLessThan(a.frame.midX, originalX - 20)
    app.buttons["touch-workspace-back"].tap()
    if app.buttons["放弃调整"].exists { app.buttons["放弃调整"].tap() }
    app.buttons["controller-touch-adjust"].tap()
    XCTAssertTrue(portrait.waitForExistence(timeout: 5))
    if portrait.isEnabled { portrait.tap() }
    assertActualTouchViewport(app)
    XCTAssertEqual(a.frame.midX, originalX, accuracy: 3)
    saveLayoutCopy(app)
    app.buttons["controller-touch-adjust"].tap()
    app.buttons["touch-workspace-settings"].tap()
    XCTAssertTrue(app.buttons["touch-template-delete"].waitForExistence(timeout: 5))
    app.buttons["touch-template-delete"].tap()
    let confirmDelete = app.buttons["touch-template-confirm-delete"].firstMatch
    XCTAssertTrue(confirmDelete.waitForExistence(timeout: 5))
    confirmDelete.tap()
    XCTAssertTrue(app.buttons["controller-touch-layout"].waitForExistence(timeout: 5))
  }

  private func saveLayoutCopy(_ app: XCUIApplication) {
    app.buttons["touch-template-actions"].tap()
    app.buttons["另存为"].tap()
    app.alerts["另存为"].buttons["touch-template-confirm-copy"].firstMatch.tap()
  }

  private func openTouchSettings(_ app: XCUIApplication) {
    XCTAssertTrue(app.buttons["primary-navigation-controller"].waitForExistence(timeout: 10))
    app.buttons["primary-navigation-controller"].tap()
    if app.buttons["section-touch"].exists { app.buttons["section-touch"].tap() }
    XCTAssertTrue(app.buttons["controller-touch-adjust"].waitForExistence(timeout: 5))
  }

  private func assertActualTouchViewport(_ app: XCUIApplication) {
    let preview = app.otherElements["touch-layout-preview"]
    XCTAssertTrue(preview.waitForExistence(timeout: 5))
    let window = app.windows.firstMatch.frame
    let portrait = window.height > window.width
    XCTAssertEqual(preview.frame.width, window.width, accuracy: 2)
    XCTAssertEqual(
      preview.frame.height, portrait ? window.height / 2 : window.height, accuracy: 2)
    XCTAssertEqual(preview.frame.minX, window.minX, accuracy: 2)
    XCTAssertEqual(preview.frame.minY, portrait ? window.midY : window.minY, accuracy: 2)
  }

  func testStreamingDiagnosticMenuGroupsCopyAndMetricsVisibility() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "--streaming-panels-ui-test", "-AppleLanguages", "(zh-Hans)",
      "-AppleLocale", "zh_CN",
    ]
    XCUIDevice.shared.orientation = .landscapeLeft
    defer { XCUIDevice.shared.orientation = .portrait }
    app.launch()
    let reveal = app.buttons["stream-controls-open"]
    XCTAssertTrue(reveal.waitForExistence(timeout: 10))
    XCUIDevice.shared.orientation = .landscapeLeft
    waitForOrientation(app, landscape: true)
    XCTAssertTrue(reveal.isHittable)
    XCTAssertGreaterThanOrEqual(reveal.frame.width, 44)
    XCTAssertGreaterThanOrEqual(reveal.frame.height, 44)
    XCTAssertTrue(app.buttons["touch-control-right/inner/1"].exists)
    save(app, "streaming-hidden-landscape")
    reveal.tap()
    let diagnostics = app.buttons["stream-diagnostics-menu"]
    XCTAssertTrue(diagnostics.waitForExistence(timeout: 5))
    let metrics = app.buttons["stream-metrics-toggle"]
    if metrics.label == "隐藏运行指标" { metrics.tap() }
    metrics.tap()
    XCTAssertTrue(app.otherElements["compact-performance-overlay"].waitForExistence(timeout: 3))
    for id in [
      "stream-picture-settings", "stream-audio-toggle", "stream-microphone-toggle",
      "stream-aspect-toggle", "stream-paste-text", "stream-exit", "stream-power-off",
      "stream-record-toggle", "stream-trace-export",
    ] {
      XCTAssertTrue(app.buttons[id].exists, id)
      revealStreamAction(id, in: app)
      XCTAssertTrue(app.buttons[id].isHittable, id)
    }
    let window = app.windows.firstMatch.frame
    XCTAssertEqual(
      app.buttons["stream-picture-settings"].frame.midY,
      app.buttons["stream-audio-toggle"].frame.midY, accuracy: 1)
    XCTAssertGreaterThan(
      diagnostics.frame.midY, app.buttons["stream-picture-settings"].frame.midY)
    XCTAssertGreaterThan(app.buttons["stream-exit"].frame.midY, diagnostics.frame.midY)
    save(app, "streaming-control-center-landscape")
    diagnostics.tap()
    let rows = app.scrollViews["stream-diagnostic-rows"]
    XCTAssertTrue(rows.waitForExistence(timeout: 5))
    XCTAssertEqual(rows.frame.midX, window.midX, accuracy: 3)
    XCTAssertEqual(rows.frame.width, 440, accuracy: 1)
    let groups = app.descendants(matching: .any)["stream-diagnostic-groups"].firstMatch
    XCTAssertTrue(groups.waitForExistence(timeout: 5))
    for (title, key) in [
      ("网络", "rtt"), ("显示", "receivedFps"), ("恢复", "recoveryEffect"),
      ("会话", "connectedElapsed"),
    ] {
      groups.buttons[title].tap()
      XCTAssertTrue(groups.buttons[title].isSelected, title)
      let row = app.descendants(matching: .any).matching(
        identifier: "stream-diagnostic-\(key)"
      ).firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 5), title)
    }
    app.scrollViews["stream-diagnostic-rows"].swipeUp()
    let copy = app.buttons["stream-diagnostic-copy"]
    copy.tap()
    XCTAssertTrue(app.staticTexts["stream-diagnostic-copy-status"].waitForExistence(timeout: 3))
    XCTAssertEqual(copy.value as? String, "已复制")
    save(app, "streaming-diagnostics-page")
    XCTAssertEqual(app.buttons["stream-diagnostics-close"].label, "返回串流菜单")
    app.buttons["stream-diagnostics-close"].tap()
    XCTAssertTrue(metrics.waitForExistence(timeout: 5))
    metrics.tap()
    XCTAssertFalse(app.otherElements["compact-performance-overlay"].exists)
    app.buttons["stream-controls-close"].tap()
    XCTAssertFalse(diagnostics.exists)
    XCTAssertTrue(reveal.waitForExistence(timeout: 3))
    reveal.tap()
    XCTAssertTrue(diagnostics.waitForExistence(timeout: 3))
  }

  func testStreamingPictureChoicesAndColorPreview() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "--streaming-panels-ui-test", "--streaming-player-orientation-ui-test",
      "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
    ]
    app.launch()
    let entry = app.buttons["stream-controls-open"]
    XCTAssertTrue(entry.waitForExistence(timeout: 10))
    waitForOrientation(app, landscape: true)
    entry.tap()
    app.buttons["stream-picture-settings"].tap()
    XCTAssertTrue(app.buttons["stream-picture-close"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons["stream-picture-close"].label, "返回串流菜单")
    let enhancement = app.buttons["stream-picture-enhancement"]
    XCTAssertEqual(enhancement.value as? String, "已收起")
    enhancement.tap()
    XCTAssertEqual(enhancement.value as? String, "已展开")
    enhancement.tap()
    save(app, "streaming-picture-page")
    let ratio = app.buttons["settings-picker-画面比例"]
    let target = ratio.value as? String == "填充" ? "适应" : "填充"
    ratio.tap()
    let selected = app.buttons["stream-picture-choice-画面比例-\(ratio.value as? String ?? "")"]
    XCTAssertTrue(selected.isSelected)
    let choice = app.buttons["stream-picture-choice-画面比例-\(target)"]
    XCTAssertGreaterThanOrEqual(choice.frame.height, 44)
    choice.tap()
    XCTAssertEqual(ratio.value as? String, target)
    let compatibility = app.switches["settings-toggle-兼容显示"]
    let color = app.buttons["stream-picture-color"]
    compatibility.tap()
    XCTAssertFalse(color.isEnabled)
    XCTAssertFalse(enhancement.isEnabled)
    compatibility.tap()
    XCTAssertTrue(color.isEnabled)
    if !color.isHittable { app.scrollViews.firstMatch.swipeUp() }
    color.tap()
    let slider = app.sliders["stream-color-slider"]
    XCTAssertTrue(slider.waitForExistence(timeout: 5))
    let reset = app.buttons["stream-color-reset"]
    let channels = ["brightness", "contrast", "saturation"]
    saveAccessibility(app, "streaming-color-channels-accessibility")
    for (index, identifier) in channels.enumerated() {
      XCTAssertEqual(app.buttons.matching(identifier: "stream-color-channel-\(identifier)").count, 1)
      let channel = app.buttons["stream-color-channel-\(identifier)"]
      XCTAssertTrue(
        channel.isHittable,
        "\(identifier): \(channel.frame); done=\(app.buttons["stream-color-done"].isHittable), slider=\(slider.isHittable)")
      XCTAssertGreaterThanOrEqual(channel.frame.width, 44)
      XCTAssertGreaterThanOrEqual(channel.frame.height, 44)
      if index > 0 {
        XCTAssertFalse(
          channel.frame.intersects(app.buttons["stream-color-channel-\(channels[index - 1])"].frame))
      }
      channel.tap()
      XCTAssertTrue(channel.isSelected)
      for other in channels where other != identifier {
        XCTAssertFalse(app.buttons["stream-color-channel-\(other)"].isSelected)
      }
      XCTAssertEqual(reset.label, "重置\(channel.label)")
      if reset.isEnabled { reset.tap() }
      XCTAssertFalse(reset.isEnabled)
      XCTAssertEqual(slider.value as? String, "100%")
      slider.adjust(toNormalizedSliderPosition: 0.75)
      XCTAssertTrue(reset.isEnabled)
      XCTAssertTrue(reset.isHittable)
      XCTAssertNotEqual(slider.value as? String, "100%")
      save(app, "streaming-color-\(identifier)-adjusted")
      reset.tap()
      XCTAssertFalse(reset.isEnabled)
      XCTAssertEqual(slider.value as? String, "100%")
    }
    XCTAssertTrue(app.buttons["stream-color-done"].isHittable)
    app.buttons["stream-color-done"].tap()
    XCTAssertTrue(app.buttons["stream-picture-close"].waitForExistence(timeout: 5))
    for (action, feedback) in [
      ("保存为下次串流默认画面", "已保存为下次串流默认画面"),
      ("恢复应用默认画面", "已恢复应用默认画面"),
      ("恢复标准画面", "已恢复标准画面"),
    ] {
      let button = app.buttons["settings-action-\(action)"]
      if !button.isHittable { app.scrollViews.firstMatch.swipeUp() }
      button.tap()
      let toast = app.staticTexts["stream-feedback-toast"]
      XCTAssertTrue(toast.waitForExistence(timeout: 3))
      XCTAssertEqual(toast.label, feedback)
    }
    save(app, "streaming-picture-reset-feedback")
    app.buttons["stream-picture-close"].tap()
    XCTAssertTrue(app.buttons["stream-controls-close"].waitForExistence(timeout: 5))
    app.buttons["stream-controls-close"].tap()
    XCTAssertTrue(entry.waitForExistence(timeout: 3))
  }

  func testStreamingMenuAndTouchHitAreasAvoidSafeAreaInBothLandscapeDirections() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .landscapeLeft
    defer { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "--streaming-panels-ui-test", "-AppleLanguages", "(zh-Hans)",
      "-AppleLocale", "zh_CN",
    ]
    app.launch()
    let reveal = app.buttons["stream-controls-open"]
    XCTAssertTrue(reveal.waitForExistence(timeout: 10))
    for (orientation, name) in [
      (UIDeviceOrientation.landscapeLeft, "landscape-left"),
      (UIDeviceOrientation.landscapeRight, "landscape-right"),
    ] {
      XCUIDevice.shared.orientation = orientation
      waitForOrientation(app, landscape: true)
      let region = streamingSafeRegion(app)
      assertInsideSafeRegion(reveal, region: region)
      XCTAssertFalse(app.buttons["stream-touch-quick-switch"].exists)
      let controls = app.buttons.matching(
        NSPredicate(format: "identifier BEGINSWITH %@", "touch-control-"))
      XCTAssertGreaterThan(controls.count, 10)
      for control in controls.allElementsBoundByIndex {
        assertInsideSafeRegion(control, region: region)
        XCTAssertFalse(control.frame.intersects(reveal.frame), control.identifier)
      }
      save(app, "streaming-safe-touch-\(name)")
      reveal.tap()
      XCTAssertTrue(app.buttons["stream-picture-settings"].waitForExistence(timeout: 5))
      for id in [
        "stream-picture-settings", "stream-audio-toggle", "stream-microphone-toggle",
        "stream-aspect-toggle", "stream-paste-text", "stream-exit", "stream-power-off",
        "stream-diagnostics-menu", "stream-metrics-toggle", "stream-record-toggle",
        "stream-trace-export", "stream-controls-close",
      ] {
        assertInsideSafeRegion(app.buttons[id], region: region)
      }
      save(app, "streaming-safe-menu-\(name)")
      app.buttons["stream-diagnostics-menu"].tap()
      let rows = app.scrollViews["stream-diagnostic-rows"]
      XCTAssertTrue(rows.waitForExistence(timeout: 5))
      assertInsideSafeRegion(rows, region: region)
      assertInsideSafeRegion(app.buttons["stream-diagnostics-close"], region: region)
      save(app, "streaming-safe-diagnostics-\(name)")
      app.buttons["stream-diagnostics-close"].tap()
      app.buttons["stream-controls-close"].tap()
      XCTAssertTrue(reveal.waitForExistence(timeout: 5))
    }
  }

  private func streamingSafeRegion(_ app: XCUIApplication) -> CGRect {
    let marker = app.otherElements["streaming-safe-area"]
    XCTAssertTrue(marker.waitForExistence(timeout: 5))
    let window = app.windows.firstMatch.frame
    guard let value = marker.value as? String else {
      XCTFail("安全区域缺少窗口几何")
      return .zero
    }
    let values = value.split(separator: ",").compactMap { Double($0) }
    guard values.count == 4 else {
      XCTFail("安全区域几何格式错误：\(value)")
      return .zero
    }
    let region = CGRect(
      x: window.minX + CGFloat(values[0]), y: window.minY + CGFloat(values[1]),
      width: CGFloat(values[2]), height: CGFloat(values[3]))
    XCTAssertTrue(window.contains(region))
    XCTAssertGreaterThan(region.width, window.width * 0.7)
    let attachment = XCTAttachment(
      string: """
        window: \(window)
        safe: \(region)
        orientation: \(XCUIDevice.shared.orientation.rawValue)
        """)
    attachment.name = "streaming-safe-region-\(XCUIDevice.shared.orientation.rawValue)"
    attachment.lifetime = .keepAlways
    add(attachment)
    return region
  }

  private func revealStreamAction(_ identifier: String, in app: XCUIApplication) {
    XCTAssertTrue(app.buttons[identifier].isHittable, identifier)
  }

  private func assertInsideSafeRegion(_ element: XCUIElement, region: CGRect) {
    XCTAssertTrue(element.exists, element.identifier)
    XCTAssertTrue(
      region.insetBy(dx: -1, dy: -1).contains(element.frame),
      "\(element.identifier): \(element.frame), safe: \(region)")
  }

  func testPortraitStreamingControlsStayBelowMidpointAndDiagnosticsStayCentered() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "--streaming-panels-ui-test", "-AppleLanguages", "(zh-Hans)",
    ]
    app.launch()
    let reveal = app.buttons["stream-controls-open"]
    XCTAssertTrue(reveal.waitForExistence(timeout: 10))
    waitForOrientation(app, landscape: false)
    let window = app.windows.firstMatch.frame
    let safe = streamingSafeRegion(app)
    assertInsideSafeRegion(reveal, region: safe)
    for id in [
      "right/inner/1", "left/outer/1", "upper/right/0", "upper/right/1", "lower/center",
    ] {
      let button = app.buttons["touch-control-\(id)"]
      XCTAssertTrue(button.exists, id)
      XCTAssertGreaterThanOrEqual(button.frame.minY, window.midY, id)
      assertInsideSafeRegion(button, region: safe)
    }
    reveal.tap()
    XCTAssertTrue(app.buttons["stream-power-off"].waitForExistence(timeout: 5))
    assertInsideSafeRegion(app.buttons["stream-picture-settings"], region: safe)
    revealStreamAction("stream-power-off", in: app)
    assertInsideSafeRegion(app.buttons["stream-power-off"], region: safe)
    save(app, "streaming-control-center-portrait")
    app.buttons["stream-exit"].tap()
    XCTAssertTrue(app.alerts["结束串流？"].waitForExistence(timeout: 3))
    app.alerts.buttons["取消"].tap()
    XCTAssertTrue(app.buttons["stream-controls-close"].waitForExistence(timeout: 3))
    app.buttons["stream-diagnostics-menu"].tap()
    let rows = app.scrollViews["stream-diagnostic-rows"]
    XCTAssertTrue(rows.waitForExistence(timeout: 5))
    XCTAssertLessThanOrEqual(rows.frame.height, 540)
    XCTAssertEqual(rows.frame.midX, safe.midX, accuracy: 2)
    assertInsideSafeRegion(rows, region: safe)
    assertInsideSafeRegion(app.buttons["stream-diagnostics-close"], region: safe)
    save(app, "streaming-diagnostics-portrait")
    app.buttons["stream-diagnostics-close"].tap()
    XCTAssertTrue(app.buttons["stream-controls-close"].exists)
  }

  func testStreamingLayoutEditorsDismissToControlCenter() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    defer { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "--streaming-panels-ui-test", "--official-touch-layouts-ui-test",
      "--streaming-player-orientation-ui-test", "--no-controller-streaming-ui-test",
      "--seed-saved-touch-layouts", "-AppleLanguages", "(zh-Hans)",
    ]
    app.launch()
    let entry = app.buttons["stream-controls-open"]
    let centerClose = app.buttons["stream-controls-close"]
    let editorBack = app.buttons["touch-workspace-back"]
    let landscape = app.buttons["touch-preview-orientation-landscape"]
    XCTAssertTrue(entry.waitForExistence(timeout: 10))
    waitForOrientation(app, landscape: true)
    entry.tap()

    app.buttons["stream-touch-layout-adjust"].tap()
    XCTAssertTrue(editorBack.waitForExistence(timeout: 5))
    XCTAssertTrue(landscape.isSelected)
    assertActualTouchViewport(app)
    save(app, "streaming-layout-editor-landscape")
    let portrait = app.buttons["touch-preview-orientation-portrait"]
    if portrait.isEnabled {
      portrait.tap()
      waitForOrientation(app, landscape: false)
    }
    editorBack.tap()
    XCTAssertTrue(centerClose.waitForExistence(timeout: 5))
    waitForOrientation(app, landscape: true)

    app.buttons["stream-touch-layout-adjust"].tap()
    XCTAssertTrue(editorBack.waitForExistence(timeout: 5))
    app.buttons["touch-workspace-settings"].tap()
    let initialSize = app.staticTexts["touch-size-value"].label
    app.sliders["touch-size"].adjust(toNormalizedSliderPosition: initialSize == "150%" ? 0 : 1)
    XCTAssertNotEqual(app.staticTexts["touch-size-value"].label, initialSize)
    editorBack.tap()
    let discard = app.buttons["放弃调整"]
    XCTAssertTrue(discard.waitForExistence(timeout: 3))
    discard.tap()
    XCTAssertTrue(centerClose.waitForExistence(timeout: 5))

    app.buttons["stream-touch-layout-adjust"].tap()
    XCTAssertTrue(app.buttons["touch-template-save"].waitForExistence(timeout: 5))
    app.buttons["touch-template-save"].tap()
    XCTAssertTrue(entry.waitForExistence(timeout: 5))
    waitForOrientation(app, landscape: true)
    let b = app.buttons["touch-control-right/inner/0"]
    b.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.3)
    let resumed = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label == %@", "32"),
      object: app.staticTexts["stream-touch-last-buttons"])
    XCTAssertEqual(XCTWaiter.wait(for: [resumed], timeout: 3), .completed)
    entry.tap()

    app.buttons["stream-touch-layout-open"].tap()
    let search = app.textFields["stream-touch-layout-search"]
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("标准操作\n")
    let clear = app.buttons["stream-touch-layout-clear-search"]
    XCTAssertTrue(clear.waitForExistence(timeout: 3))
    saveAccessibility(app, "streaming-layout-search-accessibility")
    XCTAssertTrue(clear.isHittable)
    XCTAssertGreaterThanOrEqual(clear.frame.width, 44)
    XCTAssertGreaterThanOrEqual(clear.frame.height, 44)
    XCTAssertEqual(clear.label, "清除搜索")
    clear.tap()
    XCTAssertFalse(clear.exists)
    search.tap()
    search.typeText("标准操作\n")
    let saved = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "stream-touch-layout-choice-official:")
    ).firstMatch
    XCTAssertTrue(saved.waitForExistence(timeout: 5))
    saved.tap()
    XCTAssertTrue(entry.waitForExistence(timeout: 5))
    entry.tap()
    app.buttons["stream-touch-layout-adjust"].tap()
    XCTAssertTrue(app.buttons["saved-touch-preview-save"].waitForExistence(timeout: 5))
    XCTAssertTrue(landscape.isSelected)
    let savedCanvas = app.descendants(matching: .any)["official-touch-full-preview"].firstMatch
    XCTAssertEqual(savedCanvas.frame.width, app.windows.firstMatch.frame.width, accuracy: 2)
    editorBack.tap()
    XCTAssertTrue(centerClose.waitForExistence(timeout: 5))
    save(app, "streaming-layout-editor-returned")

    app.buttons["stream-touch-layout-adjust"].tap()
    XCTAssertTrue(editorBack.waitForExistence(timeout: 5))
    app.buttons["touch-workspace-settings"].tap()
    let originalSize = app.staticTexts["touch-size-value"].label
    app.sliders["touch-size"].adjust(toNormalizedSliderPosition: 1)
    XCTAssertNotEqual(app.staticTexts["touch-size-value"].label, originalSize)
    editorBack.tap()
    XCTAssertTrue(discard.waitForExistence(timeout: 3))
    save(app, "streaming-saved-layout-discard-confirmation")
    discard.tap()
    XCTAssertTrue(centerClose.waitForExistence(timeout: 5))

    app.buttons["stream-touch-layout-adjust"].tap()
    XCTAssertTrue(app.buttons["saved-touch-preview-save"].waitForExistence(timeout: 5))
    app.buttons["saved-touch-preview-save"].tap()
    XCTAssertTrue(entry.waitForExistence(timeout: 5))
    waitForOrientation(app, landscape: true)
    entry.tap()
    for (open, close) in [
      ("stream-touch-layout-open", "stream-touch-layout-close"),
      ("stream-picture-settings", "stream-picture-close"),
      ("stream-paste-text", "stream-text-close"),
      ("stream-diagnostics-menu", "stream-diagnostics-close"),
    ] {
      app.buttons[open].tap()
      XCTAssertTrue(app.buttons[close].waitForExistence(timeout: 5), open)
      XCTAssertEqual(app.buttons[close].label, "返回串流菜单", open)
      app.buttons[close].tap()
      XCTAssertTrue(centerClose.waitForExistence(timeout: 5), close)
    }
    centerClose.tap()
    XCTAssertTrue(entry.waitForExistence(timeout: 5))
  }

  func testStreamingEnglishFeedbackAndLayoutSearchClear() {
    continueAfterFailure = false
    defer { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "--streaming-panels-ui-test", "--official-touch-layouts-ui-test",
      "--streaming-player-orientation-ui-test", "--no-controller-streaming-ui-test",
      "--seed-saved-touch-layouts", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]
    app.launchEnvironment["XBXRC_UI_TEST_LANGUAGE"] = "en"
    app.launch()
    let entry = app.buttons["stream-controls-open"]
    XCTAssertTrue(entry.waitForExistence(timeout: 10))
    waitForOrientation(app, landscape: true)
    entry.tap()
    app.buttons["stream-aspect-toggle"].tap()
    let toast = app.staticTexts["stream-feedback-toast"]
    XCTAssertTrue(toast.waitForExistence(timeout: 3))
    let ratioFeedback = toast.label
    XCTAssertTrue(ratioFeedback.hasPrefix("Aspect ratio: "), ratioFeedback)
    app.buttons["stream-picture-settings"].tap()
    let close = app.buttons["stream-picture-close"]
    XCTAssertTrue(close.waitForExistence(timeout: 5))
    XCTAssertEqual(close.label, "Return to streaming menu")
    let restore = app.buttons["settings-action-恢复标准画面"]
    if !restore.isHittable { app.scrollViews.firstMatch.swipeUp() }
    restore.tap()
    XCTAssertTrue(toast.waitForExistence(timeout: 3))
    XCTAssertEqual(toast.label, "Standard picture restored")
    save(app, "streaming-english-picture-feedback")
    close.tap()
    app.buttons["stream-touch-layout-open"].tap()
    let search = app.textFields["stream-touch-layout-search"]
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("no-matching-layout-xyz\n")
    let clear = app.buttons["stream-touch-layout-clear-search"]
    XCTAssertTrue(clear.waitForExistence(timeout: 3))
    saveAccessibility(app, "streaming-english-layout-search-accessibility")
    XCTAssertTrue(clear.isHittable)
    XCTAssertEqual(clear.label, "Clear search")
    XCTAssertGreaterThanOrEqual(clear.frame.width, 44)
    XCTAssertGreaterThanOrEqual(clear.frame.height, 44)
    clear.tap()
    XCTAssertFalse(clear.exists)
    let choices = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "stream-touch-layout-choice-"))
    XCTAssertGreaterThan(choices.count, 0)
    save(app, "streaming-english-layout-search-cleared")
    let layoutClose = app.buttons["stream-touch-layout-close"]
    XCTAssertEqual(layoutClose.label, "Return to streaming menu")
    layoutClose.tap()
    XCTAssertTrue(app.buttons["stream-controls-close"].waitForExistence(timeout: 3))
  }

  func testCloudLargeTextKeepsSessionActionsFixed() {
    continueAfterFailure = false
    defer { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "--streaming-panels-ui-test", "--cloud-touch-layouts-ui-test",
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL",
      "-AppleLanguages", "(zh-Hans)",
    ]
    app.launch()
    let entry = app.buttons["stream-controls-open"]
    XCTAssertTrue(entry.waitForExistence(timeout: 10))
    XCUIDevice.shared.orientation = .landscapeLeft
    waitForOrientation(app, landscape: true)
    entry.tap()
    let close = app.buttons["stream-controls-close"]
    XCTAssertTrue(close.waitForExistence(timeout: 5))
    XCTAssertTrue(close.isHittable)
    XCTAssertFalse(app.buttons["stream-paste-text"].exists)
    XCTAssertFalse(app.buttons["stream-power-off"].exists)
    let footerY = close.frame.midY
    app.scrollViews["stream-control-operations"].swipeUp()
    XCTAssertEqual(close.frame.midY, footerY, accuracy: 1)
    XCTAssertTrue(app.buttons["stream-exit"].isHittable)
    save(app, "streaming-cloud-large-text")
    close.tap()
    XCTAssertTrue(entry.waitForExistence(timeout: 5))
  }

  func testControlCenterEntryStaysAvailableAndGameGesturesKeepGameplayOwnership() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    defer { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "--streaming-panels-ui-test", "--official-touch-layouts-ui-test",
      "--seed-saved-touch-layouts", "--hidden-touch-mode-ui-test",
      "--no-controller-streaming-ui-test", "-AppleLanguages",
      "(zh-Hans)",
    ]
    app.launch()
    let menu = app.buttons["stream-controls-open"]
    XCTAssertTrue(menu.waitForExistence(timeout: 10))
    XCUIDevice.shared.orientation = .landscapeLeft
    waitForOrientation(app, landscape: true)
    let touchVisibility = app.staticTexts["stream-touch-visibility"]
    let initiallyVisible = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label == %@", "visible"), object: touchVisibility)
    XCTAssertEqual(XCTWaiter.wait(for: [initiallyVisible], timeout: 3), .completed)
    let a = app.buttons["touch-control-right/inner/1"]
    XCTAssertTrue(a.exists)
    a.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.3)
    let pressed = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label == %@", "16"),
      object: app.staticTexts["stream-touch-last-buttons"])
    XCTAssertEqual(XCTWaiter.wait(for: [pressed], timeout: 3), .completed)
    app.windows.firstMatch.pinch(withScale: 0.2, velocity: -4)
    save(app, "streaming-game-gesture-entry")
    XCTAssertFalse(app.buttons["stream-diagnostics-menu"].exists)
    XCTAssertTrue(
      menu.isHittable, "entry: \(menu.frame), window: \(app.windows.firstMatch.frame)")
    menu.tap()
    XCTAssertTrue(app.buttons["stream-diagnostics-menu"].waitForExistence(timeout: 3))
    XCTAssertEqual(touchVisibility.label, "suppressed")
    XCTAssertFalse(a.isHittable)
    save(app, "streaming-input-suppressed-control-center")
    app.buttons["stream-paste-text"].tap()
    save(app, "streaming-text-input-page")
    let hierarchy = XCTAttachment(string: app.debugDescription)
    hierarchy.name = "streaming-text-page-accessibility"
    hierarchy.lifetime = .keepAlways
    add(hierarchy)
    let input = app.descendants(matching: .any)["stream-text-input"].firstMatch
    XCTAssertTrue(input.waitForExistence(timeout: 3))
    XCTAssertFalse(app.buttons["stream-text-send"].isEnabled)
    app.buttons["stream-text-close"].tap()
    XCTAssertTrue(app.buttons["stream-controls-close"].waitForExistence(timeout: 3))
    app.buttons["stream-controls-close"].tap()
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    XCTAssertTrue(a.waitForExistence(timeout: 3))
    let visibleAfterClose = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label == %@", "visible"), object: touchVisibility)
    XCTAssertEqual(XCTWaiter.wait(for: [visibleAfterClose], timeout: 3), .completed)
    let b = app.buttons["touch-control-right/inner/0"]
    b.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.3)
    let resumed = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label == %@", "32"),
      object: app.staticTexts["stream-touch-last-buttons"])
    XCTAssertEqual(XCTWaiter.wait(for: [resumed], timeout: 3), .completed)
    save(app, "streaming-control-center-entry-restored")
  }

  func testSignedOutXBXRCLogoAndBottomLoginButton() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = [
      "--settings-ui-test", "--signed-out-ui-test", "-AppleLanguages", "(zh-Hans)",
    ]
    app.launch()
    let button = app.buttons["signed-out-login"]
    XCTAssertTrue(button.waitForExistence(timeout: 10))
    let logo = app.images["signed-out-logo"]
    XCTAssertTrue(logo.exists)
    XCTAssertEqual(logo.label, "XBXRC")
    XCTAssertTrue(button.isEnabled)
    XCTAssertFalse(app.images["page-xbox-logo"].exists)
    for section in ["hosts", "library", "my", "controller", "settings"] {
      XCTAssertFalse(app.buttons["primary-navigation-\(section)"].exists)
    }
    let window = app.windows.firstMatch.frame
    XCTAssertEqual(logo.frame.midX, window.midX, accuracy: 2)
    XCTAssertEqual(logo.frame.midY, window.midY, accuracy: 20)
    XCTAssertGreaterThan(button.frame.minY, logo.frame.maxY)
    XCTAssertGreaterThan(button.frame.minY, window.height * 0.75)
    XCTAssertGreaterThanOrEqual(window.maxY - button.frame.maxY, 32)
    XCTAssertLessThan(window.maxY - button.frame.maxY, 100)
    XCTAssertGreaterThan(button.frame.width, min(300, window.width * 0.75))
    XCTAssertGreaterThanOrEqual(button.frame.height, 51.9)
    save(app, "signed-out-xbxrc-logo-bottom-login")
  }

  private func save(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func saveAccessibility(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(string: app.debugDescription)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func waitForOrientation(_ app: XCUIApplication, landscape: Bool) {
    let predicate = NSPredicate { _, _ in
      MainActor.assumeIsolated {
        let frame = app.windows.firstMatch.frame
        return landscape ? frame.width > frame.height : frame.height > frame.width
      }
    }
    XCTAssertEqual(
      XCTWaiter.wait(for: [expectation(for: predicate, evaluatedWith: app)], timeout: 5),
      .completed)
  }
}
