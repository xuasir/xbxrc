import SwiftUI

enum SettingsRoute: String, AppSecondaryRoute, Sendable {
  case general, streaming, connection, diagnostics, about
  var title: String {
    switch self {
    case .general: "通用"
    case .streaming: "串流体验"
    case .connection: "连接与主机"
    case .diagnostics: "高级诊断"
    case .about: "关于"
    }
  }
  var icon: AppIcon {
    switch self {
    case .general: .paintbrush
    case .streaming: .video
    case .connection: .network
    case .diagnostics: .pulse
    case .about: .info
    }
  }
  var subtitle: String {
    switch self {
    case .general: "外观 · 语言 · 启动页 · 反馈"
    case .streaming: "画面 · 音频 · 高级码率"
    case .connection: "地区 · 服务器 · 网络"
    case .diagnostics: "录制 · 导出 · 清理"
    case .about: "版本与许可"
    }
  }
}

struct SettingsSearchItem: Identifiable, Equatable, Sendable {
  let id: String
  let title: String
  let route: SettingsRoute
  let keywords: [String]
}

/// 跨分组本地设置检索索引（对齐 PC Setting.vue 本地过滤能力）。
enum SettingsSearchCatalog {
  static let allItems: [SettingsSearchItem] = [
    .init(id: "appearance", title: "应用外观", route: .general, keywords: ["外观", "主题", "暗色", "浅色", "dark", "light", "theme"]),
    .init(id: "appIcon", title: "应用图标", route: .general, keywords: ["图标", "icon"]),
    .init(id: "language", title: "应用语言", route: .general, keywords: ["语言", "中文", "english", "locale", "language"]),
    .init(id: "startupPage", title: "启动默认页面", route: .general, keywords: ["启动", "默认页", "主机", "云游戏", "startup"]),
    .init(id: "feedback", title: "操作触觉与音效", route: .general, keywords: ["触觉", "震动", "音效", "haptics", "audio", "feedback"]),
    .init(id: "ephemeralLogin", title: "临时登录会话", route: .general, keywords: ["登录", "会话", "cookie", "login", "ephemeral"]),
    .init(id: "keepAwake", title: "串流时保持屏幕常亮", route: .general, keywords: ["屏幕", "常亮", "休眠", "awake", "screen"]),
    .init(id: "resolution", title: "云游戏与主机分辨率", route: .streaming, keywords: ["分辨率", "720p", "1080p", "1440p", "resolution"]),
    .init(id: "preventDrop", title: "防止分辨率下降", route: .streaming, keywords: ["分辨率", "降档", "prevent", "drop"]),
    .init(
        id: "picture", title: "画面比例与画面调节", route: .streaming,
        keywords: [
            "画面", "锐化", "超分辨率", "去色带", "帧生成", "插帧", "色彩", "亮度", "对比度",
            "debanding", "frame generation", "frame interpolation", "saturation", "sharpness",
        ]),
    .init(id: "startMuted", title: "以静音开始", route: .streaming, keywords: ["静音", "音频", "mute", "audio"]),
    .init(id: "perfOverlay", title: "紧凑性能显示", route: .streaming, keywords: ["性能", "帧率", "fps", "hud", "overlay"]),
    .init(id: "codecBitrate", title: "视频质量档位与码率上限", route: .streaming, keywords: ["码率", "编码", "bitrate", "codec", "mbps", "kbps"]),
    .init(id: "authRegion", title: "授权地区", route: .connection, keywords: ["地区", "授权", "region", "xcloud"]),
    .init(id: "serverRegion", title: "串流服务器与游戏语言", route: .connection, keywords: ["服务器", "节点", "游戏语言", "server", "locale"]),
    .init(id: "catalogMarket", title: "云游戏目录市场与语言", route: .connection, keywords: ["目录", "市场", "market", "catalog"]),
    .init(id: "powerOn", title: "连接时唤醒主机", route: .connection, keywords: ["唤醒", "开机", "主机", "wake", "power"]),
    .init(id: "ipv6Turn", title: "IPv6 与 TURN 中继", route: .connection, keywords: ["ipv6", "turn", "中继", "网络", "network"]),
    .init(id: "diagnostics", title: "诊断录制与日志导出", route: .diagnostics, keywords: ["诊断", "日志", "trace", "export", "log"]),
    .init(id: "about", title: "版本与开源许可", route: .about, keywords: ["关于", "版本", "许可", "about", "version"]),
  ]

  static func search(_ query: String, locale: Locale = .current) -> [SettingsSearchItem] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    return allItems.filter { item in
      let localizedTitle = appLocalizedString(item.title, locale: locale)
      let localizedRoute = appLocalizedString(item.route.title, locale: locale)
      return item.title.localizedCaseInsensitiveContains(trimmed)
        || localizedTitle.localizedCaseInsensitiveContains(trimmed)
        || item.route.title.localizedCaseInsensitiveContains(trimmed)
        || localizedRoute.localizedCaseInsensitiveContains(trimmed)
        || item.keywords.contains(where: { $0.localizedCaseInsensitiveContains(trimmed) })
    }
  }
}

struct SettingsRootView: View {
  @Environment(\.locale) private var locale
  @State private var selection: SettingsRoute?
  @State private var traceProfile = IOSRuntimeTrace.currentProfile
  @State private var searchQuery = ""

  private var searchResults: [SettingsSearchItem] {
    SettingsSearchCatalog.search(searchQuery, locale: locale)
  }

  var body: some View {
    AdaptiveSectionNavigation(title: "设置", selection: $selection, compactRows: true) {
      VStack(alignment: .leading, spacing: 12) {
        AppContentSearch(text: $searchQuery, prompt: "搜索设置")
          .accessibilityIdentifier("settings-search")
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          if searchResults.isEmpty {
            Text("没有匹配的设置项")
              .appFont(.bodySmall)
              .foregroundStyle(AppThemePalette.textSecondary)
              .padding(.vertical, 8)
              .accessibilityIdentifier("settings-search-empty")
          } else {
            VStack(spacing: 8) {
              ForEach(searchResults) { item in
                Button {
                  selection = item.route
                } label: {
                  HStack(spacing: 12) {
                    AppIconView(item.route.icon, size: 20)
                      .foregroundStyle(AppThemePalette.brandAccent)
                    VStack(alignment: .leading, spacing: 2) {
                      Text(LocalizedStringKey(item.title))
                        .appFont(.body, weight: .semibold)
                        .foregroundStyle(AppThemePalette.textPrimary)
                      Text(LocalizedStringKey(item.route.title))
                        .appFont(.caption)
                        .foregroundStyle(AppThemePalette.textSecondary)
                    }
                    Spacer(minLength: 8)
                    AppIconView(.chevron, size: 14)
                      .foregroundStyle(AppThemePalette.textSecondary)
                  }
                  .padding(.horizontal, 14)
                  .padding(.vertical, 10)
                  .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                  .appSurface(radius: AppLayoutPolicy.cardRadius)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings-search-result-\(item.id)")
              }
            }
          }
        } else {
          Text("应用偏好").appFont(.section, weight: .semibold)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    } detail: { route in
      switch route {
      case .general: GeneralSettingsView()
      case .streaming: StreamingExperienceSettingsView()
      case .connection: ConnectionSettingsView()
      case .diagnostics: DiagnosticsSettingsView(traceProfile: $traceProfile)
      case .about: AboutSettingsView()
      }
    }
  }
}
struct GeneralSettingsView: View {
  @EnvironmentObject private var settings: AppSettingsStore
  var body: some View {
    AppSettingsForm {
      Section("外观") {
        AppSettingsPicker(
          "应用外观", selection: $settings.appearanceMode,
          selectedTitle: settings.appearanceMode.title
        ) {
          ForEach(AppAppearanceMode.allCases) {
            Text(LocalizedStringKey($0.title)).tag($0)
          }
        }
        .appSettingsEffect(.instant)
        AppSettingsNavigationLink("应用图标", destination: AppearanceSettingsView())
        AppSettingsPicker(
          "应用语言", selection: $settings.mobile.appLanguage,
          selectedTitle: settings.mobile.appLanguage.title
        ) {
          ForEach(MobileAppLanguage.allCases) {
            Text(LocalizedStringKey($0.title)).tag($0)
          }
        }
        .appSettingsEffect(.instant)
      }
      Section("启动") {
        AppSettingsPicker(
          "启动默认页面", selection: $settings.mobile.startupPage,
          selectedTitle: settings.mobile.startupPage.title
        ) {
          ForEach(MobileStartupPage.allCases) {
            Text(LocalizedStringKey($0.title)).tag($0)
          }
        }
        .appSettingsEffect(.nextLaunch)
        .appSettingsHint("决定重新打开应用时默认进入的页面", identifier: "general-startup")
      }
      Section("操作反馈") {
        AppSettingsToggle("操作触觉", isOn: $settings.mobile.uiHaptics)
          .appSettingsEffect(.instant)
        AppSettingsToggle("操作音效", isOn: $settings.mobile.uiAudio)
          .appSettingsEffect(.instant)
        let hasAnyFeedback = settings.mobile.uiHaptics || settings.mobile.uiAudio
        AppSettingsActionButton("试听操作反馈") {
          MobileInteractionFeedback.play(settings.mobile)
        }
        .disabled(!hasAnyFeedback)
        .appSettingsHint(
          hasAnyFeedback ? "立即播放当前触觉与音效设置" : "开启操作触觉或操作音效后可试听",
          identifier: "general-feedback-preview")
      }
      Section("登录") {
        AppSettingsToggle("使用临时登录会话", isOn: $settings.usesEphemeralLoginSession)
          .appSettingsEffect(.nextLaunch)
          .appSettingsHint("使用独立无 Cookie 会话进行登录", identifier: "general-login")
      }
      Section("屏幕") {
        AppSettingsToggle("串流时保持屏幕常亮", isOn: $settings.mobile.keepScreenAwake)
          .appSettingsEffect(.instant)
          .appSettingsHint("退出串流后恢复自动锁定", identifier: "general-screen")
      }
    }
    .scrollContentBackground(.hidden).appThemeCanvas()
  }
}

struct StreamingExperienceSettingsView: View {
  @EnvironmentObject private var settings: AppSettingsStore
  @State private var showsAdvancedBitrate = false

  private var hasCustomBitrate: Bool {
    settings.homeBitrateMode == .custom || settings.cloudBitrateMode == .custom
      || settings.audioBitrateMode == .custom
  }

  var body: some View {
    AppSettingsForm {
      Section {
        AppSettingsPicker(
          "云游戏分辨率", selection: $settings.cloudResolution,
          selectedTitle: settings.cloudResolution.title
        ) {
          ForEach(StreamingResolutionOption.cloudChoices) {
            Text(LocalizedStringKey($0.title)).tag($0)
          }
        }
        .appSettingsEffect(.nextConnection)
        AppSettingsPicker(
          "主机串流分辨率", selection: $settings.homeResolution,
          selectedTitle: settings.homeResolution.title
        ) {
          ForEach(StreamingResolutionOption.homeChoices) {
            Text(LocalizedStringKey($0.title)).tag($0)
          }
        }
        .appSettingsEffect(.nextConnection)
        AppSettingsToggle("防止分辨率下降", isOn: $settings.mobile.preventResolutionDrops)
          .appSettingsEffect(.nextConnection)
          .appSettingsHint(
            "设备或网络压力较大时可能增加卡顿",
            identifier: "stream-adaptation")
      } header: {
        Text("画质")
      }
      Section {
        AppSettingsPicker(
          "初始画面", selection: $settings.mobile.videoFit,
          selectedTitle: MobileVideoFormat(rawValue: settings.mobile.videoFit)?.title
            ?? "完整显示"
        ) {
          ForEach(MobileVideoFormat.allCases) {
            Text(LocalizedStringKey($0.title)).tag($0.rawValue)
          }
        }
        .appSettingsEffect(.nextConnection)
        .appSettingsHint("游玩时可在控制菜单调整", identifier: "stream-playback")
        AppSettingsNavigationLink(
          "画面调节",
          destination: MobilePictureSettingsView(picture: $settings.mobile.picture))
        AppSettingsToggle("以静音开始", isOn: $settings.mobile.startMuted)
          .appSettingsEffect(.nextConnection)
          .appSettingsHint("静音可在串流菜单内切换，音量随系统按键调节", identifier: "stream-audio")
        AppSettingsToggle("紧凑性能显示", isOn: $settings.mobile.compactPerformanceOverlay)
          .appSettingsEffect(.instant)
      } header: {
        Text("播放")
      }
      // 对齐 PC Setting.vue：高级编码与码率上限默认折叠，减少日常设置噪音。
      Section {
        DisclosureGroup(isExpanded: $showsAdvancedBitrate) {
          VStack(alignment: .leading, spacing: 10) {
            AppSettingsPicker(
              "视频质量档位", selection: $settings.codecPreference,
              selectedTitle: settings.codecPreference.title
            ) {
              ForEach(StreamingCodecOption.allCases) {
                Text(LocalizedStringKey($0.title)).tag($0)
              }
            }
            .appSurface(radius: AppLayoutPolicy.rowRadius)
            AppSettingsPicker(
              "主机视频码率", selection: $settings.homeBitrateMode,
              selectedTitle: settings.homeBitrateMode.title
            ) {
              ForEach(StreamingBitrateMode.allCases) {
                Text(LocalizedStringKey($0.title)).tag($0)
              }
            }
            .appSurface(radius: AppLayoutPolicy.rowRadius)
            if settings.homeBitrateMode == .custom {
              MobileIntegerSetting(
                title: "主机码率上限", value: $settings.homeBitrateMbps,
                range: 0...200, unit: "Mb/s"
              )
              .padding(.horizontal, AppLayoutPolicy.rowInset)
              .padding(.vertical, 10)
              .appSurface(radius: AppLayoutPolicy.rowRadius)
            }
            AppSettingsPicker(
              "云游戏视频码率", selection: $settings.cloudBitrateMode,
              selectedTitle: settings.cloudBitrateMode.title
            ) {
              ForEach(StreamingBitrateMode.allCases) {
                Text(LocalizedStringKey($0.title)).tag($0)
              }
            }
            .appSurface(radius: AppLayoutPolicy.rowRadius)
            if settings.cloudBitrateMode == .custom {
              MobileIntegerSetting(
                title: "云游戏码率上限", value: $settings.cloudBitrateMbps,
                range: 0...200, unit: "Mb/s"
              )
              .padding(.horizontal, AppLayoutPolicy.rowInset)
              .padding(.vertical, 10)
              .appSurface(radius: AppLayoutPolicy.rowRadius)
            }
            AppSettingsPicker(
              "音频码率", selection: $settings.audioBitrateMode,
              selectedTitle: settings.audioBitrateMode.title
            ) {
              ForEach(StreamingBitrateMode.allCases) {
                Text(LocalizedStringKey($0.title)).tag($0)
              }
            }
            .appSurface(radius: AppLayoutPolicy.rowRadius)
            if settings.audioBitrateMode == .custom {
              MobileIntegerSetting(
                title: "音频码率上限", value: $settings.audioBitrateKbps,
                range: 0...200, unit: "kb/s"
              )
              .padding(.horizontal, AppLayoutPolicy.rowInset)
              .padding(.vertical, 10)
              .appSurface(radius: AppLayoutPolicy.rowRadius)
            }
            AppInlineHint("编码与码率上限在下次连接生效；0 为自动协商", identifier: "stream-bitrate")
              .padding(.horizontal, AppLayoutPolicy.rowInset)
              .padding(.top, 2)
          }
          .padding(.top, 10)
          .padding(.bottom, 8)
        } label: {
          HStack(spacing: 8) {
            Text("高级编码与码率")
              .appFont(.body, weight: .semibold)
              .foregroundStyle(AppThemePalette.textPrimary)
            Spacer(minLength: 8)
            if hasCustomBitrate {
              Text("已自定义")
                .appFont(.caption, weight: .medium)
                .foregroundStyle(AppThemePalette.brandAccent)
            }
          }
          .frame(minHeight: 44)
        }
        .tint(AppThemePalette.brandAccent)
        .padding(.horizontal, AppLayoutPolicy.rowInset)
        .padding(.vertical, 4)
        .appSurface(radius: AppLayoutPolicy.cardRadius)
        .appSettingsInformation(ownsPadding: true)
        .accessibilityIdentifier("settings-streaming-advanced")
      } header: {
        Text("高级")
      }
    }
    .scrollContentBackground(.hidden).appThemeCanvas()
  }
}

struct ConnectionSettingsView: View {
  @EnvironmentObject private var settings: AppSettingsStore
  @EnvironmentObject private var auth: AuthStore
  @EnvironmentObject private var cloud: CloudLibraryStore
  @State private var regions: [String] = []
  @State private var isApplying = false
  @State private var isLoadingRegions = false
  @State private var selectedRegion: CloudRegionPreset = .default
  @State private var message: String?
  @State private var showsAdvancedConnection = false
  private var hasPendingRegionChange: Bool { selectedRegion != settings.cloudRegionPreset }
  var body: some View {
    AppSettingsForm {
      Section {
        AppSettingsPicker(
          "授权地区", selection: $selectedRegion, selectedTitle: selectedRegion.title
        ) {
          ForEach(CloudRegionPreset.allCases) {
            Text(LocalizedStringKey($0.title)).tag($0)
          }
        }
        .disabled(isApplying)
        LabeledContent("云访问") {
          Text(
            LocalizedStringKey(
              MySettingsPresentation.cloudAccessStatus(
                for: auth.session.map { Int($0.appLevel) })))
        }.appSettingsInformation()
        AppSettingsActionButton(isApplying ? "正在应用…" : "应用授权地区") { applyRegion() }
          .disabled(isApplying || !hasPendingRegionChange)
          .appSettingsEffect(.nextAuthorization)
          .appSettingsHint(
            hasPendingRegionChange ? "地区已更改，点按「应用授权地区」后生效" : "用于云游戏服务准入地区",
            identifier: "connection-auth")
        if let message {
          Text(LocalizedStringKey(message))
            .appFont(.caption)
            .foregroundStyle(AppThemePalette.textSecondary)
            .appSettingsInformation()
            .accessibilityIdentifier("connection-status-message")
        }
      } header: {
        Text("云游戏授权")
      }
      Section {
        AppSettingsPicker(
          "串流服务器", selection: $settings.mobile.cloudServerRegion,
          selectedTitle: settings.mobile.cloudServerRegion == "auto"
            ? "自动选择" : settings.mobile.cloudServerRegion
        ) {
          Text("自动选择").tag("auto")
          ForEach(regionChoices, id: \.self) { Text($0).tag($0) }
        }
        .appSettingsEffect(.nextConnection)
        .appSettingsHint("当前账号可用区域", identifier: "connection-server")
        AppSettingsActionButton(isLoadingRegions ? "正在刷新服务器…" : "刷新可用服务器") {
          Task { await loadRegions(explicit: true) }
        }
        .disabled(isApplying || isLoadingRegions || !auth.isSignedIn)
        AppSettingsPicker(
          "游戏语言", selection: $settings.preferredGameLocale,
          selectedTitle: settings.preferredGameLanguageTitle
        ) {
          ForEach(PreferredGameLanguageCatalog.all) {
            Text(LocalizedStringKey($0.title)).tag($0.code)
          }
        }
        .appSettingsEffect(.nextConnection)
      } header: {
        Text("串流连接")
      }
      Section {
        AppSettingsPicker(
          "目录市场", selection: $settings.mobile.catalogMarket,
          selectedTitle: settings.mobile.catalogMarket
        ) {
          ForEach(MobilePreferences.markets, id: \.self) { Text($0).tag($0) }
        }
        AppSettingsPicker(
          "目录语言", selection: $settings.mobile.catalogLanguage,
          selectedTitle: PreferredGameLanguageCatalog.title(
            for: settings.mobile.catalogLanguage)
        ) {
          ForEach(PreferredGameLanguageCatalog.all.filter { !$0.code.isEmpty }) {
            Text(LocalizedStringKey($0.title)).tag($0.code)
          }
        }
        .appSettingsEffect(.nextConnection)
        .appSettingsHint("下次打开云游戏时生效", identifier: "connection-catalog")
      } header: {
        Text("云游戏目录")
      }
      Section {
        AppSettingsToggle("连接时唤醒主机", isOn: $settings.mobile.powerOn)
          .appSettingsEffect(.nextConnection)
          .appSettingsHint("主机需启用远程功能", identifier: "connection-power-on")
        AppSettingsToggle("优先 IPv6", isOn: $settings.preferIPv6)
          .appSettingsEffect(.nextConnection)
        AppSettingsToggle("主机串流允许 TURN 中继", isOn: $settings.homeTurnFallbackEnabled)
          .appSettingsEffect(.nextConnection)
          .appSettingsHint("直接连接失败时尝试中继", identifier: "connection-network")
      } header: {
        Text("网络与主机")
      }
      Section("高级连接") {
        DisclosureGroup(isExpanded: $showsAdvancedConnection) {
          AppSettingsNavigationLink("自定义 TURN 中继", destination: MobileTurnSettingsView())
            .appSurface(radius: AppLayoutPolicy.rowRadius)
            .padding(.top, 8)
            .padding(.bottom, 8)
        } label: {
          Text("中继服务器配置")
            .appFont(.body, weight: .semibold)
            .foregroundStyle(AppThemePalette.textPrimary)
            .frame(minHeight: 44)
        }
        .tint(AppThemePalette.brandAccent)
        .padding(.horizontal, AppLayoutPolicy.rowInset)
        .padding(.vertical, 4)
        .appSurface(radius: AppLayoutPolicy.cardRadius)
        .appSettingsInformation(ownsPadding: true)
        .accessibilityIdentifier("settings-connection-advanced")
      }
    }
    .scrollContentBackground(.hidden).appThemeCanvas()
    .task {
      selectedRegion = settings.cloudRegionPreset
      await loadRegions()
    }
  }

  private var regionChoices: [String] {
    Array(
      Set(
        regions
          + (settings.mobile.cloudServerRegion == "auto"
            ? [] : [settings.mobile.cloudServerRegion]))
    )
    .sorted()
  }

  private func loadRegions(explicit: Bool = false) async {
    guard auth.isSignedIn, !isLoadingRegions else { return }
    isLoadingRegions = true
    if explicit { message = nil }
    defer { isLoadingRegions = false }
    let owner = auth.ownerGeneration
    do {
      let access = try await auth.prepareCloudAccess()
      defer { try? releaseStreamAccess(accessHandle: access.handle) }
      let result = try streamCloudRegions(accessHandle: access.handle)
      guard owner == auth.ownerGeneration, !Task.isCancelled else { return }
      regions = result
      if explicit { message = "可用服务器列表已更新" }
    } catch {
      guard owner == auth.ownerGeneration, !Task.isCancelled else { return }
      message = CloudLibraryDiagnostics.safeError(error)
    }
  }
  private func applyRegion() {
    guard !isApplying else { return }
    isApplying = true
    message = nil
    settings.setCloudRegionPreset(selectedRegion)
    Task {
      await cloud.clear()
      if auth.isSignedIn {
        let renewed = await auth.refreshForRegionChange()
        if renewed {
          await loadRegions()
        } else {
          message = auth.errorMessage ?? "授权刷新失败，请重试"
        }
      }
      isApplying = false
    }
  }
}
