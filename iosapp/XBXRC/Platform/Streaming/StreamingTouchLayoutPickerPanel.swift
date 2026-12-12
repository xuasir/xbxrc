import SwiftUI

struct StreamingTouchLayoutPickerPanel: View {
    @ObservedObject var controller: StreamingTouchLayoutController
    let onClose: () -> Void
    var onSelected: (() -> Void)? = nil
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var library: SavedTouchLayoutsStore
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var cloud: CloudLibraryStore
    @Environment(\.locale) private var locale
    @Environment(\.displayScale) private var displayScale
    @State private var search = ""
    @FocusState private var searching: Bool
    @State private var showsMoreSources = false
    private var localGameLayouts: [XboxSavedTouchLayout] {
        guard let game = controller.cloudGame else { return [] }
        return library.layouts.filter { $0.matches(game) }.sorted { a, b in
            let preferred = settings.mobile.gameTouchLayoutIDs[a.xboxTitleId]
            if (a.id == preferred) != (b.id == preferred) { return a.id == preferred }
            return a.lastUsedAtMs > b.lastUsedAtMs
        }
    }
    private var favoriteLayouts: [XboxSavedTouchLayout] {
        library.groups.compactMap {
            settings.mobile.favoriteTouchLayout(for: $0.id, in: $0.layouts)
        }
        .filter { favorite in !recentLayouts.contains(where: { $0.id == favorite.id }) }
    }
    private var currentName: String {
        controller.displayName(
            for: controller.effectiveSelection(preferences: settings.mobile),
            preferences: settings.mobile, library: library, locale: locale)
    }
    private var recentLayouts: [XboxSavedTouchLayout] {
        Array(
            library.layouts.filter { $0.lastUsedAtMs > 0 }.sorted {
                $0.lastUsedAtMs > $1.lastUsedAtMs
            }.prefix(3))
    }
    @State private var selectionTask: Task<Void, Never>?
    @State private var catalogTask: Task<Void, Never>?

    var body: some View {
        let matchingPresets = TouchLayoutBase.allCases.filter {
            matches(appLocalizedString($0.title, locale: locale))
        }
        StreamingOverlayPage(title: "触屏布局", identifier: "stream-touch-layout-panel",
                             closeIdentifier: "stream-touch-layout-close", onClose: close) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text("当前：\(currentName)").appFont(.caption)
                        .foregroundStyle(AppThemePalette.textSecondary)
                        .padding(.horizontal, AppLayoutPolicy.rowInset).padding(.vertical, 8)
                        .accessibilityIdentifier("stream-touch-current-layout")
                    HStack {
                        Image(systemName: "magnifyingglass").accessibilityHidden(true)
                            .foregroundStyle(AppThemePalette.textSecondary)
                        TextField("搜索游戏或布局", text: $search).submitLabel(.search)
                            .focused($searching).onSubmit { searching = false }
                            .accessibilityIdentifier("stream-touch-layout-search")
                        if !search.isEmpty {
                            Button {
                                search = ""
                                MobileInteractionFeedback.play(settings.mobile)
                            } label: {
                                Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                                    .foregroundStyle(AppThemePalette.textSecondary)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(StreamingOverlayPressButtonStyle())
                            .accessibilityLabel("清除搜索")
                            .accessibilityIdentifier("stream-touch-layout-clear-search")
                        }
                    }.frame(minHeight: 44)
                    .padding(.leading, AppLayoutPolicy.rowInset)
                    .padding(.trailing, search.isEmpty ? AppLayoutPolicy.rowInset : 0)
                    .background(AppThemePalette.filterTrack,
                                in: RoundedRectangle(cornerRadius: AppLayoutPolicy.rowRadius))
                    .padding(.horizontal, AppLayoutPolicy.rowInset).padding(.bottom, 8)
                    Divider()
                    ForEach(matchingPresets) { base in
                        row(
                            name: appLocalizedString(base.title, locale: locale),
                            selection: .preset(base), identifier: base.rawValue)
                    }
                    if controller.streamTarget == .cloud {
                        ForEach(localGameLayouts.filter { matches($0.layoutName) }) { item in
                            row(
                                name: item.layoutName,
                                detail: appLocalizedString(
                                    settings.mobile.gameTouchLayoutIDs[item.xboxTitleId] == item.id
                                        ? "此游戏常用" : "已保存到本机", locale: locale),
                                selection: .saved(item.id), identifier: item.id)
                        }
                        if !localGameLayouts.isEmpty {
                            Button(showsMoreSources ? "收起更多布局" : "查找更多布局") {
                                showsMoreSources.toggle()
                                if showsMoreSources { refreshCatalog() }
                            }.frame(minHeight: 44).accessibilityIdentifier(
                                "stream-touch-more-layouts")
                        }
                        if localGameLayouts.isEmpty || showsMoreSources { currentGameLayouts }
                    } else {
                        let matchingTemplates = settings.mobile.touchLayoutTemplates.filter {
                            matches($0.name)
                        }
                        let matchingRecent = recentLayouts.filter {
                            matches($0.layoutName) || matches($0.gameName)
                        }
                        let matchingFavorites = favoriteLayouts.filter {
                            matches($0.gameName) || matches($0.layoutName)
                        }
                        let matchingGroups: [(group: SavedTouchLayoutGroup, items: [XboxSavedTouchLayout])] =
                            library.groups.compactMap { group in
                                let items = group.layouts.filter { item in
                                    (matches(group.name) || matches(item.layoutName))
                                        && !recentLayouts.contains(where: { $0.id == item.id })
                                        && !favoriteLayouts.contains(where: { $0.id == item.id })
                                }
                                return items.isEmpty ? nil : (group, items)
                            }
                        ForEach(matchingTemplates) { template in
                            row(
                                name: template.name, selection: .template(template.id),
                                identifier: "template-\(template.id)")
                        }
                        if let error = library.errorMessage {
                            Text(verbatim: error).font(.caption).foregroundStyle(
                                AppThemePalette.textSecondary)
                            Button("重试") { Task { await library.reload() } }.frame(
                                minHeight: 44)
                        }
                        if library.isLoading && library.layouts.isEmpty {
                            ProgressView("正在读取已保存布局")
                        }
                        if !matchingRecent.isEmpty {
                            Text("最近使用").font(.subheadline.weight(.semibold))
                            ForEach(matchingRecent) { item in
                                row(
                                    name: item.layoutName, detail: item.gameName,
                                    selection: .saved(item.id), identifier: item.id)
                            }
                        }
                        if !matchingFavorites.isEmpty {
                            Text("此游戏常用").font(.subheadline.weight(.semibold))
                            ForEach(matchingFavorites) { item in
                                row(
                                    name: item.layoutName, detail: item.gameName,
                                    selection: .saved(item.id), identifier: item.id)
                            }
                        }
                        ForEach(matchingGroups, id: \.group.id) { entry in
                            Text(verbatim: entry.group.name).font(.subheadline.weight(.semibold))
                                .padding(.top, 12)
                            ForEach(entry.items) { item in
                                row(
                                    name: item.layoutName,
                                    detail: settings.mobile.gameTouchLayoutIDs[
                                        item.xboxTitleId] == item.id
                                        ? appLocalizedString("此游戏常用", locale: locale)
                                        : appLocalizedString("已保存到本机", locale: locale),
                                    selection: .saved(item.id), identifier: item.id
                                )
                                .disabled(library.deletingIDs.contains(item.id))
                            }
                        }
                        let hasQuery = !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        let hasAnyHomeMatch =
                            !matchingPresets.isEmpty || !matchingTemplates.isEmpty
                            || !matchingRecent.isEmpty || !matchingFavorites.isEmpty
                            || !matchingGroups.isEmpty
                        if hasQuery && !hasAnyHomeMatch {
                            VStack(spacing: 8) {
                                Text("没有匹配的触屏布局")
                                    .font(.subheadline)
                                    .foregroundStyle(AppThemePalette.textSecondary)
                                Button("清除搜索") { search = "" }
                                    .frame(minHeight: 44)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                        } else if library.layouts.isEmpty && !library.isLoading {
                            Text("在云游戏详情中保存官方或社区布局，随后可在 Home 串流中切换。")
                                .font(.caption).foregroundStyle(AppThemePalette.textSecondary).padding(
                                    .top, 12)
                        }
                    }
                    if let error = controller.loadError {
                        Text(verbatim: error).font(.caption).foregroundStyle(
                            AppThemePalette.textSecondary
                        )
                        .accessibilityIdentifier("stream-touch-layout-error")
                    }
                }
            }
            .appFont(.body)
            .streamingOverlaySurface()
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("stream-touch-layout-scroll")
        }
        .task(id: controller.cloudGame?.productID) {
            if controller.streamTarget == .cloud {
                await queryCloudCatalog(refresh: false)
            } else {
                await library.reload()
            }
        }
        .onDisappear {
            catalogTask?.cancel()
            selectionTask?.cancel()
            controller.cancelPendingSelection()
        }
    }

    @ViewBuilder
    private var currentGameLayouts: some View {
        if let game = controller.cloudGame {
            Text(verbatim: game.name).font(.subheadline.weight(.semibold)).padding(.top, 8)
                .accessibilityIdentifier("stream-touch-current-game")
        }
        if controller.cloudCatalogLoading {
            ProgressView("正在查询当前游戏布局")
                .accessibilityIdentifier("stream-touch-catalog-loading")
        }
        if let failure = controller.cloudCatalogFailure {
            GameTouchRequestFailure(
                error: failure, title: "当前游戏布局", identifier: "stream-touch-catalog"
            ) { refreshCatalog() }
        }
        if let catalog = controller.cloudCatalog {
            ForEach(catalog.sources.filter { $0.failure != nil }, id: \.source.rawValue) { result in
                if let failure = result.failure {
                    GameTouchRequestFailure(
                        error: failure, title: result.source.title,
                        identifier: "stream-touch-source-\(result.source.rawValue)"
                    ) { refreshCatalog() }
                }
            }
            ForEach(catalog.bundles) { descriptor in
                let choices = controller.cloudLayoutChoices.filter { $0.bundleID == descriptor.id }
                if let failure = controller.cloudDownloadFailures[descriptor.id] {
                    GameTouchRequestFailure(
                        error: failure, title: descriptor.source.title,
                        identifier: "stream-touch-download-\(descriptor.id)"
                    ) { choose(.gameBundle(descriptor.id)) }
                }
                if choices.isEmpty {
                    row(
                        name: appLocalizedString(descriptor.source.title, locale: locale),
                        detail: appLocalizedFormat("版本 %@", locale: locale, descriptor.tabVersion),
                        selection: .gameBundle(descriptor.id),
                        identifier: "cloud-bundle-\(descriptor.id)")
                } else {
                    ForEach(
                        choices.filter {
                            matches($0.choice.name) || matches(descriptor.source.title)
                        }
                    ) { choice in
                        row(
                            name: choice.choice.name,
                            detail: appLocalizedString(choice.source.shortTitle, locale: locale)
                                + " · "
                                + appLocalizedFormat("版本 %@", locale: locale, choice.version),
                            selection: choice.selection, identifier: "cloud-layout-\(choice.id)"
                        )
                        if !choice.choice.issues.isEmpty {
                            Text(verbatim: choice.choice.issues.joined(separator: "\n"))
                                .font(.caption).foregroundStyle(AppThemePalette.textSecondary)
                        }
                    }
                }
            }
            if catalog.bundles.isEmpty && catalog.sources.allSatisfy({ $0.failure == nil }) {
                Text("此游戏暂无可用的手柄布局")
                    .font(.caption).foregroundStyle(AppThemePalette.textSecondary)
            }
            Button("重新查询") { refreshCatalog() }.frame(minHeight: 44)
                .accessibilityIdentifier("stream-touch-catalog-refresh")
        }
    }

    private func queryCloudCatalog(refresh: Bool) async {
        guard localGameLayouts.isEmpty || showsMoreSources else { return }
        await controller.loadCloudCatalog(
            client: library.client, serverRegion: settings.mobile.cloudServerRegion,
            locale: locale.identifier.replacingOccurrences(of: "_", with: "-"),
            displayScale: Double(displayScale), refresh: refresh,
            prepareAccess: {
                try await cloud.withCloudAccess(
                    prepareAccess: { try await auth.prepareCloudAccess() }, operation: { $0 })
            })
    }

    private func refreshCatalog() {
        catalogTask?.cancel()
        catalogTask = Task { await queryCloudCatalog(refresh: true) }
    }

    private func choose(_ selection: TouchLayoutSelection) {
        selectionTask?.cancel()
        selectionTask = Task { @MainActor in
            if await controller.select(
                selection, library: library, preferences: settings.mobile), !Task.isCancelled
            {
                (onSelected ?? onClose)()
            }
        }
    }

    private func matches(_ text: String) -> Bool {
        search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || text.localizedCaseInsensitiveContains(
                search.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func row(
        name: String, detail: String? = nil, selection: TouchLayoutSelection, identifier: String
    ) -> some View {
        let selected = controller.effectiveSelection(preferences: settings.mobile) == selection
        return Button {
            MobileInteractionFeedback.play(settings.mobile)
            choose(selection)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: name).appFont(.body, weight: .medium)
                    if let detail {
                        Text(verbatim: detail).appFont(.caption).foregroundStyle(AppThemePalette.textSecondary)
                    }
                }
                Spacer(minLength: 8)
                if controller.pendingSelection == selection {
                    ProgressView()
                } else if selected {
                    Image(systemName: "checkmark").foregroundStyle(
                        AppThemePalette.brandAccent)
                }
            }
            .foregroundStyle(AppThemePalette.textPrimary)
            .padding(.horizontal, AppLayoutPolicy.rowInset)
            .padding(.vertical, 8).frame(minHeight: 48)
            .background {
                RoundedRectangle(cornerRadius: AppLayoutPolicy.rowRadius)
                    .fill(selected ? AppThemePalette.filterSelection : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(StreamingOverlayPressButtonStyle(scale: 0.98))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("stream-touch-layout-choice-\(identifier)")
    }

    private func close() {
        catalogTask?.cancel()
        selectionTask?.cancel()
        controller.cancelPendingSelection()
        onClose()
    }
}
