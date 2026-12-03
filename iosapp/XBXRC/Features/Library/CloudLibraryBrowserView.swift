import SwiftUI

enum CloudLibraryPage: String, AppSecondaryRoute, Sendable {
  case discover, recent, favorites, newGames, popular, leaving, all, search
  var title: String {
    switch self {
    case .discover: "发现"
    case .recent: "最近游玩"
    case .newGames: "新入库"
    case .popular: "热门游戏"
    case .leaving: "即将离库"
    case .all: "全部云游戏"
    case .favorites: "收藏"
    case .search: "搜索"
    }
  }
  var icon: AppIcon {
    switch self {
    case .discover, .all: .library
    case .recent: .chart
    case .newGames: .cloud
    case .popular: .trophy
    case .leaving: .info
    case .favorites: .star
    case .search: .search
    }
  }
  var subtitle: String {
    switch self {
    case .discover: "云目录栏目与最近游玩"
    case .recent: "继续最近使用的云游戏"
    case .newGames: "最近加入 Game Pass 的游戏"
    case .popular: "Game Pass 热门游戏"
    case .leaving: "即将离开 Game Pass 的游戏"
    case .all: "浏览、分类和控制方式筛选"
    case .favorites: "收藏、置顶与保存的游戏信息"
    case .search: "按游戏名称与发行商查询"
    }
  }
  var systemImage: String {
    switch self {
    case .discover: "sparkles"
    case .recent: "clock.arrow.circlepath"
    case .newGames: "plus.square"
    case .popular: "flame"
    case .leaving: "clock"
    case .all: "square.grid.2x2"
    case .favorites: "star"
    case .search: "magnifyingglass"
    }
  }
  var collection: LibraryCollectionKind? {
    switch self {
    case .recent: .recent
    case .newGames: .newlyAdded
    case .popular: .popular
    case .leaving: .leaving
    case .favorites: .favorites
    default: .all
    }
  }
  var source: String? {
    switch self {
    case .recent: "recent"
    case .newGames: "newest"
    case .popular: "popular"
    case .leaving: "leaving"
    default: nil
    }
  }
  init(collection: LibraryCollectionKind) {
    switch collection {
    case .recent: self = .recent
    case .newlyAdded: self = .newGames
    case .popular: self = .popular
    case .leaving: self = .leaving
    case .favorites: self = .favorites
    case .all: self = .all
    }
  }
}

struct CloudCatalogStatusView: View {
  @ObservedObject var cloud: CloudLibraryStore
  @EnvironmentObject private var auth: AuthStore
  var showsLoading = true
  var extraSource: (source: String, title: String)? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      AppAccountRequestNotice()
      AppGroupedRequestState(items: requestItems)
    }
  }

  private var requestItems: [AppRequestSourceItem] {
    var items: [AppRequestSourceItem] = []
    if showsLoading || cloud.catalogFailure != nil {
      items.append(
        AppRequestSourceItem(
          title: "云游戏目录",
          status: SectionRequestStatus(
            phase: cloud.phase, isBusy: cloud.isRefreshing,
            hasSnapshot: cloud.catalogUpdatedAt != nil,
            updatedAt: cloud.catalogUpdatedAt,
            attempt: cloud.catalogUpdatedAt == nil ? .initial : .refresh,
            failure: cloud.catalogFailure),
          identifier: "cloud-catalog",
          silentLoading: !showsLoading,
          action: {
            await cloud.refresh(reason: .manualRetry) { try await auth.prepareCloudAccess() }
          }
        )
      )
    }
    if showsLoading || cloud.metadataState.requestStatus.failure != nil {
      // 图片与商品资料补齐采用静默加载，仅在失败时暴露局部重试，避免双转圈。
      items.append(
        AppRequestSourceItem(
          title: "游戏图片与资料",
          status: cloud.metadataState.requestStatus,
          identifier: "cloud-metadata",
          silentLoading: true,
          action: {
            await cloud.retryMetadata { try await auth.prepareCloudAccess() }
          }
        )
      )
    }
    if let extraSource {
      items.append(
        AppRequestSourceItem(
          title: extraSource.title,
          status: (cloud.sourceStates[extraSource.source] ?? XboxSingleDataState()).requestStatus,
          identifier: "cloud-\(extraSource.source)",
          silentLoading: !showsLoading,
          action: {
            await cloud.retrySource(extraSource.source) { try await auth.prepareCloudAccess() }
          }
        )
      )
    }
    return items
  }
}

struct CloudSourceRequestStateView: View {
  let source: String
  let title: String
  var silentLoading = false
  @EnvironmentObject private var cloud: CloudLibraryStore
  @EnvironmentObject private var auth: AuthStore
  var body: some View {
    AppSectionRequestState(
      title: title,
      status: (cloud.sourceStates[source] ?? XboxSingleDataState()).requestStatus,
      identifier: "cloud-\(source)",
      silentLoading: silentLoading
    ) {
      await cloud.retrySource(source) { try await auth.prepareCloudAccess() }
    }
  }
}

enum CloudInputFilter: String, CaseIterable, Identifiable, Sendable {
  case all
  case touch
  case mouseKeyboard

  var id: Self { self }

  var title: String {
    switch self {
    case .all: "全部"
    case .touch: "官方触控"
    case .mouseKeyboard: "键鼠"
    }
  }

  func matches(_ game: CloudLibraryGame) -> Bool {
    switch self {
    case .all:
      return true
    case .touch:
      return game.supportedInputTypes.contains { $0.localizedCaseInsensitiveContains("touch") }
    case .mouseKeyboard:
      return game.supportedInputTypes.contains {
        let lowered = $0.lowercased()
        return lowered.contains("mouse") || lowered.contains("keyboard") || lowered.contains("mnk")
      }
    }
  }
}
struct CloudLibraryBrowserView: View {
  let page: CloudLibraryPage
  var usesSidebar = false
  @EnvironmentObject private var cloud: CloudLibraryStore
  @EnvironmentObject private var favorites: CloudFavoritesStore
  @EnvironmentObject private var auth: AuthStore
  @Environment(\.appPageIsActive) private var isActive
  @Environment(\.locale) private var locale
  @State private var search = ""
  @State private var category = "all"
  @State private var inputFilter: CloudInputFilter = .all
  @State private var sort: CloudLibrarySort = .source
  @State private var restoredIdentity: String?
  private var baseGames: [CloudLibraryGame] {
    if page == .favorites { return favorites.games(in: cloud.games) }
    return LibraryPresentation.collections(fromCloudGames: cloud.games)
      .first { $0.kind == page.collection }?.games ?? []
  }
  private var categories: [String] { Array(Set(baseGames.flatMap(\.categories))).sorted() }
  private var games: [CloudLibraryGame] {
    CloudCatalogFilterEngine.filterAndSort(
      baseGames,
      search: search,
      category: category,
      inputFilter: inputFilter,
      sort: sort,
      pinnedIDs: page == .favorites ? favorites.pinnedIDs : []
    )
  }

  private var showsGridSkeleton: Bool {
    page != .favorites && games.isEmpty && isLoadingActive
      && cloud.catalogFailure == nil
      && page.source.flatMap({ cloud.sourceStates[$0]?.failure }) == nil
  }

  var body: some View {
    AppPageScroll {
      VStack(alignment: .leading, spacing: 16) {
        AppContentSearch(text: $search, prompt: "搜索云游戏")
        filters
        Text(appLocalizedFormat("%lld 款游戏", locale: locale, Int64(games.count)))
          .appFont(.caption)
          .foregroundStyle(AppThemePalette.textSecondary)
        // 冷加载时由等几何网格骨架承接；失败时仍逐源露出可点按重试。
        CloudCatalogStatusView(
          cloud: cloud,
          showsLoading: !showsGridSkeleton,
          extraSource: page.source.map { ($0, page.title) }
        )
        if showsGridSkeleton {
          AppMediaGridSkeleton(
            minimumWidth: 148, rowSpacing: 16, count: 6,
            accessibilityLabel: appLocalizedString("正在载入云游戏", locale: locale))
        } else {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: 16)], spacing: 16) {
            ForEach(games) { game in
              NavigationLink {
                GameDetailView(game: game)
              } label: {
                gameCard(game)
              }
              .buttonStyle(.plain)
              .accessibilityIdentifier("cloud-game-\(game.productID)")
              .contextMenu {
                Button(
                  favorites.productIDs.contains(game.productID) ? "移除收藏" : "收藏",
                  systemImage: "star"
                ) { favorites.toggle(game) }
                Button(
                  favorites.pinnedIDs.contains(game.productID) ? "取消置顶" : "置顶收藏",
                  systemImage: "pin"
                ) { favorites.togglePin(game) }
                if page == .favorites {
                  Button("上移收藏", systemImage: "arrow.up") {
                    sort = .source
                    favorites.move(game.productID, by: -1)
                  }
                  Button("下移收藏", systemImage: "arrow.down") {
                    sort = .source
                    favorites.move(game.productID, by: 1)
                  }
                }
              }
            }
          }
        }
        if games.isEmpty,
          !isLoadingActive,
          cloud.catalogFailure == nil,
          page.source.flatMap({ cloud.sourceStates[$0]?.failure }) == nil
        {
          let hasFilters =
            !search.isEmpty || category != "all" || inputFilter != .all || sort != .source
          AppThemeEmptyState(
            title: emptyTitle, systemImage: page.systemImage,
            actionTitle: hasFilters ? "重置筛选" : nil
          ) {
            search = ""
            category = "all"
            inputFilter = .all
            sort = .source
          }
          .frame(maxWidth: .infinity)
        }
      }
      .padding(AppLayoutPolicy.pageInset).padding(.bottom, AppLayoutPolicy.pageInset)
      .frame(maxWidth: AppLayoutPolicy.contentMaximumWidth).frame(maxWidth: .infinity)
    }
    .scrollDismissesKeyboard(.interactively)
    .accessibilityIdentifier("cloud-browser-scroll")
    .appThemeCanvas().appPageToolbar(page.title, showsBrand: usesSidebar)
    .toolbar {
      if page != .favorites {
        ToolbarItem(placement: .topBarTrailing) {
          AppRefreshButton("刷新云游戏", isRefreshing: isLoadingActive) {
            await refresh()
          }
        }
        .sharedBackgroundVisibility(.hidden)
      }
    }
    .task(id: "\(auth.ownerGeneration):\(page.rawValue):\(isActive)") {
      guard isActive else { return }
      let identity = "\(auth.ownerGeneration):\(page.rawValue)"
      guard restoredIdentity != identity else { return }
      restoredIdentity = identity
      if page == .all || page == .search {
        category = favorites.category
        sort = favorites.sort
      }
    }
    .onChange(of: category) { _, _ in persistFilters() }
    .onChange(of: sort) { _, _ in persistFilters() }
    .appRefreshable { await refresh() }
  }

  private var filters: some View {
    AppContentToolbar {
      AppSegmentedFilter(
        selection: $inputFilter, values: CloudInputFilter.allCases,
        title: { $0.title },
        identifier: "cloud-input-filter", label: "控制方式", fillsWidth: false)
      AppInformationPicker("排序", selection: $sort, selectedTitle: sort.title) {
        ForEach(CloudLibrarySort.allCases) { Text(LocalizedStringKey($0.title)).tag($0) }
      }
      AppInformationPicker(
        "游戏分类", selection: $category, selectedTitle: category == "all" ? "全部分类" : category
      ) {
        Text("全部分类").tag("all")
        ForEach(categories, id: \.self) { Text($0).tag($0) }
      }
      if category != "all" || sort != .source || inputFilter != .all || !search.isEmpty {
        Button("重置筛选") {
          search = ""
          category = "all"
          inputFilter = .all
          sort = .source
        }
        .buttonStyle(AppContentCapsuleButtonStyle())
        .accessibilityIdentifier("cloud-reset-filters")
      }
    }
    .accessibilityIdentifier("cloud-browser-tools")
  }
  private func gameCard(_ game: CloudLibraryGame) -> some View {
    let badge: String? =
      favorites.pinnedIDs.contains(game.productID)
      ? "已置顶"
      : (page == .favorites && !cloud.games.contains(where: { $0.productID == game.productID }))
        ? "已保存"
        : nil
    return AppBrandGameCard(
      title: game.name,
      meta: game.categories.first ?? game.publisherName,
      badge: badge,
      isFavorited: favorites.productIDs.contains(game.productID)
    ) {
      CloudGameRemoteImage(
        candidates: [game.tileURL, game.artworkURL, game.posterURL, game.heroURL].compactMap { $0 },
        contentMode: .fill,
        onSuccess: { cloud.recordSuccessfulImage(productID: game.productID, url: $0) }
      )
    }
  }
  private var isLoadingActive: Bool {
    if page == .favorites { return false }
    if cloud.phase == .loading || cloud.isRefreshing { return true }
    if let source = page.source, cloud.sourceStates[source]?.isRefreshing == true { return true }
    return false
  }
  private var emptyTitle: String {
    if let source = page.source, cloud.unavailableSources.contains(source) {
      return "此栏目暂时无法载入"
    }
    if page == .favorites, search.isEmpty, category == "all", inputFilter == .all { return "暂无收藏" }
    return "当前筛选结果为空"
  }
  private func persistFilters() {
    if page == .all || page == .search {
      favorites.setBrowserPreferences(category: category, sort: sort)
    }
  }
  private func refresh() async {
    if let source = page.source {
      await cloud.retrySource(source) { try await auth.prepareCloudAccess() }
    } else {
      await cloud.refresh(reason: .pullToRefresh) { try await auth.prepareCloudAccess() }
    }
    favorites.updateSnapshots(from: cloud.games)
  }
}

/// 独立可测的云目录过滤与排序引擎（对齐 PC 热门/即将离库排序及触控/键鼠筛选）。
enum CloudCatalogFilterEngine {
  static func filterAndSort(
    _ games: [CloudLibraryGame],
    search: String,
    category: String,
    inputFilter: CloudInputFilter,
    sort: CloudLibrarySort,
    pinnedIDs: Set<String> = []
  ) -> [CloudLibraryGame] {
    let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
    let indexed = Array(games.enumerated()).filter { entry in
      let game = entry.element
      let matchesSearch =
        trimmed.isEmpty
        || game.name.localizedCaseInsensitiveContains(trimmed)
        || game.publisherName.localizedCaseInsensitiveContains(trimmed)
      let matchesCategory = category == "all" || game.categories.contains(category)
      return matchesSearch && matchesCategory && inputFilter.matches(game)
    }
    return indexed.sorted { lhs, rhs in
      if !pinnedIDs.isEmpty {
        let leftPinned = pinnedIDs.contains(lhs.element.productID)
        let rightPinned = pinnedIDs.contains(rhs.element.productID)
        if leftPinned != rightPinned { return leftPinned }
      }
      switch sort {
      case .source:
        return lhs.offset < rhs.offset
      case .popular:
        if lhs.element.popularRank != rhs.element.popularRank {
          return (lhs.element.popularRank ?? .max) < (rhs.element.popularRank ?? .max)
        }
      case .leaving:
        if lhs.element.leavingRank != rhs.element.leavingRank {
          return (lhs.element.leavingRank ?? .max) < (rhs.element.leavingRank ?? .max)
        }
      case .recent:
        if lhs.element.recentRank != rhs.element.recentRank {
          return (lhs.element.recentRank ?? .max) < (rhs.element.recentRank ?? .max)
        }
      case .newest:
        if lhs.element.newRank != rhs.element.newRank {
          return (lhs.element.newRank ?? .max) < (rhs.element.newRank ?? .max)
        }
      case .name:
        break
      }
      let order = lhs.element.name.localizedStandardCompare(rhs.element.name)
      return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
    }.map(\.element)
  }
}
