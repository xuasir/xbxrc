@preconcurrency import GameController
import SwiftUI

/// 云游戏和主机串流共用会话布局、绘制与多指输入。
struct TouchGamepadOverlay: View {
    let input: StreamInputSession
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var library: SavedTouchLayoutsStore
    @ObservedObject private var layout: StreamingTouchLayoutController
    @State private var touchControlsVisible: Bool

    init(
        input: StreamInputSession,
        layout: StreamingTouchLayoutController = StreamingTouchLayoutController()
    ) {
        self.input = input
        self.layout = layout
        _touchControlsVisible = State(initialValue: input.touchControlsVisible)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            GeometryReader { geometry in
                let frame = StreamingTouchViewportPolicy.frame(in: geometry.size)
                TouchLayoutSurface(
                    input: layout.input, opacity: layout.opacity(preferences: settings.mobile),
                    assets: layout.assets,
                    capturesEmptySpace: false,
                    isPresented: touchControlsVisible && !layout.isGameHidden,
                    configuration: layout.configuration(
                        preferences: settings.mobile,
                        orientation: TouchLayoutOrientation(size: geometry.size)),
                    onPress: { MobileInteractionFeedback.play(settings.mobile) }
                )
                .opacity(layout.isGameHidden ? 0 : 1)
                .allowsHitTesting(!layout.isGameHidden)
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
            }
            if let error = layout.loadError {
                Text(error).font(.caption).foregroundStyle(.white).padding(.top, 56)
            }
        }
        .ignoresSafeArea()
        .opacity(touchControlsVisible ? 1 : 0)
        .accessibilityHidden(!touchControlsVisible)
        .allowsHitTesting(touchControlsVisible)
        .onAppear {
            layout.bind(to: input)
            refreshTouchVisibility()
        }
        .task(id: "\(layout.cloudScopeRevision):\(library.hasLoadedLayouts)") {
            await layout.restoreGameFavorite(preferences: settings.mobile, library: library)
        }
        .onReceive(input.$isSuppressed.removeDuplicates()) { suppressed in
            refreshTouchVisibility(suppressed: suppressed)
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidConnect)) { _ in
            refreshTouchVisibility()
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidDisconnect)) { _ in
            refreshTouchVisibility()
        }
        .task(id: ObjectIdentifier(input)) {
            while !Task.isCancelled {
                refreshTouchVisibility()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        .onDisappear { layout.surfaceClosed() }
    }

    private func refreshTouchVisibility(suppressed: Bool? = nil) {
        // Published 在赋值前通知，菜单隐藏直接消费新值。
        let inputSuppressed = suppressed ?? input.isSuppressed
        let visible = input.showsTouchController && !inputSuppressed
        guard visible != touchControlsVisible else { return }
        if !visible {
            layout.input.cancelAll(
                reason: inputSuppressed ? "inputSuppressed" : "controllerConnected")
            if !inputSuppressed { input.releaseTouches() }
        }
        touchControlsVisible = visible
    }
}

enum StreamingTouchViewportPolicy {
    static func frame(in size: CGSize) -> CGRect {
        let portrait = size.height > size.width
        return CGRect(
            x: 0, y: portrait ? size.height / 2 : 0,
            width: size.width, height: portrait ? size.height / 2 : size.height)
    }
}
