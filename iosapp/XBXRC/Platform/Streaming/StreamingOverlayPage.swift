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
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Text(title).appFont(.section, weight: .semibold)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(AppThemePalette.icon)
                                .frame(width: 32, height: 32)
                                .background {
                                    StreamingOverlayShapeSurface(shape: Circle(), prominent: false)
                                }
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(StreamingOverlayPressButtonStyle())
                        .accessibilityLabel("返回串流菜单")
                        .accessibilityIdentifier(closeIdentifier)
                    }
                    content()
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .appFont(.body)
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

/// 串流浮层统一轻材质表面：毛玻璃在下、深炭黑渐变居中、高光描边在上、外投影在最外层，并默认裁剪子内容避免滚出圆角。
extension View {
    func streamingOverlaySurface(
        radius: CGFloat = AppLayoutPolicy.cardRadius,
        isEnabled: Bool = true,
        clipContent: Bool = true
    ) -> some View {
        modifier(
            StreamingOverlaySurfaceModifier(
                radius: radius, isEnabled: isEnabled, clipContent: clipContent))
    }
}

struct StreamingOverlayShapeSurface<SurfaceShape: InsettableShape>: View {
    let shape: SurfaceShape
    var prominent = false
    var fillOverlay: Color = .clear
    var borderOverride: Color? = nil
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var baseColors: [Color] {
        if reduceTransparency {
            return [AppThemePalette.panel, AppThemePalette.panel]
        }
        if prominent {
            return [
                Color(red: 23 / 255, green: 25 / 255, blue: 27 / 255).opacity(0.84),
                Color(red: 12 / 255, green: 14 / 255, blue: 17 / 255).opacity(0.74),
            ]
        }
        return [
            Color(red: 23 / 255, green: 25 / 255, blue: 27 / 255).opacity(0.72),
            Color(red: 10 / 255, green: 12 / 255, blue: 15 / 255).opacity(0.58),
        ]
    }

    var body: some View {
        ZStack {
            if !reduceTransparency {
                shape.fill(.ultraThinMaterial)
                    .environment(\.colorScheme, .dark)
            }
            shape.fill(
                LinearGradient(
                    colors: baseColors, startPoint: .topLeading, endPoint: .bottomTrailing))
            if fillOverlay != .clear {
                shape.fill(fillOverlay)
            }
        }
        .overlay {
            if let borderOverride {
                shape.strokeBorder(borderOverride, lineWidth: 1)
            } else {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.10),
                            Color(red: 155 / 255, green: 158 / 255, blue: 164 / 255).opacity(0.18),
                        ],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            }
        }
        .shadow(color: .black.opacity(prominent ? 0.30 : 0.22), radius: prominent ? 12 : 8, y: 3)
    }
}

/// 串流浮层按钮统一按压反馈，遵循减少动态效果偏好。
struct StreamingOverlayPressButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.94
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct StreamingOverlaySurfaceModifier: ViewModifier {
    let radius: CGFloat
    let isEnabled: Bool
    let clipContent: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if isEnabled {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            Group {
                if clipContent {
                    content.clipShape(shape)
                } else {
                    content
                }
            }
            .background {
                StreamingOverlayShapeSurface(shape: shape)
            }
        } else {
            content
        }
    }
}
