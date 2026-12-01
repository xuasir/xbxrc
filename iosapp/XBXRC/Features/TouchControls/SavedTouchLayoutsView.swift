import SwiftUI

struct SavedTouchLayoutsView: View {
    @EnvironmentObject private var library: SavedTouchLayoutsStore
    @EnvironmentObject private var streaming: StreamingFeatureStore
    @State private var pendingDelete: XboxSavedTouchLayout?
    @State private var preview: XboxSavedTouchLayout?
    @State private var errorMessage: String?

    var body: some View {
        AppSettingsForm {
            if let error = errorMessage ?? library.errorMessage {
                Section {
                    Text(verbatim: error).foregroundStyle(AppThemePalette.textSecondary)
                    AppSettingsActionButton("重试") { Task { await library.reload() } }
                }
            }
            if library.isLoading && library.layouts.isEmpty {
                Section { ProgressView("正在读取已保存布局") }
            } else if library.layouts.isEmpty {
                Section {
                    Text("在游戏详情中保存布局，再从串流菜单选择使用。")
                        .foregroundStyle(AppThemePalette.textSecondary)
                        .accessibilityIdentifier("saved-touch-layouts-empty")
                }
            } else {
                ForEach(library.groups) { group in
                    Section {
                        ForEach(group.layouts) { item in
                            SavedTouchLayoutRow(
                                item: item, onPreview: { preview = item },
                                onDelete: { pendingDelete = item })
                        }
                    } header: {
                        Text(verbatim: group.name)
                    }
                }
            }
        }
        .appThemeCanvas().appPageToolbar("已保存的游戏布局")
        .task { await library.reload() }
        .fullScreenCover(item: $preview, onDismiss: { AppOrientationCoordinator.shared.refresh() })
        {
            SavedTouchLayoutPreviewView(item: $0)
        }
        .confirmationDialog(
            "删除此游戏布局？",
            isPresented: Binding(
                get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            if let item = pendingDelete {
                Button("删除布局", role: .destructive) {
                    pendingDelete = nil
                    Task {
                        do {
                            try await library.delete(item, controller: streaming.touchLayout)
                        } catch { errorMessage = CloudLibraryDiagnostics.safeError(error) }
                    }
                }.accessibilityIdentifier("saved-touch-confirm-delete")
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("正在使用的布局会切换为通用 Xbox。")
        }
    }
}

struct SavedTouchLayoutRow: View {
    let item: XboxSavedTouchLayout
    let onPreview: () -> Void
    var onDelete: (() -> Void)? = nil
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var library: SavedTouchLayoutsStore

    private var favorite: Bool { settings.mobile.gameTouchLayoutIDs[item.xboxTitleId] == item.id }
    var body: some View {
        HStack(spacing: 12) {
            Button(action: onPreview) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: item.layoutName).appFont(.body, weight: .semibold)
                        .accessibilityIdentifier("saved-touch-name-\(item.id)")
                    Text(favorite ? "此游戏常用" : "已保存到本机 · 点按试用")
                        .appFont(.caption)
                        .foregroundStyle(
                            favorite ? AppThemePalette.brand : AppThemePalette.textSecondary
                        )
                        .accessibilityIdentifier("saved-touch-status-\(item.id)")
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("saved-touch-preview-\(item.id)")
            Menu {
                Button("试按布局", action: onPreview)
                Button(favorite ? "取消此游戏常用" : "设为此游戏常用") {
                    if favorite {
                        settings.mobile.gameTouchLayoutIDs.removeValue(forKey: item.xboxTitleId)
                    } else {
                        settings.mobile.setFavoriteTouchLayout(item)
                    }
                }
                Text(LocalizedStringKey(item.source.title))
                Text(verbatim: item.bundleVersion)
                Text(
                    ByteCountFormatter.string(
                        fromByteCount: Int64(clamping: item.byteCount), countStyle: .file))
                if item.isDefault { Text("包内默认") }
                if let onDelete { Button("删除布局", role: .destructive, action: onDelete) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("布局操作")
            .accessibilityIdentifier("saved-touch-actions-\(item.id)")
        }
        .disabled(library.deletingIDs.contains(item.id))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("saved-touch-layout-\(item.id)")
    }
}

struct SavedTouchLayoutPreviewView: View {
    let item: XboxSavedTouchLayout
    var onApplied: (() -> Void)? = nil
    @EnvironmentObject private var library: SavedTouchLayoutsStore
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var streaming: StreamingFeatureStore
    @Environment(\.dismiss) private var dismiss
    @State private var prepared: PreparedTouchLayout?
    @State private var appearance = TouchLayoutAppearance()
    @State private var orientation: TouchLayoutOrientation = .portrait
    @State private var error: String?
    @State private var revision = 0
    @State private var applying = false
    @State private var applyTask: Task<Void, Never>?
    private var favorite: Bool { settings.mobile.gameTouchLayoutIDs[item.xboxTitleId] == item.id }
    private var canApply: Bool {
        streaming.isPresentingPlayer
            && (streaming.touchLayout.streamTarget == .home
                || streaming.touchLayout.cloudGame.map { item.matches($0) } == true)
    }
    var body: some View {
        Group {
            if let prepared {
                TouchLayoutWorkspace(
                    title: "试按布局", saveIdentifier: "saved-touch-preview-save",
                    onSave: saveAndClose, orientation: $orientation, appearance: appearance,
                    configuration: .init(identity: item.id, scale: appearance.scale),
                    preparedLayout: prepared, onBack: saveAndClose, backLabel: "保存并返回",
                    saving: applying
                ) {
                    LabeledContent("游戏") { Text(verbatim: item.gameName) }
                    LabeledContent("布局") { Text(verbatim: item.layoutName) }
                    Text("触摸按键体验布局").appFont(.caption)
                    TouchAppearanceSlider(
                        "透明度", value: $appearance.opacity,
                        range: TouchLayoutAppearance.opacityRange, identifier: "touch-opacity")
                    TouchAppearanceSlider(
                        "大小", value: $appearance.scale,
                        range: TouchLayoutAppearance.scaleRange, identifier: "touch-size")
                    AppSettingsActionButton(favorite ? "此游戏常用" : "设为此游戏常用") {
                        settings.mobile.setFavoriteTouchLayout(item)
                    }.accessibilityIdentifier("saved-touch-set-favorite").disabled(favorite)
                    if canApply {
                        AppSettingsActionButton("保存并使用") { apply() }
                            .accessibilityIdentifier("saved-touch-use")
                    }
                    DisclosureGroup("来源与版本") {
                        Text(LocalizedStringKey(item.source.title))
                        Text(verbatim: item.bundleVersion)
                        if item.isDefault { Text("包内默认") }
                        ForEach(prepared.layout.report.diagnosticMessages, id: \.self) {
                            Text(verbatim: $0).appFont(.caption)
                        }
                    }
                    if let error {
                        Text(verbatim: error).foregroundStyle(AppThemePalette.textSecondary)
                    }
                }
            } else {
                VStack(spacing: 16) {
                    if let error {
                        Text(verbatim: error)
                        Button("重试") { revision += 1 }
                    } else {
                        ProgressView("正在准备布局预览")
                    }
                    Button("返回") { dismiss() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).appThemeCanvas()
            }
        }
        .environment(\.appFloatingNavigationInset, 0).environment(\.appCanvasBounds, nil)
        .preferredColorScheme(.dark).interactiveDismissDisabled()
        .onDisappear { applyTask?.cancel() }
        .task(id: revision) {
            appearance = settings.mobile.savedTouchAppearance(for: item.id)
            error = nil
            do { prepared = try await library.load(item) } catch {
                if !Task.isCancelled { self.error = CloudLibraryDiagnostics.safeError(error) }
            }
        }
    }
    private func saveAndClose() {
        settings.mobile.savedTouchAppearances[item.id] = appearance.normalized()
        onApplied?()
        dismiss()
    }
    private func apply() {
        guard !applying else { return }
        applying = true
        settings.mobile.savedTouchAppearances[item.id] = appearance.normalized()
        applyTask = Task { @MainActor in
            defer { applying = false }
            if await streaming.touchLayout.select(
                .saved(item.id), library: library, preferences: settings.mobile)
            {
                guard !Task.isCancelled else { return }
                onApplied?()
                dismiss()
            } else {
                error = streaming.touchLayout.loadError
            }
        }
    }
}
