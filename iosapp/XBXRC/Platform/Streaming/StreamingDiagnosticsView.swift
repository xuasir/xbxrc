import SwiftUI
import UIKit

struct StreamingLiveMetricsBar: View {
    let store: StreamingFeatureStore
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            StreamingRuntimeMetricsBar(
                model: StreamingDiagnosticsModel(
                    diagnostics: store.diagnostics, state: store.state, picture: store.picture))
        }
    }
}

struct StreamingRuntimeMetricsBar: View {
    let model: StreamingDiagnosticsModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                renderMode
                resolution
                fps
                bitrate
                latency
                loss
            }.fixedSize()
            VStack(spacing: 5) {
                HStack(spacing: 12) {
                    renderMode
                    resolution
                    fps
                }
                HStack(spacing: 12) {
                    bitrate
                    latency
                    loss
                }
            }.fixedSize()
            VStack(spacing: 5) {
                HStack(spacing: 12) {
                    renderMode
                    resolution
                    fps
                }
                HStack(spacing: 12) { latency }
                HStack(spacing: 12) {
                    bitrate
                    loss
                }
            }.fixedSize()
            VStack(spacing: 5) {
                HStack(spacing: 8) {
                    renderMode
                    resolution
                }
                HStack(spacing: 8) { fps }
                HStack(spacing: 8) { latency }
                HStack(spacing: 8) {
                    bitrate
                    loss
                }
            }.fixedSize()
        }
        .appFont(.caption, weight: .medium)
        .monospacedDigit()
        .foregroundStyle(AppThemePalette.textPrimary.opacity(0.9))
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(AppThemePalette.canvas.opacity(0.82), in: RoundedRectangle(cornerRadius: AppLayoutPolicy.rowRadius))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("compact-performance-overlay")
        .allowsHitTesting(false)
    }

    private var renderMode: some View { Text(LocalizedStringKey(model.renderLabel)) }
    private var resolution: some View {
        Text(verbatim: model.resolution).accessibilityIdentifier("stream-metric-resolution")
    }
    @ViewBuilder private var fps: some View {
        frameRate("FPS", value: model.presentFps, spokenLabel: "原始帧率")
            .accessibilityIdentifier("stream-metric-present-fps")
        if model.showsFrameGeneration {
            frameRate("Gen FPS", value: model.outputFps, spokenLabel: "生成后总帧率")
                .accessibilityIdentifier("stream-metric-output-fps")
        }
    }

    private func frameRate(_ label: LocalizedStringKey, value: String, spokenLabel: LocalizedStringKey) -> some View {
        HStack(spacing: 3) {
            Text(label)
            Text(verbatim: value)
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(spokenLabel))
            .accessibilityValue(Text(verbatim: "\(value) FPS"))
    }
    @ViewBuilder private var bitrate: some View {
        if let notice = model.notice {
            Text(LocalizedStringKey(notice)).foregroundStyle(AppThemePalette.warning)
        } else {
            Text(verbatim: model.videoBitrate).accessibilityIdentifier(
                "stream-metric-video-bitrate")
        }
    }
    @ViewBuilder private var latency: some View {
        Text(verbatim: "RTT \(model.rtt)")
            .accessibilityLabel(Text("网络 RTT"))
            .accessibilityValue(Text(verbatim: model.rtt))
            .accessibilityIdentifier("stream-metric-rtt")
        HStack(spacing: 3) {
            Text("帧延迟")
            Text(verbatim: model.localLatency)
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("帧延迟（本地估算）"))
            .accessibilityValue(Text(verbatim: model.localLatency))
            .accessibilityIdentifier("stream-metric-local-latency")
    }
    private var loss: some View {
        HStack(spacing: 3) {
            Text("丢包")
            Text(verbatim: model.packetLoss)
        }.accessibilityElement(children: .combine).accessibilityIdentifier(
            "stream-metric-packet-loss")
    }
}

struct StreamingDiagnosticsView: View {
    let store: StreamingFeatureStore
    @State private var group: StreamingDiagnosticGroup = .network
    @State private var copied = false

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let model = StreamingDiagnosticsModel(
                    diagnostics: store.diagnostics, state: store.state, picture: store.picture)
                StreamingDiagnosticsPanel(
                    model: model, group: $group, copied: $copied,
                    compact: geometry.size.height < 420, overlayStyle: true)
            }
        }
        .onAppear {
            group =
                StreamingDiagnosticsModel(
                    diagnostics: store.diagnostics, state: store.state, picture: store.picture
                ).initialGroup
        }
        .onChange(of: group) { _, _ in copied = false }
    }
}

struct StreamingDiagnosticsPanel: View {
    @EnvironmentObject private var settings: AppSettingsStore
    let model: StreamingDiagnosticsModel
    @Binding var group: StreamingDiagnosticGroup
    @Binding var copied: Bool
    var compact = false
    var overlayStyle = false

    private var usesOverlayStyle: Bool { compact || overlayStyle }

    var body: some View {
        VStack(spacing: compact ? 6 : 12) {
            ViewThatFits(in: .horizontal) {
                groupButtons.fixedSize(horizontal: true, vertical: false)
                ScrollView(.horizontal) { groupButtons }.scrollIndicators(.visible)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("stream-diagnostic-groups")
            ScrollView {
                LazyVStack(spacing: 0) {
                    let rows = model.rows(group)
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        HStack(alignment: .firstTextBaseline, spacing: 16) {
                            Text(LocalizedStringKey(row.title))
                                .foregroundStyle(AppThemePalette.textSecondary)
                            Spacer(minLength: 0)
                            Text(LocalizedStringKey(row.value))
                                .monospaced(usesOverlayStyle)
                                .monospacedDigit().multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                        .appFont(.bodySmall)
                        .padding(.vertical, compact ? 6 : 12)
                        .padding(.horizontal, AppLayoutPolicy.rowInset)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("stream-diagnostic-\(row.id)")
                        if index < rows.count - 1 {
                            Divider().opacity(0.35).padding(.horizontal, AppLayoutPolicy.rowInset)
                        }
                    }
                    if compact {
                        Text(LocalizedStringKey(group.hint))
                            .appFont(.caption).foregroundStyle(AppThemePalette.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, AppLayoutPolicy.rowInset).padding(.vertical, 8)
                    }
                }
            }
            .streamingOverlaySurface(isEnabled: usesOverlayStyle)
            .id(group)
            .accessibilityIdentifier("stream-diagnostic-rows")
            if !compact {
                Text(LocalizedStringKey(group.hint))
                    .appFont(.caption).foregroundStyle(AppThemePalette.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button {
                    UIPasteboard.general.string = model.clipboardSummary
                    copied = true
                    MobileInteractionFeedback.play(settings.mobile)
                } label: {
                    Label("复制诊断摘要", systemImage: "doc.on.doc")
                        .frame(minHeight: 44).contentShape(Rectangle())
                        .foregroundStyle(usesOverlayStyle ? AppThemePalette.textPrimary : AppThemePalette.brandAccent)
                }
                .buttonStyle(StreamingOverlayPressButtonStyle(scale: 0.98))
                .accessibilityValue(copied ? Text("已复制") : Text(""))
                .accessibilityIdentifier("stream-diagnostic-copy")
                if copied {
                    Text("已复制").appFont(.caption)
                        .foregroundStyle(usesOverlayStyle ? AppThemePalette.brandAccent : AppThemePalette.textPrimary)
                        .accessibilityIdentifier("stream-diagnostic-copy-status")
                }
                Spacer()
            }
            .frame(minHeight: 44)
        }
    }

    private var groupButtons: some View {
        HStack(spacing: 2) {
            ForEach(StreamingDiagnosticGroup.allCases) { item in
                Button {
                    group = item
                    MobileInteractionFeedback.play(settings.mobile)
                } label: {
                    Text(LocalizedStringKey(item.title))
                        .appFont(.bodySmall, weight: item == group ? .semibold : .regular)
                        .foregroundStyle(item == group ? AppThemePalette.textPrimary : AppThemePalette.textSecondary)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .frame(minWidth: 44, minHeight: 44)
                        .background {
                            if item == group {
                                RoundedRectangle(cornerRadius: AppLayoutPolicy.rowRadius)
                                    .fill(AppThemePalette.filterSelection)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(StreamingOverlayPressButtonStyle(scale: 0.98))
                .accessibilityAddTraits(item == group ? .isSelected : [])
                .accessibilityIdentifier("stream-diagnostic-group-\(item.rawValue)")
            }
        }
        .padding(3)
        .background {
            RoundedRectangle(cornerRadius: AppLayoutPolicy.rowRadius).fill(AppThemePalette.filterTrack)
        }
    }
}

#if DEBUG
    /// 无远端会话的界面验收入口，直接装配正式触屏、控制菜单与诊断浮层。
    struct StreamingPanelsUITestView: View {
        @EnvironmentObject private var settings: AppSettingsStore
        @EnvironmentObject private var store: StreamingFeatureStore
        @State private var revealToken = 0
        @State private var revealSource: StreamingControlsRevealSource = .button

        var body: some View {
            ZStack(alignment: .top) {
                LinearGradient(
                    colors: [
                        AppThemePalette.info.opacity(0.65),
                        AppThemePalette.brandAccent.opacity(0.45),
                        AppThemePalette.canvas,
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ).ignoresSafeArea()
                TouchGamepadOverlay(input: store.input, layout: store.touchLayout)
                if ProcessInfo.processInfo.arguments.contains("--official-touch-layouts-ui-test") {
                    StreamingTouchLayoutUITestMarker(
                        controller: store.touchLayout, session: store.input
                    ).padding(.top, 50)
                }
                if settings.mobile.compactPerformanceOverlay {
                    StreamingRuntimeMetricsBar(
                        model: StreamingDiagnosticsModel(
                            diagnostics: store.diagnostics, state: store.state,
                            picture: store.picture)
                    )
                    .padding(.horizontal, 64)
                }
                StreamingControlsOverlay(
                    store: store, revealToken: revealToken, revealSource: revealSource
                )
                .zIndex(1)
            }
            .background { StreamingSafeAreaUITestMarker().allowsHitTesting(false) }
            .statusBarHidden(true)
            .onAppear {
                if ProcessInfo.processInfo.arguments.contains("--hidden-touch-mode-ui-test") {
                    settings.mobile.touchControllerMode = .hidden
                }
                let cloudGame =
                    ProcessInfo.processInfo.arguments.contains("--cloud-touch-layouts-ui-test")
                    ? PCPageFixtures.cloudGames().first : nil
                store.prepareControlsUITestPreview(cloudGame: cloudGame)
                if ProcessInfo.processInfo.arguments.contains("--streaming-player-orientation-ui-test") {
                    AppOrientationCoordinator.shared.sync(streamingPresented: true)
                }
            }
        }
    }

    private struct StreamingSafeAreaUITestMarker: UIViewRepresentable {
        func makeUIView(context: Context) -> StreamingSafeAreaUITestMarkerView {
            let view = StreamingSafeAreaUITestMarkerView()
            view.isAccessibilityElement = true
            view.accessibilityLabel = "系统安全区域"
            view.accessibilityIdentifier = "streaming-safe-area"
            return view
        }

        func updateUIView(_ view: StreamingSafeAreaUITestMarkerView, context: Context) {
            view.updateSafeFrame()
        }
    }

    private final class StreamingSafeAreaUITestMarkerView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateSafeFrame()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateSafeFrame()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            updateSafeFrame()
        }

        func updateSafeFrame() {
            guard let window else { return }
            let safe = window.bounds.inset(by: window.safeAreaInsets)
            accessibilityValue = "\(safe.minX),\(safe.minY),\(safe.width),\(safe.height)"
        }
    }
#endif
