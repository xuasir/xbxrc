import AVKit
import SwiftUI

private enum AlbumFilter: String, CaseIterable, Identifiable {
  case all, screenshot, clip
  var id: Self { self }
  var title: String {
    switch self {
    case .all: "全部"
    case .screenshot: "截图"
    case .clip: "游戏片段"
    }
  }
  var kinds: [XboxAlbumKind] {
    switch self {
    case .all: XboxAlbumKind.allCases
    case .screenshot: [.screenshot]
    case .clip: [.clip]
    }
  }
}

struct XboxAlbumView: View {
  var fixedTitleID: String? = nil
  @EnvironmentObject private var auth: AuthStore
  @EnvironmentObject private var data: XboxDataStore
  @Environment(\.appPageIsActive) private var isActive
  @Environment(\.locale) private var locale
  @Environment(\.appInformationIsEmbedded) private var isEmbedded
  @State private var filter: AlbumFilter = .all
  @State private var gameFilter = "all"
  @State private var selectedMedia: XboxAlbumMedia?
  private var sources: [XboxNativeDataState<XboxAlbumMedia>] {
    filter.kinds.map { data.albumStates[$0] ?? XboxNativeDataState() }
  }
  private var items: [XboxAlbumMedia] {
    PersonalLibraryPresentation.album(sources).filter {
      (fixedTitleID == nil || $0.titleID == fixedTitleID)
        && (gameFilter == "all" || $0.titleID == gameFilter)
    }
  }
  private var gameOptions: [(id: String, name: String)] {
    var seen = Set<String>()
    return sources.flatMap(\.items).compactMap { item in
      guard let title = item.titleID, seen.insert(title).inserted else { return nil }
      return (title, item.titleName.isEmpty ? "Xbox 游戏" : item.titleName)
    }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  var body: some View {
    Group {
      if isEmbedded {
        albumContent(minimumHeight: 0)
      } else {
        GeometryReader { geometry in
          AppPageScroll {
            albumContent(minimumHeight: geometry.size.height)
          }.accessibilityIdentifier("app-information-scroll")
        }
      }
    }
    .appThemeCanvas()
    .appInformationTypography()
    .task(id: "\(auth.ownerGeneration):\(filter.rawValue):\(isActive)") {
      guard isActive else { return }
      await load()
    }
    .appRefreshable { await load(refresh: true) }
    .toolbar {
      if !isEmbedded {
        ToolbarItem(placement: .topBarTrailing) {
          AppRefreshButton("刷新相册", isRefreshing: sources.contains(where: \.isRefreshing)) {
            await load(refresh: true)
          }
        }.sharedBackgroundVisibility(.hidden)
      }
    }
    .onChange(of: auth.ownerGeneration) { _, _ in
      selectedMedia = nil
      gameFilter = "all"
    }
    .onChange(of: filter) { _, _ in
      normalizeGameFilter()
    }
    .onChange(of: gameOptions.map(\.id)) { _, _ in
      normalizeGameFilter()
    }
    .navigationDestination(item: $selectedMedia) { selected in
      AlbumMediaDetailView(items: items, initialItem: selected)
    }
  }

  private func albumContent(minimumHeight: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 16) {
      AppAccountRequestNotice()
      if fixedTitleID == nil {
        AppContentToolbar {
          mediaFilter(fillsWidth: false)
          AppInformationPicker(
            "游戏", selection: $gameFilter,
            selectedTitle: gameOptions.first { $0.id == gameFilter }?.name ?? "全部游戏"
          ) {
            Text("全部游戏").tag("all")
            ForEach(gameOptions, id: \.id) { Text($0.name).tag($0.id) }
          }
        }
      } else {
        mediaFilter(fillsWidth: true)
      }
      let showsAlbumSkeleton =
        items.isEmpty
        && sources.allSatisfy({ !$0.hasSnapshot && $0.failure == nil })
        && sources.contains(where: { $0.phase == .idle || $0.phase == .loading })
      // 截图与游戏片段冷加载由 240×160 等几何网格骨架承接，失败仍按来源暴露重试。
      AppGroupedRequestState(
        items: filter.kinds.compactMap { kind in
          let state = data.albumStates[kind] ?? XboxNativeDataState()
          guard state.requestAttempt != .nextPage else { return nil }
          return AppRequestSourceItem(
            title: kind.title, status: state.requestStatus,
            identifier: "album-\(kind.rawValue)",
            silentLoading: showsAlbumSkeleton,
            action: { await data.loadAlbum(kind: kind, refresh: true) })
        }
      )
      if showsAlbumSkeleton {
        AppAlbumGridSkeleton(
          count: 4,
          accessibilityLabel: appLocalizedString("正在载入 Xbox 相册", locale: locale))
      } else {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 16)], spacing: 16) {
          ForEach(items, id: \.queryIdentity) { item in
            Button {
              selectedMedia = item
            } label: {
              mediaCard(item)
            }.buttonStyle(.plain)
              .accessibilityIdentifier("album-media-\(item.queryIdentity)")
          }
        }
      }
      if items.isEmpty, sources.allSatisfy({ $0.phase == .loaded }) {
        let hasFilters = filter != .all || (fixedTitleID == nil && gameFilter != "all")
        Spacer(minLength: 0)
        AppThemeEmptyState(
          title: fixedTitleID == nil && gameFilter == "all" ? "暂无媒体记录" : "当前游戏暂无媒体记录",
          systemImage: "photo.on.rectangle",
          actionTitle: hasFilters ? "查看全部媒体" : nil
        ) {
          filter = .all
          gameFilter = "all"
        }
        .accessibilityIdentifier("album-empty-state")
        Spacer(minLength: 0)
      }
      ForEach(filter.kinds) { kind in
        let state = data.albumStates[kind] ?? XboxNativeDataState()
        if state.requestAttempt == .nextPage, state.failure != nil {
          AppSectionRequestState(
            title: kind.title, status: state.requestStatus,
            identifier: "album-page-\(kind.rawValue)"
          ) {
            await data.loadAlbum(
              kind: kind, refresh: state.failure?.kind == .repeatedContinuation,
              nextPage: state.failure?.kind != .repeatedContinuation)
          }
        }
      }
      if sources.contains(where: { $0.continuation != nil }) {
        AppLoadMoreButton(isLoading: sources.contains(where: \.isRefreshing)) {
          await load(nextPage: true)
        }
      }
    }
    .padding(AppLayoutPolicy.pageInset).padding(.bottom, AppLayoutPolicy.pageInset)
    .frame(maxWidth: AppLayoutPolicy.contentMaximumWidth, minHeight: minimumHeight)
    .frame(maxWidth: .infinity)
  }

  private func mediaFilter(fillsWidth: Bool) -> some View {
    AppSegmentedFilter(
      selection: $filter, values: AlbumFilter.allCases, title: { $0.title },
      identifier: "album-media-types", label: "媒体类型", fillsWidth: fillsWidth)
  }

  private func mediaCard(_ item: XboxAlbumMedia) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      SharedRemoteImage(url: item.thumbnailURL ?? (item.kind == .screenshot ? item.url : nil)) {
        image in
        image.resizable().scaledToFill()
      } placeholder: { _ in
        Rectangle().fill(AppThemePalette.panel.opacity(0.45)).overlay {
          Image(systemName: item.kind == .clip ? "play.rectangle" : "photo").font(
            .largeTitle
          ).foregroundStyle(AppThemePalette.textSecondary)
        }
      }
      .frame(height: 160).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
      Text(LocalizedStringKey(item.titleName.isEmpty ? item.kind.title : item.titleName))
        .appFont(.body, weight: .semibold).lineLimit(2)
      HStack {
        Text(LocalizedStringKey(item.kind.title))
        if let seconds = item.durationSeconds {
          Text(appLocalizedFormat("%lld 秒", locale: locale, Int64(clamping: seconds)))
            .accessibilityIdentifier("album-duration-\(item.queryIdentity)")
        }
        Spacer(minLength: 0)
      }.appFont(.caption).foregroundStyle(AppThemePalette.textSecondary)
      if let date = item.capturedAt {
        Text(
          date.formatted(
            Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))
        ).appFont(.caption)
          .accessibilityIdentifier("album-captured-\(item.queryIdentity)")
          .foregroundStyle(AppThemePalette.textSecondary)
      }
      if item.isExpired {
        Text("打开后刷新媒体链接").appFont(.caption).foregroundStyle(AppThemePalette.textSecondary)
      }
    }
    .foregroundStyle(AppThemePalette.textPrimary).padding(.bottom, 8).frame(
      maxWidth: .infinity, alignment: .leading
    ).contentShape(Rectangle())
  }
  private func normalizeGameFilter() {
    if gameFilter != "all", !gameOptions.contains(where: { $0.id == gameFilter }) {
      gameFilter = "all"
    }
  }

  private func load(refresh: Bool = false, nextPage: Bool = false) async {
    // 两来源独立失败和分页，共同投影到相册的时间范围。
    let store = data
    let kinds = filter.kinds
    await withTaskGroup(of: Void.self) { group in
      for kind in kinds {
        group.addTask {
          await store.loadAlbum(kind: kind, refresh: refresh, nextPage: nextPage)
        }
      }
    }
  }
}

private struct AlbumExport: Identifiable {
  let id = UUID()
  let url: URL
}

private struct AlbumSaveRequest: Identifiable {
  let id = UUID()
  let item: XboxAlbumMedia
}

private struct AlbumMediaDetailView: View {
  @EnvironmentObject private var auth: AuthStore
  @EnvironmentObject private var data: XboxDataStore
  @Environment(\.appFloatingNavigationInset) private var navigationInset
  @State private var items: [XboxAlbumMedia]
  @State private var currentIndex: Int
  @State private var failure: SectionRequestFailure?
  @State private var busy = false
  @State private var saveRequest: AlbumSaveRequest?
  @State private var operation: Task<Void, Never>?
  @State private var imageRevision = 0
  @State private var zoomScale: CGFloat = 1
  @State private var lastZoomScale: CGFloat = 1
  init(items: [XboxAlbumMedia], initialItem: XboxAlbumMedia) {
    let resolved = items.isEmpty ? [initialItem] : items
    let index = resolved.firstIndex { $0.queryIdentity == initialItem.queryIdentity } ?? 0
    _items = State(initialValue: resolved)
    _currentIndex = State(initialValue: index)
  }

  private var item: XboxAlbumMedia {
    items.indices.contains(currentIndex) ? items[currentIndex] : items[0]
  }

  var body: some View {
    VStack(spacing: 12) {
      preview.frame(maxWidth: .infinity, maxHeight: .infinity)
      if let failure {
        AppSectionRequestState(
          title: "媒体预览",
          status: SectionRequestStatus(phase: .failed, isBusy: busy, failure: failure),
          identifier: "album-preview"
        ) {
          await renew()
        }.padding(.horizontal, AppLayoutPolicy.pageInset)
      }
      if items.count > 1 {
        HStack(spacing: 16) {
          Button {
            stepMedia(by: -1)
          } label: {
            AppIconView(.chevron, size: 16).rotationEffect(.degrees(180))
              .frame(width: 44, height: 44).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(currentIndex <= 0)
          .opacity(currentIndex <= 0 ? 0.35 : 1)
          .accessibilityLabel("上一项媒体")
          .accessibilityIdentifier("album-preview-prev")

          Text("\(currentIndex + 1) / \(items.count)")
            .appFont(.caption, weight: .semibold).monospacedDigit()
            .foregroundStyle(AppThemePalette.textSecondary)
            .accessibilityIdentifier("album-preview-counter")

          Button {
            stepMedia(by: 1)
          } label: {
            AppIconView(.chevron, size: 16)
              .frame(width: 44, height: 44).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(currentIndex >= items.count - 1)
          .opacity(currentIndex >= items.count - 1 ? 0.35 : 1)
          .accessibilityLabel("下一项媒体")
          .accessibilityIdentifier("album-preview-next")
        }
        .padding(.horizontal, 12)
        .appCapsuleSurface()
      }
    }
    .padding(.bottom, navigationInset + 16)
    .appThemeCanvas().appPageToolbar(item.titleName.isEmpty ? item.kind.title : item.titleName)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        AppRefreshButton("刷新媒体链接", isRefreshing: busy) { await renew() }
      }.sharedBackgroundVisibility(.hidden)
      ToolbarItem(placement: .topBarTrailing) {
        // 取消单选项菜单，点按分享直接触发下载与系统分享表。
        Button {
          saveRequest = AlbumSaveRequest(item: item)
        } label: {
          AppIconView(.share, size: 22).foregroundStyle(AppThemePalette.textPrimary)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy || item.url == nil)
        .accessibilityLabel("保存与分享文件")
        .accessibilityIdentifier("album-media-share")
      }.sharedBackgroundVisibility(.hidden)
    }
    .task(id: item.queryIdentity) {
      failure = nil
      if item.isExpired { await renew() }
    }
    .onDisappear {
      operation?.cancel()
      operation = nil
    }
    .sheet(item: $saveRequest) { AlbumSaveSheet(item: $0.item) }
  }

  private func stepMedia(by delta: Int) {
    let next = currentIndex + delta
    guard items.indices.contains(next) else { return }
    operation?.cancel()
    failure = nil
    zoomScale = 1
    lastZoomScale = 1
    currentIndex = next
  }

  @ViewBuilder
  private var preview: some View {
    if item.isExpired {
      AppThemeEmptyState(title: "媒体链接已过期", systemImage: "clock", description: "刷新链接后继续查看。")
    } else if let url = item.url {
      if item.kind == .clip {
        AlbumVideoPlayer(url: url) {
          failure = SectionRequestFailure(kind: .network)
        }
      } else {
        SharedRemoteImage(url: url) { image in
          image.resizable().scaledToFit()
            .scaleEffect(zoomScale)
            .gesture(
              MagnifyGesture()
                .onChanged { value in
                  zoomScale = min(max(lastZoomScale * value.magnification, 1), 4)
                }
                .onEnded { _ in
                  lastZoomScale = zoomScale
                }
            )
            .simultaneousGesture(
              DragGesture(minimumDistance: 36)
                .onEnded { value in
                  guard zoomScale <= 1.01,
                    abs(value.translation.width) > abs(value.translation.height)
                  else { return }
                  if value.translation.width < -48 {
                    stepMedia(by: 1)
                  } else if value.translation.width > 48 {
                    stepMedia(by: -1)
                  }
                }
            )
            .onTapGesture(count: 2) {
              withAnimation(.easeInOut(duration: 0.2)) {
                zoomScale = zoomScale > 1.01 ? 1 : 2.5
                lastZoomScale = zoomScale
              }
            }
        } placeholder: { showProgress in
          if showProgress || busy {
            ProgressView("正在载入截图")
          } else {
            AppSectionRequestState(
              title: "截图",
              status: SectionRequestStatus(
                phase: .failed,
                failure: SectionRequestFailure(kind: .network)),
              identifier: "album-image"
            ) {
              imageRevision += 1
              await renew()
            }
            .padding(AppLayoutPolicy.pageInset)
          }
        }
        .id("\(item.queryIdentity):\(imageRevision)")
      }
    } else {
      AppThemeEmptyState(title: "媒体链接暂不可用", systemImage: "photo", actionTitle: "刷新链接") {
        run { await renew() }
      }
    }
  }

  private func run(_ action: @escaping @MainActor () async -> Void) {
    guard !busy else { return }
    operation?.cancel()
    operation = Task { await action() }
  }

  private func renew() async {
    guard !busy else { return }
    busy = true
    failure = nil
    let owner = auth.ownerGeneration
    let targetIndex = currentIndex
    let targetItem = item
    defer { busy = false }
    do {
      let fresh = try await data.renewAlbumMedia(targetItem)
      guard !Task.isCancelled, owner == auth.ownerGeneration else { return }
      if items.indices.contains(targetIndex) {
        items[targetIndex] = fresh
      }
      if fresh.isExpired { failure = SectionRequestFailure(kind: .invalidResponse) }
    } catch {
      if !SectionRequestFailure.isCancellation(error) {
        failure = SectionRequestFailure(error: error)
      }
    }
  }
}
private struct AlbumSaveSheet: View {
  @EnvironmentObject private var auth: AuthStore
  @EnvironmentObject private var data: XboxDataStore
  @Environment(\.dismiss) private var dismiss
  @State private var item: XboxAlbumMedia
  @State private var busy = true
  @State private var receivedBytes: Int64 = 0
  @State private var expectedBytes: Int64 = 0
  @State private var failure: SectionRequestFailure?
  @State private var attempt = 0
  @State private var export: AlbumExport?
  @State private var exportedURL: URL?

  init(item: XboxAlbumMedia) { _item = State(initialValue: item) }

  private var progress: Double? {
    expectedBytes > 0 ? min(1, Double(receivedBytes) / Double(expectedBytes)) : nil
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        HStack {
          Text("媒体下载").appFont(.title, weight: .semibold)
          Spacer()
          Button(busy ? "取消下载" : "关闭") { dismiss() }
            .appFont(.body).buttonStyle(.plain).frame(minWidth: 44, minHeight: 44)
            .accessibilityIdentifier("album-download-cancel")
        }
        Text(verbatim: item.titleName).appFont(.body).foregroundStyle(AppThemePalette.textSecondary)
        if let failure {
          AppSectionRequestState(
            title: "媒体下载",
            status: SectionRequestStatus(phase: .failed, failure: failure),
            identifier: "album-download"
          ) {
            busy = true
            attempt += 1
          }
        } else {
          ProgressView(value: progress) {
            Text(item.isExpired ? "正在更新媒体链接" : "正在下载媒体")
          }
          .progressViewStyle(.linear).tint(AppThemePalette.brandAccent)
          .accessibilityIdentifier("album-download-progress")
          .accessibilityValue(
            progress.map { $0.formatted(.percent.precision(.fractionLength(0))) }
              ?? ByteCountFormatter.string(fromByteCount: receivedBytes, countStyle: .file))
          HStack {
            Text(
              verbatim: ByteCountFormatter.string(fromByteCount: receivedBytes, countStyle: .file))
            Spacer()
            if let progress { Text(progress, format: .percent.precision(.fractionLength(0))) }
          }
          .appFont(.caption).foregroundStyle(AppThemePalette.textSecondary)
        }
      }
      .padding(AppLayoutPolicy.pageInset)
    }
    .appThemeCanvas().appInformationTypography()
    .presentationDetents([.fraction(0.33)])
    .presentationDragIndicator(.hidden)
    // 下载期间由浮窗阻挡页面返回，取消操作明确结束当前下载。
    .interactiveDismissDisabled(busy || export != nil)
    .task(id: attempt) { await save() }
    .sheet(
      item: $export,
      onDismiss: {
        cleanExport()
        dismiss()
      }
    ) { AlbumFileShareSheet(url: $0.url) }
    .onDisappear { if export == nil { cleanExport() } }
  }

  private func save() async {
    busy = true
    failure = nil
    receivedBytes = 0
    expectedBytes = 0
    let owner = auth.ownerGeneration
    defer { busy = false }
    do {
      item = try await data.renewAlbumMedia(item)
      guard !Task.isCancelled, owner == auth.ownerGeneration else { return }
      guard let url = item.url, !item.isExpired else { throw AlbumDownloadFailure.expired }
      let downloadAttempt = attempt
      let downloader = AlbumFileDownload(kind: item.kind) { received, expected in
        guard busy, attempt == downloadAttempt else { return }
        receivedBytes = received
        expectedBytes = expected
      }
      let (download, _) = try await downloader.download(from: url)
      var published = false
      defer { if !published { try? FileManager.default.removeItem(at: download) } }
      try Task.checkCancellation()
      guard owner == auth.ownerGeneration else { return }
      cleanExport()
      exportedURL = download
      export = AlbumExport(url: download)
      published = true
    } catch {
      if !SectionRequestFailure.isCancellation(error), owner == auth.ownerGeneration {
        failure = SectionRequestFailure(error: error)
      }
    }
  }

  private func cleanExport() {
    if let exportedURL { try? FileManager.default.removeItem(at: exportedURL) }
    exportedURL = nil
  }
}

private struct AlbumFileShareSheet: UIViewControllerRepresentable {
  let url: URL
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [url], applicationActivities: nil)
  }
  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct AlbumVideoPlayer: View {
  let url: URL
  let onFailure: () -> Void
  @Environment(\.scenePhase) private var scenePhase
  @State private var player: AVPlayer?
  @State private var aspectRatio: CGFloat = 16 / 9
  var body: some View {
    GeometryReader { geometry in
      let width = min(geometry.size.width, geometry.size.height * aspectRatio)
      AlbumNativeVideoPlayer(player: player)
        .frame(width: width, height: width / aspectRatio)
        .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        .accessibilityIdentifier("album-video-player")
    }
    .task(id: url) {
      player?.pause()
      let activePlayer = AVPlayer(url: url)
      player = activePlayer
      aspectRatio = 16 / 9
      activePlayer.play()
      while !Task.isCancelled {
        if let size = activePlayer.currentItem?.presentationSize, size.width > 0, size.height > 0 {
          aspectRatio = size.width / size.height
        }
        if activePlayer.currentItem?.status == .failed {
          onFailure()
          return
        }
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
      }
    }
    .onChange(of: scenePhase) { _, phase in if phase != .active { player?.pause() } }
  }
}

private struct AlbumNativeVideoPlayer: UIViewControllerRepresentable {
  let player: AVPlayer?

  func makeUIViewController(context: Context) -> AVPlayerViewController {
    let controller = AVPlayerViewController()
    controller.player = player
    controller.showsPlaybackControls = true
    controller.entersFullScreenWhenPlaybackBegins = false
    controller.videoGravity = .resizeAspect
    controller.view.backgroundColor = .clear
    return controller
  }

  func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
    if controller.player !== player { controller.player = player }
  }

  static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
    controller.player?.pause()
    controller.player = nil
  }
}
