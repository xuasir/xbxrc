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
    @State private var localMessage: String?
    @State private var localMessageTask: Task<Void, Never>?
    @State private var confirmExit = false
    @State private var confirmPowerOff = false
    @State private var capturing = false
    @State private var exporting = false
    @State private var sharedTrace: StreamingTraceShareItem?
    @State private var exportError: String?
    @State private var messageTask: Task<Void, Never>?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .caption) private var commandWidth = 64.0

    var body: some View {
        ZStack {
            if controls.quickControlsVisible {
                VStack {
                    HStack {
                        StreamingControlCenterButton(
                            systemName: "line.3.horizontal", title: "串流",
                            label: "打开串流菜单", identifier: "stream-controls-open",
                            width: 52, showsTitle: false, lightweightEntry: true
                        ) { reveal(source: .button) }
                        Spacer(minLength: 0)
                    }
                    Spacer()
                }
                .padding(12)
            }
            if controls.dockVisible {
                // 轻压暗游戏画面以保障高亮场景下的标签可读性并接住关闭触点，菜单期间游戏输入保持释放。
                AppThemePalette.canvas.opacity(0.32)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: hideDock)
                    .accessibilityHidden(true)
                    .transition(.opacity)
                controlCenter
                    .transition(.opacity)
            }
            if let message = localMessage ?? message {
                VStack {
                    Text(appLocalizedString(message, locale: locale))
                        .appFont(.bodySmall, weight: .semibold)
                        .foregroundStyle(AppThemePalette.textPrimary)
                        .lineLimit(2).padding(.horizontal, 14).padding(.vertical, 9)
                        .accessibilityIdentifier("stream-feedback-toast")
                        .background {
                            StreamingOverlayShapeSurface(shape: Capsule(), prominent: true)
                        }
                    Spacer()
                }.padding(.top, 18).padding(.horizontal, 64)
                    .allowsHitTesting(false)
                    .zIndex(2)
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
                    store: store,
                    onAdjustColor: { controls.present(.colorAdjustment) },
                    onFeedback: showLocalToast,
                    onClose: resumeDock)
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
            localMessageTask?.cancel()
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
                Rectangle().fill(AppThemePalette.textPrimary.opacity(0.24))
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
                let modeTitle = appLocalizedString(store.videoContentMode.title, locale: locale)
                showLocalToast(appLocalizedFormat("画面比例：%@", locale: locale, modeTitle))
            }
        case .audio:
            commandButton(
                action, audioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", audioMuted ? "已静音" : "声音",
                audioMuted ? "恢复声音" : "静音",
                "stream-audio-toggle", width: width, tone: audioMuted ? .caution : .neutral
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
                tone: (microphoneEnabled || microphonePending) ? .active : .neutral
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
                tone: settings.mobile.compactPerformanceOverlay ? .active : .neutral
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
                "stream-record-toggle", width: width,
                tone: capturing ? .recording : .neutral,
                busy: exporting && capturing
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
                width: width, busy: exporting && !capturing
            ) {
                performExport { try await IOSRuntimeTrace.prepareExport(allFiles: false) }
            }.disabled(exporting)
        case .exit:
            commandButton(
                action, "rectangle.portrait.and.arrow.right", "结束串流", "结束串流", "stream-exit",
                width: width, tone: .destructive
            ) {
                controls.present(.confirmingExit)
                confirmExit = true
            }
        case .powerOff:
            commandButton(
                action, "power", "关闭主机", "关闭主机并结束", "stream-power-off",
                width: width, tone: .destructive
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
        width: CGFloat, tone: StreamingControlCenterButton.Tone = .neutral, busy: Bool = false,
        value: String = "", action: @escaping () -> Void
    ) -> some View {
        StreamingControlCenterButton(
            systemName: icon, title: title, label: label, identifier: identifier,
            width: width, tone: tone, busy: busy, value: value
        ) {
            returnAction = kind
            MobileInteractionFeedback.play(settings.mobile)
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
        // 操作反馈优先展示，不能被同次操作异步发布的底层消息覆盖。
        localMessageTask?.cancel()
        localMessage = text
        localMessageTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled, localMessage == text else { return }
            localMessage = nil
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
    enum Tone: Equatable {
        case neutral
        case active
        case caution
        case recording
        case destructive
    }

    let systemName: String
    let title: String
    let label: String
    let identifier: String
    let width: CGFloat
    var tone: Tone = .neutral
    var showsTitle = true
    var lightweightEntry = false
    var busy = false
    var value = ""
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var isEnabled
    @ScaledMetric(relativeTo: .caption) private var titleHeight = 28.0

    private var isSelectedState: Bool {
        tone == .active || tone == .caution || tone == .recording
    }

    private var iconColor: Color {
        switch tone {
        case .neutral: AppThemePalette.icon
        case .active: AppThemePalette.onBrand
        case .caution: AppThemePalette.warning
        case .recording, .destructive: AppThemePalette.danger
        }
    }

    private var titleColor: Color {
        switch tone {
        case .destructive: AppThemePalette.danger
        case .recording: AppThemePalette.danger
        case .caution: AppThemePalette.warning
        case .neutral, .active: AppThemePalette.textPrimary
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Group {
                    if busy {
                        ProgressView()
                            .tint(iconColor)
                            .scaleEffect(0.85)
                    } else {
                        Image(systemName: systemName)
                            .font(.system(size: 21, weight: .medium))
                            .foregroundStyle(iconColor)
                            .shadow(color: AppThemePalette.canvas.opacity(0.3), radius: 1)
                    }
                }
                .frame(width: min(48, width), height: min(48, width))
                .background {
                    circleBackdrop.allowsHitTesting(false)
                }
                if showsTitle {
                    Text(LocalizedStringKey(title))
                        .appFont(.caption, weight: .medium)
                        .foregroundStyle(titleColor)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, reduceTransparency ? 4 : 0)
                        .background(
                            reduceTransparency ? AppThemePalette.panel : .clear,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .shadow(color: AppThemePalette.canvas.opacity(0.95), radius: 2, y: 1)
                        .frame(minHeight: titleHeight, alignment: .top)
                }
            }
            .frame(width: width)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.38)
        }
        .buttonStyle(StreamingOverlayPressButtonStyle())
        .accessibilityAddTraits(isSelectedState ? .isSelected : [])
        .accessibilityLabel(Text(LocalizedStringKey(label)))
        .accessibilityValue(Text(LocalizedStringKey(value.isEmpty ? (isSelectedState ? "已开启" : "") : value)))
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private var circleBackdrop: some View {
        if lightweightEntry {
            Circle()
                .fill(reduceTransparency ? AppThemePalette.panel.opacity(0.9) : AppThemePalette.canvas.opacity(0.32))
                .overlay {
                    Circle().strokeBorder(AppThemePalette.border, lineWidth: 0.5)
                }
        } else {
            switch tone {
            case .active:
                Circle()
                    .fill(AppThemePalette.brand)
                    .overlay {
                        Circle().strokeBorder(AppThemePalette.brandAccent.opacity(0.45), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
            case .caution:
                StreamingOverlayShapeSurface(
                    shape: Circle(),
                    fillOverlay: AppThemePalette.warning.opacity(0.18),
                    borderOverride: AppThemePalette.warning.opacity(0.55))
            case .recording:
                StreamingOverlayShapeSurface(
                    shape: Circle(),
                    fillOverlay: AppThemePalette.danger.opacity(0.22),
                    borderOverride: AppThemePalette.danger.opacity(0.65))
            case .neutral, .destructive:
                StreamingOverlayShapeSurface(shape: Circle())
            }
        }
    }
}

private struct StreamingTextInputPanel: View {
    let onClose: () -> Void
    let onSend: (String) -> Void
    @State private var draft = ""
    @FocusState private var editing: Bool

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        StreamingOverlayPage(
            title: "发送文字", identifier: "stream-text-panel", closeIdentifier: "stream-text-close",
            closesOnBackdrop: false, onClose: onClose
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("输入要发送的文字", text: $draft, axis: .vertical)
                        .lineLimit(1...4).textFieldStyle(.plain)
                        .appFont(.body)
                        .focused($editing)
                        .padding(.horizontal, AppLayoutPolicy.rowInset)
                        .padding(.vertical, 10)
                        .frame(minHeight: 44, alignment: .leading)
                        .streamingOverlaySurface(radius: AppLayoutPolicy.rowRadius)
                        .accessibilityLabel("输入要发送的文字")
                        .accessibilityIdentifier("stream-text-input")
                        .onChange(of: draft) { _, value in
                            if value.count > 512 { draft = String(value.prefix(512)) }
                        }
                    HStack(spacing: 12) {
                        PasteButton(payloadType: String.self) { values in
                            if let text = values.first { draft = String(text.prefix(512)) }
                        }
                        .tint(AppThemePalette.filterSelection)
                        Text(verbatim: "\(draft.count)/512")
                            .appFont(.caption)
                            .monospacedDigit()
                            .foregroundStyle(
                                draft.count >= 460 ? AppThemePalette.warning : AppThemePalette.textSecondary)
                        Spacer(minLength: 8)
                        Button { onSend(draft) } label: {
                            Text("发送").appFont(.body, weight: .semibold)
                                .padding(.horizontal, 18)
                                .frame(minWidth: 44, minHeight: 44)
                                .foregroundStyle(AppThemePalette.onBrand)
                                .background(
                                    AppThemePalette.brand,
                                    in: RoundedRectangle(cornerRadius: AppLayoutPolicy.rowRadius, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(StreamingOverlayPressButtonStyle())
                        .disabled(!canSend)
                        .opacity(canSend ? 1 : 0.45)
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
    let onFeedback: (String) -> Void
    let onClose: () -> Void
    @State private var picture: MobilePicturePreferences
    @State private var contentMode: StreamingVideoContentMode

    init(
        store: StreamingFeatureStore,
        onAdjustColor: @escaping () -> Void,
        onFeedback: @escaping (String) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.store = store
        self.onAdjustColor = onAdjustColor
        self.onFeedback = onFeedback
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
                onSaveDefault: {
                    settings.mobile.picture = store.picture
                    onFeedback("已保存为下次串流默认画面")
                },
                onRestoreDefault: {
                    store.picture = settings.mobile.picture
                    onFeedback("已恢复应用默认画面")
                },
                onAdjustColor: onAdjustColor,
                onFeedback: onFeedback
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

        var identifier: String {
            switch self {
            case .brightness: "brightness"
            case .contrast: "contrast"
            case .saturation: "saturation"
            }
        }

        var resetTitle: String {
            switch self {
            case .brightness: "重置亮度"
            case .contrast: "重置对比度"
            case .saturation: "重置饱和度"
            }
        }
    }

    @EnvironmentObject private var settings: AppSettingsStore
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

    private var currentValue: Double { picture[keyPath: channel.keyPath] }
    private var canResetChannel: Bool { abs(currentValue - 100) > 0.5 }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                // 色彩通道仅保留一套按钮，窄宽度下可横向滚动。
                ScrollView(.horizontal) {
                    channelPicker
                }
                .scrollIndicators(.hidden)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                StreamingColorButton(
                    title: "完成", identifier: "stream-color-done",
                    foreground: AppThemePalette.brandAccent, isPrimary: true,
                    hint: "返回画面设置"
                ) {
                    MobileInteractionFeedback.play(settings.mobile)
                    onClose()
                }
            }
            HStack(spacing: 10) {
                Text(currentValue / 100, format: .percent)
                    .appFont(.bodySmall, weight: .medium)
                    .monospacedDigit()
                    .foregroundStyle(AppThemePalette.textSecondary)
                    .frame(minWidth: 44, alignment: .leading)
                Slider(value: Binding(get: { currentValue }, set: { value in
                    store.picture[keyPath: channel.keyPath] = value
                }), in: 0...200, step: 1)
                    .frame(minHeight: 44)
                    .accessibilityLabel(Text(LocalizedStringKey(channel.rawValue)))
                    .accessibilityIdentifier("stream-color-slider")
                    .accessibilityValue(Text(currentValue / 100, format: .percent))
                StreamingColorButton(
                    title: "重置", identifier: "stream-color-reset",
                    isEnabled: canResetChannel, label: channel.resetTitle
                ) {
                    store.picture[keyPath: channel.keyPath] = 100
                    MobileInteractionFeedback.play(settings.mobile)
                }
            }
        }
        .frame(maxWidth: 440).padding(.horizontal, 16).padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) {
            Group {
                if reduceTransparency {
                    AppThemePalette.canvas
                        .overlay(alignment: .top) {
                            Rectangle().fill(AppThemePalette.border).frame(height: 1)
                        }
                } else {
                    LinearGradient(
                        stops: [
                            .init(color: AppThemePalette.canvas.opacity(0), location: 0),
                            .init(color: AppThemePalette.canvas.opacity(0.76), location: 0.35),
                            .init(color: AppThemePalette.canvas.opacity(0.94), location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                        .padding(.top, -28)
                }
            }
            .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
            .allowsHitTesting(false)
        }
        // 模态读屏范围只包含实际操作区，让透明预览背景与按钮保持独立的命中层级。
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background {
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: onClose)
                .ignoresSafeArea().accessibilityHidden(true)
        }
        .foregroundStyle(AppThemePalette.textPrimary).tint(AppThemePalette.brandAccent)
        .onReceive(store.$picture.removeDuplicates()) { picture = $0 }
    }

    private var channelPicker: some View {
        HStack(spacing: 2) {
            ForEach(Channel.allCases, id: \.self) { item in
                let selected = item == channel
                StreamingColorButton(
                    title: item.rawValue, identifier: "stream-color-channel-\(item.identifier)",
                    foreground: selected ? AppThemePalette.textPrimary : AppThemePalette.textSecondary,
                    isSelected: selected
                ) {
                    channel = item
                    MobileInteractionFeedback.play(settings.mobile)
                }
            }
        }
        .padding(3)
        .background {
            RoundedRectangle(cornerRadius: AppLayoutPolicy.rowRadius, style: .continuous)
                .fill(AppThemePalette.filterTrack)
                .overlay {
                    RoundedRectangle(cornerRadius: AppLayoutPolicy.rowRadius, style: .continuous)
                        .strokeBorder(AppThemePalette.border, lineWidth: 1)
                }
        }
    }
}

/// 色彩预览区的按钮使用原生控件提供稳定的辅助功能命中，参数和动作继续由 SwiftUI 持有。
private struct StreamingColorButton: UIViewRepresentable {
    let title: String
    let identifier: String
    var foreground = AppThemePalette.textPrimary
    var isPrimary = false
    var isSelected = false
    var isEnabled = true
    var label: String?
    var hint: String?
    let action: () -> Void
    @Environment(\.locale) private var locale

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.addTarget(
            context.coordinator, action: #selector(Coordinator.activate), for: .touchUpInside)
        button.configurationUpdateHandler = { button in
            button.alpha = button.isEnabled ? (button.isHighlighted ? 0.78 : 1) : 0.35
        }
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.action = action
        button.isEnabled = isEnabled
        button.isSelected = isSelected
        let font = UIFont.systemFont(
            ofSize: isPrimary ? 14 : 13, weight: isPrimary || isSelected ? .semibold : .regular)
        var attributes = AttributeContainer()
        attributes.font = UIFontMetrics(forTextStyle: isPrimary ? .body : .subheadline)
            .scaledFont(for: font, compatibleWith: button.traitCollection)
        var configuration = UIButton.Configuration.plain()
        configuration.attributedTitle = AttributedString(
            appLocalizedString(title, locale: locale), attributes: attributes)
        configuration.baseForegroundColor = UIColor(foreground)
        configuration.contentInsets = .init(
            top: 0, leading: isPrimary ? 12 : 10, bottom: 0, trailing: isPrimary ? 12 : 10)
        configuration.background.cornerRadius = AppLayoutPolicy.rowRadius
        configuration.background.backgroundColor =
            isSelected ? UIColor(AppThemePalette.filterSelection) : .clear
        configuration.background.strokeColor =
            isSelected ? UIColor(AppThemePalette.surfaceEdge) : .clear
        configuration.background.strokeWidth = isSelected ? 1 : 0
        button.configuration = configuration
        button.accessibilityIdentifier = identifier
        button.accessibilityLabel = appLocalizedString(label ?? title, locale: locale)
        button.accessibilityHint = hint.map { appLocalizedString($0, locale: locale) }
        button.accessibilityTraits = isSelected ? [.button, .selected] : .button
        if !isEnabled { button.accessibilityTraits.insert(.notEnabled) }
        button.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        let size = uiView.intrinsicContentSize
        return CGSize(width: max(44, size.width), height: max(44, size.height))
    }

    @MainActor final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func activate() { action() }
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
