import SwiftUI

enum LibraryLayoutMetrics {
    static let heroMinimumHeight: CGFloat = 480
    static let heroMaximumHeight: CGFloat = 540
    static let heroViewportFraction: CGFloat = 0.54
    static let posterWidth: CGFloat = 152
    static let posterHeight: CGFloat = 152
    static let posterCornerRadius: CGFloat = 8
    static let recentCardWidth: CGFloat = 250
    static let recentCardHeight: CGFloat = 148
    static let collectionPageSize = 24
    static let homeShelfLimit = 8
    static let heroLimit = 5

    static func heroHeight(for viewportHeight: CGFloat) -> CGFloat {
        min(heroMaximumHeight, max(heroMinimumHeight, viewportHeight * heroViewportFraction))
    }
}

struct LibraryShelf: View {
    @EnvironmentObject private var favorites: CloudFavoritesStore
    @Environment(\.locale) private var locale
    let collection: LibraryCollection

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            NavigationLink {
                CloudLibraryBrowserView(page: CloudLibraryPage(collection: collection.kind))
                    .toolbar(.visible, for: .navigationBar)
            } label: {
                HStack(spacing: 8) {
                    Text(LocalizedStringKey(collection.title))
                        .appFont(.section, weight: .semibold)
                        .foregroundStyle(AppThemePalette.textPrimary)
                    if !collection.games.isEmpty {
                        Text("\(collection.games.count)")
                            .appFont(.caption, weight: .medium)
                            .monospacedDigit()
                            .foregroundStyle(AppThemePalette.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(AppThemePalette.filterTrack, in: Capsule())
                    }
                    Spacer(minLength: 12)
                    Text("查看全部")
                        .appFont(.bodySmall, weight: .medium)
                        .foregroundStyle(AppThemePalette.textSecondary)
                    AppIconView(.chevron, size: 12)
                        .foregroundStyle(AppThemePalette.textSecondary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(LibraryPressStyle())
            .padding(.horizontal, AppLayoutPolicy.pageInset)
            .accessibilityLabel(
                appLocalizedFormat(
                    "%@，共 %lld 个游戏", locale: locale,
                    appLocalizedString(collection.title, locale: locale),
                    Int64(collection.games.count))
            )
            .accessibilityHint(Text("打开完整列表"))

            if let source = collection.kind.requestSource {
                // 货架已有内容时后台更新保持静默，避免首页多货架同时转圈；失败仍局部暴露可重试。
                CloudSourceRequestStateView(
                    source: source, title: collection.title,
                    silentLoading: !collection.homeGames.isEmpty
                )
                .padding(.horizontal, AppLayoutPolicy.pageInset)
            }

            if !collection.homeGames.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(collection.homeGames) { game in
                            NavigationLink {
                                GameDetailView(game: game)
                                    .toolbar(.visible, for: .navigationBar)
                            } label: {
                                LibraryPosterCard(
                                    game: game,
                                    kind: collection.kind
                                )
                            }
                            .buttonStyle(LibraryPressStyle())
                            .contextMenu {
                                Button(
                                    favorites.productIDs.contains(game.productID) ? "移除收藏" : "收藏",
                                    systemImage: "star"
                                ) { favorites.toggle(game) }
                                Button(
                                    favorites.pinnedIDs.contains(game.productID) ? "取消置顶" : "置顶收藏",
                                    systemImage: "pin"
                                ) { favorites.togglePin(game) }
                            }
                            .accessibilityLabel(gameAccessibilityLabel(game))
                            .accessibilityHint(Text("查看游戏详情"))
                            .accessibilityIdentifier("cloud-game-\(game.productID)")
                        }
                    }
                }
                .contentMargins(.horizontal, AppLayoutPolicy.pageInset, for: .scrollContent)
                .scrollIndicators(.hidden)
            }
        }
    }

    private func gameAccessibilityLabel(_ game: CloudLibraryGame) -> String {
        [
            game.name,
            LibraryPresentation.metadata(for: game, kind: collection.kind, locale: locale),
        ].joined(separator: "，")
    }
}

private struct LibraryPosterCard: View {
    @EnvironmentObject private var cloudStore: CloudLibraryStore
    @EnvironmentObject private var favorites: CloudFavoritesStore
    @Environment(\.locale) private var locale
    let game: CloudLibraryGame
    let kind: LibraryCollectionKind

    private var imageCandidates: [URL] {
        var seen = Set<URL>()
        return [
            cloudStore.preferredImageURL(for: game),
            game.tileURL, game.artworkURL, game.posterURL,
        ].compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    private var badgeText: String? {
        if favorites.pinnedIDs.contains(game.productID) { return "已置顶" }
        if game.supportedInputTypes.contains(where: { $0.localizedCaseInsensitiveContains("touch") }) {
            return "官方触控"
        }
        return nil
    }

    var body: some View {
        AppBrandGameCard(
            title: game.name,
            meta: LibraryPresentation.metadata(for: game, kind: kind, locale: locale),
            badge: badgeText,
            isFavorited: favorites.productIDs.contains(game.productID)
        ) {
            CloudGameRemoteImage(
                candidates: imageCandidates,
                contentMode: .fill,
                onSuccess: { cloudStore.recordSuccessfulImage(productID: game.productID, url: $0) }
            )
        }
        .frame(width: LibraryLayoutMetrics.posterWidth)
    }
}

private struct LibraryPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .animation(
                reduceMotion ? nil : .snappy(duration: 0.2),
                value: configuration.isPressed
            )
    }
}
