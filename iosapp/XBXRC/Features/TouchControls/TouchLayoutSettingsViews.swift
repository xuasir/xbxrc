import SwiftUI
import UIKit

struct TouchLayoutEditorView: View {
    @EnvironmentObject private var settings: AppSettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var history: TouchLayoutEditHistory
    @State private var orientation: TouchLayoutOrientation = .portrait
    @State private var testing = false
    @State private var selectedControl: String?
    @State private var showDelete = false
    @State private var showLimit = false
    @State private var showDiscard = false
    @State private var saving = false
    @State private var saveError: String?
    @State private var saveTask: Task<Void, Never>?
    private let originalID: String?
    var onApply: ((String) async -> Bool)? = nil

    init(
        template: TouchLayoutTemplate?, appearance: TouchLayoutAppearance,
        base: TouchLayoutBase = .standard, onApply: ((String) async -> Bool)? = nil
    ) {
        originalID = template?.id
        _history = State(
            initialValue: TouchLayoutEditHistory(
                template ?? TouchLayoutTemplate(appearance: appearance, base: base)))
        self.onApply = onApply
    }

    var body: some View {
        TouchLayoutWorkspace(
            title: "调整布局", saveIdentifier: "touch-template-save", onSave: { save() },
            orientation: $orientation, appearance: history.draft.appearance,
            configuration: .init(
                identity: history.draft.id, positions: history.draft.positions(for: orientation),
                scale: history.draft.appearance.scale, base: history.draft.base),
            onMove: testing
                ? nil
                : { id, point, size, insets in
                    history.draft.setPosition(
                        TouchLayoutGeometry.normalizedPosition(point, size: size, insets: insets),
                        for: id, orientation: orientation)
                },
            onEditingChanged: { active in
                if active { history.beginChange() } else { history.endChange() }
            }, onSelectControl: { selectedControl = $0 },
            onToggleTest: {
                history.endChange()
                testing.toggle()
            }, isTesting: testing,
            onUndo: { history.undo() }, canUndo: history.canUndo,
            onBack: {
                history.endChange()
                if history.hasChanges { showDiscard = true } else { dismiss() }
            }, saving: saving
        ) {
            LabeledContent("布局名称") {
                TextField("输入名称", text: $history.draft.name).multilineTextAlignment(.trailing)
                    .submitLabel(.done).accessibilityIdentifier("touch-template-name")
            }
            Text(instructions)
                .appFont(.caption).foregroundStyle(AppThemePalette.textSecondary)
            TouchAppearanceSlider(
                "透明度", value: $history.draft.appearance.opacity,
                range: TouchLayoutAppearance.opacityRange, identifier: "touch-opacity",
                onEditingChanged: recordChange)
            TouchAppearanceSlider(
                "大小", value: $history.draft.appearance.scale,
                range: TouchLayoutAppearance.scaleRange, identifier: "touch-size",
                onEditingChanged: recordChange)
            if let selectedControl {
                AppSettingsActionButton("恢复选中按键") {
                    history.resetControl(selectedControl, orientation: orientation)
                }
                .accessibilityIdentifier("touch-template-reset-control")
            }
            AppSettingsActionButton("恢复当前方向位置") {
                history.beginChange()
                history.draft.resetPositions(for: orientation)
                history.endChange()
            }.accessibilityIdentifier("touch-template-reset")
            AppSettingsActionButton("恢复默认外观") {
                history.beginChange()
                history.draft.appearance = .init()
                history.endChange()
            }.accessibilityIdentifier("touch-appearance-reset")
            if originalID != nil {
                AppSettingsActionButton("另存为新布局") { save(asNew: true) }
                    .accessibilityIdentifier("touch-template-save-new")
                AppSettingsActionButton("删除布局", role: .destructive) { showDelete = true }
                    .accessibilityIdentifier("touch-template-delete")
            }
            if let saveError { Text(verbatim: saveError).appFont(.caption) }
        }
        .interactiveDismissDisabled()
        .onChange(of: orientation) { _, _ in history.endChange() }
        .onDisappear { saveTask?.cancel() }
        .confirmationDialog("保存布局调整？", isPresented: $showDiscard, titleVisibility: .visible) {
            Button("保存并返回") { save() }
            Button("放弃调整", role: .destructive) { dismiss() }
            Button("继续调整", role: .cancel) {}
        }
        .confirmationDialog("删除此本地布局？", isPresented: $showDelete, titleVisibility: .visible) {
            Button("删除布局", role: .destructive) {
                if let originalID { settings.mobile.deleteTouchTemplate(originalID) }
                dismiss()
            }.accessibilityIdentifier("touch-template-confirm-delete")
        }
        .alert("本地模板已达上限", isPresented: $showLimit) {
            Button("完成", role: .cancel) {}
        } message: {
            Text("最多保存 20 个模板，可更新或删除已有模板。")
        }
    }
    private var instructions: LocalizedStringKey {
        if history.draft.base == .fusion {
            return testing ? "左侧移动 · 右侧滑动视角 · 17 键常驻"
                : "拖动按键或区域提示可调整位置。移动与视角的命中区固定在两侧。"
        }
        return testing ? "按住摇杆并同时点按按键，体验当前布局。"
            : "点按选择按键，拖动调整位置；横竖屏分别保存。"
    }

    private func recordChange(_ active: Bool) {
        if active { history.beginChange() } else { history.endChange() }
    }
    private func save(asNew: Bool = false) {
        guard !saving else { return }
        history.endChange()
        var preferences = settings.mobile
        guard preferences.saveTouchTemplate(history.draft, asNew: asNew) else {
            showLimit = true
            return
        }
        settings.mobile = preferences
        saving = true
        saveTask = Task { @MainActor in
            defer { saving = false }
            if let onApply, !(await onApply(preferences.touchLayoutID)) {
                saveError = "布局已保存，请重试应用到当前串流。"
                return
            }
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }
}

struct TouchAppearanceSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let identifier: String
    var onEditingChanged: (Bool) -> Void = { _ in }
    init(
        _ title: String, value: Binding<Double>, range: ClosedRange<Double>, identifier: String,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.title = title
        _value = value
        self.range = range
        self.identifier = identifier
        self.onEditingChanged = onEditingChanged
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent {
                Text("\(Int((value * 100).rounded()))%")
                    .accessibilityIdentifier("\(identifier)-value")
            } label: {
                Text(LocalizedStringKey(title))
            }
            Slider(value: $value, in: range, step: 0.01, onEditingChanged: onEditingChanged)
                .frame(minHeight: 44)
                .accessibilityLabel(Text(LocalizedStringKey(title)))
                .accessibilityValue(Text("\(Int((value * 100).rounded()))%"))
                .accessibilityIdentifier(identifier)
        }
    }
}

@MainActor
private func orientationPicker(selection: Binding<TouchLayoutOrientation>) -> some View {
    AppSegmentedFilter(
        selection: selection, values: TouchLayoutOrientation.allCases,
        title: { $0.title }, identifier: "touch-preview-orientation", label: "预览方向",
        fillsWidth: false
    )
}

/// 画布占满实际窗口，工具浮在上方；收起设置后直接体验串流中的按键尺寸。
struct TouchLayoutWorkspace<SettingsContent: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let saveIdentifier: String
    let onSave: () -> Void
    @Binding var orientation: TouchLayoutOrientation
    let appearance: TouchLayoutAppearance
    let configuration: TouchLayoutConfiguration
    var onMove: ((String, CGPoint, CGSize, TouchSurfaceInsets) -> Void)? = nil
    var onEditingChanged: ((Bool) -> Void)? = nil
    var onSelectControl: ((String) -> Void)? = nil
    var onToggleTest: (() -> Void)? = nil
    var isTesting = false
    var onUndo: (() -> Void)? = nil
    var canUndo = false
    var preparedLayout: PreparedTouchLayout? = nil
    var onBack: (() -> Void)? = nil
    var backIdentifier = "touch-workspace-back"
    var backLabel = "返回"
    var saving = false
    var saveDisabled = false
    var backDisabled = false
    @ViewBuilder let settingsContent: () -> SettingsContent
    @State private var showsSettings = false
    @State private var settingsHeight: CGFloat = 280
    @State private var toolsHeight: CGFloat = 100

    private var canSelectOrientation: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                TouchLayoutCanvas(
                    orientation: $orientation, appearance: appearance,
                    configuration: configuration, settingsPresented: showsSettings || saving,
                    onMove: onMove, onEditingChanged: onEditingChanged,
                    onSelectControl: onSelectControl, preparedLayout: preparedLayout
                )
                .ignoresSafeArea()
                .allowsHitTesting(!saving)
                VStack(spacing: 12) {
                    VStack(spacing: 12) {
                        workspaceTools
                        if !canSelectOrientation {
                            Text("旋转设备或调整窗口以切换方向")
                                .appFont(.caption).foregroundStyle(AppThemePalette.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityIdentifier("touch-workspace-orientation-guidance")
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        toolsHeight = $0
                    }
                    if showsSettings {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12, content: settingsContent)
                                .padding(16)
                                .onGeometryChange(for: CGFloat.self) {
                                    $0.size.height
                                } action: {
                                    settingsHeight = $0
                                }
                        }
                        .frame(
                            height: min(
                                settingsHeight, max(44, geometry.size.height - toolsHeight - 20))
                        )
                        .scrollBounceBehavior(.basedOnSize)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16)
                                .strokeBorder(AppThemePalette.border, lineWidth: 1)
                        }
                        .accessibilityIdentifier("touch-workspace-settings-panel")
                    }
                }
                .frame(maxWidth: 420)
                .padding(.horizontal, 16).padding(.top, 8)
                .frame(maxWidth: .infinity)
            }
        }
        .ignoresSafeArea(.keyboard, edges: showsSettings ? [] : .all)
        .toolbar(.hidden, for: .navigationBar)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .appResponsiveTypography()
        .appFont(.body).foregroundStyle(AppThemePalette.textPrimary)
        .tint(AppThemePalette.brandAccent)
    }

    @ViewBuilder
    private var workspaceTools: some View {
        // 大字号独立呈现标题与方向胶囊，保证窄窗仍有完整的阅读和操作空间。
        if dynamicTypeSize.isAccessibilitySize {
            workspaceTitle
            HStack(spacing: 12) {
                backButton
                Spacer(minLength: 0)
                settingsButton
                saveButton
            }
            HStack {
                orientationControl
                Spacer(minLength: 0)
                editingTools
            }
        } else {
            HStack(spacing: 8) {
                backButton
                workspaceTitle
                saveButton
            }
            HStack(spacing: 12) {
                orientationControl
                Spacer(minLength: 0)
                editingTools
                settingsButton
            }
        }
    }

    @ViewBuilder private var editingTools: some View {
        if let onUndo {
            Button(action: onUndo) {
                Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
            }.buttonStyle(.plain).disabled(!canUndo)
                .accessibilityLabel("撤销").accessibilityIdentifier("touch-template-undo")
        }
        if let onToggleTest {
            Button(isTesting ? "继续调整" : "试按", action: onToggleTest)
                .buttonStyle(AppContentCapsuleButtonStyle())
                .accessibilityValue(isTesting ? "试按中" : "调整中")
                .accessibilityIdentifier("touch-template-test-mode")
        }
    }

    private var workspaceTitle: some View {
        Text(LocalizedStringKey(title)).appFont(.title, weight: .semibold)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("current-page-title")
    }

    private var backButton: some View {
        Button {
            if let onBack { onBack() } else { dismiss() }
        } label: {
            AppIconView(.chevron, size: 18).rotationEffect(.degrees(180))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain).disabled(saving || backDisabled)
        .accessibilityLabel(Text(LocalizedStringKey(backLabel)))
        .accessibilityIdentifier(backIdentifier)
    }

    private var saveButton: some View {
        Button(action: onSave) {
            if saving { ProgressView() } else { Text("保存") }
        }
        .buttonStyle(AppContentCapsuleButtonStyle())
        .disabled(saving || saveDisabled)
        .accessibilityIdentifier(saveIdentifier)
    }

    private var orientationControl: some View {
        orientationPicker(
            selection: Binding(
                get: { orientation },
                set: {
                    AppOrientationCoordinator.shared.requestInterfaceOrientation(
                        $0 == .portrait ? .portrait : .landscape)
                })
        )
        .disabled(!canSelectOrientation)
    }

    private var settingsButton: some View {
        Button {
            showsSettings.toggle()
        } label: {
            AppIconView(.sliders, size: 20).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .appFilterTrackSurface()
        .accessibilityLabel(Text(LocalizedStringKey(showsSettings ? "收起设置" : "展开设置")))
        .accessibilityValue(Text(LocalizedStringKey(showsSettings ? "已展开" : "已收起")))
        .accessibilityIdentifier("touch-workspace-settings")
    }
}

/// 正式 Surface 直接消费真实窗口尺寸，竖屏视口沿串流合同保持在下半区。
private struct TouchLayoutCanvas: View {
    @Binding var orientation: TouchLayoutOrientation
    let appearance: TouchLayoutAppearance
    let configuration: TouchLayoutConfiguration
    let settingsPresented: Bool
    var onMove: ((String, CGPoint, CGSize, TouchSurfaceInsets) -> Void)? = nil
    var onEditingChanged: ((Bool) -> Void)? = nil
    var onSelectControl: ((String) -> Void)? = nil
    var preparedLayout: PreparedTouchLayout? = nil
    @State private var input = TouchInputAccumulator()
    @State private var loadError: String?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let actualOrientation = TouchLayoutOrientation(size: size)
            let frame = StreamingTouchViewportPolicy.frame(in: size)
            ZStack(alignment: .topLeading) {
                Color(white: 0.06)
                Text("游戏画面").font(.system(size: 18)).foregroundStyle(.white.opacity(0.25))
                    .position(
                        x: size.width / 2,
                        y: actualOrientation == .portrait ? size.height / 4 : size.height / 2)
                if actualOrientation == .portrait {
                    Rectangle().fill(.white.opacity(0.08)).frame(width: size.width, height: 1)
                        .position(x: size.width / 2, y: size.height / 2)
                }
                TouchLayoutSurface(
                    input: input, opacity: appearance.opacity,
                    assets: preparedLayout?.assets ?? .empty,
                    configuration: configuration, onMoveControl: onMove,
                    onEditingChanged: onEditingChanged, onSelectControl: onSelectControl
                )
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
                .accessibilityIdentifier(
                    preparedLayout == nil ? "touch-layout-preview" : "official-touch-full-preview"
                )
                .accessibilityValue(actualOrientation.rawValue)
                if let loadError { Text(verbatim: loadError).foregroundStyle(.white).padding() }
            }
        }
        .onGeometryChange(for: TouchLayoutOrientation.self) {
            TouchLayoutOrientation(size: $0.size)
        } action: {
            orientation = $0
        }
        .onAppear { loadLayout() }
        .onChange(of: configuration.base) { _, _ in loadLayout() }
        .onChange(of: orientation) { _, _ in input.cancelAll(reason: "previewOrientationChanged") }
        .onChange(of: settingsPresented) { _, _ in input.cancelAll(reason: "previewSettingsChanged")
        }
        .onDisappear { input.cancelAll(reason: "previewClosed") }
    }

    private func loadLayout() {
        do {
            input.load(try preparedLayout?.layout ?? TouchLayoutCatalog.preset(configuration.base))
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }
}
