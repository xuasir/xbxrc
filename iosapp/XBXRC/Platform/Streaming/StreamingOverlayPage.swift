import SwiftUI

/// 页首留在安全区，滚动和键盘焦点由各页正文管理。
struct StreamingOverlayPage<Content: View>: View {
    let title: LocalizedStringKey
    let identifier: String
    let closeIdentifier: String
    var closesOnBackdrop = true
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    static func size(in available: CGSize) -> CGSize {
        CGSize(width: max(1, min(440, available.width - 32)),
               height: max(1, min(540, available.height - 16)))
    }

    var body: some View {
        GeometryReader { geometry in
            let size = Self.size(in: geometry.size)
            ZStack {
                Group {
                    if reduceTransparency {
                        AppThemePalette.canvas
                    } else {
                        LinearGradient(
                            colors: [AppThemePalette.canvas.opacity(0.52), AppThemePalette.canvas.opacity(0.88),
                                     AppThemePalette.canvas.opacity(0.76)],
                            startPoint: .top, endPoint: .bottom)
                    }
                }
                .ignoresSafeArea(.container)
                .contentShape(Rectangle())
                .onTapGesture { if closesOnBackdrop { onClose() } }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        Text(title).appFont(.section, weight: .semibold)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        Button(action: onClose) {
                            Image(systemName: "xmark").frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("关闭")
                        .accessibilityIdentifier(closeIdentifier)
                    }
                    content()
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .foregroundStyle(AppThemePalette.textPrimary)
                .tint(AppThemePalette.brandAccent)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(identifier)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape, onClose)
        }
    }
}
