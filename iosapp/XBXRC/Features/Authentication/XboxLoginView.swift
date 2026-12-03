import SwiftUI

struct XboxLoginView: View {
    @EnvironmentObject private var settings: AppSettingsStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    let isBusy: Bool
    let errorMessage: String?
    let action: () -> Void
    @State private var isExporting = false
    @State private var exportedTrace: LoginTraceShareItem?
    @State private var exportError: String?

    private var isChinese: Bool {
        switch settings.mobile.appLanguage {
        case .chinese: true
        case .english: false
        case .system: locale.identifier.lowercased().hasPrefix("zh")
        }
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                // 对齐 PC Login.vue：右上角快捷切换语言与外观。
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button {
                        settings.mobile.appLanguage = isChinese ? .english : .chinese
                        MobileInteractionFeedback.play(settings.mobile)
                    } label: {
                        Text(isChinese ? "EN" : "中文")
                            .appFont(.caption, weight: .semibold)
                            .foregroundStyle(AppThemePalette.textSecondary)
                            .padding(.horizontal, 12)
                            .frame(minWidth: 48, minHeight: 36)
                            .appSurface(radius: 6)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换语言")
                    .accessibilityIdentifier("login-switch-language")

                    Button {
                        settings.appearanceMode = colorScheme == .dark ? .light : .dark
                        MobileInteractionFeedback.play(settings.mobile)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: colorScheme == .dark ? "sun.max" : "moon")
                                .font(.system(size: 12, weight: .semibold))
                            Text(colorScheme == .dark ? "浅色" : "深色")
                                .appFont(.caption, weight: .semibold)
                        }
                        .foregroundStyle(AppThemePalette.textSecondary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .appSurface(radius: 6)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换外观")
                    .accessibilityIdentifier("login-switch-theme")
                }
                .padding(.horizontal, AppLayoutPolicy.pageInset)
                .padding(.top, 12)

                Spacer(minLength: 24)

                VStack(spacing: 16) {
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        AppThemePalette.ambientAccent.opacity(
                                            colorScheme == .dark ? 0.24 : 0.14),
                                        .clear,
                                    ],
                                    center: .center, startRadius: 8, endRadius: 96
                                )
                            )
                            .frame(width: 184, height: 184)
                            .accessibilityHidden(true)

                        Image("LaunchIcon")
                            .renderingMode(.original)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 112, height: 112)
                            .accessibilityLabel(Text(verbatim: "XBXRC"))
                            .accessibilityIdentifier("signed-out-logo")
                    }

                    VStack(spacing: 8) {
                        Text(verbatim: "XBXRC")
                            .appFont(.hero, weight: .bold)
                            .tracking(2.4)
                            .foregroundStyle(AppThemePalette.textPrimary)
                        Text("远程游玩 Xbox 主机与云游戏")
                            .appFont(.body)
                            .foregroundStyle(AppThemePalette.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, AppLayoutPolicy.pageInset)

                Spacer(minLength: 24)

                VStack(spacing: 12) {
                    if let errorMessage {
                        VStack(alignment: .leading, spacing: 10) {
                            Label(errorMessage, systemImage: "exclamationmark.triangle")
                                .appFont(.caption, weight: .medium)
                                .foregroundStyle(AppThemePalette.danger)
                                .fixedSize(horizontal: false, vertical: true)
                            Button {
                                exportDiagnostics()
                            } label: {
                                HStack(spacing: 6) {
                                    if isExporting {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "square.and.arrow.up")
                                            .font(.system(size: 12, weight: .semibold))
                                    }
                                    Text(isExporting ? "正在导出诊断…" : "导出诊断日志")
                                        .appFont(.caption, weight: .semibold)
                                }
                                .foregroundStyle(AppThemePalette.brandAccent)
                                .frame(minHeight: 36)
                            }
                            .buttonStyle(.plain)
                            .disabled(isExporting)
                            .accessibilityIdentifier("login-export-diagnostics")
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .appSurface(radius: AppLayoutPolicy.cardRadius)
                    }

                    if let exportError {
                        Text(exportError)
                            .appFont(.caption)
                            .foregroundStyle(AppThemePalette.textSecondary)
                    }

                    Button(action: action) {
                        HStack(spacing: 8) {
                            if isBusy { ProgressView().controlSize(.small) }
                            Text(isBusy ? "正在连接" : "登录 Xbox")
                        }
                        .appFont(.body, weight: .semibold)
                        .foregroundStyle(AppThemePalette.onBrand)
                        .tint(AppThemePalette.onBrand)
                        .padding(.horizontal, AppLayoutPolicy.pageInset)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(
                            AppThemePalette.brand,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .opacity(isBusy ? 0.6 : 1)
                    .disabled(isBusy)
                    .accessibilityLabel(isBusy ? "正在连接 Xbox" : "登录 Xbox")
                    .accessibilityIdentifier("signed-out-login")
                }
                .frame(maxWidth: 360)
                .padding(.horizontal, AppLayoutPolicy.pageInset)
                .padding(.bottom, 32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $exportedTrace) { item in
            LoginActivityView(url: item.url)
        }
    }

    private func exportDiagnostics() {
        guard !isExporting else { return }
        isExporting = true
        exportError = nil
        Task {
            do {
                let url = try await IOSRuntimeTrace.prepareExport(allFiles: false)
                exportedTrace = LoginTraceShareItem(url: url)
            } catch {
                exportError = CloudLibraryDiagnostics.safeError(error)
            }
            isExporting = false
        }
    }
}

private struct LoginTraceShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct LoginActivityView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
