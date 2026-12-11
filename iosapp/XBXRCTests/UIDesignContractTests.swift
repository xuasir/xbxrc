import Foundation
import XCTest

@testable import XBXRC

final class UIDesignContractTests: XCTestCase {
    // MARK: - WCAG 2.1 Contrast Gate

    private func relativeLuminance(_ hex: UInt32) -> Double {
        func linear(_ channel: UInt32) -> Double {
            let srgb = Double(channel) / 255.0
            return srgb <= 0.03928 ? srgb / 12.92 : pow((srgb + 0.055) / 1.055, 2.4)
        }
        let r = linear((hex >> 16) & 255)
        let g = linear((hex >> 8) & 255)
        let b = linear(hex & 255)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    private func contrastRatio(_ a: UInt32, _ b: UInt32) -> Double {
        let la = relativeLuminance(a)
        let lb = relativeLuminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    func testPaletteMeetsWCAGAAAcrossDarkAndLightSurfaces() {
        let darkPairs: [(String, UInt32, UInt32, Double)] = [
            ("textPrimary/canvas", AppThemePaletteHex.textPrimaryDark, AppThemePaletteHex.canvasDark, 4.5),
            ("textSecondary/canvas", AppThemePaletteHex.textSecondaryDark, AppThemePaletteHex.canvasDark, 4.5),
            ("onBrand/brand", AppThemePaletteHex.onBrandDark, AppThemePaletteHex.brandDark, 4.5),
            ("brandAccent/canvas", AppThemePaletteHex.brandAccentDark, AppThemePaletteHex.canvasDark, 4.5),
            ("brandAccent/filterTrack", AppThemePaletteHex.brandAccentDark, AppThemePaletteHex.filterTrackDark, 4.5),
            ("textPrimary/filterSelection", AppThemePaletteHex.textPrimaryDark, AppThemePaletteHex.filterSelectionDark, 4.5),
            ("success/canvas", AppThemePaletteHex.successDark, AppThemePaletteHex.canvasDark, 4.5),
            ("warning/canvas", AppThemePaletteHex.warningDark, AppThemePaletteHex.canvasDark, 4.5),
            ("danger/canvas", AppThemePaletteHex.dangerDark, AppThemePaletteHex.canvasDark, 4.5),
            ("info/canvas", AppThemePaletteHex.infoDark, AppThemePaletteHex.canvasDark, 4.5),
        ]
        for (name, fg, bg, floor) in darkPairs {
            let ratio = contrastRatio(fg, bg)
            XCTAssertGreaterThanOrEqual(ratio, floor, "Dark \(name) contrast \(ratio) < \(floor)")
        }

        let lightPairs: [(String, UInt32, UInt32, Double)] = [
            ("textPrimary/canvas", AppThemePaletteHex.textPrimaryLight, AppThemePaletteHex.canvasLight, 4.5),
            ("textSecondary/canvas", AppThemePaletteHex.textSecondaryLight, AppThemePaletteHex.canvasLight, 4.5),
            ("onBrand/brand", AppThemePaletteHex.onBrandLight, AppThemePaletteHex.brandLight, 4.5),
            ("brandAccent/canvas", AppThemePaletteHex.brandAccentLight, AppThemePaletteHex.canvasLight, 4.5),
            ("brandAccent/filterTrack", AppThemePaletteHex.brandAccentLight, AppThemePaletteHex.filterTrackLight, 4.5),
            ("textPrimary/filterSelection", AppThemePaletteHex.textPrimaryLight, AppThemePaletteHex.filterSelectionLight, 4.5),
            ("success/canvas", AppThemePaletteHex.successLight, AppThemePaletteHex.canvasLight, 4.5),
            ("warning/canvas", AppThemePaletteHex.warningLight, AppThemePaletteHex.canvasLight, 4.5),
            ("danger/canvas", AppThemePaletteHex.dangerLight, AppThemePaletteHex.canvasLight, 4.5),
            ("info/canvas", AppThemePaletteHex.infoLight, AppThemePaletteHex.canvasLight, 4.5),
        ]
        for (name, fg, bg, floor) in lightPairs {
            let ratio = contrastRatio(fg, bg)
            XCTAssertGreaterThanOrEqual(ratio, floor, "Light \(name) contrast \(ratio) < \(floor)")
        }
    }

    // MARK: - Single-Loading Owner Governance

    func testGroupedRequestPlannerEmitsAtMostOneLoadingWhilePreservingAllFailures() {
        let busyInitial = SectionRequestStatus(phase: .loading, isBusy: true, hasSnapshot: false)
        let busyRefresh = SectionRequestStatus(phase: .loaded, isBusy: true, hasSnapshot: true)
        let failed = SectionRequestStatus(
            phase: .failed, isBusy: false, hasSnapshot: true,
            failure: SectionRequestFailure(kind: .network))
        let authFailed = SectionRequestStatus(
            phase: .failed, isBusy: false, hasSnapshot: false,
            failure: SectionRequestFailure(kind: .authentication))

        let plan = AppGroupedRequestPlanner.plan(
            [
                .init(identifier: "primary", status: busyInitial, silentLoading: false, showsAuthenticationFailure: false),
                .init(identifier: "secondary", status: busyRefresh, silentLoading: false, showsAuthenticationFailure: false),
                .init(identifier: "artwork", status: busyInitial, silentLoading: true, showsAuthenticationFailure: false),
                .init(identifier: "storage", status: failed, silentLoading: false, showsAuthenticationFailure: false),
                .init(identifier: "auth", status: authFailed, silentLoading: false, showsAuthenticationFailure: false),
            ],
            isPullRefreshing: false
        )

        XCTAssertEqual(plan.activeLoadingIdentifier, "primary")
        XCTAssertFalse(plan.isUpdatingSnapshot)
        XCTAssertEqual(plan.failedIdentifiers, ["storage"])
    }

    func testGroupedRequestPlannerSuppressesLoadingForSnapshotsPullRefreshAndSilentSources() {
        let busyWithSnapshot = SectionRequestStatus(phase: .loaded, isBusy: true, hasSnapshot: true)
        let busyCold = SectionRequestStatus(phase: .loading, isBusy: true, hasSnapshot: false)

        let silentOnly = AppGroupedRequestPlanner.plan(
            [
                .init(identifier: "presence", status: busyCold, silentLoading: true, showsAuthenticationFailure: false),
                .init(identifier: "social", status: busyCold, silentLoading: true, showsAuthenticationFailure: false),
            ],
            isPullRefreshing: false
        )
        XCTAssertNil(silentOnly.activeLoadingIdentifier)

        let pullRefreshing = AppGroupedRequestPlanner.plan(
            [
                .init(identifier: "games", status: busyCold, silentLoading: false, showsAuthenticationFailure: false),
            ],
            isPullRefreshing: true
        )
        XCTAssertNil(pullRefreshing.activeLoadingIdentifier)

        // 已有快照时的增量刷新严禁在正文流插入行内 loading，避免整页上下跳动。
        let updatingSnapshots = AppGroupedRequestPlanner.plan(
            [
                .init(identifier: "a", status: busyWithSnapshot, silentLoading: false, showsAuthenticationFailure: false),
                .init(identifier: "b", status: busyWithSnapshot, silentLoading: false, showsAuthenticationFailure: false),
            ],
            isPullRefreshing: false
        )
        XCTAssertNil(updatingSnapshots.activeLoadingIdentifier)
        XCTAssertFalse(updatingSnapshots.isUpdatingSnapshot)
    }

    // MARK: - Naming Parity, Host Facts & Localization

    func testCloudShelfAndBrowserTitlesStayConsistent() {
        XCTAssertEqual(CloudLibraryPage.newGames.title, LibraryCollectionKind.newlyAdded.title)
        XCTAssertEqual(CloudLibraryPage.all.title, LibraryCollectionKind.all.title)
        XCTAssertEqual(CloudLibraryPage.recent.title, LibraryCollectionKind.recent.title)
        XCTAssertEqual(CloudLibraryPage.popular.title, LibraryCollectionKind.popular.title)
        XCTAssertEqual(CloudLibraryPage.leaving.title, LibraryCollectionKind.leaving.title)
        XCTAssertEqual(CloudLibraryPage.favorites.title, LibraryCollectionKind.favorites.title)
    }

    func testHostSummaryExposesReadinessAndNetworkWarnings() {
        let offlineHost = XboxHostSummary(
            id: "h1", commandID: "c1", streamTargetID: "s1", name: "Living Room",
            consoleType: "XboxSeriesS", locale: "en-US", region: "US",
            powerState: "Off", remoteManagementEnabled: true, consoleStreamingEnabled: true,
            wirelessWarning: true, outOfHomeWarning: true, storageDevices: []
        )
        XCTAssertFalse(offlineHost.canStartRemotePlay)
        XCTAssertEqual(offlineHost.wirelessWarning, true)
        XCTAssertEqual(offlineHost.outOfHomeWarning, true)
        XCTAssertFalse(offlineHost.readinessDescription.isEmpty)
    }

    func testLibraryPresentationMetadataLocalizesForEnglishLocale() {
        let game = CloudLibraryGame(
            productID: "P1",
            streamTitleID: "T1",
            xboxTitleID: "1",
            name: "Halo",
            publisherName: "Xbox Game Studios",
            description: "",
            tileURL: nil,
            posterURL: nil,
            heroURL: nil,
            artworkURL: nil,
            categories: ["Shooter"],
            supportedInputTypes: ["Controller"],
            hasEntitlement: true,
            isRecentlyPlayed: false,
            isNew: true,
            lastPlayedAt: nil,
            playtimeMinutes: nil,
            achievementProgress: nil
        )
        let enLocale = Locale(identifier: "en")
        let subtitle = LibraryPresentation.metadata(for: game, kind: .newlyAdded, locale: enLocale)
        XCTAssertTrue(
            subtitle.contains("Recently Added to Game Pass") || subtitle.contains("Game Pass"),
            "Unexpected English subtitle: \(subtitle)")
        XCTAssertFalse(
            subtitle.contains("新入库"), "English subtitle must not leak bare Chinese: \(subtitle)")
    }

    func testLocalizableStringCatalogHasCompleteEnglishTranslationsForAllCJKKeys() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let catalogURL = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("XBXRC/Resources/Localizable.xcstrings")
        let data = try Data(contentsOf: catalogURL)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: [String: Any]])

        var missing: [String] = []
        for (key, value) in strings {
            let hasCJK = key.unicodeScalars.contains { $0.value >= 0x4E00 && $0.value <= 0x9FFF }
            guard hasCJK else { continue }
            let localizations = value["localizations"] as? [String: Any]
            let en = localizations?["en"] as? [String: Any]
            let unit = en?["stringUnit"] as? [String: Any]
            let translated = unit?["value"] as? String
            if translated?.isEmpty ?? true {
                missing.append(key)
            }
        }
        XCTAssertTrue(missing.isEmpty, "Missing English translations in Localizable.xcstrings: \(missing.sorted())")
    }

    func testStreamingInteractionCopyHasExplicitBilingualTranslations() throws {
        let catalogURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("XBXRC/Resources/Localizable.xcstrings")
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: [String: Any]])
        let translations = [
            "已恢复标准画面": "Standard picture restored",
            "已恢复应用默认画面": "App default picture restored",
            "已保存为下次串流默认画面": "Saved as the default picture for future streams",
            "画面比例：%@": "Aspect ratio: %@",
            "返回串流菜单": "Return to streaming menu",
            "返回画面设置": "Return to picture settings",
            "收起选项": "Collapse options",
            "展开选项": "Expand options",
            "重置亮度": "Reset brightness",
            "重置对比度": "Reset contrast",
            "重置饱和度": "Reset saturation",
            "清除搜索": "Clear search",
            "已展开": "Expanded",
            "已收起": "Collapsed",
            "已恢复声音": "Audio unmuted",
        ]
        for (key, english) in translations {
            let entry = try XCTUnwrap(strings[key], "Missing streaming copy: \(key)")
            XCTAssertNotEqual(entry["extractionState"] as? String, "stale", key)
            let localizations = try XCTUnwrap(entry["localizations"] as? [String: [String: Any]])
            for (language, expected) in [("en", english), ("zh-Hans", key)] {
                let unit = try XCTUnwrap(localizations[language]?["stringUnit"] as? [String: String])
                XCTAssertEqual(unit["state"], "translated", "\(key): \(language)")
                XCTAssertEqual(unit["value"], expected, "\(key): \(language)")
                XCTAssertEqual(appLocalizedString(key, locale: Locale(identifier: language)), expected)
            }
        }
        XCTAssertEqual(
            appLocalizedFormat("画面比例：%@", locale: Locale(identifier: "en"), "Fit"),
            "Aspect ratio: Fit")
    }

    // MARK: - PC Brand & Feature Parity Contracts

    func testStartupPagePreferenceResolvesCorrectPrimarySection() {
        var prefs = MobilePreferences()
        prefs.startupPage = .hosts
        XCTAssertEqual(AppSection.resolvedStartup(from: prefs), .hosts)

        prefs.startupPage = .library
        XCTAssertEqual(AppSection.resolvedStartup(from: prefs), .library)

        prefs.startupPage = .last
        prefs.lastPrimaryTab = "my"
        XCTAssertEqual(AppSection.resolvedStartup(from: prefs), .my)

        prefs.lastPrimaryTab = "invalid"
        XCTAssertEqual(prefs.normalized().lastPrimaryTab, "hosts")
    }

    func testCloudCatalogFilterEngineSupportsPopularLeavingAndMouseKeyboard() {
        let games = [
            CloudLibraryGame(
                productID: "A", streamTitleID: "TA", xboxTitleID: "1",
                name: "Alpha", publisherName: "PubA", description: "",
                tileURL: nil, posterURL: nil, heroURL: nil, artworkURL: nil,
                categories: ["Action"], supportedInputTypes: ["Controller", "MouseKeyboard"],
                hasEntitlement: true, isRecentlyPlayed: false, isNew: false,
                lastPlayedAt: nil, playtimeMinutes: nil, achievementProgress: nil,
                popularRank: 2, leavingRank: 1),
            CloudLibraryGame(
                productID: "B", streamTitleID: "TB", xboxTitleID: "2",
                name: "Beta", publisherName: "PubB", description: "",
                tileURL: nil, posterURL: nil, heroURL: nil, artworkURL: nil,
                categories: ["Action"], supportedInputTypes: ["Controller", "Touch"],
                hasEntitlement: true, isRecentlyPlayed: false, isNew: false,
                lastPlayedAt: nil, playtimeMinutes: nil, achievementProgress: nil,
                popularRank: 0, leavingRank: 5),
        ]

        let popular = CloudCatalogFilterEngine.filterAndSort(
            games, search: "", category: "all", inputFilter: .all, sort: .popular)
        XCTAssertEqual(popular.map(\.productID), ["B", "A"])

        let leaving = CloudCatalogFilterEngine.filterAndSort(
            games, search: "", category: "all", inputFilter: .all, sort: .leaving)
        XCTAssertEqual(leaving.map(\.productID), ["A", "B"])

        let mnkOnly = CloudCatalogFilterEngine.filterAndSort(
            games, search: "", category: "all", inputFilter: .mouseKeyboard, sort: .name)
        XCTAssertEqual(mnkOnly.map(\.productID), ["A"])
    }

    func testCloudLanguageSupportSorterPrioritizesPreferredAndAppLocale() {
        let list = [
            CloudLanguageSupport(locale: "fr-FR", interface: 1, audio: 1, subtitles: 1),
            CloudLanguageSupport(locale: "zh-CN", interface: 1, audio: 0, subtitles: 1),
            CloudLanguageSupport(locale: "ja-JP", interface: 1, audio: 1, subtitles: 1),
            CloudLanguageSupport(locale: "en-US", interface: 1, audio: 1, subtitles: 1),
        ]
        let sorted = CloudLanguageSupportSorter.sort(
            list, preferredGameLocale: "ja-JP", appLocale: Locale(identifier: "zh-Hans"))
        XCTAssertEqual(sorted.prefix(3).map(\.locale), ["ja-JP", "zh-CN", "en-US"])
    }

    func testSettingsSearchCatalogFindsItemsAcrossGroups() {
        let bitrateHits = SettingsSearchCatalog.search("码率", locale: Locale(identifier: "zh-Hans"))
        XCTAssertTrue(bitrateHits.contains(where: { $0.id == "codecBitrate" && $0.route == .streaming }))

        let turnHits = SettingsSearchCatalog.search("TURN", locale: Locale(identifier: "en"))
        XCTAssertTrue(turnHits.contains(where: { $0.id == "ipv6Turn" && $0.route == .connection }))

        let startupHits = SettingsSearchCatalog.search("startup", locale: Locale(identifier: "en"))
        XCTAssertTrue(startupHits.contains(where: { $0.id == "startupPage" && $0.route == .general }))
    }

    func testSettingsRowHintSpacingAndLocalizedHintComposition() {
        // 说明块紧贴所属设置项（<= 8pt，兼容 UI 贴附测试）且明显小于到下一项的间距。
        XCTAssertGreaterThan(AppLayoutPolicy.settingsHintSpacing, AppLayoutPolicy.detailSpacing)
        XCTAssertLessThanOrEqual(AppLayoutPolicy.settingsHintSpacing, 8)
        XCTAssertGreaterThan(AppLayoutPolicy.settingsHintRowSpacing, AppLayoutPolicy.settingsRowSpacing)
        XCTAssertGreaterThanOrEqual(
            AppLayoutPolicy.settingsHintRowSpacing,
            AppLayoutPolicy.settingsHintSpacing * 2
        )

        let zh = Locale(identifier: "zh-Hans")
        XCTAssertNil(AppSettingEffect.composeHint(effect: .instant, hint: nil, locale: zh))
        XCTAssertEqual(
            AppSettingEffect.composeHint(effect: .instant, hint: "退出串流后恢复自动锁定", locale: zh),
            "退出串流后恢复自动锁定"
        )
        XCTAssertEqual(
            AppSettingEffect.composeHint(
                effect: .nextConnection,
                hint: "静音可在串流菜单内切换，音量随系统按键调节",
                locale: zh
            ),
            "下次连接生效 · 静音可在串流菜单内切换，音量随系统按键调节"
        )

        let en = Locale(identifier: "en")
        let enComposed = AppSettingEffect.composeHint(
            effect: .nextConnection,
            hint: "静音可在串流菜单内切换，音量随系统按键调节",
            locale: en
        )
        XCTAssertNotNil(enComposed)
        XCTAssertFalse(enComposed?.contains("下次连接生效") ?? true, "English hint must not leak Chinese effect prefix: \(String(describing: enComposed))")
        XCTAssertFalse(enComposed?.contains("静音可在串流菜单内切换") ?? true, "English hint must not leak Chinese hint body: \(String(describing: enComposed))")
    }
}
