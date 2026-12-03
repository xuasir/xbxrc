import Foundation
import SwiftUI

private enum HostPage: Hashable { case overview, installed }

struct HostListView: View {
    @EnvironmentObject private var authStore: AuthStore
    @EnvironmentObject private var dataStore: XboxDataStore
    @EnvironmentObject private var streamingStore: StreamingFeatureStore
    @EnvironmentObject private var settings: AppSettingsStore
    @Environment(\.locale) private var locale
    @State private var page: HostPage = .overview
    @State private var selectedHostID: String?
    @State private var confirmPowerOffHost: XboxHostSummary?
    let isActive: Bool
    init(isActive: Bool = true) {
        self.isActive = isActive
    }

    private var activationID: String {
        "\(authStore.ownerGeneration):\(isActive)"
    }

    var body: some View {
        NavigationStack(
            path: Binding(
                get: { page == .overview ? [] : [page] },
                set: { page = $0.last ?? .overview }
            )
        ) {
            content
                .appThemeCanvas()
                .appInformationTypography()
                .appPageToolbar("主机", showsBrand: true)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        AppRefreshButton("刷新主机", isRefreshing: dataStore.isRefreshingHosts) {
                            await dataStore.refreshHosts()
                        }
                        .disabled(!authStore.isSignedIn)
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
                .navigationDestination(for: HostPage.self) { _ in
                    if let host = selectedHost { HostInstalledGamesView(host: host) }
                }
        }
        .onChange(of: authStore.ownerGeneration) { _, _ in
            page = .overview
            selectedHostID = nil
            confirmPowerOffHost = nil
        }
        .confirmationDialog(
            "关闭主机？",
            isPresented: Binding(
                get: { confirmPowerOffHost != nil },
                set: { if !$0 { confirmPowerOffHost = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let host = confirmPowerOffHost {
                Button("确认关机", role: .destructive) {
                    confirmPowerOffHost = nil
                    powerOffSelectedHost(host)
                }
                .accessibilityIdentifier("host-power-off-confirm")
            }
            Button("取消", role: .cancel) { confirmPowerOffHost = nil }
        } message: {
            if let host = confirmPowerOffHost {
                Text("将关闭「\(host.name)」，正在运行的游戏进度可能未保存。")
            }
        }
        .task(id: activationID) {
            guard isActive, authStore.phase == .signedIn else { return }
            await dataStore.sync(
                session: authStore.session,
                ownerGeneration: authStore.ownerGeneration
            )
            await dataStore.activateHostsOnce()
        }
        .onChange(of: dataStore.hosts.map(\.id), initial: true) { _, _ in
            normalizeSelectedHost()
        }
    }

    @ViewBuilder
    private var content: some View {
        if !authStore.isSignedIn {
            XboxLoginView(
                isBusy: authStore.isBusy,
                errorMessage: authStore.errorMessage
            ) {
                Task { await authStore.retry() }
            }
        } else if dataStore.hosts.isEmpty {
            emptyContent
        } else {
            hostContent
        }
    }

    private var hostContent: some View {
        GeometryReader { geometry in
            let contentWidth = max(
                0,
                min(geometry.size.width, AppLayoutPolicy.contentMaximumWidth)
                    - AppLayoutPolicy.pageInset * 2)
            AppPageScroll {
                VStack(alignment: .leading, spacing: 16) {
                    AppAccountRequestNotice()
                    hostRequestState

                    if let selectedHost {
                        hostHeaderHint
                        HostOverviewHero(
                            host: selectedHost,
                            width: contentWidth,
                            isRecentHost: settings.mobile.recentHomeHostID == selectedHost.id,
                            isStreamReady: selectedHost.canStartRemotePlay,
                            canStream: canStream(selectedHost),
                            isRefreshing: dataStore.isRefreshingHosts,
                            isPowerExecuting: dataStore.hostPowerCommandState.isExecuting,
                            powerAction: powerAction(for: selectedHost),
                            isPowerEnabled: powerAction(for: selectedHost).map {
                                isPowerActionEnabled($0, for: selectedHost)
                            } ?? false,
                            onStream: { streamSelectedHost(selectedHost) },
                            onPower: {
                                switch powerAction(for: selectedHost) {
                                case .powerOn: powerOnSelectedHost(selectedHost)
                                case .powerOff: confirmPowerOffHost = selectedHost
                                case nil: break
                                }
                            },
                            onInstalled: { page = .installed },
                            onRecheck: { Task { await dataStore.refreshHosts() } }
                        )
                    }

                    if let error = dataStore.hostPowerCommandState.errorMessage {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .appFont(.caption)
                            .foregroundStyle(AppThemePalette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let selectedHost {
                        HostFactsSection(host: selectedHost, width: contentWidth)
                    }
                    if dataStore.hosts.count > 1 { hostSwitcher }
                }
                .padding(AppLayoutPolicy.pageInset)
                .padding(.bottom, AppLayoutPolicy.pageInset)
                .frame(maxWidth: AppLayoutPolicy.contentMaximumWidth)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("host-overview-scroll")
            .scrollIndicators(.hidden)
            .appRefreshable { await dataStore.refreshHosts() }
        }
    }

    private var hostHeaderHint: some View {
        let base = appLocalizedString("选择主机，开始远程游玩", locale: locale)
        let text: String = {
            guard let updatedAt = dataStore.hostsUpdatedAt else { return base }
            let time = updatedAt.formatted(
                Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
            return "\(base) · \(appLocalizedFormat("更新于 %@", locale: locale, time))"
        }()
        return Text(text)
            .appFont(.caption)
            .foregroundStyle(AppThemePalette.textSecondary)
            .accessibilityIdentifier("host-updated-at")
    }

    private var hostSwitcher: some View {
        VStack(alignment: .leading, spacing: AppLayoutPolicy.itemSpacing) {
            HStack(alignment: .firstTextBaseline) {
                Text("切换主机")
                    .appFont(.section, weight: .semibold)
                    .foregroundStyle(AppThemePalette.textPrimary)
                Spacer(minLength: 8)
                Text(appLocalizedFormat("共 %lld 台", locale: locale, Int64(dataStore.hosts.count)))
                    .appFont(.caption)
                    .foregroundStyle(AppThemePalette.textSecondary)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: AppLayoutPolicy.itemSpacing) {
                        ForEach(dataStore.hosts) { host in
                            Button {
                                selectedHostID = host.id
                            } label: {
                                HostSwitcherItem(host: host, isSelected: selectedHostID == host.id)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("host-select-\(host.id)")
                            .accessibilityAddTraits(selectedHostID == host.id ? .isSelected : [])
                            .id(host.id)
                            .contextMenu {
                                if let action = powerAction(for: host) {
                                    Button(
                                        LocalizedStringKey(action.title),
                                        role: action == .powerOff ? .destructive : nil
                                    ) {
                                        switch action {
                                        case .powerOn: powerOnSelectedHost(host)
                                        case .powerOff: confirmPowerOffHost = host
                                        }
                                    }
                                    .disabled(!isPowerActionEnabled(action, for: host))
                                }
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .accessibilityIdentifier("host-switcher")
                .onChange(of: selectedHostID, initial: true) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
    }
    private var selectedHost: XboxHostSummary? {
        dataStore.hosts.first { $0.id == selectedHostID } ?? dataStore.hosts.first
    }

    private func normalizeSelectedHost() {
        guard let firstHost = dataStore.hosts.first else {
            selectedHostID = nil
            page = .overview
            return
        }
        if !dataStore.hosts.contains(where: { $0.id == selectedHostID }) {
            if let recentID = settings.mobile.recentHomeHostID,
                dataStore.hosts.contains(where: { $0.id == recentID })
            {
                selectedHostID = recentID
            } else {
                selectedHostID = firstHost.id
            }
        }
    }

    private func canPowerOn(_ host: XboxHostSummary) -> Bool {
        return host.commandID != nil
            && host.remoteManagementEnabled != false
            && !dataStore.hostPowerCommandState.isExecuting
    }

    private func canPowerOff(_ host: XboxHostSummary) -> Bool {
        return host.commandID != nil
            && !dataStore.hostPowerCommandState.isExecuting
    }

    private func powerAction(for host: XboxHostSummary) -> HostPowerAction? {
        switch host.powerState {
        case "On":
            return host.commandID != nil ? .powerOff : nil
        case "Off", "ConnectedStandby", "Connected":
            return host.commandID != nil && host.remoteManagementEnabled != false
                ? .powerOn
                : nil
        default:
            return nil
        }
    }

    private func isPowerActionEnabled(
        _ action: HostPowerAction,
        for host: XboxHostSummary
    ) -> Bool {
        switch action {
        case .powerOn: canPowerOn(host)
        case .powerOff: canPowerOff(host)
        }
    }

    private func canStream(_ host: XboxHostSummary) -> Bool {
        host.canStartRemotePlay
            && !dataStore.hostPowerCommandState.isExecuting
    }

    private func powerOnSelectedHost(_ host: XboxHostSummary) {
        Task { await dataStore.powerOn(host: host) }
    }

    private func powerOffSelectedHost(_ host: XboxHostSummary) {
        Task { await dataStore.powerOff(host: host) }
    }

    private func streamSelectedHost(_ host: XboxHostSummary) {
        guard let targetID = host.streamTargetID else { return }
        settings.mobile.recentHomeHostID = host.id
        streamingStore.startHome(targetID: targetID) { startup in
            try await authStore.prepareHomeAccess(startup: startup)
        }
    }

    @ViewBuilder
    private var emptyContent: some View {
        switch dataStore.hostPhase {
        case .idle, .loading:
            HostListLoadingView()
                .appRefreshable { await dataStore.refreshHosts() }
        case .failed:
            refreshableEmptyState { hostRequestState.padding(AppLayoutPolicy.pageInset) }
        case .loaded:
            refreshableEmptyState {
                VStack(spacing: 16) {
                    hostRequestState
                    AppThemeEmptyState(
                        title: "暂无可用主机",
                        systemImage: "desktopcomputer",
                        description: "请确认主机已绑定到当前 Xbox 账户",
                        actionTitle: "刷新"
                    ) {
                        Task { await dataStore.refreshHosts() }
                    }
                }
            }
        }
    }

    private var hostRequestState: some View {
        AppSectionRequestState(
            title: "主机列表",
            status: SectionRequestStatus(
                phase: dataStore.hostPhase, isBusy: dataStore.isRefreshingHosts,
                hasSnapshot: dataStore.hostsUpdatedAt != nil, updatedAt: dataStore.hostsUpdatedAt,
                attempt: dataStore.hostsUpdatedAt == nil ? .initial : .refresh,
                failure: dataStore.hostFailure), identifier: "hosts"
        ) {
            await dataStore.refreshHosts(reason: .manualRetry)
        }
    }

    private func refreshableEmptyState<Content: View>(
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        GeometryReader { geometry in
            AppPageScroll {
                content()
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .appRefreshable { await dataStore.refreshHosts() }
        }
    }
}

extension XboxHostSummary {
    fileprivate var consoleAssetName: String {
        consoleType.lowercased().replacingOccurrences(of: " ", with: "").contains("seriess")
            ? "ConsoleSeriesS" : "ConsoleSeriesX"
    }

    fileprivate var modelTitle: String {
        switch consoleType.lowercased().replacingOccurrences(of: " ", with: "") {
        case "xboxseriesx": "Xbox Series X"
        case "xboxseriess": "Xbox Series S"
        case "xboxonex": "Xbox One X"
        case "xboxones": "Xbox One S"
        case "xboxone": "Xbox One"
        default: consoleType
        }
    }

    fileprivate var statusColor: Color {
        switch powerState {
        case "On", "ConnectedStandby", "Connected": AppThemePalette.success
        default: AppThemePalette.textSecondary
        }
    }

    /// 对齐 PC Home.vue 的状态文案口径。
    fileprivate var pcStatusTitle: String {
        switch powerState {
        case "On": "可用: 已开机"
        case "ConnectedStandby", "Connected": "可用: 待机中"
        case "Off": "不可用: 已关机"
        default: "不可用: 状态未知"
        }
    }

    /// 对齐 PC Home.vue 的单行行动说明。
    fileprivate var pcActionDescription: String {
        if powerState == "On" && consoleStreamingEnabled != false {
            return "已准备好开始游玩"
        }
        if (powerState == "ConnectedStandby" || powerState == "Connected")
            && remoteManagementEnabled == true
        {
            return "可远程唤醒开始游玩"
        }
        if powerState == "Off" {
            return "请检查网络与远程设置"
        }
        return "当前暂不可开始游玩"
    }
}

/// 严格参考 PC `Home.vue` `.home-page__hero`：极光玻璃卡承载 4 项精炼信息、单排动作与右侧高清主机图。
private struct HostOverviewHero: View {
    @Environment(\.locale) private var locale
    let host: XboxHostSummary
    let width: CGFloat
    let isRecentHost: Bool
    let isStreamReady: Bool
    let canStream: Bool
    let isRefreshing: Bool
    let isPowerExecuting: Bool
    let powerAction: HostPowerAction?
    let isPowerEnabled: Bool
    let onStream: () -> Void
    let onPower: () -> Void
    let onInstalled: () -> Void
    let onRecheck: () -> Void

    var body: some View {
        let innerWidth = max(0, width - 48)
        let imageWidth = min(220, max(116, innerWidth * 0.38))
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 24) {
                VStack(alignment: .leading, spacing: 16) {
                    details
                    if innerWidth >= 460 { actions(expands: false) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                artwork(width: imageWidth, height: min(192, max(136, imageWidth * 0.96)))
            }
            if innerWidth < 460 { actions(expands: true) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appBrandHeroSurface(radius: 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("host-selected-hero")
    }

    private func artwork(width: CGFloat, height: CGFloat) -> some View {
        Image(host.consoleAssetName)
            .resizable().scaledToFit()
            .frame(width: width, height: height)
            .shadow(color: .black.opacity(0.28), radius: 16, x: 8, y: 12)
            .accessibilityHidden(true)
    }

    private var isStandbyWake: Bool {
        canStream && (host.powerState == "ConnectedStandby" || host.powerState == "Connected")
    }

    private var eyebrowText: String {
        let base = "\(appLocalizedString("远程游玩", locale: locale)) · \(host.modelTitle)"
        if isRecentHost {
            return "\(base) · \(appLocalizedString("上次使用", locale: locale))"
        }
        return base
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(eyebrowText)
                .appFont(.caption)
                .tracking(0.6)
                .foregroundStyle(AppThemePalette.textSecondary)
                .padding(.bottom, 10)
            Text(host.name)
                .appFont(.hero, weight: .medium)
                .foregroundStyle(AppThemePalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("host-selected-name")
            status
                .padding(.top, 10)
            Text(LocalizedStringKey(host.pcActionDescription))
                .appFont(.caption)
                .foregroundStyle(AppThemePalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
                .accessibilityIdentifier("host-readiness-hint")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actions(expands: Bool) -> some View {
        AppWrappingLayout(spacing: 10, lineSpacing: 10) {
            // 主操作对齐 PC：开始串流 / 唤醒并连接，正宗 Xbox 绿实底 + 纯白字。
            Button(action: onStream) {
                Text(LocalizedStringKey(isStandbyWake ? "唤醒并连接" : "开始串流"))
                    .appFont(.body, weight: .semibold)
                    .foregroundStyle(AppThemePalette.onBrand)
                    .padding(.horizontal, 20)
                    .frame(minWidth: expands ? 128 : 116, minHeight: 44)
                    .background(
                        AppThemePalette.brand,
                        in: RoundedRectangle(cornerRadius: AppLayoutPolicy.rowRadius, style: .continuous)
                    )
                    .opacity(canStream ? 1 : 0.42)
            }
            .buttonStyle(.plain)
            .disabled(!canStream)
            .accessibilityLabel(appLocalizedFormat("开始游玩 %@", locale: locale, host.name))
            .accessibilityHint(appLocalizedString(host.pcActionDescription, locale: locale))
            .accessibilityIdentifier("host-start-stream")

            if !isStreamReady {
                HostActionButton(
                    title: "重新检测状态", systemImage: "arrow.clockwise",
                    isEnabled: !isRefreshing, isLoading: isRefreshing, expands: false, action: onRecheck,
                    accessibilityLabel: appLocalizedString("重新检测状态", locale: locale),
                    accessibilityHint: appLocalizedString("刷新主机电源与远程游玩状态", locale: locale),
                    identifier: "host-recheck-status"
                )
            }

            HostActionButton(
                title: "已安装游戏", systemImage: "books.vertical",
                isEnabled: true, expands: false, action: onInstalled,
                accessibilityLabel: appLocalizedString("已安装游戏", locale: locale),
                accessibilityHint: appLocalizedString("查看主机上的游戏与存储空间", locale: locale),
                identifier: "host-open-installed"
            )

            if let powerAction {
                HostActionButton(
                    title: isPowerExecuting ? powerAction.executingTitle : powerAction.title,
                    systemImage: "power",
                    isEnabled: isPowerEnabled, isLoading: isPowerExecuting, expands: false,
                    action: onPower,
                    accessibilityLabel: appLocalizedFormat(
                        powerAction == .powerOn ? "开机 %@" : "关机 %@", locale: locale, host.name),
                    accessibilityHint: appLocalizedString(
                        powerAction == .powerOn ? "启动当前主机" : "关闭当前主机", locale: locale),
                    identifier: "host-power"
                )
            }
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            Circle().fill(host.statusColor).frame(width: 6, height: 6)
            Text(LocalizedStringKey(host.pcStatusTitle))
                .appFont(.body)
                .foregroundStyle(AppThemePalette.textSecondary)
        }.fixedSize()
    }
}

/// 严格参考 PC `Home.vue` `.home-page__facts`：等宽双卡分别呈现「远程能力与网络」与「主机存储」。
private struct HostFactsSection: View {
    @Environment(\.locale) private var locale
    let host: XboxHostSummary
    let width: CGFloat

    private var storageDevicesWithMetrics: [XboxHostStorageSummary] {
        host.storageDevices.filter { $0.freeBytes != nil || $0.totalBytes != nil }
    }

    var body: some View {
        let showsStorage = !storageDevicesWithMetrics.isEmpty
        if width >= 540 && showsStorage {
            HStack(alignment: .top, spacing: 16) {
                capabilitiesCard
                storageCard
            }
            .accessibilityIdentifier("host-facts-section")
        } else {
            VStack(alignment: .leading, spacing: 16) {
                capabilitiesCard
                if showsStorage { storageCard }
            }
            .accessibilityIdentifier("host-facts-section")
        }
    }

    private var capabilitiesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("远程能力与网络")
                .appFont(.caption, weight: .semibold)
                .tracking(0.4)
                .foregroundStyle(AppThemePalette.textSecondary)
            AppWrappingLayout(spacing: 8, lineSpacing: 8) {
                capabilityPill(title: "远程游玩", active: host.consoleStreamingEnabled != false)
                capabilityPill(title: "远程唤醒", active: host.remoteManagementEnabled == true)
            }
            if host.wirelessWarning == true {
                warningRow("主机当前使用无线网络，串流可能受干扰或抖动", id: "host-wireless-warning")
            }
            if host.outOfHomeWarning == true {
                warningRow("当前不在同一局域网，外网串流延迟可能升高", id: "host-out-of-home-warning")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appSurface(radius: 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("host-capabilities-card")
    }

    private func capabilityPill(title: String, active: Bool) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(active ? AppThemePalette.success : AppThemePalette.textSecondary)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(
                "\(Text(LocalizedStringKey(title))) · \(Text(LocalizedStringKey(active ? "可用" : "未开启")))"
            )
            .appFont(.caption)
            .foregroundStyle(AppThemePalette.textSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(AppThemePalette.filterTrack, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    private func warningRow(_ message: String, id: String) -> some View {
        Text(LocalizedStringKey(message))
            .appFont(.caption)
            .foregroundStyle(AppThemePalette.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                AppThemePalette.warning.opacity(0.16),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(AppThemePalette.warning.opacity(0.28), lineWidth: 1)
            }
            .accessibilityIdentifier(id)
    }

    private var storageCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("主机存储")
                .appFont(.caption, weight: .semibold)
                .tracking(0.4)
                .foregroundStyle(AppThemePalette.textSecondary)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(storageDevicesWithMetrics) { device in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(device.name)
                                .appFont(.bodySmall)
                                .foregroundStyle(AppThemePalette.textSecondary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(storageFreeText(device))
                                .appFont(.bodySmall, weight: .semibold)
                                .monospacedDigit()
                                .foregroundStyle(AppThemePalette.textPrimary)
                        }
                        if let fraction = device.usedFraction {
                            ProgressView(value: fraction)
                                .tint(AppThemePalette.success)
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appSurface(radius: 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("host-storage-card")
    }

    private func storageFreeText(_ device: XboxHostStorageSummary) -> String {
        guard let free = device.freeBytes else {
            return appLocalizedString("空间同步中", locale: locale)
        }
        let freeFormatted = ByteCountFormatter.string(
            fromByteCount: Int64(clamping: free), countStyle: .file)
        return appLocalizedFormat("可用 %@", locale: locale, freeFormatted)
    }
}

private struct HostSwitcherItem: View {
    let host: XboxHostSummary
    let isSelected: Bool
    var body: some View {
        HStack(spacing: AppLayoutPolicy.itemSpacing) {
            Image(host.consoleAssetName).resizable().scaledToFit()
                .frame(width: 30, height: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(host.name).appFont(.bodySmall, weight: .medium)
                    .foregroundStyle(AppThemePalette.textPrimary).lineLimit(1)
                HStack(spacing: 5) {
                    Circle().fill(host.statusColor).frame(width: 5, height: 5)
                    Text(LocalizedStringKey(host.statusTitle)).appFont(.caption)
                        .foregroundStyle(AppThemePalette.textSecondary).lineLimit(1)
                }
                Text(LocalizedStringKey(host.readinessDescription))
                    .appFont(.caption)
                    .foregroundStyle(AppThemePalette.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(AppLayoutPolicy.rowInset)
        .frame(minWidth: 196, maxWidth: 224, minHeight: 74)
        .background {
            if isSelected {
                AppSelectionBackdrop(
                    outline: RoundedRectangle(
                        cornerRadius: AppLayoutPolicy.cardRadius, style: .continuous))
            } else {
                Color.clear.appSurface(radius: AppLayoutPolicy.cardRadius)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isSelected {
                Circle()
                    .fill(AppThemePalette.brandAccent)
                    .frame(width: 6, height: 6)
                    .padding(10)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("选择主机，长按显示电源操作")
    }
}

private enum HostPowerAction: Equatable {
    case powerOn
    case powerOff

    var title: String {
        switch self {
        case .powerOn: "开机"
        case .powerOff: "关机"
        }
    }

    var executingTitle: String {
        switch self {
        case .powerOn: "正在开机…"
        case .powerOff: "正在关机…"
        }
    }
}

private struct HostActionButton: View {
    let title: String
    let systemImage: String
    let isEnabled: Bool
    var isLoading: Bool = false
    var expands: Bool = false
    let action: () -> Void
    let accessibilityLabel: String
    let accessibilityHint: String
    let identifier: String

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .semibold))
                }
                Text(LocalizedStringKey(title))
                    .appFont(.bodySmall, weight: .medium)
                    .lineLimit(1)
            }
            .foregroundStyle(AppThemePalette.textPrimary)
            .padding(.horizontal, 12)
            .frame(maxWidth: expands ? .infinity : nil, minHeight: 44)
            .appSurface(radius: AppLayoutPolicy.rowRadius)
            .opacity(isEnabled || isLoading ? 1 : 0.38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(accessibilityHint)
        .accessibilityIdentifier(identifier)
    }
}

private struct HostListLoadingView: View {
    var body: some View {
        AppPageScroll {
            VStack(alignment: .leading, spacing: AppLayoutPolicy.sectionSpacing) {
                // 骨架屏与真实 HostOverviewHero 保持左图右文结构一致，消除加载完成后布局跳变。
                HStack(alignment: .center, spacing: AppLayoutPolicy.pageInset) {
                    RoundedRectangle(cornerRadius: AppLayoutPolicy.cardRadius)
                        .fill(.quaternary)
                        .frame(width: 148, height: 210)
                    VStack(alignment: .leading, spacing: AppLayoutPolicy.groupSpacing) {
                        Capsule().fill(.quaternary).frame(width: 150, height: 22)
                        Capsule().fill(.quaternary).frame(width: 110, height: 14)
                        Capsule().fill(.quaternary).frame(width: 132, height: 12)
                        Capsule().fill(.quaternary).frame(width: 96, height: 12)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: AppLayoutPolicy.itemSpacing) {
                    RoundedRectangle(cornerRadius: AppLayoutPolicy.rowRadius)
                        .fill(.quaternary).frame(height: 48)
                    HStack(spacing: AppLayoutPolicy.itemSpacing) {
                        RoundedRectangle(cornerRadius: AppLayoutPolicy.rowRadius)
                            .fill(.quaternary).frame(height: 44)
                        RoundedRectangle(cornerRadius: AppLayoutPolicy.rowRadius)
                            .fill(.quaternary).frame(height: 44)
                    }
                }
                VStack(alignment: .leading, spacing: AppLayoutPolicy.groupSpacing) {
                    VStack(alignment: .leading, spacing: 10) {
                        Capsule().fill(.quaternary).frame(width: 108, height: 12)
                        HStack(spacing: 8) {
                            Capsule().fill(.quaternary).frame(width: 116, height: 28)
                            Capsule().fill(.quaternary).frame(width: 116, height: 28)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .appSurface(radius: AppLayoutPolicy.cardRadius)
                    VStack(alignment: .leading, spacing: 10) {
                        Capsule().fill(.quaternary).frame(width: 84, height: 12)
                        Capsule().fill(.quaternary).frame(height: 12)
                        Capsule().fill(.quaternary).frame(height: 6)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .appSurface(radius: AppLayoutPolicy.cardRadius)
                }
            }
            .padding(AppLayoutPolicy.pageInset)
            .frame(maxWidth: AppLayoutPolicy.contentMaximumWidth)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .skeletonPulse(accessibilityLabel: "正在载入主机")
    }
}
