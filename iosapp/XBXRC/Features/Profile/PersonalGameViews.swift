import SwiftUI

enum PersonalGameSection: String, CaseIterable, Identifiable {
  case overview, achievements, album, statistics
  var id: Self { self }
  var title: String {
    switch self {
    case .overview: "概览"
    case .achievements: "成就"
    case .album: "相册"
    case .statistics: "统计"
    }
  }
}

struct GameHistoryView: View {
  let targetID: String?
  let statistics: Bool
  @EnvironmentObject private var auth: AuthStore
  @EnvironmentObject private var data: XboxDataStore
  @Environment(\.appPageIsActive) private var isActive
  @Environment(\.locale) private var locale
  @State private var search = ""
  @State private var filter: PersonalProgressFilter = .all
  @State private var sort: PersonalHistorySort
  init(targetID: String? = nil, statistics: Bool = false) {
    self.targetID = targetID
    self.statistics = statistics
    _sort = State(initialValue: statistics ? .playtime : .recent)
  }
  private var state: XboxNativeDataState<GameSummary> { data.historyState(targetID: targetID) }
  private var games: [GameSummary] {
    PersonalLibraryPresentation.history(state.items, search: search, filter: filter, sort: sort)
  }

  private var showsHistorySkeleton: Bool {
    !state.hasSnapshot && state.failure == nil
      && (state.phase == .idle || state.phase == .loading)
  }

  var body: some View {
    AppInformationPage {
      Section {
        if state.hasSnapshot {
          PersonalProgressSummary(games: state.items, statistics: statistics)
        } else if showsHistorySkeleton {
          // 指标卡槽位在冷加载时提前用同几何骨架占位，避免加载完成后将下方网格向下顶开。
          AppMetricGridSkeleton(
            count: statistics ? 3 : 2, accessibilityLabel: "正在载入游玩记录")
        }
      }
      Section {
        AppContentSearch(text: $search, prompt: "搜索游玩记录")
        AppContentToolbar {
          AppSegmentedFilter(
            selection: $filter, values: PersonalProgressFilter.allCases,
            title: { $0.title }, identifier: "history-progress-filter",
            label: "成就进度", fillsWidth: false)
          AppInformationPicker("排序", selection: $sort, selectedTitle: sort.title) {
            ForEach(PersonalHistorySort.allCases) {
              Text(LocalizedStringKey($0.title)).tag($0)
            }
          }
          if filter != .all || sort != defaultSort {
            Button("重置筛选") { resetFilters() }
              .buttonStyle(AppContentCapsuleButtonStyle())
          }
        }
      }
      AppGroupedRequestState(items: historyRequestItems(silentLoading: showsHistorySkeleton))
      Section {
        if showsHistorySkeleton {
          if statistics {
            AppListRowsSkeleton(
              count: 6, showsAvatar: true, avatarSize: 44, avatarRounded: false,
              accessibilityLabel: appLocalizedString("正在载入游玩记录", locale: locale))
          } else {
            AppMediaGridSkeleton(
              minimumWidth: 132, count: 6,
              accessibilityLabel: appLocalizedString("正在载入游玩记录", locale: locale))
          }
        } else if statistics {
          VStack(spacing: 10) {
            ForEach(Array(games.enumerated()), id: \.element.id) { index, game in
              NavigationLink {
                PersonalGameDetailView(
                  game: game, targetID: targetID, section: .statistics)
              } label: {
                PersonalPlaytimeRankRow(rank: index + 1, game: game)
              }
              .buttonStyle(.plain)
              .accessibilityIdentifier("statistics-game-\(game.titleID)")
            }
          }
        } else {
          AppMediaGrid {
            ForEach(games) { game in
              NavigationLink {
                PersonalGameDetailView(
                  game: game, targetID: targetID, section: .achievements)
              } label: {
                PersonalGameCard(game: game, showsPlaytime: false)
              }.buttonStyle(.plain)
            }
          }
        }
        if games.isEmpty, state.phase == .loaded {
          let hasFilters = !search.isEmpty || filter != .all || sort != defaultSort
          AppThemeEmptyState(
            title: search.isEmpty && filter == .all ? "暂无游玩记录" : "当前筛选结果为空",
            systemImage: "gamecontroller",
            actionTitle: hasFilters ? "重置筛选" : nil
          ) {
            resetFilters()
          }
          .frame(maxWidth: .infinity)
        }
      } header: {
        HStack {
          Text(statistics ? "游玩排行" : "游戏")
          Spacer()
          if !statistics, targetID == nil, let score = auth.profile?.gamerScore {
            Text("\(score) G")
              .appFont(.caption, weight: .semibold)
              .monospacedDigit()
              .foregroundStyle(AppThemePalette.brandAccent)
          }
          Text("\(games.count)").appFont(.caption).monospacedDigit().foregroundStyle(
            AppThemePalette.textSecondary)
        }
      }
      if statistics {
        let completedGames = state.items.filter {
          PersonalLibraryPresentation.isCompleted($0.achievementProgress)
        }
        if !completedGames.isEmpty {
          Section {
            VStack(spacing: 10) {
              ForEach(completedGames) { game in
                NavigationLink {
                  PersonalGameDetailView(
                    game: game, targetID: targetID, section: .achievements)
                } label: {
                  HStack(spacing: 12) {
                    PersonalArtwork(url: game.artworkURL, size: 42)
                    VStack(alignment: .leading, spacing: 3) {
                      Text(game.name)
                        .appFont(.bodySmall, weight: .semibold)
                        .foregroundStyle(AppThemePalette.textPrimary)
                        .lineLimit(1)
                      if let progress = game.achievementProgress {
                        Text(
                          "\(progress.unlockedCount) / \(progress.totalCount) · \(progress.earnedGamerscore) G"
                        )
                        .appFont(.caption)
                        .monospacedDigit()
                        .foregroundStyle(AppThemePalette.brandAccent)
                      }
                    }
                    Spacer(minLength: 8)
                    AppIconView(.chevron, size: 14).foregroundStyle(AppThemePalette.textSecondary)
                  }
                  .padding(12)
                  .appSurface(radius: AppLayoutPolicy.cardRadius)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("statistics-completed-\(game.titleID)")
              }
            }
          } header: {
            HStack {
              Text("全成就游戏")
              Spacer()
              Text("\(completedGames.count)").appFont(.caption).monospacedDigit()
                .foregroundStyle(AppThemePalette.textSecondary)
            }
          }
        }
      }
      if state.requestAttempt == .nextPage, state.failure != nil {
        AppSectionRequestState(
          title: "更多游玩记录", status: state.requestStatus, identifier: "history-page"
        ) {
          await data.loadHistory(
            targetID: targetID, refresh: state.failure?.kind == .repeatedContinuation,
            nextPage: state.failure?.kind != .repeatedContinuation)
        }
      } else if state.continuation != nil {
        AppLoadMoreButton(isLoading: state.isRefreshing) {
          await data.loadHistory(targetID: targetID, nextPage: true)
          if statistics {
            await data.loadHistoryPlaytimes(targetID: targetID)
          }
        }
      }
    }
    .scrollDismissesKeyboard(.interactively)
    .appThemeCanvas()
    .task(id: "\(auth.ownerGeneration):\(targetID ?? "self"):\(isActive)") {
      guard isActive else { return }
      await load(refresh: false)
    }
    .appRefreshable { await load(refresh: true) }
  }

  private func historyRequestItems(silentLoading: Bool) -> [AppRequestSourceItem] {
    var items: [AppRequestSourceItem] = []
    if state.requestAttempt != .nextPage {
      items.append(
        AppRequestSourceItem(
          title: "游玩记录", status: state.requestStatus, identifier: "history",
          silentLoading: silentLoading,
          action: { await data.loadHistory(targetID: targetID, refresh: true) }))
    }
    if statistics {
      items.append(
        AppRequestSourceItem(
          title: "游玩时长",
          status: (data.historyPlaytimeStates[targetID ?? "self"] ?? XboxSingleDataState())
            .requestStatus,
          identifier: "history-times",
          silentLoading: true,
          action: { await data.loadHistoryPlaytimes(targetID: targetID) }))
    }
    return items
  }

  private var defaultSort: PersonalHistorySort { statistics ? .playtime : .recent }

  private func resetFilters() {
    search = ""
    filter = .all
    sort = defaultSort
  }

  private func load(refresh: Bool) async {
    await data.loadHistory(targetID: targetID, refresh: refresh)
    if statistics {
      await data.loadHistoryPlaytimes(targetID: targetID, refresh: refresh)
    }
  }
}


struct PersonalArtwork: View {
  let url: URL?
  var size: CGFloat = 64
  var body: some View {
    SharedRemoteImage(url: url) { image in
      image.resizable().scaledToFill()
    } placeholder: { _ in
      Rectangle().fill(AppThemePalette.panel.opacity(0.45)).overlay {
        Image(systemName: "gamecontroller").foregroundStyle(
          AppThemePalette.textSecondary)
      }
    }
    .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: 8))
    .accessibilityHidden(true)
  }
}

/// 根页保留最常用的概况，完整口径和时长明细由统计子页承载。
struct PersonalLibraryOverview: View {
  let games: [GameSummary]
  var body: some View {
    AppMetricGrid {
      AppMetric(title: "游玩过的游戏", value: "\(games.count)")
      AppMetric(
        title: "已解锁成就",
        value:
          games.isEmpty || games.contains(where: { $0.achievementProgress != nil })
          ? "\(games.compactMap(\.achievementProgress).reduce(0) { $0 + $1.unlockedCount })" : "—"
      )
    }
  }
}

struct PersonalProgressSummary: View {
  @Environment(\.locale) private var locale
  let games: [GameSummary]
  var statistics = false
  private var progress: [AchievementProgress] { games.compactMap(\.achievementProgress) }
  private var knownTimeCount: Int { games.filter { $0.playtimeMinutes != nil }.count }
  var body: some View {
    AppMetricGrid {
      if statistics {
        AppMetric(
          title: "已记录时长",
          value: XboxPresentation.playtime(
            games.isEmpty || knownTimeCount > 0
              ? games.compactMap(\.playtimeMinutes).reduce(0, +) : nil, locale: locale),
          identifier: "personal-playtime-summary",
          context: games.isEmpty
            ? nil
            : String(
              format: appLocalizedString("已记录 %lld / %lld 款", locale: locale),
              Int64(knownTimeCount), Int64(games.count)))
        AppMetric(
          title: "已载入游戏",
          value: "\(games.count)")
      }
      AppMetric(
        title: "全成就游戏",
        value:
          "\(games.filter { PersonalLibraryPresentation.isCompleted($0.achievementProgress) }.count)",
        hint: "当前游戏列表")
      if !statistics {
        AppMetric(
          title: "成就点数",
          value:
            games.isEmpty || !progress.isEmpty
            ? "\(progress.reduce(0) { $0 + $1.earnedGamerscore }) G" : "—",
          hint: "当前游戏列表")
      }
    }
  }
}

struct PersonalPlaytimeRankRow: View {
  @Environment(\.locale) private var locale
  let rank: Int
  let game: GameSummary

  var body: some View {
    HStack(spacing: 12) {
      Text("\(rank)")
        .appFont(.bodySmall, weight: .bold)
        .monospacedDigit()
        .foregroundStyle(rank <= 3 ? AppThemePalette.brandAccent : AppThemePalette.textSecondary)
        .frame(width: 24, alignment: .center)
      PersonalArtwork(url: game.artworkURL, size: 44)
      VStack(alignment: .leading, spacing: 3) {
        Text(game.name)
          .appFont(.bodySmall, weight: .semibold)
          .foregroundStyle(AppThemePalette.textPrimary)
          .lineLimit(1)
        HStack(spacing: 6) {
          if let lastPlayed = game.lastPlayedAt {
            Text(
              lastPlayed.formatted(
                Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale))
            )
          }
          if PersonalLibraryPresentation.isCompleted(game.achievementProgress) {
            Text("· 全成就")
              .foregroundStyle(AppThemePalette.brandAccent)
          }
        }
        .appFont(.caption)
        .foregroundStyle(AppThemePalette.textSecondary)
        .lineLimit(1)
      }
      Spacer(minLength: 8)
      Text(XboxPresentation.playtime(game.playtimeMinutes, locale: locale))
        .appFont(.caption, weight: .semibold)
        .monospacedDigit()
        .foregroundStyle(AppThemePalette.textPrimary)
        .fixedSize(horizontal: true, vertical: false)
      AppIconView(.chevron, size: 14)
        .foregroundStyle(AppThemePalette.textSecondary)
    }
    .padding(12)
    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
    .appSurface(radius: AppLayoutPolicy.cardRadius)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}

struct PersonalGameCard: View {
  @Environment(\.locale) private var locale
  let game: GameSummary
  var showsPlaytime = false

  private var metaText: String? {
    if showsPlaytime {
      return XboxPresentation.playtime(game.playtimeMinutes, locale: locale)
    }
    if let progress = game.achievementProgress {
      return appLocalizedFormat("%lld%% 成就进度", locale: locale, progress.percentage)
    }
    return nil
  }

  private var progressFraction: Double? {
    guard !showsPlaytime, let progress = game.achievementProgress, progress.totalCount > 0 else {
      return nil
    }
    return Double(progress.unlockedCount) / Double(progress.totalCount)
  }

  var body: some View {
    AppBrandGameCard(
      title: game.name,
      meta: metaText,
      badge: PersonalLibraryPresentation.isCompleted(game.achievementProgress) ? "全成就" : nil,
      progressFraction: progressFraction
    ) {
      SharedRemoteImage(url: game.artworkURL) { image in
        image.resizable().scaledToFill()
      } placeholder: { _ in
        Rectangle().fill(AppThemePalette.panel).overlay {
          AppIconView(.controller, size: 34)
            .foregroundStyle(AppThemePalette.icon.opacity(0.45))
        }
      }
    }
    .accessibilityElement(children: .combine)
  }
}

struct PersonalGameDetailView: View {
  @Environment(\.locale) private var locale
  let initialGame: GameSummary
  let targetID: String?
  let installedGame: XboxInstalledGameSummary?
  let host: XboxHostSummary?
  @EnvironmentObject private var auth: AuthStore
  @EnvironmentObject private var data: XboxDataStore
  @EnvironmentObject private var streaming: StreamingFeatureStore
  @EnvironmentObject private var cloud: CloudLibraryStore
  @EnvironmentObject private var settings: AppSettingsStore
  @Environment(\.appPageIsActive) private var isActive
  @Environment(\.dynamicTypeSize) private var textSize
  @State private var section: PersonalGameSection
  @State private var descriptionExpanded = false

  init(
    game: GameSummary, targetID: String? = nil, section: PersonalGameSection = .overview,
    installedGame: XboxInstalledGameSummary? = nil, host: XboxHostSummary? = nil
  ) {
    initialGame = game
    self.targetID = targetID
    self.installedGame = installedGame
    self.host = host
    let resolvedSection = (targetID != nil && section == .album) ? .overview : section
    _section = State(initialValue: resolvedSection)
  }

  private var visibleSections: [PersonalGameSection] {
    targetID == nil ? PersonalGameSection.allCases : [.overview, .achievements, .statistics]
  }

  private var key: String { XboxPersonalQueryKey.game(initialGame.titleID, targetID: targetID) }
  private var detailState: XboxSingleDataState<GameSummary> {
    data.libraryGameStates[key] ?? XboxSingleDataState()
  }
  private var timeState: XboxSingleDataState<Int> {
    data.playerPlaytimeStates[key] ?? XboxSingleDataState()
  }
  private var record: GameSummary {
    detailState.value ?? data.historyState(targetID: targetID).items.first {
      $0.titleID == initialGame.titleID
    } ?? initialGame
  }
  private var productID: String? {
    installedGame?.productID ?? initialGame.productID ?? record.productID
  }
  private var productState: XboxSingleDataState<CloudProductDetails> {
    productID.map { cloud.productDetailState($0) } ?? XboxSingleDataState()
  }
  private var game: GameSummary {
    guard let detail = productState.value else { return record }
    // 商品文案与图片按目录配置取值，个人记录继续提供成就和游玩事实。
    return GameSummary(
      id: record.id, titleID: record.titleID,
      name: detail.name.isEmpty ? record.name : detail.name,
      artworkURL: detail.tileURL ?? detail.posterURL ?? record.artworkURL,
      heroURL: detail.heroURL ?? record.heroURL,
      lastPlayedAt: record.lastPlayedAt, playtimeMinutes: record.playtimeMinutes,
      achievementProgress: record.achievementProgress,
      description: detail.description.isEmpty ? record.description : detail.description,
      productID: productID, scid: record.scid)
  }
  private var coverURL: URL? {
    game.artworkURL ?? initialGame.artworkURL ?? installedGame?.artworkURL
  }
  private var backdropURL: URL? {
    game.heroURL ?? initialGame.heroURL ?? coverURL
  }

  var body: some View {
    GeometryReader { geometry in
      VStack(spacing: 0) {
        // 游戏身份区在所有内容分类上方保持稳定，短窗和辅助字号收起额外留白。
        header(compact: geometry.size.height < 520 || textSize.isAccessibilitySize)
          .frame(maxWidth: AppLayoutPolicy.contentMaximumWidth)
        AppTextTabs(
          selection: $section, values: visibleSections, title: { $0.title },
          identifier: "personal-game-sections", buttonPrefix: "personal-game-section"
        )
        .frame(maxWidth: AppLayoutPolicy.contentMaximumWidth)
        Group {
          switch section {
          case .overview: overview
          case .achievements: AchievementComparisonView(game: game, targetID: targetID)
          case .album: XboxAlbumView(fixedTitleID: game.titleID)
          case .statistics: statistics
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .appPageTransition(value: section)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .appThemeCanvas().appPageToolbar(
      game.name, artwork: .game(backdropURL)
    )
    .appInformationTypography()
    .task(
      id: "\(auth.ownerGeneration):\(key):\(cloud.productScopeID):\(productID ?? ""):\(isActive)"
    ) {
      guard isActive else { return }
      await load(refresh: false)
    }
  }

  private var matchingCloudGame: CloudLibraryGame? {
    if let productID, let match = cloud.games.first(where: { $0.productID == productID }) {
      return match
    }
    return cloud.games.first { $0.xboxTitleID == game.titleID }
  }

  private func header(compact: Bool) -> some View {
    // 与云游戏详情统一：身份区直接融于通顶艺术背景渐隐，不再套叠大白卡遮挡封面。
    HStack(alignment: .bottom, spacing: 14) {
      PersonalArtwork(url: coverURL, size: compact ? 56 : 76)
        .overlay {
          RoundedRectangle(cornerRadius: 8).strokeBorder(AppThemePalette.border, lineWidth: 1)
        }
      VStack(alignment: .leading, spacing: compact ? 4 : 6) {
        HStack(alignment: .center, spacing: 12) {
          Text(game.name).appFont(compact ? .title : .hero, weight: .bold)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("personal-game-name")
          if let host {
            HostStreamButton(host: host, size: 44) {
              if let target = host.streamTargetID {
                streaming.startHome(targetID: target) { startup in
                  try await auth.prepareHomeAccess(startup: startup)
                }
              }
            }
            .accessibilityIdentifier("personal-game-start-stream")
          }
        }
        HStack(spacing: 10) {
          if let progress = game.achievementProgress {
            Text(
              appLocalizedFormat(
                "%lld%% 成就进度", locale: locale, progress.percentage)
            )
            .appFont(.bodySmall)
            .monospacedDigit()
            .foregroundStyle(AppThemePalette.textSecondary)
          }
          Text(
            XboxPresentation.playtime(
              timeState.hasSnapshot && timeState.failure == nil
                ? timeState.value : game.playtimeMinutes, locale: locale)
          )
          .appFont(.caption)
          .monospacedDigit()
          .foregroundStyle(AppThemePalette.textSecondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxWidth: .infinity, minHeight: compact ? 0 : 124, alignment: .bottomLeading)
    .padding(.horizontal, AppLayoutPolicy.pageInset)
    .padding(.top, compact ? AppLayoutPolicy.itemSpacing : AppLayoutPolicy.groupSpacing)
    .padding(.bottom, AppLayoutPolicy.itemSpacing)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("personal-game-header")
  }

  private var overview: some View {
    AppInformationPage {
      if installedGame != nil || matchingCloudGame != nil {
        Section {
          if installedGame != nil {
            GameTouchLayoutsLink(
              game: CloudLibraryGame(gameSummary: game),
              identifier: "installed-official-touch-layouts")
          }
          if let cloudGame = matchingCloudGame {
            NavigationLink {
              GameDetailView(game: cloudGame)
            } label: {
              HStack(spacing: 12) {
                AppIconView(.cloud).foregroundStyle(AppThemePalette.brandAccent)
                VStack(alignment: .leading, spacing: 3) {
                  Text("在云游戏中查看").appFont(.body, weight: .semibold)
                  Text("查看云游戏详情或直接云端游玩")
                    .appFont(.caption)
                    .foregroundStyle(AppThemePalette.textSecondary)
                }
                Spacer(minLength: 8)
                AppIconView(.chevron, size: 16).foregroundStyle(AppThemePalette.textSecondary)
              }
              .padding(16)
              .frame(minHeight: 44)
              .contentShape(Rectangle())
              .appSurface(radius: AppLayoutPolicy.cardRadius)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("personal-game-open-cloud")
          }
        }
      }
      let showsDescriptionSkeleton =
        (game.description?.isEmpty ?? true)
        && ((productID != nil && productState.isRefreshing && productState.failure == nil)
          || (!detailState.hasSnapshot && detailState.isRefreshing && detailState.failure == nil))
      Section {
        AppGroupedRequestState(
          items: overviewRequestItems(silentLoading: showsDescriptionSkeleton))
      }
      if let description = game.description, !description.isEmpty {
        let needsCollapse = shouldCollapseDescription(description)
        Section {
          Text(description).appFont(.body)
            .lineLimit(descriptionExpanded || !needsCollapse ? nil : 3)
        } header: {
          HStack(alignment: .firstTextBaseline) {
            Text("游戏简介")
            Spacer(minLength: 8)
            if needsCollapse {
              Button(descriptionExpanded ? "收起简介" : "展开简介") {
                descriptionExpanded.toggle()
              }
              .appFont(.caption).foregroundStyle(AppThemePalette.brandAccent)
              .frame(minHeight: 44).buttonStyle(.plain)
              .accessibilityIdentifier("game-description-toggle")
            }
          }
        }
      } else if showsDescriptionSkeleton {
        Section("游戏简介") {
          AppTextBlockSkeleton(
            lines: 3, accessibilityLabel: appLocalizedString("正在载入游戏资料", locale: locale))
        }
      } else if installedGame == nil {
        let resolvedPlaytime =
          timeState.hasSnapshot && timeState.failure == nil
          ? timeState.value : game.playtimeMinutes
        Section("游玩概况") {
          AppMetricGrid {
            AppMetric(
              title: targetID == nil ? "我的游玩时长" : "玩家游玩时长",
              value: XboxPresentation.playtime(resolvedPlaytime, locale: locale))
            if let progress = game.achievementProgress {
              AppMetric(
                title: "已解锁成就",
                value: "\(progress.unlockedCount) / \(progress.totalCount)")
            }
            if let date = game.lastPlayedAt {
              AppMetric(
                title: "最近游玩",
                value: date.formatted(
                  Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale)))
            }
          }
          Text("暂无游戏简介")
            .appFont(.caption)
            .foregroundStyle(AppThemePalette.textSecondary)
        }
      }
      if let installedGame {
        Section {
          AppMetricGrid {
            if let host { AppMetric(title: "主机", value: host.name) }
            AppMetric(
              title:
                "大小",
              value: installedGame.sizeBytes.map {
                ByteCountFormatter.string(
                  fromByteCount: Int64(clamping: $0), countStyle: .file)
              } ?? "大小未知")
            if let date = installedGame.installedAt {
              AppMetric(
                title: "安装时间",
                value: date.formatted(
                  Date.FormatStyle(date: .numeric, time: .omitted).locale(locale)))
            }
            if let date = installedGame.lastPlayedAt {
              AppMetric(
                title: "最近游玩",
                value: date.formatted(
                  Date.FormatStyle(date: .numeric, time: .omitted).locale(locale)))
            }
          }
        } header: {
          Text("安装信息")
        }
      }
    }
    .appRefreshable { await load(refresh: true) }
  }

  private var statistics: some View {
    let showsStatsSkeleton =
      !detailState.hasSnapshot && !timeState.hasSnapshot
      && game.achievementProgress == nil && game.playtimeMinutes == nil
      && detailState.failure == nil && timeState.failure == nil
      && (detailState.isRefreshing || timeState.isRefreshing)
    return AppInformationPage {
      Section {
        if showsStatsSkeleton {
          AppMetricGridSkeleton(
            count: 4, accessibilityLabel: appLocalizedString("正在载入游玩记录", locale: locale))
        } else {
          AppMetricGrid {
            AppMetric(
              title: targetID == nil ? "我的游玩时长" : "玩家游玩时长",
              value: XboxPresentation.playtime(
                timeState.hasSnapshot && timeState.failure == nil
                  ? timeState.value : game.playtimeMinutes, locale: locale))
            if let date = game.lastPlayedAt {
              AppMetric(
                title: "最近游玩",
                value: date.formatted(
                  Date.FormatStyle(date: .abbreviated, time: .shortened).locale(
                    locale)))
            }
            if let progress = game.achievementProgress {
              AppMetric(
                title: "已解锁成就",
                value: "\(progress.unlockedCount) / \(progress.totalCount)")
              AppMetric(
                title: "成就点数",
                value: "\(progress.earnedGamerscore) / \(progress.totalGamerscore) G")
            }
          }
          if let progress = game.achievementProgress {
            ProgressView(value: Double(progress.percentage), total: 100).tint(
              AppThemePalette.brandAccent)
          }
        }
        AppGroupedRequestState(items: [
          AppRequestSourceItem(
            title: "游玩时长", status: timeState.requestStatus,
            identifier: "game-statistics-time",
            silentLoading: true,
            action: {
              await data.loadPlayerPlaytime(
                titleID: initialGame.titleID, targetID: targetID, refresh: true)
            }),
          AppRequestSourceItem(
            title: "游戏记录", status: detailState.requestStatus,
            identifier: "game-statistics-record",
            silentLoading: showsStatsSkeleton || game.achievementProgress != nil
              || game.playtimeMinutes != nil,
            action: {
              await data.loadLibraryGame(
                titleID: initialGame.titleID, targetID: targetID, refresh: true)
            }),
        ])
      } header: {
        Text("游玩统计")
      } footer: {
        AppInlineHint("时长来自 Xbox，部分游戏受隐私与服务覆盖范围影响。", identifier: "playtime-source")
      }
    }
    .appRefreshable { await load(refresh: true) }
  }
  private func overviewRequestItems(silentLoading: Bool) -> [AppRequestSourceItem] {
    var items: [AppRequestSourceItem] = []
    if let productID {
      items.append(
        AppRequestSourceItem(
          title: "游戏资料", status: productState.requestStatus,
          identifier: "personal-game-catalog",
          silentLoading: silentLoading || !(game.description?.isEmpty ?? true),
          action: { await cloud.loadProductDetail(productID: productID, refresh: true) }))
    }
    items.append(
      AppRequestSourceItem(
        title: "游戏记录", status: detailState.requestStatus, identifier: "personal-game",
        silentLoading: silentLoading || detailState.hasSnapshot,
        action: {
          await data.loadLibraryGame(
            titleID: initialGame.titleID, targetID: targetID, refresh: true)
        }))
    items.append(
      AppRequestSourceItem(
        title: "游玩时长", status: timeState.requestStatus, identifier: "personal-game-time",
        silentLoading: true,
        action: {
          await data.loadPlayerPlaytime(
            titleID: initialGame.titleID, targetID: targetID, refresh: true)
        }))
    return items
  }

  private func shouldCollapseDescription(_ text: String) -> Bool {
    let visualUnits = text.unicodeScalars.reduce(0) { total, scalar in
      total + (scalar.value > 0x2E80 ? 2 : 1)
    }
    return visualUnits > 220
  }

  private func load(refresh: Bool) async {
    async let detail: Void = data.loadLibraryGame(
      titleID: initialGame.titleID, targetID: targetID, refresh: refresh)
    async let time: Void = data.loadPlayerPlaytime(
      titleID: initialGame.titleID, targetID: targetID, refresh: refresh)
    async let product: Void = loadProduct(refresh: refresh)
    _ = await (detail, time, product)
  }

  private func loadProduct(refresh: Bool) async {
    guard let productID else { return }
    await cloud.loadProductDetail(productID: productID, refresh: refresh)
  }
}
