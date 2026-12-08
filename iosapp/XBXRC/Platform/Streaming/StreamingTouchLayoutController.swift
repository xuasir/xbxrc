import Combine
import Foundation

enum TouchLayoutSelection: Equatable, Sendable {
  case preferences
  case preset(TouchLayoutBase)
  case template(String)
  case saved(String)
  case gameBundle(String)
  case gameLayout(bundleID: String, layoutID: String)

  static let standard = Self.preset(.standard)

  var persistentID: String? {
    switch self {
    case .preset(let base): base == .standard ? nil : base.id
    case .template(let id): "template:" + id
    case .saved(let id): id
    case .preferences, .gameBundle, .gameLayout: nil
    }
  }

  static func fromPersistentID(_ id: String?) -> Self? {
    guard let id, id.count <= 200 else { return nil }
    if let base = TouchLayoutBase(id: id), base != .standard { return .preset(base) }
    if id.hasPrefix("template:"), let uuid = UUID(uuidString: String(id.dropFirst(9))) {
      return .template(uuid.uuidString)
    }
    if id.hasPrefix("official:") || id.hasPrefix("community:") { return .saved(id) }
    return nil
  }

  var source: String {
    switch self {
    case .preferences: "preferences"
    case .preset(let base): base.rawValue
    case .template: "template"
    case .saved(let id): id.hasPrefix("community:") ? "community" : "official"
    case .gameBundle(let id), .gameLayout(let id, _):
      GameTouchLayoutSource.identify(id).rawValue
    }
  }

  var isGameSelection: Bool {
    switch self {
    case .gameBundle, .gameLayout: true
    default: false
    }
  }
}

@MainActor
final class StreamingTouchLayoutController: ObservableObject {
  let input = TouchInputAccumulator()
  @Published private(set) var selection: TouchLayoutSelection = .preferences
  @Published private(set) var pendingSelection: TouchLayoutSelection?
  @Published private(set) var recentCustomSelection: TouchLayoutSelection?
  var onRecentSelectionChanged: ((String?) -> Void)?
  @Published private(set) var assets = TouchLayoutAssets.empty
  @Published private(set) var isGameHidden = false
  @Published private(set) var loadError: String?
  @Published private(set) var streamTarget: StreamingLaunchTarget = .home
  @Published private(set) var cloudGame: CloudLibraryGame?
  @Published private(set) var cloudCatalog: OfficialTouchCatalog?
  @Published private(set) var cloudCatalogLoading = false
  @Published private(set) var cloudCatalogFailure: SectionRequestFailure?
  @Published private(set) var cloudDownloadFailures: [String: SectionRequestFailure] = [:]
  @Published private var cloudDownloadedBundles: [String: any OfficialTouchBundleProviding] = [:]
  private let standard: TouchLayout?
  @Published private(set) var cloudScopeRevision: UInt64 = 0
  private var favoriteRestoreAttempted = false
  private var localCloudBundles: [String: SavedTouchLayoutBundle] = [:]
  private var activeCloudBundleID: String?
  private var sessionGeneration: UInt64?
  private var selectionRevision: UInt64 = 0
  private var savedRevision: String?
  private weak var session: StreamInputSession?
  private var suppressionSubscription: AnyCancellable?
  private var cloudCatalogRevision: UInt64 = 0
  private var cloudCatalogContext: String?
  private var recentGameSelection: TouchLayoutSelection?
  private var cloudBundleStates: [String: String] = [:]
  private var commandTask: Task<Void, Never>?
  private var pendingCommands: [XboxStreamTouchLayoutCommand] = []
  private var commandEpoch: UInt64 = 0
  private var cloudDownload: (@Sendable (String) async throws -> any OfficialTouchBundleProviding)?

  var cloudDownloadedBundleCount: Int { cloudDownloadedBundles.count }
  var cloudLayoutChoices: [StreamingGameTouchLayoutChoice] {
    (cloudCatalog?.bundles ?? []).flatMap { descriptor in
      guard let bundle = cloudDownloadedBundles[descriptor.id] else {
        return [StreamingGameTouchLayoutChoice]()
      }
      return bundle.choices.map {
        StreamingGameTouchLayoutChoice(
          bundleID: descriptor.id, version: bundle.version, choice: $0)
      }
    }
  }

  init(bundle: Bundle = .main) {
    do {
      let layout = try TouchLayoutCatalog.standard(bundle: bundle)
      standard = layout
      input.load(layout)
    } catch {
      standard = nil
      loadError = error.localizedDescription
    }
  }

  func bind(to session: StreamInputSession) {
    guard self.session !== session else { return }
    if let previous = self.session { unbind(from: previous) }
    self.session = session
    session.onTouchLayoutCommand = { [weak self] command in self?.receive(command) }
    input.onInput = { [weak session] frame in
      session?.submitTouchLayoutFrame(frame)
    }
    suppressionSubscription = session.$isSuppressed.removeDuplicates().sink {
      [weak self] value in
      if value { self?.input.cancelAll(reason: "inputSuppressed") }
    }
  }

  func unbind(from session: StreamInputSession) {
    guard self.session === session else { return }
    input.cancelAll(reason: "streamLayoutClosed")
    input.onInput = nil
    suppressionSubscription = nil
    session.releaseTouches()
    session.onTouchLayoutCommand = nil
    resetCommands()
    self.session = nil
  }

  func beginSession(
    generation: UInt64, preferences: MobilePreferences = .init(),
    target: StreamingLaunchTarget = .home
  ) {
    sessionGeneration = generation
    resetCommands()
    isGameHidden = false
    cancelPendingSelection()
    streamTarget = target
    cloudGame = nil
    resetCloudResources()
    savedRevision = nil
    do {
      let prepared = try presetSnapshot(target == .home ? preferences.selectedTouchBase : .standard)
      commit(prepared.layout, assets: prepared.assets,
             selection: target == .cloud ? .standard : .preferences)
    } catch {
      if let standard { commit(standard, assets: .empty, selection: .standard) }
      loadError = error.localizedDescription
    }
    if target == .home { rememberCustomSelection(effectiveSelection(preferences: preferences)) }
  }

  func setCloudGame(_ game: CloudLibraryGame, generation: UInt64) {
    guard streamTarget == .cloud, sessionGeneration == generation else { return }
    guard cloudGame?.productID != game.productID || cloudGame?.xboxTitleID != game.xboxTitleID
    else {
      return
    }
    let hadGame = cloudGame != nil
    cancelPendingSelection()
    cloudGame = game
    cloudScopeRevision &+= 1
    resetCloudResources()
    if hadGame, let standard { commit(standard, assets: .empty, selection: .standard) }
  }

  /// Cloud 先交付目录，下载闭包留给点选操作；成功包仅在当前会话复用。
  func loadCloudCatalog(
    client: any XboxTouchLayoutClient, serverRegion: String, locale: String,
    displayScale: Double, refresh: Bool = false,
    prepareAccess: @escaping TouchLayoutAccessProvider
  ) async {
    guard streamTarget == .cloud, let game = cloudGame, let generation = sessionGeneration else {
      return
    }
    let context = "\(game.productID):\(serverRegion):\(locale):\(displayScale)"
    if !refresh, cloudCatalog != nil, cloudCatalogContext == context { return }
    if pendingSelection?.isGameSelection == true { cancelPendingSelection() }
    cloudCatalogRevision &+= 1
    let request = cloudCatalogRevision
    cloudCatalogLoading = true
    cloudCatalogFailure = nil
    defer { if request == cloudCatalogRevision { cloudCatalogLoading = false } }
    do {
      let catalog = try await client.catalog(
        game: game, serverRegion: serverRegion, refresh: refresh, prepareAccess: prepareAccess)
      try Task.checkCancellation()
      guard request == cloudCatalogRevision, generation == sessionGeneration,
        cloudGame?.productID == game.productID
      else { return }
      let previous = cloudCatalog?.bundles ?? []
      cloudDownloadedBundles = cloudDownloadedBundles.filter { id, _ in
        context == cloudCatalogContext
          && catalog.bundles.contains { current in
            current.id == id
              && previous.contains {
                $0.id == id && $0.tabVersion == current.tabVersion
                  && $0.manifestVersion == current.manifestVersion
                  && $0.layoutVersion == current.layoutVersion
              }
          }
      }
      cloudBundleStates = cloudBundleStates.filter { cloudDownloadedBundles[$0.key] != nil }
      cloudCatalog = catalog
      cloudCatalogContext = context
      cloudDownloadFailures = [:]
      cloudDownload = { bundleID in
        try await client.download(
          titleID: catalog.titleID, bundleID: bundleID, game: game, locale: locale,
          displayScale: displayScale, prepareAccess: prepareAccess)
      }
      startCommands()
    } catch {
      guard request == cloudCatalogRevision, generation == sessionGeneration,
        !Task.isCancelled
      else { return }
      cloudCatalogFailure = SectionRequestFailure(error: error)
    }
  }

  private func resetCloudResources() {
    favoriteRestoreAttempted = false
    localCloudBundles = [:]
    activeCloudBundleID = nil
    cloudCatalogRevision &+= 1
    cloudCatalog = nil
    cloudCatalogLoading = false
    cloudCatalogFailure = nil
    cloudDownloadFailures = [:]
    cloudDownloadedBundles = [:]
    cloudCatalogContext = nil
    cloudDownload = nil
    recentGameSelection = nil
    cloudBundleStates = [:]
    resetCommands()
  }

  func endSession() {
    sessionGeneration = nil
    cancelPendingSelection()
    cloudGame = nil
    resetCloudResources()
    input.cancelAll(reason: "touchLayoutSessionEnded")
    session?.releaseTouches()
    selection = .preferences
    savedRevision = nil
    assets = .empty
    isGameHidden = false
  }

  func surfaceClosed() {
    input.cancelAll(reason: "streamLayoutSurfaceClosed")
    session?.releaseTouches()
  }

  func saveCurrentGameLayout(library: SavedTouchLayoutsStore) async throws -> XboxSavedTouchLayout {
    guard case .gameLayout(let bundleID, let layoutID) = selection,
      let bundle = cloudDownloadedBundles[bundleID], let game = cloudGame
    else {
      throw TouchLayoutError.invalid("当前游戏布局暂缺")
    }
    let generation = sessionGeneration
    let request = selectionRevision
    let snapshot = try await bundle.preview(layoutID: layoutID)
    let prepared = try await PreparedTouchLayout.prepare(snapshot)
    try await library.save(bundle: bundle, prepared: prepared)
    guard generation == sessionGeneration, request == selectionRevision,
      let item = library.layouts.first(where: {
        $0.matches(game) && $0.layoutId == layoutID && $0.bundleVersion == bundle.version
          && $0.bundleId
            == (GameTouchLayoutSource.identify(bundleID) == .community
              ? "community:better-xcloud" : bundleID)
      })
    else { throw StreamingRuntimeError.superseded }
    return item
  }

  func restoreGameFavorite(preferences: MobilePreferences, library: SavedTouchLayoutsStore) async {
    guard streamTarget == .cloud, let game = cloudGame, library.hasLoadedLayouts,
      !favoriteRestoreAttempted, selection == .standard, pendingSelection == nil
    else { return }
    favoriteRestoreAttempted = true
    guard let titleID = game.xboxTitleID,
      let item = preferences.favoriteTouchLayout(for: titleID, in: library.layouts)
    else { return }
    _ = await select(.saved(item.id), library: library, preferences: preferences)
  }

  func displayName(
    for choice: TouchLayoutSelection, preferences: MobilePreferences,
    library: SavedTouchLayoutsStore, locale: Locale = .current
  ) -> String {
    switch choice {
    case .preferences:
      return preferences.selectedTouchTemplate?.name
        ?? appLocalizedString(preferences.selectedTouchBase.title, locale: locale)
    case .preset(let base): return appLocalizedString(base.title, locale: locale)
    case .template(let id):
      return preferences.touchLayoutTemplates.first { $0.id == id }?.name ?? "个人布局"
    case .saved(let id): return library.layouts.first { $0.id == id }?.layoutName ?? "游戏布局"
    case .gameLayout(let bundleID, let layoutID):
      return cloudDownloadedBundles[bundleID]?.choices.first { $0.id == layoutID }?.name ?? "游戏布局"
    case .gameBundle(let id): return GameTouchLayoutSource.identify(id).title
    }
  }

  func effectiveSelection(preferences: MobilePreferences) -> TouchLayoutSelection {
    if selection == .preferences {
      return preferences.selectedTouchTemplate.map { .template($0.id) }
        ?? .preset(preferences.selectedTouchBase)
    }
    return selection
  }

  func restoreRecentSelection(preferences: MobilePreferences) {
    recentCustomSelection = TouchLayoutSelection.fromPersistentID(
      preferences.recentCustomTouchLayoutID)
  }

  func mostRecentCustomSelection(
    preferences: MobilePreferences, library: SavedTouchLayoutsStore
  ) -> TouchLayoutSelection? {
    if streamTarget == .cloud {
      return recentGameSelection.flatMap {
        isAvailable($0, preferences: preferences, library: library) ? $0 : nil
      }
    }
    if let recentCustomSelection,
      isAvailable(recentCustomSelection, preferences: preferences, library: library)
    {
      return recentCustomSelection
    }
    if let saved = library.layouts.filter({ $0.lastUsedAtMs > 0 && library.isAvailable($0.id) })
      .max(by: { $0.lastUsedAtMs < $1.lastUsedAtMs })
    {
      return .saved(saved.id)
    }
    return preferences.selectedTouchTemplate.map { .template($0.id) }
      ?? TouchLayoutSelection.fromPersistentID(preferences.selectedTouchBase.id)
  }

  func nextQuickSelection(
    preferences: MobilePreferences, library: SavedTouchLayoutsStore
  ) -> TouchLayoutSelection? {
    // 准备阶段再次点击时，按待应用项循环，立即取消旧加载并切回标准。
    let current = pendingSelection ?? effectiveSelection(preferences: preferences)
    return current == .standard
      ? mostRecentCustomSelection(preferences: preferences, library: library) : .standard
  }

  private func isAvailable(
    _ choice: TouchLayoutSelection, preferences: MobilePreferences,
    library: SavedTouchLayoutsStore
  ) -> Bool {
    switch choice {
    case .template(let id): preferences.touchLayoutTemplates.contains { $0.id == id }
    case .preset: true
    case .saved(let id):
      library.isAvailable(id)
        && (streamTarget == .home
          || library.layouts.first(where: { $0.id == id }).map { item in
            cloudGame.map { item.matches($0) } ?? false
          } == true)
    case .gameLayout(let bundleID, let layoutID):
      streamTarget == .cloud
        && cloudLayoutChoices.contains {
          $0.bundleID == bundleID && $0.choice.id == layoutID
        }
    case .gameBundle: false
    case .preferences: false
    }
  }

  func configuration(
    preferences: MobilePreferences, orientation: TouchLayoutOrientation
  ) -> TouchLayoutConfiguration {
    if selection == .preferences { return preferences.touchConfiguration(for: orientation) }
    if case .template(let id) = selection,
      let template = preferences.touchLayoutTemplates.first(where: { $0.id == id })
    {
      return .init(
        identity: id, positions: template.positions(for: orientation),
        scale: template.appearance.scale, base: template.base)
    }
    let appearance: TouchLayoutAppearance
    if case .saved(let id) = selection {
      appearance = preferences.savedTouchAppearance(for: id)
    } else {
      appearance = .init(opacity: preferences.touchOpacity, scale: preferences.touchScale)
    }
    let base = input.layout?.base ?? .standard
    return .init(identity: savedRevision ?? base.id, scale: appearance.scale, base: base)
  }

  func opacity(preferences: MobilePreferences) -> Double {
    if selection == .preferences { return preferences.selectedTouchAppearance.opacity }
    if case .template(let id) = selection,
      let template = preferences.touchLayoutTemplates.first(where: { $0.id == id })
    {
      return template.appearance.opacity
    }
    if case .saved(let id) = selection { return preferences.savedTouchAppearance(for: id).opacity }
    return preferences.touchOpacity
  }

  @discardableResult
  func select(
    _ next: TouchLayoutSelection, library: SavedTouchLayoutsStore,
    preferences: MobilePreferences
  ) async -> Bool {
    guard
      streamTarget == .cloud
        ? (next.isGameSelection || isAvailable(next, preferences: preferences, library: library))
        : !next.isGameSelection
    else {
      loadError = "请选择当前会话的布局"
      return false
    }
    if streamTarget == .cloud { favoriteRestoreAttempted = true }
    selectionRevision &+= 1
    let request = selectionRevision
    let generation = sessionGeneration
    let catalogRevision = cloudCatalogRevision
    guard generation != nil else { return false }
    pendingSelection = next
    loadError = nil
    let startedAt = Date()
    trace("touchLayoutPrepareStarted", source: next.source, revision: request)
    do {
      var prepared: PreparedTouchLayout
      var localBundle: SavedTouchLayoutBundle?
      var item: XboxSavedTouchLayout?
      var appliedSelection = next
      var resourceRevision: String?
      switch next {
      case .saved(let id):
        guard let saved = library.layouts.first(where: { $0.id == id }) else {
          throw TouchLayoutError.invalid("已保存布局暂缺")
        }
        item = saved
        prepared = try await library.load(saved)
        if streamTarget == .cloud {
          let items = library.layouts.filter {
            $0.xboxTitleId == saved.xboxTitleId && $0.bundleId == saved.bundleId
              && $0.bundleVersion == saved.bundleVersion && library.isAvailable($0.id)
          }
          localBundle = SavedTouchLayoutBundle(items: items, client: library.client)
          if case .gameLayout(let sourceID, _) = selection,
            (GameTouchLayoutSource.identify(sourceID) == .community
              ? "community:better-xcloud" : sourceID) == saved.bundleId,
            let state = cloudBundleStates[sourceID]
          {
            cloudBundleStates[saved.localBundleID] = state
          }
          prepared = try applyingState(to: prepared, bundleID: saved.localBundleID)
        }
      case .template(let id):
        guard let template = preferences.touchLayoutTemplates.first(where: { $0.id == id }) else {
          throw TouchLayoutError.invalid("自定义模板已删除")
        }
        prepared = try presetSnapshot(template.base)
      case .preset(let base):
        prepared = try presetSnapshot(base)
      case .preferences:
        prepared = try presetSnapshot(preferences.selectedTouchBase)
      case .gameBundle(let bundleID), .gameLayout(let bundleID, _):
        let bundle = try await loadCloudBundle(
          bundleID, request: request, generation: generation, catalogRevision: catalogRevision)
        let layoutID: String
        if case .gameLayout(_, let requestedID) = next {
          layoutID = requestedID
        } else {
          guard
            let initial = bundle.choices.first(where: { $0.isDefault })
              ?? bundle.choices.first
          else {
            throw TouchLayoutError.invalid("布局包中暂无可用布局")
          }
          layoutID = initial.id
        }
        let snapshot = try await bundle.preview(layoutID: layoutID)
        prepared = try applyingState(
          to: await PreparedTouchLayout.prepare(snapshot), bundleID: bundleID)
        guard prepared.layout.report.isRunnable else {
          throw TouchLayoutError.invalid("此布局的操作能力等待适配")
        }
        appliedSelection = .gameLayout(bundleID: bundleID, layoutID: layoutID)
        resourceRevision = bundle.version + ":" + layoutID
      }
      try Task.checkCancellation()
      guard request == selectionRevision, generation == sessionGeneration,
        !next.isGameSelection || catalogRevision == cloudCatalogRevision,
        item.map({ library.isAvailable($0.id, revision: $0.revision) }) ?? true
      else { return false }
      if let localBundle, let item {
        localCloudBundles[item.localBundleID] = localBundle
        activeCloudBundleID = item.localBundleID
      } else if case .gameLayout(let bundleID, _) = appliedSelection {
        activeCloudBundleID = bundleID
      }
      savedRevision = resourceRevision ?? item?.revision
      commit(prepared.layout, assets: prepared.assets, selection: appliedSelection)
      if streamTarget == .cloud {
        if appliedSelection != .standard { recentGameSelection = appliedSelection }
      } else {
        rememberCustomSelection(effectiveSelection(preferences: preferences))
      }
      pendingSelection = nil
      trace(
        "touchLayoutApplied", source: next.source, revision: request, startedAt: startedAt)
      if streamTarget == .cloud { startCommands() }
      if let item { await library.markUsed(item.id) }
      return request == selectionRevision && generation == sessionGeneration
    } catch {
      guard request == selectionRevision, generation == sessionGeneration,
        !next.isGameSelection || catalogRevision == cloudCatalogRevision
      else {
        return false
      }
      pendingSelection = nil
      if !Task.isCancelled {
        loadError = CloudLibraryDiagnostics.safeError(error)
        if case .gameBundle(let id) = next, cloudDownloadedBundles[id] == nil {
          cloudDownloadFailures[id] = SectionRequestFailure(error: error)
        }
        trace(
          "touchLayoutPrepareFailed", source: next.source, revision: request,
          startedAt: startedAt)
      }
      return false
    }
  }

  private func loadCloudBundle(
    _ id: String, request: UInt64, generation: UInt64?, catalogRevision: UInt64
  ) async throws -> any OfficialTouchBundleProviding {
    if streamTarget == .cloud, let local = localCloudBundles[id] { return local }
    guard streamTarget == .cloud, cloudCatalog?.bundles.contains(where: { $0.id == id }) == true,
      let download = cloudDownload
    else { throw TouchLayoutError.invalid("当前游戏的布局来源暂缺") }
    if let cached = cloudDownloadedBundles[id] { return cached }
    let bundle = try await download(id)
    try Task.checkCancellation()
    guard request == selectionRevision, generation == sessionGeneration,
      catalogRevision == cloudCatalogRevision
    else { throw StreamingRuntimeError.superseded }
    cloudDownloadedBundles[id] = bundle
    cloudDownloadFailures[id] = nil
    return bundle
  }

  func cancelPendingSelection() {
    selectionRevision &+= 1
    pendingSelection = nil
  }

  func prepareForDeletion(_ id: String) throws {
    localCloudBundles = localCloudBundles.compactMapValues { bundle in
      let items = bundle.items.filter { $0.id != id }
      return items.isEmpty ? nil : SavedTouchLayoutBundle(items: items, client: bundle.client)
    }
    if recentGameSelection == .saved(id) { recentGameSelection = nil }
    if recentCustomSelection == .saved(id) {
      recentCustomSelection = nil
      onRecentSelectionChanged?(nil)
    }
    if pendingSelection == .saved(id) { cancelPendingSelection() }
    guard selection == .saved(id) else { return }
    let prepared = try standardSnapshot()
    cancelPendingSelection()
    savedRevision = nil
    commit(prepared.layout, assets: .empty, selection: .standard)
  }

  func reconcile(preferences: MobilePreferences, library: SavedTouchLayoutsStore) {
    if let recentCustomSelection,
      isConfirmedUnavailable(recentCustomSelection, preferences: preferences, library: library)
    {
      self.recentCustomSelection = nil
      onRecentSelectionChanged?(nil)
    }
    let invalid = isConfirmedUnavailable(
      selection, preferences: preferences, library: library, revision: savedRevision)
    guard invalid, let standard else { return }
    cancelPendingSelection()
    savedRevision = nil
    commit(standard, assets: .empty, selection: .standard)
  }

  private func isConfirmedUnavailable(
    _ choice: TouchLayoutSelection, preferences: MobilePreferences,
    library: SavedTouchLayoutsStore, revision: String? = nil
  ) -> Bool {
    // 首次本机读取成功后，列表才具有删除与缺失判断的权威。
    switch choice {
    case .saved(let id): library.hasLoadedLayouts && !library.isAvailable(id, revision: revision)
    case .template(let id): !preferences.touchLayoutTemplates.contains { $0.id == id }
    case .gameBundle, .gameLayout: streamTarget != .cloud
    case .preset, .preferences: false
    }
  }

  private func standardSnapshot() throws -> PreparedTouchLayout {
    guard let standard else { throw TouchLayoutError.invalid("通用布局资源暂缺") }
    return PreparedTouchLayout(layout: standard, assets: .empty)
  }

  private func presetSnapshot(_ base: TouchLayoutBase) throws -> PreparedTouchLayout {
    if base == .standard { return try standardSnapshot() }
    return PreparedTouchLayout(layout: try TouchLayoutCatalog.preset(base), assets: .empty)
  }

  private func rememberCustomSelection(_ choice: TouchLayoutSelection) {
    guard let id = choice.persistentID else { return }
    recentCustomSelection = choice
    onRecentSelectionChanged?(id)
  }

  private func commit(
    _ layout: TouchLayout, assets: TouchLayoutAssets, selection: TouchLayoutSelection
  ) {
    switch selection {
    case .saved, .gameBundle, .gameLayout: break
    default: activeCloudBundleID = nil
    }
    // 资源已准备完成；旧触点、sticky、toggle 和 layer 经同一输出出口释放。
    input.cancelAll(reason: "touchLayoutReplaced")
    session?.releaseTouchesForLayoutChange()
    input.setConfiguration(nil)
    self.assets = assets
    input.load(layout)
    self.selection = selection
    isGameHidden = false
    rememberState(layout)
    loadError = nil
  }

  private func resetCommands() {
    commandEpoch &+= 1
    commandTask?.cancel()
    commandTask = nil
    pendingCommands.removeAll()
  }

  /// 命令按接收顺序处理，包下载期间的状态补丁也受同一个队列预算约束。
  func receive(_ command: XboxStreamTouchLayoutCommand) {
    guard sessionGeneration != nil, streamTarget == .cloud, pendingCommands.count < 32 else {
      return
    }
    pendingCommands.append(command)
    startCommands()
  }

  private func startCommands() {
    guard commandTask == nil, !pendingCommands.isEmpty else { return }
    // show 可早于目录返回；本机常用包或远端目录就绪后继续消费。
    if cloudCatalog == nil, activeCloudBundleID == nil,
      pendingCommands.first?.kind.hasPrefix("show") == true
    {
      return
    }
    let epoch = commandEpoch
    commandTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { if epoch == self.commandEpoch { self.commandTask = nil } }
      while epoch == self.commandEpoch, !Task.isCancelled, !self.pendingCommands.isEmpty {
        let command = self.pendingCommands.removeFirst()
        await self.apply(command)
      }
    }
  }

  private func applyingState(to prepared: PreparedTouchLayout, bundleID: String) throws
    -> PreparedTouchLayout
  {
    guard let state = cloudBundleStates[bundleID], let source = prepared.layout.runtimeDocument
    else { return prepared }
    let layout = try TouchLayoutNormalizer.decode(
      Data(source.utf8), defaultID: prepared.id,
      availableAssets: prepared.layout.availableAssets, stateJSON: state,
      format: prepared.layout.report.format
    ).first!
    return PreparedTouchLayout(layout: layout, assets: prepared.assets)
  }

  private func rememberState(_ layout: TouchLayout) {
    guard let bundleID = activeCloudBundleID, let source = layout.runtimeDocument,
      let document = try? JSONDecoder().decode(TouchJSON.self, from: Data(source.utf8)),
      let state = document["_xbxrcRuntime"]?["context"]?["state"]
    else { return }
    cloudBundleStates[bundleID] = try? state.encodedJSON()
  }

  func apply(_ command: XboxStreamTouchLayoutCommand) async {
    let epoch = commandEpoch
    let generation = sessionGeneration
    guard generation != nil, streamTarget == .cloud else { return }
    do {
      let patch: String?
      if let encoded = command.patchBase64 {
        guard encoded.utf8.count <= 90 * 1024, let data = Data(base64Encoded: encoded),
          data.count <= 64 * 1024, let text = String(data: data, encoding: .utf8)
        else {
          throw TouchLayoutError.invalid("游戏状态补丁格式无效")
        }
        patch = text
      } else {
        patch = nil
      }
      switch command.kind {
      case "hide":
        cancelPendingSelection()
        input.cancelAll(reason: "gameTouchLayoutHidden")
        session?.releaseTouchesForLayoutChange()
        isGameHidden = true
      case "patchstate":
        guard let layout = input.layout, let source = layout.runtimeDocument, let patch else {
          return
        }
        var updated = try TouchLayoutNormalizer.decode(
          Data(source.utf8), defaultID: layout.id,
          availableAssets: layout.availableAssets, patchJSON: patch
        ).first!
        guard updated.report.isRunnable else { throw TouchLayoutError.invalid("状态更新后的布局能力等待适配") }
        updated.base = layout.base
        input.updateLayout(updated)
        rememberState(updated)
      case "showlayout", "showlayoutv2", "showtitledefault":
        let bundleID: String
        if let id = activeCloudBundleID {
          bundleID = id
        } else if case .gameLayout(let id, _) = selection {
          bundleID = id
        } else if case .gameLayout(let id, _) = recentGameSelection {
          bundleID = id
        } else if let id = cloudCatalog?.bundles.first(where: { $0.source == .official })?.id
          ?? cloudCatalog?.bundles.first?.id
        {
          bundleID = id
        } else {
          throw TouchLayoutError.invalid("当前游戏的布局目录暂缺")
        }
        cancelPendingSelection()
        let request = selectionRevision
        let revision = cloudCatalogRevision
        let bundle = try await loadCloudBundle(
          bundleID, request: request, generation: generation, catalogRevision: revision)
        let requestedID = command.kind == "showtitledefault" ? "" : command.layoutId ?? ""
        guard
          let choice = requestedID.isEmpty
            ? bundle.choices.first(where: { $0.isDefault }) ?? bundle.choices.first
            : bundle.choices.first(where: { $0.id == requestedID })
        else {
          throw TouchLayoutError.invalid("游戏请求的布局暂缺")
        }
        let snapshot = try await bundle.preview(layoutID: choice.id)
        var prepared = try applyingState(
          to: await PreparedTouchLayout.prepare(snapshot), bundleID: bundleID)
        if let patch, let source = prepared.layout.runtimeDocument {
          let updated = try TouchLayoutNormalizer.decode(
            Data(source.utf8), defaultID: choice.id,
            availableAssets: prepared.layout.availableAssets, patchJSON: patch
          ).first!
          prepared = PreparedTouchLayout(layout: updated, assets: prepared.assets)
        }
        guard epoch == commandEpoch, generation == sessionGeneration, request == selectionRevision,
          revision == cloudCatalogRevision, !Task.isCancelled
        else { return }
        guard prepared.layout.report.isRunnable else {
          throw TouchLayoutError.invalid("游戏请求的布局能力等待适配")
        }
        let localItem = localCloudBundles[bundleID]?.items.first { $0.layoutId == choice.id }
        savedRevision = localItem?.revision ?? bundle.version + ":" + choice.id
        activeCloudBundleID = bundleID
        let next =
          localItem.map { TouchLayoutSelection.saved($0.id) }
          ?? .gameLayout(bundleID: bundleID, layoutID: choice.id)
        commit(prepared.layout, assets: prepared.assets, selection: next)
        recentGameSelection = next
      default: return
      }
      loadError = nil
      trace("touchLayoutCommandApplied", source: command.kind, revision: selectionRevision)
    } catch {
      guard epoch == commandEpoch, generation == sessionGeneration, !Task.isCancelled else {
        return
      }
      loadError = CloudLibraryDiagnostics.safeError(error)
      trace("touchLayoutCommandFailed", source: command.kind, revision: selectionRevision)
    }
  }

  private func trace(_ event: String, source: String, revision: UInt64, startedAt: Date? = nil) {
    var payload: [String: IOSRuntimeTraceValue] = [
      "source": .string(source), "selectionRevision": .integer(Int64(clamping: revision)),
      "sessionGeneration": sessionGeneration.map { .integer(Int64(clamping: $0)) } ?? .null,
    ]
    if let startedAt {
      payload["elapsedMs"] = .integer(
        Int64(CloudLibraryDiagnostics.elapsedMilliseconds(since: startedAt)))
      payload["neutral"] = .bool(input.gamepad == .neutral && input.activeLayers.isEmpty)
    }
    IOSRuntimeTrace.event(
      domain: "touch-layout", event: event, payload: payload, dimension: .input,
      importance: .key)
  }
}
