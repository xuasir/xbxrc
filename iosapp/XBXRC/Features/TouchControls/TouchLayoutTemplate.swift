import CoreGraphics
import Foundation

enum TouchLayoutOrientation: String, Codable, CaseIterable, Identifiable, Sendable {
    case landscape, portrait
    var id: String { rawValue }
    var title: String { self == .landscape ? "横屏" : "竖屏" }
    var previewSize: CGSize {
        self == .landscape ? CGSize(width: 844, height: 390) : CGSize(width: 390, height: 844)
    }
    init(size: CGSize) { self = size.height > size.width ? .portrait : .landscape }
}

struct TouchLayoutAppearance: Codable, Equatable, Sendable {
    var opacity = 0.65
    var scale = 1.0
    static let opacityRange = 0.2...1.0
    static let scaleRange = 0.75...1.5

    func normalized() -> Self {
        .init(
            opacity: opacity.isFinite ? min(1, max(0.2, opacity)) : 0.65,
            scale: scale.isFinite ? min(1.5, max(0.75, scale)) : 1)
    }
}

enum TouchLayoutBase: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard, fusion

    init?(id: String) {
        guard let base = Self.allCases.first(where: { $0.id == id }) else { return nil }
        self = base
    }

    var id: String { self == .fusion ? "touch-fusion" : "classic" }
    var title: String { self == .fusion ? "触屏融合" : "通用 Xbox" }
}

/// 模板记录基底、位置和外观；Xbox 动作继续来自随包布局的公共编译结果。
struct TouchLayoutTemplate: Codable, Equatable, Identifiable, Sendable {
    static let maximumCount = 20
    static let standardID = TouchLayoutBase.standard.id
    var version = 1
    var id = UUID().uuidString
    var name = ""
    var landscape: [String: TouchPoint] = [:]
    var portrait: [String: TouchPoint] = [:]
    var appearance = TouchLayoutAppearance()
    var base: TouchLayoutBase = .standard

    private enum CodingKeys: String, CodingKey {
        case version, id, name, landscape, portrait, appearance, base
    }

    var isPreset: Bool { id == base.id }
    var selection: TouchLayoutSelection { isPreset ? .preset(base) : .template(id) }

    func configuration(for orientation: TouchLayoutOrientation) -> TouchLayoutConfiguration {
        .init(identity: id, positions: positions(for: orientation), scale: appearance.scale, base: base)
    }

    func positions(for orientation: TouchLayoutOrientation) -> [String: TouchPoint] {
        orientation == .landscape ? landscape : portrait
    }

    mutating func setPosition(
        _ position: CGPoint, for id: String, orientation: TouchLayoutOrientation
    ) {
        if orientation == .landscape {
            landscape[id] = TouchPoint(position)
        } else {
            portrait[id] = TouchPoint(position)
        }
    }

    mutating func resetPositions(for orientation: TouchLayoutOrientation) {
        if orientation == .landscape { landscape = [:] } else { portrait = [:] }
    }

    func normalized() -> Self? {
        guard version == 1 else { return nil }
        var value = self
        if isPreset {
            value.name = base.title
        } else {
            guard let uuid = UUID(uuidString: id) else { return nil }
            value.id = uuid.uuidString
            value.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        }
        value.appearance = appearance.normalized()
        let validControlIDs = Self.controlIDs(for: base)
        func positions(_ source: [String: TouchPoint]) -> [String: TouchPoint] {
            source.filter {
                validControlIDs.contains($0.key) && $0.value.x.isFinite && $0.value.y.isFinite
            }
            .mapValues { TouchPoint(CGPoint(x: min(1, max(0, $0.x)), y: min(1, max(0, $0.y)))) }
        }
        value.landscape = positions(landscape)
        value.portrait = positions(portrait)
        return value
    }

    static func normalized(_ templates: [Self]) -> [Self] {
        var ids: Set<String> = []
        return templates.compactMap { template in
            guard !template.isPreset, let value = template.normalized(),
                ids.insert(value.id).inserted
            else { return nil }
            return value
        }.prefix(maximumCount).map { $0 }
    }

    // 随包资源只解析一次，设置归一化与编辑器共享当前标准控件身份。
    static let standardControlIDs: Set<String> = {
        guard let layout = try? TouchLayoutCatalog.standard() else { return [] }
        return Set(
            TouchLayoutGeometry.sockets(
                content: layout.content, size: CGSize(width: 844, height: 390)
            ).map(\.id))
    }()

    static let fusionControlIDs: Set<String> = {
        guard let layout = try? TouchLayoutCatalog.preset(.fusion) else { return [] }
        return Set(TouchLayoutGeometry.sockets(content: layout.content,
            size: CGSize(width: 844, height: 390)).map(\.id))
    }()

    static func controlIDs(for base: TouchLayoutBase) -> Set<String> {
        base == .fusion ? fusionControlIDs : standardControlIDs
    }
}

extension TouchLayoutTemplate {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        landscape = try values.decode([String: TouchPoint].self, forKey: .landscape)
        portrait = try values.decode([String: TouchPoint].self, forKey: .portrait)
        appearance = try values.decode(TouchLayoutAppearance.self, forKey: .appearance)
        // 旧模板或未知基底不从当前选择推断，严格回到标准合同。
        base = (try? values.decode(TouchLayoutBase.self, forKey: .base)) ?? .standard
    }
}

/// 某个模板损坏时仍保留同一偏好快照中的其他有效模板。
struct TouchLayoutTemplateList: Decodable {
    let templates: [TouchLayoutTemplate]
    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var result: [TouchLayoutTemplate] = []
        while !container.isAtEnd {
            let item = try container.superDecoder()
            if let template = try? TouchLayoutTemplate(from: item) { result.append(template) }
        }
        templates = result
    }
}

struct TouchLayoutConfiguration: Equatable, Sendable {
    var identity = TouchLayoutTemplate.standardID
    var positions: [String: TouchPoint] = [:]
    var scale = 1.0
    var base: TouchLayoutBase = .standard
}

extension MobilePreferences {
    func touchPreset(_ base: TouchLayoutBase) -> TouchLayoutTemplate {
        if let saved = touchPresetOverrides[base.id] { return saved }
        return TouchLayoutTemplate(
            id: base.id, name: base.title,
            appearance: .init(opacity: touchOpacity, scale: touchScale), base: base)
    }
    var selectedTouchTemplate: TouchLayoutTemplate? {
        touchLayoutTemplates.first { $0.id == touchLayoutID }
    }
    var selectedTouchLayout: TouchLayoutTemplate {
        selectedTouchTemplate ?? touchPreset(TouchLayoutBase(id: touchLayoutID) ?? .standard)
    }
    var selectedTouchBase: TouchLayoutBase { selectedTouchLayout.base }
    var selectedTouchLayoutName: String { selectedTouchLayout.name }
    var selectedTouchAppearance: TouchLayoutAppearance { selectedTouchLayout.appearance }
    func touchConfiguration(for orientation: TouchLayoutOrientation) -> TouchLayoutConfiguration {
        selectedTouchLayout.configuration(for: orientation)
    }

    func newTouchTemplateName(locale: Locale = .current) -> String {
        let names = Set(touchLayoutTemplates.map(\.name))
        var number = 1
        var name: String
        repeat {
            name = appLocalizedFormat("自定义布局 %lld", locale: locale, number)
            number += 1
        } while names.contains(name)
        return name
    }

    @discardableResult
    mutating func saveTouchTemplate(_ draft: TouchLayoutTemplate, asNew: Bool = false) -> Bool {
        var template = draft
        if asNew { template.id = UUID().uuidString }
        guard var normalized = template.normalized() else { return false }
        if normalized.name.isEmpty { normalized.name = newTouchTemplateName() }
        if normalized.isPreset {
            touchPresetOverrides[normalized.id] = normalized
        } else if let index = touchLayoutTemplates.firstIndex(where: { $0.id == normalized.id }) {
            touchLayoutTemplates[index] = normalized
        } else {
            guard touchLayoutTemplates.count < TouchLayoutTemplate.maximumCount else {
                return false
            }
            touchLayoutTemplates.append(normalized)
        }
        touchLayoutID = normalized.id
        return true
    }

    mutating func deleteTouchTemplate(_ id: String) {
        touchLayoutTemplates.removeAll { $0.id == id }
        if touchLayoutID == id { touchLayoutID = TouchLayoutTemplate.standardID }
        if recentCustomTouchLayoutID == TouchLayoutSelection.template(id).persistentID {
            recentCustomTouchLayoutID = nil
        }
    }

    mutating func saveTouchAppearance(_ appearance: TouchLayoutAppearance, for id: String) {
        let appearance = appearance.normalized()
        if let base = TouchLayoutBase(id: id) {
            var preset = touchPreset(base)
            preset.appearance = appearance
            touchPresetOverrides[id] = preset
        } else if let index = touchLayoutTemplates.firstIndex(where: { $0.id == id }) {
            touchLayoutTemplates[index].appearance = appearance
        }
    }
}

/// 一次拖动或滑块手势只记录一次，撤销保留另一方向及其余按键。
struct TouchLayoutEditHistory {
    var draft: TouchLayoutTemplate
    private let original: TouchLayoutTemplate
    private var previous: [TouchLayoutTemplate] = []
    private var changeStart: TouchLayoutTemplate?
    var canUndo: Bool { !previous.isEmpty }
    var hasChanges: Bool { draft != original }

    init(_ template: TouchLayoutTemplate) {
        draft = template
        original = template
    }
    mutating func beginChange() { if changeStart == nil { changeStart = draft } }
    mutating func endChange() {
        guard let before = changeStart else { return }
        changeStart = nil
        guard before != draft else { return }
        previous.append(before)
        if previous.count > 32 { previous.removeFirst() }
    }
    mutating func undo() {
        endChange()
        if let before = previous.popLast() { draft = before }
    }
    mutating func restoreDefaults() {
        endChange()
        beginChange()
        draft.portrait = [:]
        draft.landscape = [:]
        draft.appearance = .init()
        endChange()
    }
    mutating func resetControl(_ id: String, orientation: TouchLayoutOrientation) {
        beginChange()
        if orientation == .landscape {
            draft.landscape.removeValue(forKey: id)
        } else {
            draft.portrait.removeValue(forKey: id)
        }
        endChange()
    }
}

extension MobilePreferences {
    func favoriteTouchLayout(for titleID: String, in layouts: [XboxSavedTouchLayout])
        -> XboxSavedTouchLayout?
    {
        guard let id = gameTouchLayoutIDs[titleID] else { return nil }
        return layouts.first { $0.id == id && $0.xboxTitleId == titleID }
    }
    mutating func setFavoriteTouchLayout(_ item: XboxSavedTouchLayout) {
        gameTouchLayoutIDs[item.xboxTitleId] = item.id
    }
    mutating func reconcileSavedTouchLayouts(_ layouts: [XboxSavedTouchLayout]) {
        let identities = Dictionary(uniqueKeysWithValues: layouts.map { ($0.id, $0.xboxTitleId) })
        gameTouchLayoutIDs = gameTouchLayoutIDs.filter { identities[$0.value] == $0.key }
        savedTouchAppearances = savedTouchAppearances.filter { identities[$0.key] != nil }
    }
    func savedTouchAppearance(for id: String) -> TouchLayoutAppearance {
        savedTouchAppearances[id] ?? .init(opacity: touchOpacity, scale: touchScale)
    }
}
