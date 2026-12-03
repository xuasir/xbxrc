import SwiftUI

private struct SkeletonPulseModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appIsPullRefreshing) private var isPullRefreshing
    @State private var isHighlighted = false

    let accessibilityLabel: String

    func body(content: Content) -> some View {
        content
            .opacity(reduceMotion || isPullRefreshing ? 0.62 : (isHighlighted ? 0.74 : 0.44))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .task(id: reduceMotion || isPullRefreshing) {
                guard !reduceMotion && !isPullRefreshing else {
                    return
                }

                while !Task.isCancelled {
                    withAnimation(.easeInOut(duration: 0.9)) {
                        isHighlighted.toggle()
                    }
                    try? await Task.sleep(for: .seconds(0.9))
                }
            }
    }
}

extension View {
    func skeletonPulse(accessibilityLabel: String) -> some View {
        modifier(SkeletonPulseModifier(accessibilityLabel: accessibilityLabel))
    }
}

/// 1:1 封面网格骨架，与 AppMediaGrid / CloudLibraryBrowserView 保持相同列宽与间距，消除冷加载跳动。
struct AppMediaGridSkeleton: View {
    var minimumWidth: CGFloat = 132
    var rowSpacing: CGFloat = 24
    var count: Int = 6
    let accessibilityLabel: String

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: minimumWidth), spacing: 16, alignment: .topLeading)],
            alignment: .leading, spacing: rowSpacing
        ) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: AppLayoutPolicy.itemSpacing) {
                    Color.clear.aspectRatio(1, contentMode: .fit)
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(.quaternary)
                        }
                    Capsule().fill(.quaternary).frame(width: 96, height: 14)
                    Capsule().fill(.quaternary).frame(width: 64, height: 11)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .skeletonPulse(accessibilityLabel: accessibilityLabel)
    }
}

/// 相册媒体网格骨架，与 XboxAlbumView 240×160 媒体卡严格同几何。
struct AppAlbumGridSkeleton: View {
    var count: Int = 4
    let accessibilityLabel: String

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 16)], spacing: 16) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.quaternary)
                        .frame(height: 160)
                    Capsule().fill(.quaternary).frame(width: 148, height: 14)
                    Capsule().fill(.quaternary).frame(width: 96, height: 11)
                }
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .skeletonPulse(accessibilityLabel: accessibilityLabel)
    }
}

/// 卡片行列表骨架，覆盖好友列表、成就列表、触控布局列表的冷加载占位。
struct AppListRowsSkeleton: View {
    var count: Int = 5
    var showsAvatar: Bool = false
    var avatarSize: CGFloat = 40
    var avatarRounded: Bool = true
    var showsThirdLine: Bool = false
    let accessibilityLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: AppLayoutPolicy.itemSpacing) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(alignment: .center, spacing: 12) {
                    if showsAvatar {
                        Group {
                            if avatarRounded {
                                Circle().fill(.quaternary)
                            } else {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(.quaternary)
                            }
                        }
                        .frame(width: avatarSize, height: avatarSize)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule().fill(.quaternary).frame(width: 140, height: 14)
                        Capsule().fill(.quaternary).frame(maxWidth: 210).frame(height: 11)
                        if showsThirdLine {
                            Capsule().fill(.quaternary).frame(width: 88, height: 11)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .appSurface(radius: AppLayoutPolicy.cardRadius)
            }
        }
        .skeletonPulse(accessibilityLabel: accessibilityLabel)
    }
}

/// 指标卡骨架，与 AppMetricGrid 保持完全一致的内边距、列宽与表面。
struct AppMetricGridSkeleton: View {
    var count: Int = 2
    let accessibilityLabel: String

    var body: some View {
        AppMetricGrid {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: AppLayoutPolicy.detailSpacing) {
                    Capsule().fill(.quaternary).frame(maxWidth: 64).frame(height: 18)
                    Capsule().fill(.quaternary).frame(maxWidth: 48).frame(height: 12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .skeletonPulse(accessibilityLabel: accessibilityLabel)
    }
}

/// 文本段落骨架，用于游戏简介与个人游玩记录区的冷加载占位。
struct AppTextBlockSkeleton: View {
    var lines: Int = 3
    let accessibilityLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(0..<lines, id: \.self) { index in
                Capsule()
                    .fill(.quaternary)
                    .frame(maxWidth: index == lines - 1 ? 180 : .infinity, alignment: .leading)
                    .frame(height: 13)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .skeletonPulse(accessibilityLabel: accessibilityLabel)
    }
}
