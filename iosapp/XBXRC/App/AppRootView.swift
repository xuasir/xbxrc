import SwiftUI

/// 对齐 PC Play Xbox / XBXRC 品牌色板：黑曜石深色基底、冷白浅色基底、正宗 Xbox 绿主 CTA 与解耦强调色，全表面满足 WCAG 2.1 AA。
enum AppThemePaletteHex {
  static let brandDark: UInt32 = 0x007738
  static let brandLight: UInt32 = 0x007738
  static let brandPressedDark: UInt32 = 0x008746
  static let brandPressedLight: UInt32 = 0x008746
  static let brandAccentDark: UInt32 = 0x2BC24A
  static let brandAccentLight: UInt32 = 0x006E38
  static let canvasDark: UInt32 = 0x07090B
  static let canvasLight: UInt32 = 0xF8F9FB
  static let textPrimaryDark: UInt32 = 0xFFFFFF
  static let textPrimaryLight: UInt32 = 0x202329
  static let textSecondaryDark: UInt32 = 0xB9BEC6
  static let textSecondaryLight: UInt32 = 0x525963
  static let onBrandDark: UInt32 = 0xFFFFFF
  static let onBrandLight: UInt32 = 0xFFFFFF
  static let iconDark: UInt32 = 0xD7DBE0
  static let iconLight: UInt32 = 0x525963
  static let panelDark: UInt32 = 0x17191B
  static let panelLight: UInt32 = 0xFFFFFF
  static let filterTrackDark: UInt32 = 0x16191D
  static let filterTrackLight: UInt32 = 0xE8ECF0
  static let filterSelectionDark: UInt32 = 0x2B3038
  static let filterSelectionLight: UInt32 = 0xFFFFFF
  static let successDark: UInt32 = 0x73D9B2
  static let successLight: UInt32 = 0x006E38
  static let warningDark: UInt32 = 0xFDB900
  static let warningLight: UInt32 = 0x9A5B00
  static let dangerDark: UInt32 = 0xFF6B6B
  static let dangerLight: UInt32 = 0xC62828
  static let infoDark: UInt32 = 0x52AAFF
  static let infoLight: UInt32 = 0x005A9E
}

enum AppThemePalette {
  /// 主 CTA 实底专用（深浅模式统一正宗 Xbox Brand Green `#007738` + `#FFFFFF`）。
  static let brand = adaptive(
    dark: AppThemePaletteHex.brandDark, light: AppThemePaletteHex.brandLight)
  static let brandPressed = adaptive(
    dark: AppThemePaletteHex.brandPressedDark, light: AppThemePaletteHex.brandPressedLight)
  /// 文本、图标、下划线、进度条与勾选强调（对齐 PC `--brand-accent`）。
  static let brandAccent = adaptive(
    dark: AppThemePaletteHex.brandAccentDark, light: AppThemePaletteHex.brandAccentLight)
  static let canvas = adaptive(
    dark: AppThemePaletteHex.canvasDark, light: AppThemePaletteHex.canvasLight)
  static let textPrimary = adaptive(
    dark: AppThemePaletteHex.textPrimaryDark, light: AppThemePaletteHex.textPrimaryLight)
  static let textSecondary = adaptive(
    dark: AppThemePaletteHex.textSecondaryDark, light: AppThemePaletteHex.textSecondaryLight)
  static let onBrand = adaptive(
    dark: AppThemePaletteHex.onBrandDark, light: AppThemePaletteHex.onBrandLight)
  static let icon = adaptive(dark: AppThemePaletteHex.iconDark, light: AppThemePaletteHex.iconLight)
  static let panel = adaptive(
    dark: AppThemePaletteHex.panelDark, light: AppThemePaletteHex.panelLight)
  static let filterTrack = adaptive(
    dark: AppThemePaletteHex.filterTrackDark, light: AppThemePaletteHex.filterTrackLight)
  static let filterSelection = adaptive(
    dark: AppThemePaletteHex.filterSelectionDark, light: AppThemePaletteHex.filterSelectionLight)
  static let success = adaptive(
    dark: AppThemePaletteHex.successDark, light: AppThemePaletteHex.successLight)
  static let warning = adaptive(
    dark: AppThemePaletteHex.warningDark, light: AppThemePaletteHex.warningLight)
  static let danger = adaptive(
    dark: AppThemePaletteHex.dangerDark, light: AppThemePaletteHex.dangerLight)
  static let info = adaptive(dark: AppThemePaletteHex.infoDark, light: AppThemePaletteHex.infoLight)
  static let ambient = adaptive(dark: 0x566A57, light: 0x566A57)
  static let ambientAccent = adaptive(dark: 0x008746, light: 0x008746)
  static let ambientEdge = adaptive(dark: 0x007DB5, light: 0x007DB5)
  static let border = Color(
    uiColor: UIColor { traits in
      if traits.userInterfaceStyle == .dark {
        return UIColor(red: 155 / 255, green: 158 / 255, blue: 164 / 255, alpha: 0.17)
      }
      return UIColor(red: 15 / 255, green: 23 / 255, blue: 42 / 255, alpha: 0.08)
    })
  static let surfaceEdge = Color(
    uiColor: UIColor { traits in
      UIColor(white: 1, alpha: traits.userInterfaceStyle == .dark ? 0.06 : 0.80)
    })

  private static func adaptive(dark: UInt32, light: UInt32) -> Color {
    Color(
      uiColor: UIColor { traits in
        let rgb = traits.userInterfaceStyle == .dark ? dark : light
        return UIColor(
          red: CGFloat((rgb >> 16) & 255) / 255,
          green: CGFloat((rgb >> 8) & 255) / 255,
          blue: CGFloat(rgb & 255) / 255, alpha: 1)
      })
  }
}

struct AppThemeBackground: View {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.appCanvasBounds) private var canvasBounds
  var canvasRegion: CGRect? = nil

  var body: some View {
    GeometryReader { geometry in
      let localBounds = canvasRegion ?? geometry.frame(in: .global)
      let bounds = canvasBounds ?? localBounds
      ZStack {
        AppThemePalette.canvas
        ZStack {
          // 对齐 PC AppShellLayout：顶部居中克制森林绿微光 + 左右 Xbox 绿/青蓝双极柔光。
          RadialGradient(
            colors: [
              AppThemePalette.ambient.opacity(colorScheme == .dark ? 0.34 : 0.08),
              .clear,
            ],
            center: UnitPoint(x: 0.48, y: 0.0), startRadius: 0,
            endRadius: max(bounds.width * 0.75, bounds.height * 0.56)
          )
          RadialGradient(
            colors: [
              AppThemePalette.ambientAccent.opacity(
                colorScheme == .dark ? 0.08 : 0.045),
              .clear,
            ], center: UnitPoint(x: 0.25, y: 0.16), startRadius: 0,
            endRadius: max(bounds.width * 0.65, bounds.height * 0.52)
          )
          RadialGradient(
            colors: [
              AppThemePalette.ambientEdge.opacity(
                colorScheme == .dark ? 0.07 : 0.04),
              .clear,
            ], center: UnitPoint(x: 0.72, y: 0.08), startRadius: 0,
            endRadius: max(bounds.width * 0.6, bounds.height * 0.48)
          )
        }
      }
      .frame(width: bounds.width, height: bounds.height)
      .offset(x: bounds.minX - localBounds.minX, y: bounds.minY - localBounds.minY)
    }
    .ignoresSafeArea()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

extension View {
  func appThemeCanvas() -> some View {
    modifier(AppThemeCanvasModifier())
      .appResponsiveTypography()
  }

  func appResponsiveTypography() -> some View {
    modifier(AppResponsiveTypographyModifier())
      .labelStyle(AppIconLabelStyle())
  }
}

private struct AppShellCanvasKey: EnvironmentKey {
  static let defaultValue = false
}

private struct AppCompactTypographyKey: EnvironmentKey {
  static let defaultValue = false
}

private struct AppTypographyManagedKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  @Entry var appCanvasBounds: CGRect? = nil

  var appShellOwnsCanvas: Bool {
    get { self[AppShellCanvasKey.self] }
    set { self[AppShellCanvasKey.self] = newValue }
  }

  var appUsesCompactTypography: Bool {
    get { self[AppCompactTypographyKey.self] }
    set { self[AppCompactTypographyKey.self] = newValue }
  }

  var appTypographyIsManaged: Bool {
    get { self[AppTypographyManagedKey.self] }
    set { self[AppTypographyManagedKey.self] = newValue }
  }
}

/// 按页面实际可用宽度统一字号密度，分屏与独立子页沿同一规则。
private struct AppResponsiveTypographyModifier: ViewModifier {
  @Environment(\.appTypographyIsManaged) private var isManaged
  @State private var usesCompactTypography = false

  func body(content: Content) -> some View {
    if isManaged {
      content
    } else {
      content
        .onGeometryChange(for: Bool.self) { geometry in
          geometry.size.width > 0 && geometry.size.width < 360
        } action: {
          usesCompactTypography = $0
        }
        .environment(\.appUsesCompactTypography, usesCompactTypography)
        .environment(\.appTypographyIsManaged, true)
    }
  }
}

private struct AppThemeCanvasModifier: ViewModifier {
  @Environment(\.appShellOwnsCanvas) private var shellOwnsCanvas
  @Environment(\.appInformationIsEmbedded) private var isEmbedded

  @ViewBuilder
  func body(content: Content) -> some View {
    if isEmbedded {
      content.appFont(.body).foregroundStyle(AppThemePalette.textPrimary)
    } else {
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .appFont(.body)
        .foregroundStyle(AppThemePalette.textPrimary)
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectHidden()
        .clipped()
        .background {
          // 原生导航容器拥有通顶画布，独立展示的内容自行提供背景。
          if !shellOwnsCanvas { AppThemeBackground() }
        }
    }
  }
}

struct AppRootView: View {
  @EnvironmentObject private var authStore: AuthStore
  @EnvironmentObject private var settings: AppSettingsStore
  let streamingStore: StreamingFeatureStore
  @State private var streamingPresented = false
  @State private var selection: AppSection = .hosts
  @State private var didApplyStartupPage = false
  @State private var launchVisible = true

  init(streamingStore: StreamingFeatureStore) {
    self.streamingStore = streamingStore
    _streamingPresented = State(initialValue: streamingStore.isPresentingPlayer)
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains("--settings-ui-test") {
        _selection = State(initialValue: .settings)
        _didApplyStartupPage = State(initialValue: true)
        _launchVisible = State(initialValue: false)
      }
    #endif
  }

  var body: some View {
    ZStack {
      Group {
        if showsNavigation {
          AppNavigationShell(selection: $selection)
        } else {
          XboxLoginView(isBusy: authStore.isBusy, errorMessage: authStore.errorMessage) {
            Task { await authStore.retry() }
          }
          .appThemeCanvas()
        }
      }
      .opacity(streamingPresented ? 0 : 1)
      .allowsHitTesting(!streamingPresented)
      .accessibilityHidden(streamingPresented)

      if streamingPresented {
        StreamingPageRoot(store: streamingStore)
      }

      if launchVisible && !streamingPresented {
        LaunchExperienceView(isRestoring: authStore.phase == .restoring) {
          launchVisible = false
        }
      }
    }
    .onAppear {
      if !didApplyStartupPage {
        didApplyStartupPage = true
        selection = AppSection.resolvedStartup(from: settings.mobile)
      }
      AppOrientationCoordinator.shared.sync(
        streamingPresented: streamingStore.isPresentingPlayer
      )
    }
    .onReceive(streamingStore.$state.map(\.presentsPlayer).removeDuplicates()) {
      streamingPresented = $0
    }
    .onChange(of: streamingPresented) { _, isPresenting in
      AppOrientationCoordinator.shared.sync(streamingPresented: isPresenting)
    }
  }

  private var showsNavigation: Bool {
    #if DEBUG
      // 设置夹具沿用独立入口，登录验收完整经过正式根视图。
      if ProcessInfo.processInfo.arguments.contains("--settings-ui-test")
        && !ProcessInfo.processInfo.arguments.contains("--signed-out-ui-test")
      {
        return true
      }
    #endif
    return authStore.isSignedIn
  }
}

enum AppSection: Int, CaseIterable, Identifiable {
  case hosts
  case library
  case my
  case controller
  case settings

  var id: Self { self }

  var storageKey: String {
    switch self {
    case .hosts: "hosts"
    case .library: "library"
    case .my: "my"
    case .controller: "controller"
    case .settings: "settings"
    }
  }

  static func fromStorageKey(_ key: String) -> AppSection? {
    allCases.first { $0.storageKey == key }
  }

  static func resolvedStartup(from preferences: MobilePreferences) -> AppSection {
    switch preferences.startupPage {
    case .hosts: .hosts
    case .library: .library
    case .last: fromStorageKey(preferences.lastPrimaryTab) ?? .hosts
    }
  }

  var title: String {
    switch self {
    case .hosts: "主机"
    case .library: "云游戏"
    case .my: "我的"
    case .controller: "控制器"
    case .settings: "设置"
    }
  }

  var systemImage: String {
    switch self {
    case .hosts: "desktopcomputer"
    case .library: "cloud"
    case .my: "person"
    case .controller: "gamecontroller"
    case .settings: "gearshape"
    }
  }

  var icon: AppIcon {
    switch self {
    case .hosts: .console
    case .library: .cloud
    case .my: .person
    case .controller: .xboxController
    case .settings: .settings
    }
  }
}
struct AppNavigationShell: View {
  @EnvironmentObject private var settings: AppSettingsStore
  @EnvironmentObject private var streamingStore: StreamingFeatureStore
  @Environment(\.colorScheme) private var colorScheme
  @Binding var selection: AppSection

  init(selection: Binding<AppSection>) {
    _selection = selection
  }

  var body: some View {
    GeometryReader { geometry in
      let globalFrame = geometry.frame(in: .global)
      let canvasBounds = CGRect(
        x: globalFrame.minX - geometry.safeAreaInsets.leading,
        y: globalFrame.minY - geometry.safeAreaInsets.top,
        width: geometry.size.width + geometry.safeAreaInsets.leading
          + geometry.safeAreaInsets.trailing,
        height: geometry.size.height + geometry.safeAreaInsets.top
          + geometry.safeAreaInsets.bottom)
      ZStack(alignment: .bottom) {
        TabView(selection: $selection) {
          ForEach(AppSection.allCases) { section in
            page(for: section)
              // 分页内部提供完整画布，宽窗侧栏与导航容器共享页面背景。
              .background { AppThemeBackground() }
              .environment(
                \.appPageIsActive,
                selection == section && !streamingStore.isPresentingPlayer
              )
              .tag(section)
              .toolbar(.hidden, for: .tabBar)
          }
        }
        .tabViewStyle(.tabBarOnly)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        PrimaryNavigation(
          selection: selection,
          input: streamingStore.input,
          onSelect: select
        )
          .padding(.horizontal, 8)
          .padding(.vertical, 8)
          .frame(maxWidth: 560)
          .background {
            // 品牌融合悬浮胶囊：Play Xbox 深邃炭黑/纯白高透磨砂 + 顶部高光与极淡绿蓝微边。
            Capsule(style: .continuous)
              .fill(.ultraThinMaterial)
              .overlay {
                Capsule(style: .continuous)
                  .fill(
                    colorScheme == .dark
                      ? Color(red: 12 / 255, green: 14 / 255, blue: 18 / 255).opacity(0.76)
                      : Color.white.opacity(0.82)
                  )
              }
              .overlay {
                Capsule(style: .continuous)
                  .strokeBorder(
                    LinearGradient(
                      colors: colorScheme == .dark
                        ? [
                          Color.white.opacity(0.14),
                          AppThemePalette.border,
                          AppThemePalette.ambientEdge.opacity(0.16),
                        ]
                        : [
                          Color.white.opacity(0.9),
                          AppThemePalette.border,
                        ],
                      startPoint: .topLeading,
                      endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                  )
              }
              .shadow(
                color: .black.opacity(colorScheme == .dark ? 0.36 : 0.09),
                radius: 20,
                y: 8)
          }
          .padding(.horizontal, AppLayoutPolicy.pageInset)
          .padding(
            .bottom,
            AppLayoutPolicy.navigationBottomPadding(
              safeAreaInset: geometry.safeAreaInsets.bottom)
          )
          .frame(maxWidth: .infinity)
      }
      .environment(\.appShellOwnsCanvas, true)
      .environment(\.appFloatingNavigationInset, AppLayoutPolicy.floatingNavigationInset)
      .environment(\.appCanvasBounds, canvasBounds)
      // 悬浮底栏叠在完整内容区上，页面和安全区共享一张连续画布。
      .background { AppThemeBackground() }
      .tint(AppThemePalette.brandAccent)
      .appResponsiveTypography()
      .onChange(of: selection) { _, section in
        if settings.mobile.lastPrimaryTab != section.storageKey {
          settings.mobile.lastPrimaryTab = section.storageKey
        }
        MobileInteractionFeedback.play(settings.mobile)
      }
    }
  }

  @ViewBuilder
  private func page(for section: AppSection) -> some View {
    let isActive = selection == section && !streamingStore.isPresentingPlayer
    switch section {
    case .hosts: HostListView(isActive: isActive)
    case .library: GameLibraryView(isActive: isActive)
    case .my: ProfileView(isActive: isActive)
    case .controller: ControllerView(isActive: isActive)
    case .settings: SettingsRootView()
    }
  }

  private func select(_ section: AppSection) {
    guard selection != section else { return }
    // 分页只更新归属，正文和底栏各自执行动效，保持原生标题栏的固定几何。
    var transaction = Transaction()
    transaction.animation = nil
    withTransaction(transaction) { selection = section }
  }
}

private struct PrimaryNavigation: View {
  let selection: AppSection
  @ObservedObject var input: StreamInputSession
  let onSelect: (AppSection) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Namespace private var selectionAnimation

  var body: some View {
    HStack(spacing: 0) {
      ForEach(AppSection.allCases) { section in
        let isSelected = selection == section
        Button {
          onSelect(section)
        } label: {
          ZStack {
            AppIconView(section.icon, size: 24, selected: isSelected)
              .foregroundStyle(
                isSelected
                  ? AppThemePalette.textPrimary
                  : AppThemePalette.icon
              )
              .overlay(alignment: .topTrailing) {
                if section == .controller && input.hasController {
                  Circle()
                    .fill(AppThemePalette.success)
                    .frame(width: 6, height: 6)
                    .offset(x: 5, y: -3)
                    .accessibilityHidden(true)
                }
              }
              .offset(y: isSelected ? -2 : 0)
          }
          .frame(maxWidth: .infinity)
          .frame(height: 48)
          .background {
            if isSelected {
              AppSelectionBackdrop(outline: Capsule())
                .matchedGeometryEffect(
                  id: "primary-selection", in: selectionAnimation
                )
                .padding(.horizontal, 3)
            }
          }
          .overlay(alignment: .bottom) {
            if isSelected {
              Capsule()
                .fill(AppThemePalette.brandAccent)
                .frame(width: 14, height: 2)
                .padding(.bottom, 3)
                .matchedGeometryEffect(
                  id: "primary-indicator", in: selectionAnimation
                )
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(LocalizedStringKey(section.title)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("primary-navigation-\(section)")
      }
    }
    .animation(
      reduceMotion ? .easeInOut(duration: 0.16) : .smooth(duration: 0.28), value: selection
    )
  }
}
private struct StreamingPageRoot: View {
  let store: StreamingFeatureStore

  var body: some View {
    StreamingPlayerView(store: store)
  }
}
