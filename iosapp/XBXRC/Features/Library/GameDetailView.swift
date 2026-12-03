import SwiftUI

struct GameDetailView: View {
  @EnvironmentObject private var authStore: AuthStore
  @EnvironmentObject private var dataStore: XboxDataStore
  @EnvironmentObject private var cloudStore: CloudLibraryStore
  @EnvironmentObject private var streamingStore: StreamingFeatureStore
  @EnvironmentObject private var settings: AppSettingsStore
  @EnvironmentObject private var favorites: CloudFavoritesStore
  @Environment(\.appPageIsActive) private var isActive
  @Environment(\.locale) private var locale
  private let initialGame: CloudLibraryGame
  var onPlay: ((String) -> Void)?
  @State private var selectedScreenshotIndex: CloudScreenshotSelection?
  @State private var descriptionExpanded = false
  init(game: CloudLibraryGame, onPlay: ((String) -> Void)? = nil) {
    initialGame = game
    self.onPlay = onPlay
  }
  init(gameSummary: GameSummary, onPlay: ((String) -> Void)? = nil) {
    initialGame = CloudLibraryGame(gameSummary: gameSummary)
    self.onPlay = onPlay
  }
  private var game: CloudLibraryGame {
    cloudStore.games.first { $0.productID == initialGame.productID } ?? initialGame
  }
  private var detailState: XboxSingleDataState<CloudProductDetails> {
    cloudStore.productDetailState(game.productID)
  }
  private var detail: CloudProductDetails? { detailState.value }
  private var artworkCandidates: [URL] {
    var seen = Set<URL>()
    return [
      detail?.heroURL, game.heroURL, initialGame.heroURL,
      detail?.posterURL, game.posterURL, initialGame.posterURL,
      detail?.tileURL, game.tileURL, game.artworkURL,
      initialGame.tileURL, initialGame.artworkURL,
    ].compactMap { $0 }.filter { seen.insert($0).inserted }
  }
  private var coverCandidates: [URL] {
    [detail?.tileURL, game.tileURL, game.artworkURL, detail?.posterURL, game.posterURL]
      .compactMap { $0 }
  }
  private var waitState: XboxSingleDataState<UInt64> {
    cloudStore.waitTimeState(productID: game.productID)
  }
  private var canPlay: Bool { authStore.isSignedIn && game.hasEntitlement != false }
  @Environment(\.appFloatingNavigationInset) private var navigationInset
  @State private var playBarHeight: CGFloat = 64
  private var personalGame: GameSummary? {
    guard let titleID = game.xboxTitleID else { return nil }
    return GameSummary(
      id: titleID, titleID: titleID, name: detail?.name ?? game.name,
      artworkURL: detail?.tileURL ?? game.tileURL ?? game.artworkURL,
      heroURL: detail?.heroURL ?? game.heroURL ?? initialGame.heroURL,
      lastPlayedAt: personalLastPlayed,
      playtimeMinutes: personalPlaytime, achievementProgress: personalProgress,
      description: detail?.description ?? game.description, productID: game.productID)
  }

  var body: some View {
    AppPageScroll(bottomClearance: playBarHeight + 24) {
      VStack(alignment: .leading, spacing: 28) {
        AppAccountRequestNotice()
        header
        // 按用户决策顺序排布：先了解游戏内容与截图，再看发行事实、个人记录与触控布局。
        aboutSection
        screenshots
        releaseSection
        if showsPersonalSection { personalSection }
        touchLayoutsSection
        languages
        accessibility
      }
      .padding(AppLayoutPolicy.pageInset).padding(.bottom, AppLayoutPolicy.pageInset)
      .frame(maxWidth: AppLayoutPolicy.contentMaximumWidth, alignment: .leading).frame(
        maxWidth: .infinity)
    }
    .accessibilityIdentifier("cloud-detail-scroll")
    .appThemeCanvas().appPageToolbar(
      detail?.name ?? game.name,
      artwork: .cloudGame(artworkCandidates),
      onArtworkSuccess: {
        cloudStore.recordSuccessfulImage(productID: game.productID, url: $0)
      }
    )
    .appInformationTypography()
    .overlay(alignment: .bottom) {
      playBar
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          playBarHeight = $0
        }
        .padding(.bottom, navigationInset + 12)
    }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        let isFavorited = favorites.productIDs.contains(game.productID)
        Button {
          favorites.toggle(game)
        } label: {
          AppIconView(.star, size: 22, selected: isFavorited)
            .foregroundStyle(
              isFavorited ? AppThemePalette.brandAccent : AppThemePalette.textPrimary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isFavorited ? "移除收藏" : "收藏游戏")
      }.sharedBackgroundVisibility(.hidden)
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button(
            favorites.pinnedIDs.contains(game.productID) ? "取消置顶" : "置顶收藏",
            systemImage: "pin"
          ) { favorites.togglePin(game) }
          Button("刷新游戏资料", systemImage: "arrow.clockwise") {
            Task { await load(refresh: true) }
          }
        } label: {
          Image(systemName: "ellipsis")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(AppThemePalette.textPrimary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("游戏操作")
      }.sharedBackgroundVisibility(.hidden)
    }
    .task(
      id:
        "\(authStore.ownerGeneration):\(cloudStore.productScopeID):\(game.productID):\(settings.mobile.cloudServerRegion):\(isActive)"
    ) {
      guard isActive, authStore.isSignedIn else { return }
      await load(refresh: false)
    }
    .appRefreshable { await load(refresh: true) }
    .navigationDestination(item: $selectedScreenshotIndex) { selection in
      CloudScreenshotPreview(
        screenshots: detail?.screenshots ?? [selection.url],
        initialIndex: selection.index)
    }
    .onChange(of: authStore.ownerGeneration) { _, _ in selectedScreenshotIndex = nil }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .bottom, spacing: 16) {
        CloudGameRemoteImage(
          candidates: coverCandidates, contentMode: .fill,
          onSuccess: { cloudStore.recordSuccessfulImage(productID: game.productID, url: $0) }
        )
        .frame(width: 84, height: 84).clipped()
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
          RoundedRectangle(cornerRadius: 8).strokeBorder(AppThemePalette.border, lineWidth: 1)
        }
        .accessibilityHidden(true)
        .accessibilityIdentifier("cloud-detail-cover")
        VStack(alignment: .leading, spacing: 6) {
          AppEyebrow(text: "Xbox 云游戏")
          Text(detail?.name ?? game.name).appFont(.hero, weight: .bold)
            .foregroundStyle(AppThemePalette.textPrimary)
          Text(detail?.publisherName ?? game.publisherName).appFont(.caption).foregroundStyle(
            AppThemePalette.textSecondary)
          if favorites.pinnedIDs.contains(game.productID) {
            Label("已置顶", systemImage: "pin.fill").appFont(.caption, weight: .medium)
              .foregroundStyle(AppThemePalette.brandAccent)
          }
        }
      }
      AppWrappingLayout(spacing: 12, lineSpacing: 4) {
        Label("手柄", systemImage: "gamecontroller")
        if game.supportedInputTypes.contains(where: {
          $0.localizedCaseInsensitiveContains("touch")
        }) {
          Label("官方触控", systemImage: "hand.tap")
        }
        if game.supportedInputTypes.contains(where: {
          let lowered = $0.lowercased()
          return lowered.contains("mouse") || lowered.contains("keyboard") || lowered.contains("mnk")
        }) {
          Label("键鼠", systemImage: "keyboard")
        }
      }.appFont(.caption).foregroundStyle(AppThemePalette.textSecondary)
      let rating = detail?.rating ?? ""
      let heroChips =
        Array((detail?.categories ?? game.categories).prefix(3))
        + (rating.isEmpty ? [] : [rating])
      if !heroChips.isEmpty {
        AppWrappingLayout(spacing: 6, lineSpacing: 6) {
          ForEach(Array(heroChips.enumerated()), id: \.offset) { _, chip in
            Text(chip)
              .appFont(.caption)
              .foregroundStyle(AppThemePalette.textSecondary)
              .padding(.horizontal, 8)
              .padding(.vertical, 4)
              .background(AppThemePalette.filterTrack, in: RoundedRectangle(cornerRadius: 6))
              .overlay {
                RoundedRectangle(cornerRadius: 6)
                  .strokeBorder(AppThemePalette.border, lineWidth: 1)
              }
          }
        }
        .accessibilityIdentifier("cloud-detail-chips")
      }
    }
    .frame(
      maxWidth: .infinity, minHeight: artworkCandidates.isEmpty ? 0 : 216,
      alignment: .bottomLeading
    )
  }

  private var touchLayoutsSection: some View {
    GameTouchLayoutsLink(game: game, identifier: "cloud-official-touch-layouts")
  }

  private var recordState: XboxSingleDataState<GameSummary> {
    guard let title = game.xboxTitleID else { return XboxSingleDataState() }
    return dataStore.libraryGameStates[XboxPersonalQueryKey.game(title, targetID: nil)]
      ?? XboxSingleDataState()
  }
  private var recordTimeState: XboxSingleDataState<Int> {
    guard let title = game.xboxTitleID else { return XboxSingleDataState() }
    return dataStore.playerPlaytimeStates[XboxPersonalQueryKey.game(title, targetID: nil)]
      ?? XboxSingleDataState()
  }
  private var personalPlaytime: Int? {
    recordTimeState.hasSnapshot ? recordTimeState.value : game.playtimeMinutes
  }
  private var personalProgress: AchievementProgress? {
    recordState.hasSnapshot ? recordState.value?.achievementProgress : game.achievementProgress
  }
  private var personalLastPlayed: Date? {
    recordState.hasSnapshot ? recordState.value?.lastPlayedAt : game.lastPlayedAt
  }
  private var showsPersonalSection: Bool {
    game.xboxTitleID != nil || personalPlaytime != nil || personalProgress != nil
      || personalLastPlayed != nil
  }
  private var personalSection: some View {
    let hasPersonalFacts =
      personalPlaytime != nil || personalProgress != nil || personalLastPlayed != nil
    let showsPersonalSkeleton =
      game.xboxTitleID != nil && !hasPersonalFacts && !recordState.hasSnapshot
      && recordState.failure == nil && recordState.isRefreshing
    return VStack(alignment: .leading, spacing: 16) {
      Text("我的游戏记录").appFont(.section, weight: .semibold)
      // 冷加载由局部骨架承接，已有快照的增量刷新静默不插行，失败按源保留独立重试。
      AppGroupedRequestState(items: [
        AppRequestSourceItem(
          title: "我的游戏记录", status: recordState.requestStatus, identifier: "cloud-record",
          silentLoading: showsPersonalSkeleton || hasPersonalFacts,
          action: {
            if let title = game.xboxTitleID {
              await dataStore.loadLibraryGame(titleID: title, refresh: true)
            }
          }),
        AppRequestSourceItem(
          title: "游玩时长", status: recordTimeState.requestStatus,
          identifier: "cloud-record-time",
          silentLoading: true,
          action: {
            if let title = game.xboxTitleID {
              await dataStore.loadPlayerPlaytime(titleID: title, refresh: true)
            }
          }),
      ])
      if showsPersonalSkeleton {
        AppTextBlockSkeleton(
          lines: 2, accessibilityLabel: appLocalizedString("正在载入游玩记录", locale: locale))
      } else if recordState.hasSnapshot, recordState.value == nil, recordState.failure == nil {
        Text("暂无此游戏的游玩记录").appFont(.caption).foregroundStyle(AppThemePalette.textSecondary)
      }
      if personalPlaytime != nil || personalProgress != nil || personalLastPlayed != nil {
        HStack {
          if personalPlaytime != nil {
            Text(XboxPresentation.playtime(personalPlaytime, locale: locale))
              .appFont(.body)
          }
          Spacer(minLength: 8)
          if let progress = personalProgress {
            Text(appLocalizedFormat("%lld%% 成就进度", locale: locale, progress.percentage))
              .appFont(.bodySmall).foregroundStyle(
                AppThemePalette.textSecondary)
          }
        }
        if let date = personalLastPlayed {
          Text(
            "\(appLocalizedString("上次游玩", locale: locale)) · \(date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale)))"
          )
          .appFont(.caption).foregroundStyle(AppThemePalette.textSecondary)
        }
      }
      if let personalGame {
        VStack(spacing: 10) {
          NavigationLink {
            PersonalGameDetailView(game: personalGame, section: .achievements)
          } label: {
            HStack(spacing: 12) {
              AppIconView(.trophy).foregroundStyle(AppThemePalette.brandAccent)
              VStack(alignment: .leading, spacing: 4) {
                Text("成就与游玩统计").appFont(.body, weight: .semibold)
                Text("查看我的解锁进度与游玩数据").appFont(.caption)
                  .foregroundStyle(AppThemePalette.textSecondary)
              }
              Spacer(minLength: 8)
              AppIconView(.chevron, size: 16).foregroundStyle(AppThemePalette.textSecondary)
            }.padding(12).frame(minHeight: 44).contentShape(Rectangle())
              .appSurface(radius: AppLayoutPolicy.cardRadius)
          }.buttonStyle(.plain)
          NavigationLink {
            PersonalGameDetailView(game: personalGame, section: .album)
          } label: {
            HStack(spacing: 12) {
              AppIconView(.photos).foregroundStyle(AppThemePalette.brandAccent)
              VStack(alignment: .leading, spacing: 4) {
                Text("Xbox 相册").appFont(.body, weight: .semibold)
                Text("查看此游戏的截图与录制片段").appFont(.caption)
                  .foregroundStyle(AppThemePalette.textSecondary)
              }
              Spacer(minLength: 8)
              AppIconView(.chevron, size: 16).foregroundStyle(AppThemePalette.textSecondary)
            }.padding(12).frame(minHeight: 44).contentShape(Rectangle())
              .appSurface(radius: AppLayoutPolicy.cardRadius)
          }.buttonStyle(.plain)
        }
      }
    }
  }

  private var aboutSection: some View {
    let description = detail?.description ?? game.description
    let needsCollapse = shouldCollapseDescription(description)
    let showsAboutSkeleton =
      description.isEmpty && detailState.failure == nil
      && (detailState.phase == .idle || detailState.phase == .loading)
    return VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline) {
        Text("关于游戏").appFont(.section, weight: .semibold)
        Spacer(minLength: 8)
        if needsCollapse {
          descriptionToggle
        }
      }
      AppSectionRequestState(
        title: "游戏资料", status: detailState.requestStatus,
        identifier: "cloud-product",
        silentLoading: showsAboutSkeleton || !description.isEmpty
      ) {
        await cloudStore.loadProductDetail(productID: game.productID, refresh: true)
      }
      if showsAboutSkeleton {
        AppTextBlockSkeleton(
          lines: 3, accessibilityLabel: appLocalizedString("正在载入游戏资料", locale: locale))
      } else if !description.isEmpty {
        Text(description).appFont(.body).fixedSize(horizontal: false, vertical: true)
          .lineLimit(descriptionExpanded || !needsCollapse ? nil : 3)
      }
    }
  }

  private var releaseSection: some View {
    VStack(alignment: .leading, spacing: 24) {
      VStack(alignment: .leading, spacing: 12) {
        Text("发行信息").appFont(.section, weight: .semibold)
        productFact("开发商", detail?.developer)
        productFact("发行商", detail?.publisherName ?? game.publisherName)
        productFact("发行日期", releaseDateText)
        productFact("分级", detail?.rating)
        productFact("分类", (detail?.categories ?? game.categories).joined(separator: " · "))
        productFact("平台", detail?.platforms.joined(separator: " · "))
      }
      .padding(16).frame(maxWidth: .infinity, alignment: .leading)
      .appSurface(radius: AppLayoutPolicy.cardRadius)
      .accessibilityIdentifier("cloud-release-card")
      if let attributes = detail?.attributes, !attributes.isEmpty {
        VStack(alignment: .leading, spacing: 12) {
          Text("游戏特性").appFont(.section, weight: .semibold)
          AppWrappingLayout(spacing: 8, lineSpacing: 8) {
            ForEach(Array(attributes.enumerated()), id: \.offset) { _, attribute in
              Text(attribute).appFont(.caption)
                .foregroundStyle(AppThemePalette.textSecondary)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(AppThemePalette.filterTrack, in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                  RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(AppThemePalette.border, lineWidth: 1)
                }
            }
          }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
          .appSurface(radius: AppLayoutPolicy.cardRadius)
          .accessibilityIdentifier("cloud-features-card")
      }
    }
  }
  /// 按视觉宽度估算折叠阈值：中日韩字符按 2 倍宽度计，避免中英文 140 字符数不对等。
  private func shouldCollapseDescription(_ text: String) -> Bool {
    let visualUnits = text.unicodeScalars.reduce(0) { total, scalar in
      total + (scalar.value > 0x2E80 ? 2 : 1)
    }
    return visualUnits > 220
  }

  private var descriptionToggle: some View {
    Button {
      descriptionExpanded.toggle()
    } label: {
      HStack(spacing: 4) {
        Text(descriptionExpanded ? "收起简介" : "展开简介")
        AppIconView(.chevron, size: 10)
          .rotationEffect(.degrees(descriptionExpanded ? -90 : 90))
      }.appFont(.caption).foregroundStyle(AppThemePalette.brandAccent).frame(minHeight: 44)
    }
    .buttonStyle(.plain).accessibilityIdentifier("cloud-description-toggle")
  }

  private var releaseDateText: String? {
    guard let value = detail?.releaseDate, !value.isEmpty else { return nil }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd"
    guard let date = formatter.date(from: String(value.prefix(10))) else { return value }
    return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale))
  }

  @ViewBuilder
  private func productFact(_ title: String, _ value: String?) -> some View {
    if let value, !value.isEmpty {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Text(LocalizedStringKey(title)).appFont(.caption)
          .foregroundStyle(AppThemePalette.textSecondary)
          .frame(minWidth: 56, alignment: .leading)
        Text(value).appFont(.body)
      }
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("cloud-product-fact-\(title)")
    }
  }

  @ViewBuilder
  private var screenshots: some View {
    if let screenshots = detail?.screenshots, !screenshots.isEmpty {
      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .firstTextBaseline) {
          Text("游戏截图").appFont(.section, weight: .semibold)
          Spacer(minLength: 8)
          Text("\(screenshots.count)")
            .appFont(.caption)
            .monospacedDigit()
            .foregroundStyle(AppThemePalette.textSecondary)
        }
        ScrollView(.horizontal) {
          LazyHStack(spacing: 16) {
            ForEach(Array(screenshots.enumerated()), id: \.offset) { index, url in
              Button {
                selectedScreenshotIndex = CloudScreenshotSelection(index: index, url: url)
              } label: {
                CloudGameRemoteImage(
                  candidates: [url], contentMode: .fill, onSuccess: { _ in }
                )
                .frame(width: 280, height: 158).clipped()
                .overlay(alignment: .bottomTrailing) {
                  Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(6)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                    .padding(8)
                    .accessibilityHidden(true)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
              }.buttonStyle(.plain)
                .accessibilityLabel(
                  appLocalizedFormat("查看游戏截图 %lld", locale: locale, Int64(index + 1)))
                .accessibilityIdentifier("cloud-screenshot-\(index)")
            }
          }
        }
        .frame(height: 158)
        .scrollIndicators(.hidden)
      }
    }
  }

  @ViewBuilder
  private var languages: some View {
    if let languages = detail?.languages, !languages.isEmpty {
      let sorted = CloudLanguageSupportSorter.sort(
        languages,
        preferredGameLocale: settings.preferredGameLocale,
        appLocale: locale
      )
      let primary = Array(sorted.prefix(4))
      let remaining = Array(sorted.dropFirst(4))
      VStack(alignment: .leading, spacing: 12) {
        Text("语言支持").appFont(.section, weight: .semibold)
        VStack(spacing: 0) {
          HStack(spacing: 8) {
            Text("语言").frame(maxWidth: .infinity, alignment: .leading)
            Text("界面").frame(width: 52, alignment: .center)
            Text("配音").frame(width: 52, alignment: .center)
            Text("字幕").frame(width: 52, alignment: .center)
          }
          .appFont(.caption, weight: .semibold)
          .foregroundStyle(AppThemePalette.textSecondary)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          Divider().overlay(AppThemePalette.border)
          ForEach(primary) { language in
            languageTableRow(language)
          }
          if !remaining.isEmpty {
            DisclosureGroup {
              VStack(spacing: 0) {
                ForEach(remaining) { language in
                  languageTableRow(language)
                }
              }
            } label: {
              Text(
                appLocalizedFormat("查看其余 %lld 种语言", locale: locale, Int64(remaining.count))
              )
              .appFont(.caption, weight: .semibold)
              .foregroundStyle(AppThemePalette.brandAccent)
              .padding(.vertical, 6)
            }
            .tint(AppThemePalette.brandAccent)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .accessibilityIdentifier("cloud-languages-more")
          }
        }
        .appSurface(radius: AppLayoutPolicy.cardRadius)
      }
    }
  }

  private func languageTableRow(_ language: CloudLanguageSupport) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Text(locale.localizedString(forIdentifier: language.locale) ?? language.locale)
          .appFont(.bodySmall, weight: .medium)
          .foregroundStyle(AppThemePalette.textPrimary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .lineLimit(1)
        languageCell(language.interface)
        languageCell(language.audio)
        languageCell(language.subtitles)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 9)
      Divider().overlay(AppThemePalette.border.opacity(0.6))
    }
    .accessibilityElement(children: .combine)
  }

  private func languageCell(_ value: UInt64?) -> some View {
    Group {
      if value == 1 {
        Image(systemName: "checkmark")
          .font(.system(size: 11, weight: .bold))
          .foregroundStyle(AppThemePalette.brandAccent)
          .accessibilityLabel(Text("支持"))
      } else {
        Text("—")
          .appFont(.caption)
          .foregroundStyle(AppThemePalette.textSecondary.opacity(0.65))
          .accessibilityLabel(Text(LocalizedStringKey(supportText(value))))
      }
    }
    .frame(width: 52, alignment: .center)
  }
  @ViewBuilder
  private var accessibility: some View {
    if let features = detail?.accessibility, !features.isEmpty {
      VStack(alignment: .leading, spacing: 16) {
        Text("无障碍支持").appFont(.section, weight: .semibold)
        VStack(alignment: .leading, spacing: 12) {
          ForEach(Array(features.enumerated()), id: \.offset) { _, feature in
            Text(feature).appFont(.body)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private var playBar: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .center, spacing: 16) {
        playStatus
        Spacer(minLength: 8)
        playAction
      }
      VStack(alignment: .trailing, spacing: 8) {
        playStatus
          .frame(maxWidth: .infinity, alignment: .leading)
        playAction
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .appSurface(radius: AppLayoutPolicy.cardRadius, prominent: true)
    .padding(.horizontal, AppLayoutPolicy.pageInset).padding(.vertical, 4)
    .frame(maxWidth: AppLayoutPolicy.contentMaximumWidth, alignment: .leading)
    .frame(maxWidth: .infinity, alignment: .center)
  }

  private var playAction: some View {
    Button(action: handlePlay) {
      Label("游玩", systemImage: "play.fill")
    }
    .buttonStyle(AppCompactPlayButtonStyle()).disabled(!canPlay)
    .opacity(canPlay ? 1 : 0.45)
    .accessibilityLabel("游玩 \(game.name)")
    .accessibilityIdentifier("cloud-play-action")
  }

  private var playStatus: some View {
    VStack(alignment: .leading, spacing: 4) {
      if game.hasEntitlement == false {
        Text("当前账户需要对应的云游戏访问权限")
      } else if let seconds = waitState.value {
        Text(
          seconds == 0
            ? appLocalizedString("当前预计可直接进入", locale: locale)
            : appLocalizedFormat("预计等待 %@", locale: locale, waitText(seconds)))
      } else if waitState.isRefreshing {
        Text("正在查询排队时间…")
      } else if waitState.failure != nil {
        HStack(spacing: 8) {
          Text("排队时间暂不可用")
          if let streamTitleID = game.streamTitleID {
            Button("重试") {
              Task {
                await cloudStore.loadWaitTime(
                  productID: game.productID, streamTitleID: streamTitleID, refresh: true
                ) {
                  try await authStore.prepareCloudAccess()
                }
              }
            }
            .appFont(.caption, weight: .semibold)
            .foregroundStyle(AppThemePalette.brandAccent)
            .buttonStyle(.plain)
            .accessibilityIdentifier("cloud-wait-retry")
          }
        }
      } else {
        Text("准备好就开始游玩")
      }
    }
    .appFont(.caption).foregroundStyle(AppThemePalette.textSecondary)
    .fixedSize(horizontal: false, vertical: true)
  }

  private func supportText(_ value: UInt64?) -> String {
    switch value {
    case 1: "支持"
    case 0: "暂无支持"
    case .none: "信息暂缺"
    case .some: "信息暂缺"
    }
  }
  private func waitText(_ seconds: UInt64) -> String {
    seconds < 60
      ? appLocalizedFormat("%@ 秒", locale: locale, seconds.formatted(.number.locale(locale)))
      : appLocalizedFormat(
        "%@ 分钟", locale: locale,
        Int((Double(seconds) / 60).rounded(.up)).formatted(.number.locale(locale)))
  }
  private func handlePlay() {
    guard canPlay else { return }
    settings.mobile.recentCloudProductID = game.productID
    settings.mobile.recentCloudName = detail?.name ?? game.name
    if let onPlay, let streamTitleID = game.streamTitleID {
      onPlay(streamTitleID)
    } else {
      streamingStore.startCloudGame(productID: game.productID) { startup in
        try await authStore.prepareCloudAccess(startup: startup)
      }
    }
  }
  private func load(refresh: Bool) async {
    async let record: Void = loadRecord(refresh: refresh)
    async let product: Void = cloudStore.loadProductDetail(
      productID: game.productID, refresh: refresh)
    if let streamTitleID = game.streamTitleID {
      await cloudStore.loadWaitTime(
        productID: game.productID, streamTitleID: streamTitleID, refresh: refresh
      ) {
        try await authStore.prepareCloudAccess()
      }
    }
    _ = await (product, record)
  }
  private func loadRecord(refresh: Bool) async {
    if let title = game.xboxTitleID {
      async let record: Void = dataStore.loadLibraryGame(titleID: title, refresh: refresh)
      async let time: Void = dataStore.loadPlayerPlaytime(titleID: title, refresh: refresh)
      _ = await (record, time)
    }
  }
}

private struct CloudScreenshotSelection: Identifiable, Hashable {
  let index: Int
  let url: URL
  var id: String { "\(index):\(url.absoluteString)" }
}
/// 语言支持表优先排序（对齐 PC CloudGameDetail：首选游戏语言 > 当前应用语言 > 常用中英 > 字母序）。
enum CloudLanguageSupportSorter {
  static func sort(
    _ languages: [CloudLanguageSupport],
    preferredGameLocale: String,
    appLocale: Locale
  ) -> [CloudLanguageSupport] {
    let appLang = appLocale.language.languageCode?.identifier.lowercased() ?? ""
    let fallback: [String] = appLang.hasPrefix("zh") ? ["zh-cn", "zh-tw", "en-us"] : ["en-us", "en-gb"]
    var preferred: [String] = []
    let normalizedPreferred = preferredGameLocale.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if !normalizedPreferred.isEmpty { preferred.append(normalizedPreferred) }
    for item in fallback where !preferred.contains(item) { preferred.append(item) }
    func priority(_ code: String) -> Int {
      let lowered = code.lowercased()
      if let exact = preferred.firstIndex(of: lowered) { return exact }
      if !appLang.isEmpty && lowered.hasPrefix(appLang) { return preferred.count }
      return preferred.count + 10
    }
    return languages.sorted { lhs, rhs in
      let lp = priority(lhs.locale)
      let rp = priority(rhs.locale)
      if lp != rp { return lp < rp }
      return lhs.locale < rhs.locale
    }
  }
}

private struct CloudScreenshotPreview: View {
  @Environment(\.appFloatingNavigationInset) private var navigationInset
  let screenshots: [URL]
  @State private var currentIndex: Int
  @State private var revision = 0
  @State private var zoomScale: CGFloat = 1
  @State private var committedScale: CGFloat = 1

  init(screenshots: [URL], initialIndex: Int) {
    self.screenshots = screenshots
    _currentIndex = State(initialValue: min(max(0, initialIndex), max(0, screenshots.count - 1)))
  }

  private var currentURL: URL? {
    screenshots.indices.contains(currentIndex) ? screenshots[currentIndex] : screenshots.first
  }

  var body: some View {
    VStack(spacing: 12) {
      TabView(selection: $currentIndex) {
        ForEach(Array(screenshots.enumerated()), id: \.offset) { index, url in
          SharedRemoteImage(url: url) { image in
            image.resizable().scaledToFit()
              .scaleEffect(index == currentIndex ? zoomScale : 1)
              .gesture(
                MagnifyGesture()
                  .onChanged { value in
                    zoomScale = min(4, max(1, committedScale * value.magnification))
                  }
                  .onEnded { _ in
                    committedScale = zoomScale
                  }
              )
              .onTapGesture(count: 2) {
                withAnimation(.easeInOut(duration: 0.2)) {
                  if zoomScale > 1.05 {
                    zoomScale = 1
                    committedScale = 1
                  } else {
                    zoomScale = 2.2
                    committedScale = 2.2
                  }
                }
              }
          } placeholder: { showProgress in
            if showProgress {
              ProgressView("正在载入截图")
            } else {
              AppSectionRequestState(
                title: "截图",
                status: SectionRequestStatus(
                  phase: .failed,
                  failure: SectionRequestFailure(kind: .network)),
                identifier: "cloud-screenshot"
              ) { revision += 1 }
              .padding(AppLayoutPolicy.pageInset)
            }
          }
          .id("\(revision):\(index)")
          .tag(index)
        }
      }
      .tabViewStyle(.page(indexDisplayMode: .never))
      .onChange(of: currentIndex) { _, _ in
        zoomScale = 1
        committedScale = 1
      }

      // 与相册大图预览保持一致：底部胶囊翻页器并留足与主导航底栏的呼吸间距。
      if screenshots.count > 1 {
        HStack(spacing: 16) {
          Button {
            withAnimation(.easeInOut(duration: 0.2)) {
              currentIndex = max(0, currentIndex - 1)
            }
          } label: {
            AppIconView(.chevron, size: 16).rotationEffect(.degrees(180))
              .frame(width: 44, height: 44).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(currentIndex <= 0)
          .opacity(currentIndex <= 0 ? 0.35 : 1)
          .accessibilityLabel("上一张截图")
          .accessibilityIdentifier("cloud-screenshot-prev")

          Text("\(currentIndex + 1) / \(screenshots.count)")
            .appFont(.caption, weight: .semibold).monospacedDigit()
            .foregroundStyle(AppThemePalette.textSecondary)
            .accessibilityIdentifier("cloud-screenshot-counter")

          Button {
            withAnimation(.easeInOut(duration: 0.2)) {
              currentIndex = min(screenshots.count - 1, currentIndex + 1)
            }
          } label: {
            AppIconView(.chevron, size: 16)
              .frame(width: 44, height: 44).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(currentIndex >= screenshots.count - 1)
          .opacity(currentIndex >= screenshots.count - 1 ? 0.35 : 1)
          .accessibilityLabel("下一张截图")
          .accessibilityIdentifier("cloud-screenshot-next")
        }
        .padding(.horizontal, 12)
        .appCapsuleSurface()
      }
    }
    .padding(.bottom, navigationInset + 16)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .appThemeCanvas()
    .appPageToolbar("游戏截图", backIdentifier: "cloud-screenshot-close")
    .toolbar {
      if let currentURL {
        ToolbarItem(placement: .topBarTrailing) {
          ShareLink(item: currentURL) {
            AppIconView(.share, size: 22).foregroundStyle(AppThemePalette.textPrimary)
              .frame(width: 44, height: 44).contentShape(Rectangle())
          }
          .accessibilityLabel("分享截图")
        }.sharedBackgroundVisibility(.hidden)
      }
    }
  }
}
