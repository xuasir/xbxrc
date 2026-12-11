import Combine
import SwiftUI
import UIKit

struct StreamingControlsOverlay: View {
    // 控制中心只订阅操作状态，统计采样交给指标叶子视图。
    let store: StreamingFeatureStore
    let revealToken: Int
    let revealSource: StreamingControlsRevealSource
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var library: SavedTouchLayoutsStore
    @State private var layoutEditor: StreamingTouchEditorPresentation?
    @State private var editorTask: Task<Void, Never>?
    @State private var playerOrientation: TouchLayoutOrientation = .portrait
    @State private var resumeGameAfterEditor = false
    @State private var returnAction: StreamingControlCenterAction?
    @AccessibilityFocusState private var accessibleAction: StreamingControlCenterAction?
    @FocusState private var focusedAction: StreamingControlCenterAction?
    @State private var controls = StreamingControlsState()
    @State private var audioMuted = false
    @State private var microphoneEnabled = false
    @State private var microphonePending = false
    @State private var videoContentMode: StreamingVideoContentMode = .fit
    @State private var capabilities = StreamingControlCapabilities.unavailable
    @State private var message: String?
    @State private var confirmExit = false
    @State private var confirmPowerOff = false
    @State private var capturing = false
    @State private var exporting = false
    @State private var sharedTrace: StreamingTraceShareItem?
    @State private var exportError: String?
    @State private var messageTask: Task<Void, Never>?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .caption) private var commandWidth = 64.0

    var body: some View {
        ZStack {
            if controls.quickControlsVisible {
                VStack {
                    HStack {
                        StreamingControlCenterButton(
                            systemName: "line.3.horizontal", title: "串流",
                            label: "打开串流菜单", identifier: "stream-controls-open",
                            width: 52, showsTitle: false
                        ) { reveal(source: .button) }
                        Spacer(minLength: 0)
                    }
                    Spacer()
                }
                .padding(12)
            }
            if controls.dockVisible {
                // 轻蒙层压低游戏画面亮度并接住关闭触点，菜单期间游戏输入保持释放。
                AppThemePalette.canvas.opacity(0.12)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: hideDock)
                    .accessibilityHidden(true)
                    .transition(.opacity)
                controlCenter
                    .transition(.opacity)
            }
            if let message {
                VStack {
                    Text(LocalizedStringKey(message))
                        .appFont(.bodySmall, weight: .semibold)
                        .foregroundStyle(AppThemePalette.textPrimary)
                        .lineLimit(2).padding(.horizontal, 14).padding(.vertical, 9)
                        .background(AppThemePalette.panel.opacity(0.9), in: Capsule())
                    Spacer()
                }.padding(.top, 18).padding(.horizontal, 64)
                    .allowsHitTesting(false)
            }
            if controls.surface == .textSheet {
                StreamingTextInputPanel(onClose: resumeDock) { text in
                    store.sendText(text)
                    resumeDock()
                }
            }
            if controls.surface == .debugSheet {
                StreamingOverlayPage(
                    title: "诊断详情", identifier: "stream-diagnostics-floating-panel",
                    closeIdentifier: "stream-diagnostics-close", onClose: resumeDock
                ) { StreamingDiagnosticsView(store: store) }
            }
            if controls.surface == .touchLayoutPicker {
                StreamingTouchLayoutPickerPanel(
                    controller: store.touchLayout, onClose: resumeDock, onSelected: hideDock)
            }
            if controls.surface == .pictureSheet {
                StreamingPictureControlsPanel(
                    store: store, onAdjustColor: { controls.present(.colorAdjustment) }, onClose: resumeDock)
            }
            if controls.surface == .colorAdjustment {
                StreamingColorAdjustmentPanel(store: store) { controls.present(.pictureSheet) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: controls.surface)
        .onGeometryChange(for: TouchLayoutOrientation.self) {
            TouchLayoutOrientation(size: $0.size)
        } action: { playerOrientation = $0 }
        .fullScreenCover(
            item: $layoutEditor,
            onDismiss: {
                AppOrientationCoordinator.shared.endStreamEditor()
                if resumeGameAfterEditor || store.state != .playing { hideDock() } else { resumeDock() }
                resumeGameAfterEditor = false
            }
        ) { presentation in
            NavigationStack {
                switch presentation.kind {
                case .personal(let template):
                    TouchLayoutEditorView(
                        template: template, initialOrientation: presentation.orientation,
                        onApply: { selection in
                            let applied = await store.touchLayout.select(
                                selection, library: library, preferences: settings.mobile)
                            resumeGameAfterEditor = applied
                            return applied
                        }, onClose: closeLayoutEditor)
                case .saved(let item):
                    SavedTouchLayoutPreviewView(
                        item: item, initialOrientation: presentation.orientation,
                        onApplied: { resumeGameAfterEditor = true }, onClose: closeLayoutEditor)
                }
            }.environment(\.appFloatingNavigationInset, 0).environment(\.appCanvasBounds, nil)
                .preferredColorScheme(.dark)
                .onDisappear { AppOrientationCoordinator.shared.endStreamEditor() }
        }
        .accessibilityAction(named: "打开串流控制") { reveal(source: .accessibility) }
        .onChange(of: revealToken) { _, _ in
            guard controls.surface == .hidden || controls.dockVisible else { return }
            controls.dockVisible ? hideDock() : reveal(source: revealSource)
        }
        .onReceive(store.$audioMuted.removeDuplicates()) { audioMuted = $0 }
        .onReceive(store.$microphoneEnabled.removeDuplicates()) { microphoneEnabled = $0 }
        .onReceive(store.$microphonePending.removeDuplicates()) { microphonePending = $0 }
        .onReceive(store.$videoContentMode.removeDuplicates()) { videoContentMode = $0 }
        .onReceive(
            store.$state.combineLatest(store.$diagnostics, store.$streamTarget)
                .map { state, diagnostics, target in
                    StreamingControlCapabilities(
                        canMuteAudio: state == .playing && diagnostics.audioTrackReady,
                        canSendText: state == .playing && target == .home,
                        canPowerOff: state == .playing && target == .home)
                }.removeDuplicates()
        ) { capabilities = $0 }
        .onReceive(store.$controlMessage.removeDuplicates()) { value in
            message = value
            messageTask?.cancel()
            guard let value else { return }
            messageTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                store.clearControlMessage(ifMatching: value)
            }
        }
        .onReceive(store.input.$diagnosticsRevealToken.dropFirst()) { _ in
            guard controls.surface == .hidden || controls.dockVisible else { return }
            returnAction = .diagnostics
            showDiagnostics()
        }
        .alert("结束串流？", isPresented: $confirmExit) {
            Button("取消", role: .cancel) { resumeDock() }
            Button("结束串流", role: .destructive) { store.stop() }
        } message: {
            if capabilities.canPowerOff { Text("主机和游戏将继续运行。") }
        }
        .alert("关闭主机并结束串流？", isPresented: $confirmPowerOff) {
            Button("取消", role: .cancel) { resumeDock() }
            Button("关闭主机", role: .destructive) { store.powerOffAndStop() }
        }
        .sheet(item: $sharedTrace, onDismiss: resumeDock) { item in
            StreamingActivityView(url: item.url)
        }
        .alert(
            "Trace 导出失败",
            isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })
        ) {
            Button("知道了", role: .cancel) {
                exportError = nil
                resumeDock()
            }
        } message: {
            if let exportError { Text(verbatim: exportError) }
        }
        .onChange(of: controls.surface, initial: true) { _, value in
            if value != .dock { editorTask?.cancel() }
            store.input.setSuppressed(value != .hidden)
        }
        .task(id: controls.surface) {
            guard controls.dockVisible, let returnAction else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            accessibleAction = returnAction
            focusedAction = returnAction
        }
        .task(id: controls.dockVisible) {
            guard controls.dockVisible else { return }
            while !Task.isCancelled {
                capturing = IOSRuntimeTrace.isCapturing
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onDisappear {
            messageTask?.cancel()
            editorTask?.cancel()
            if store.state != .playing || (layoutEditor == nil && sharedTrace == nil) {
                store.input.setSuppressed(false)
            }
        }
    }

    private var controlCenter: some View {
        GeometryReader { geometry in
            let lowerHalf = geometry.size.height > geometry.size.width && !dynamicTypeSize.isAccessibilitySize
            let height = lowerHalf ? geometry.size.height / 2 : geometry.size.height
            let width = max(1, min(540, geometry.size.width - 16))
            let minimumWidth = dynamicTypeSize.isAccessibilitySize ? commandWidth : 44
            let columns = max(1, min(dynamicTypeSize.isAccessibilitySize ? 3 : 6,
                Int((width + 6) / (minimumWidth + 6))))
            let cellWidth = max(44, min(commandWidth, (width - CGFloat(columns - 1) * 6) / CGFloat(columns)))
            let layout = StreamingControlCenterLayout(capabilities: capabilities, maximumColumns: columns)
            VStack(spacing: 8) {
                ViewThatFits(in: .vertical) {
                    commandRows(layout.operationRows, width: cellWidth).fixedSize(horizontal: false, vertical: true)
                    ScrollView { commandRows(layout.operationRows, width: cellWidth).padding(.vertical, 2) }
                        .scrollBounceBehavior(.basedOnSize)
                        .accessibilityIdentifier("stream-control-operations")
                }
                Rectangle().fill(AppThemePalette.textPrimary.opacity(0.17))
                    .frame(height: 0.5).padding(.horizontal, 22)
                commandRows([layout.sessionActions], width: min(commandWidth, (width - 12) / CGFloat(layout.sessionActions.count)))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: width)
            .frame(maxHeight: max(1, height - 16))
            .position(
                x: geometry.size.width / 2,
                y: lowerHalf ? geometry.size.height * 0.75 : geometry.size.height / 2
            )
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("stream-control-center")
            .accessibilityAction(named: "回到游戏", hideDock)
        }
    }

    private func commandRows(_ rows: [[StreamingControlCenterAction]], width: CGFloat) -> some View
    {
        VStack(spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 6) {
                    ForEach(row, id: \.self) { action in
                        command(action, width: width)
                            .accessibilityFocused($accessibleAction, equals: action)
                            .focused($focusedAction, equals: action)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func command(_ action: StreamingControlCenterAction, width: CGFloat) -> some View {
        switch action {
        case .layout:
            commandButton(
                action, "gamecontroller", "触屏布局", "切换触屏布局", "stream-touch-layout-open",
                width: width
            ) {
                controls.present(.touchLayoutPicker)
            }
        case .edit:
            commandButton(
                action, "hand.draw", "调整布局", "调整布局与试按", "stream-touch-layout-adjust",
                width: width, action: openLayoutEditor)
        case .picture:
            commandButton(
                action, "slider.horizontal.3", "画面设置", "画面设置", "stream-picture-settings",
                width: width
            ) {
                controls.present(.pictureSheet)
            }
        case .ratio:
            commandButton(
                action, "arrow.up.left.and.arrow.down.right", "画面比例", "画面比例", "stream-aspect-toggle", width: width, value: videoContentMode.title
            ) {
                store.toggleVideoContentMode()
            }
        case .audio:
            commandButton(
                action, audioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", audioMuted ? "已静音" : "声音",
                audioMuted ? "恢复声音" : "静音",
                "stream-audio-toggle", width: width, active: audioMuted
            ) {
                let nextMuted = !audioMuted
                store.setAudioMuted(nextMuted)
                showLocalToast(nextMuted ? "已静音" : "已恢复声音")
            }.disabled(!capabilities.canMuteAudio)
        case .microphone:
            commandButton(
                action, microphoneEnabled ? "mic.fill" : "mic.slash", "麦克风",
                microphonePending ? "取消开启麦克风" : (microphoneEnabled ? "关闭麦克风" : "开启麦克风"),
                "stream-microphone-toggle", width: width,
                active: microphoneEnabled || microphonePending
            ) {
                store.setMicrophoneEnabled(!microphoneEnabled && !microphonePending)
            }
        case .text:
            commandButton(
                action, "keyboard", "发送文字", "发送文字", "stream-paste-text",
                width: width
            ) {
                controls.present(.textSheet)
            }
        case .metrics:
            commandButton(
                action, "chart.bar", "运行指标",
                settings.mobile.compactPerformanceOverlay ? "隐藏运行指标" : "显示运行指标",
                "stream-metrics-toggle", width: width,
                active: settings.mobile.compactPerformanceOverlay
            ) {
                settings.mobile.compactPerformanceOverlay.toggle()
            }
        case .diagnostics:
            commandButton(
                action, "waveform.path.ecg", "诊断详情", "显示诊断指标", "stream-diagnostics-menu",
                width: width, action: showDiagnostics)
        case .record:
            commandButton(
                action, capturing ? "stop.circle" : "record.circle", capturing ? "录制中" : "诊断录制",
                capturing ? "停止并导出诊断录制" : "开始诊断录制",
                "stream-record-toggle", width: width, active: capturing
            ) {
                performExport {
                    if IOSRuntimeTrace.isCapturing { return await IOSRuntimeTrace.stopCapture() }
                    try await IOSRuntimeTrace.startCapture()
                    return nil
                }
            }.disabled(exporting)
        case .export:
            commandButton(
                action, "square.and.arrow.up", "导出日志", "导出运行日志", "stream-trace-export",
                width: width
            ) {
                performExport { try await IOSRuntimeTrace.prepareExport(allFiles: false) }
            }.disabled(exporting)
        case .exit:
            commandButton(
                action, "rectangle.portrait.and.arrow.right", "结束串流", "结束串流", "stream-exit",
                width: width
            ) {
                controls.present(.confirmingExit)
                confirmExit = true
            }
        case .powerOff:
            commandButton(
                action, "power", "关闭主机", "关闭主机并结束", "stream-power-off", width: width
            ) {
                controls.present(.confirmingPowerOff)
                confirmPowerOff = true
            }
        case .resume:
            commandButton(
                action, "xmark", "回到游戏", "收起串流菜单", "stream-controls-close",
                width: width,
                action: hideDock)
        }
    }

    private func commandButton(
        _ kind: StreamingControlCenterAction, _ icon: String, _ title: String, _ label: String, _ identifier: String,
        width: CGFloat, active: Bool = false, value: String = "", action: @escaping () -> Void
    ) -> some View {
        StreamingControlCenterButton(
            systemName: icon, title: title, label: label, identifier: identifier,
            width: width, destructive: kind == .exit || kind == .powerOff, active: active, value: value
        ) {
            returnAction = kind
            action()
        }
    }

    private func openLayoutEditor() {
        editorTask?.cancel()
        editorTask = Task { @MainActor in
            let choice = store.touchLayout.effectiveSelection(preferences: settings.mobile)
            let kind: StreamingTouchEditorPresentation.Kind
            switch choice {
            case .saved(let id):
                guard let item = library.layouts.first(where: { $0.id == id }) else { return }
                kind = .saved(item)
            case .gameLayout:
                do {
                    let item = try await store.touchLayout.saveCurrentGameLayout(library: library)
                    guard !Task.isCancelled, controls.dockVisible else { return }
                    guard
                        await store.touchLayout.select(
                            .saved(item.id), library: library, preferences: settings.mobile)
                    else { return }
                    kind = .saved(item)
                } catch {
                    if !Task.isCancelled { message = CloudLibraryDiagnostics.safeError(error) }
                    return
                }
            default:
                guard let template = store.touchLayout.editableLayout(preferences: settings.mobile)
                else { return }
                kind = .personal(template)
            }
            guard !Task.isCancelled, controls.dockVisible, store.isPresentingPlayer else { return }
            resumeGameAfterEditor = false
            AppOrientationCoordinator.shared.beginStreamEditor(orientation: playerOrientation)
            controls.present(.touchLayoutEditor)
            layoutEditor = .init(kind: kind, orientation: playerOrientation)
        }
    }

    private func closeLayoutEditor() {
        // 全屏弹窗由串流页持有，根层 NavigationStack 的 dismiss 交给呈现者处理。
        layoutEditor = nil
    }

    private func reveal(source: StreamingControlsRevealSource) {
        returnAction = nil
        controls.reveal()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        IOSRuntimeTrace.state(
            domain: "ios-streaming", event: "streamControlsVisibilityChanged",
            payload: ["visible": .bool(true), "source": .string(source.rawValue)],
            dimension: .input,
            importance: .debug)
    }

    private func showLocalToast(_ text: String) {
        messageTask?.cancel()
        message = text
        messageTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled, message == text else { return }
            message = nil
        }
    }

    private func resumeDock() {
        controls.reveal()
    }
    private func showDiagnostics() {
        controls.present(.debugSheet)
    }
    private func hideDock() {
        controls.hide()
    }

    private func performExport(_ operation: @escaping @MainActor () async throws -> URL?) {
        guard !exporting else { return }
        exporting = true
        Task { @MainActor in
            defer {
                exporting = false
                capturing = IOSRuntimeTrace.isCapturing
            }
            do {
                if let url = try await operation() {
                    controls.present(.sharing)
                    sharedTrace = StreamingTraceShareItem(url: url)
                }
            } catch {
                controls.present(.sharing)
                exportError = CloudLibraryDiagnostics.safeError(error)
            }
        }
    }

}

private struct StreamingControlCenterButton: View {
    let systemName: String
    let title: String
    let label: String
    let identifier: String
    let width: CGFloat
    var destructive = false
    var showsTitle = true
    var active = false
    var value = ""
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .caption) private var titleHeight = 28.0

    private var iconColor: Color {
        if destructive { return AppThemePalette.danger }
        return active ? AppThemePalette.brandAccent : AppThemePalette.icon
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: systemName)
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(iconColor)
                    .shadow(color: AppThemePalette.canvas.opacity(0.3), radius: 1)
                    .frame(width: min(48, width), height: min(48, width))
                    .background {
                        Circle().fill(reduceTransparency ? AppThemePalette.panel : AppThemePalette.canvas.opacity(0.28))
                            .overlay { if active { Circle().fill(AppThemePalette.brandAccent.opacity(0.24)) } }
                    }
                if showsTitle {
                    Text(LocalizedStringKey(title))
                        .appFont(.caption, weight: .medium)
                        .foregroundStyle(destructive ? AppThemePalette.danger : AppThemePalette.textPrimary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, reduceTransparency ? 2 : 0)
                        .background(reduceTransparency ? AppThemePalette.panel : .clear)
                        .shadow(color: AppThemePalette.canvas.opacity(0.95), radius: 2, y: 1)
                        .frame(minHeight: titleHeight, alignment: .top)
                }
            }
            .frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityLabel(Text(LocalizedStringKey(label)))
        .accessibilityValue(Text(LocalizedStringKey(value.isEmpty ? (active ? "已开启" : "") : value)))
        .accessibilityIdentifier(identifier)
    }
}

private struct StreamingTextInputPanel: View {
    let onClose: () -> Void
    let onSend: (String) -> Void
    @State private var draft = ""

    @FocusState private var editing: Bool

    var body: some View {
        StreamingOverlayPage(
            title: "发送文字", identifier: "stream-text-panel", closeIdentifier: "stream-text-close",
            closesOnBackdrop: false, onClose: onClose
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("输入要发送的文字", text: $draft, axis: .vertical)
                        .lineLimit(1...4).textFieldStyle(.plain)
                        .focused($editing)
                        .frame(minHeight: 44)
                        .accessibilityLabel("输入要发送的文字")
                        .accessibilityIdentifier("stream-text-input")
                        .onChange(of: draft) { _, value in
                            if value.count > 512 { draft = String(value.prefix(512)) }
                        }
                    Divider()
                    HStack {
                        PasteButton(payloadType: String.self) { values in
                            if let text = values.first { draft = String(text.prefix(512)) }
                        }
                        Spacer()
                        Button { onSend(draft) } label: {
                            Text("发送").appFont(.body, weight: .semibold)
                                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("stream-text-send")
                    }
                }
            }.scrollDismissesKeyboard(.interactively)
        }
        .onAppear { editing = true }
    }
}

private struct StreamingPictureControlsPanel: View {
    @EnvironmentObject private var settings: AppSettingsStore
    let store: StreamingFeatureStore
    let onAdjustColor: () -> Void
    let onClose: () -> Void
    @State private var picture: MobilePicturePreferences
    @State private var contentMode: StreamingVideoContentMode

    init(store: StreamingFeatureStore, onAdjustColor: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.store = store
        self.onAdjustColor = onAdjustColor
        self.onClose = onClose
        _picture = State(initialValue: store.picture)
        _contentMode = State(initialValue: store.videoContentMode)
    }

    var body: some View {
        StreamingOverlayPage(title: "画面设置", identifier: "stream-picture-panel",
                             closeIdentifier: "stream-picture-close", onClose: onClose) {
            MobilePictureSettingsView(
                picture: Binding(get: { picture }, set: { picture = $0; store.picture = $0 }),
                videoContentMode: Binding(get: { contentMode }, set: { contentMode = $0; store.setVideoContentMode($0) }),
                onSaveDefault: { settings.mobile.picture = store.picture },
                onRestoreDefault: { store.picture = settings.mobile.picture }, onAdjustColor: onAdjustColor
            )
        }
        .onReceive(store.$picture.removeDuplicates()) { picture = $0 }
        .onReceive(store.$videoContentMode.removeDuplicates()) { contentMode = $0 }
    }
}

private struct StreamingColorAdjustmentPanel: View {
    enum Channel: String, CaseIterable {
        case brightness = "亮度", contrast = "对比度", saturation = "饱和度"

        var keyPath: WritableKeyPath<MobilePicturePreferences, Double> {
            switch self {
            case .brightness: \.brightness
            case .contrast: \.contrast
            case .saturation: \.saturation
            }
        }
    }

    let store: StreamingFeatureStore
    let onClose: () -> Void
    @State private var channel = Channel.brightness
    @State private var picture: MobilePicturePreferences
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(store: StreamingFeatureStore, onClose: @escaping () -> Void) {
        self.store = store
        self.onClose = onClose
        _picture = State(initialValue: store.picture)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: onClose)
                .ignoresSafeArea().accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack {
                    Picker("色彩调节", selection: $channel) {
                        ForEach(Channel.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                    }.pickerStyle(.menu)
                    Text(picture[keyPath: channel.keyPath] / 100, format: .percent)
                        .monospacedDigit()
                    Spacer()
                    Button(action: onClose) {
                        Text("完成").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("stream-color-done")
                }
                Slider(value: Binding(get: { picture[keyPath: channel.keyPath] }, set: { value in
                    store.picture[keyPath: channel.keyPath] = value
                }), in: 0...200, step: 1)
                    .frame(minHeight: 44).accessibilityLabel(Text(LocalizedStringKey(channel.rawValue)))
                    .accessibilityIdentifier("stream-color-slider")
            }
            .frame(maxWidth: 440).padding(.horizontal, 16).padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background(alignment: .bottom) {
                Group {
                    if reduceTransparency {
                        AppThemePalette.canvas
                    } else {
                        LinearGradient(
                            stops: [
                                .init(color: AppThemePalette.canvas.opacity(0), location: 0),
                                .init(color: AppThemePalette.canvas.opacity(0.85), location: 0.4),
                                .init(color: AppThemePalette.canvas, location: 1),
                            ], startPoint: .top, endPoint: .bottom)
                            .padding(.top, -32)
                    }
                }.ignoresSafeArea(.container, edges: [.horizontal, .bottom])
            }
        }
        .foregroundStyle(AppThemePalette.textPrimary).tint(AppThemePalette.brandAccent)
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
        .onReceive(store.$picture.removeDuplicates()) { picture = $0 }
    }
}

struct StreamingActivityView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private struct StreamingTraceShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct StreamingTouchEditorPresentation: Identifiable {
    enum Kind {
        case personal(TouchLayoutTemplate)
        case saved(XboxSavedTouchLayout)
    }
    let id = UUID()
    let kind: Kind
    let orientation: TouchLayoutOrientation
}
