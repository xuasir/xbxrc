import Foundation

struct TouchLayoutChoice: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let titleID: String?
    let layout: TouchLayout
}

enum TouchLayoutCatalog {
    static func standard(bundle: Bundle = .main) throws -> TouchLayout {
        guard let layout = try read("generic", bundle: bundle).first else {
            throw TouchLayoutError.invalid("通用 Xbox 布局为空")
        }
        return layout
    }

    static func preset(_ base: TouchLayoutBase, bundle: Bundle = .main) throws -> TouchLayout {
        switch base {
        case .standard: try standard(bundle: bundle)
        case .fusion: try fusionPreset.get()
        }
    }

    /// 独立内置预设仍走公共编译器，不修改标准资源或 Rust IR。
    private static let fusionPreset = Result<TouchLayout, Error> {
        let document = """
        {"content": {
          "left": {
            "inner": [{"type":"joystick","relative":true,"axis":{"input":"axisXY","output":"leftJoystick"}}],
            "outer": [
              {"type":"button","action":"leftTrigger"},
              {"type":"button","action":"leftBumper"},
              {"type":"button","action":"leftThumb"},
              {"type":"button","action":"dPadUp"},
              {"type":"button","action":"dPadDown"},
              {"type":"button","action":"dPadLeft"},
              {"type":"button","action":"dPadRight"}]
          },
          "right": {
            "inner": [{"type":"touchpad","axis":{"input":"axisXY","output":"rightJoystick"}}],
            "outer": [
              {"type":"button","action":"rightTrigger"},
              {"type":"button","action":"rightBumper"},
              {"type":"button","action":"rightThumb"},
              {"type":"button","action":"gamepadA"},
              {"type":"button","action":"gamepadB"},
              {"type":"button","action":"gamepadX"},
              {"type":"button","action":"gamepadY"}]
          },
          "upper": {"right": [
            {"type":"button","action":"guide"},
            {"type":"button","action":"menu"},
            {"type":"button","action":"view"}]}
        }}
        """
        guard var layout = try TouchLayoutNormalizer.decode(
            Data(document.utf8), defaultID: TouchLayoutBase.fusion.id).first else {
            throw TouchLayoutError.invalid("触屏融合布局为空")
        }
        layout.base = .fusion
        return layout
    }

    static func read(_ resource: String, bundle: Bundle = .main) throws -> [TouchLayout] {
        guard
            let url = bundle.url(
                forResource: resource, withExtension: "json", subdirectory: "TouchLayouts")
                ?? bundle.url(forResource: resource, withExtension: "json")
        else { throw TouchLayoutError.invalid("资源 \(resource) 缺失") }
        return try TouchLayoutNormalizer.decode(Data(contentsOf: url), defaultID: resource)
    }

    static func builtIn(bundle: Bundle = .main) throws -> [TouchLayoutChoice] {
        let generic = try read("generic", bundle: bundle)
        let forza = try read("forza-layouts", bundle: bundle)
        let official = try read("official-layout", bundle: bundle)
        return generic.map {
            .init(id: "generic:\($0.id)", title: "通用 Xbox", titleID: nil, layout: $0)
        }
            + [.init(id: TouchLayoutBase.fusion.id, title: TouchLayoutBase.fusion.title,
                     titleID: nil, layout: try preset(.fusion))]
            + forza.map {
                .init(
                    id: "forza:\($0.id)",
                    title: $0.id.contains("throttle") ? "地平线 5 · 踏板" : "地平线 5 · 按键",
                    titleID: "2030093255", layout: $0)
            }
            + official.map {
                .init(id: "official:\($0.id)", title: "官方格式示例", titleID: nil, layout: $0)
            }
    }
}
