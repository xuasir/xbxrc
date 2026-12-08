import CoreGraphics
import Foundation

struct TouchSurfaceInsets: Equatable, Sendable {
  var top: CGFloat = 0
  var left: CGFloat = 0
  var bottom: CGFloat = 0
  var right: CGFloat = 0
}

struct TouchControlSocket: Equatable, Sendable {
  let control: TouchControl
  let center: CGPoint
  let diameter: CGFloat
  let unitSize: CGFloat
  let regionOrder: Int
  var inputRegion: CGRect? = nil
  var usesRectangularHitArea = false
  var id: String { control.id }
  var collisionRadius: CGFloat { max(22, diameter / 2) }
  var hitFrame: CGRect {
    CGRect(
      x: center.x - collisionRadius, y: center.y - collisionRadius,
      width: collisionRadius * 2, height: collisionRadius * 2)
  }
  var frame: CGRect {
    .init(
      x: center.x - diameter / 2, y: center.y - diameter / 2,
      width: diameter, height: diameter)
  }

  func contains(_ point: CGPoint, includeRegion: Bool = true) -> Bool {
    if includeRegion, let inputRegion { return inputRegion.contains(point) }
    if usesRectangularHitArea { return hitFrame.contains(point) }
    if control.kind == .touchpad && !control.renderAsButton {
      return CGPath(
        roundedRect: hitFrame, cornerWidth: collisionRadius * 0.36,
        cornerHeight: collisionRadius * 0.36, transform: nil
      ).contains(point)
    }
    if control.kind == .arcadeButtons {
      return hypot(point.x - center.x, point.y - center.y) <= collisionRadius
        || TouchArcadeGeometry.buttons(in: self).contains { $0.contains(point) }
    }
    return hypot(point.x - center.x, point.y - center.y) <= collisionRadius
  }
}

/// 格斗按键的绘制与组合命中共用同一组圆形区域。
enum TouchArcadeGeometry {
  static func buttons(in socket: TouchControlSocket) -> [TouchControlSocket] {
    let special =
      socket.control.properties["specialPunch"]?.object != nil
      || socket.control.properties["specialKick"]?.object != nil
    let radius = socket.collisionRadius
    let columns = special ? 4 : 3
    let spacing = radius * (special ? 0.42 : 0.6)
    let diameter = radius * (special ? 0.48 : 0.64)
    var buttons: [TouchControlSocket] = []
    for (row, suffix) in ["Punch", "Kick"].enumerated() {
      for (column, prefix) in ["light", "medium", "heavy", "special"].enumerated() {
        let name = prefix + suffix
        guard var properties = socket.control.properties[name]?.object else { continue }
        properties["type"] = .string("button")
        let control = TouchControl(
          id: socket.id + "/" + name, kind: .button, properties: .object(properties),
          compiled: socket.control.compiled?.children[name])
        guard control.visible else { continue }
        let center = CGPoint(
          x: socket.center.x + (CGFloat(column) - CGFloat(columns - 1) / 2) * spacing,
          y: socket.center.y + (CGFloat(row) - 0.5) * radius * 0.8)
        buttons.append(
          .init(
            control: control, center: center, diameter: diameter,
            unitSize: diameter, regionOrder: socket.regionOrder))
      }
    }
    return buttons
  }

  static func activeButtonIDs(at point: CGPoint, in socket: TouchControlSocket) -> Set<String> {
    let buttons = buttons(in: socket)
    let offset = CGPoint(x: point.x - socket.center.x, y: point.y - socket.center.y)
    if abs(offset.x) <= socket.collisionRadius * 0.75,
      abs(offset.y) >= socket.collisionRadius * 0.75,
      hypot(offset.x, offset.y) <= socket.collisionRadius
    {
      let suffix = offset.y < 0 ? "Punch" : "Kick"
      return Set(buttons.filter { $0.id.hasSuffix(suffix) }.map(\.id))
    }
    return Set(buttons.filter { $0.contains(point) }.map(\.id))
  }
}

enum TouchLayoutGeometry {
  static func availableRect(size: CGSize, insets: TouchSurfaceInsets = .init()) -> CGRect {
    CGRect(
      x: insets.left + 12, y: insets.top + 12,
      width: max(1, size.width - insets.left - insets.right - 24),
      height: max(1, size.height - insets.top - insets.bottom - 24))
  }

  static func configured(
    _ sockets: [TouchControlSocket], size: CGSize,
    insets: TouchSurfaceInsets, configuration: TouchLayoutConfiguration
  ) -> [TouchControlSocket] {
    let available = availableRect(size: size, insets: insets)
    let fusion = configuration.base == .fusion
    let configuredScale = configuration.scale.isFinite ? min(1.5, max(0.75, configuration.scale)) : 1
    let source = fusion ? fusionSockets(sockets, available: available, scale: configuredScale) : sockets
    let scale = fusion ? 1 : configuredScale
    return source.map { socket in
      let diameter = min(socket.diameter * scale, min(available.width, available.height))
      let radius = max(22, diameter / 2)
      var center = socket.center
      if let point = configuration.positions[socket.id], point.x.isFinite, point.y.isFinite {
        center = CGPoint(
          x: available.minX + point.x * available.width,
          y: available.minY + point.y * available.height)
      }
      func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        lower <= upper ? min(upper, max(lower, value)) : (lower + upper) / 2
      }
      center.x = clamp(center.x, available.minX + radius, available.maxX - radius)
      center.y = clamp(center.y, available.minY + radius, available.maxY - radius)
      return .init(
        control: socket.control, center: center, diameter: diameter,
        unitSize: socket.unitSize * diameter / socket.diameter,
        regionOrder: socket.regionOrder, inputRegion: socket.inputRegion,
        usesRectangularHitArea: socket.usesRectangularHitArea)
    }
  }

  static func normalizedPosition(
    _ point: CGPoint, size: CGSize, insets: TouchSurfaceInsets = .init()
  ) -> CGPoint {
    let available = availableRect(size: size, insets: insets)
    return CGPoint(
      x: min(1, max(0, (point.x - available.minX) / available.width)),
      y: min(1, max(0, (point.y - available.minY) / available.height)))
  }

  static func sockets(
    content: TouchJSON, size: CGSize, insets: TouchSurfaceInsets = .init(),
    compiledControls: [String: TouchCompiledControl] = [:]
  ) -> [TouchControlSocket] {
    guard size.width > 0, size.height > 0 else { return [] }
    let available = CGRect(
      x: insets.left + 12, y: insets.top + 12,
      width: max(1, size.width - insets.left - insets.right - 24),
      height: max(1, size.height - insets.top - insets.bottom - 24))
    let unit = max(28, min(52, min(available.width / 11.5, available.height / 6.6)))
    let outerRadius = unit * 2.5
    let margin = unit * 3.0
    let centerY = max(available.midY, available.maxY - unit * 2.9)
    var result: [TouchControlSocket] = []
    for (order, side) in ["left", "center", "right"].enumerated() {
      guard let wheel = content[side] else { continue }
      let centerX: CGFloat
      switch side {
      case "left": centerX = available.minX + margin
      case "right": centerX = available.maxX - margin
      default: centerX = available.midX
      }
      let center = CGPoint(x: centerX, y: centerY)
      let inner = wheel["inner"]?.array ?? []
      for (index, item) in inner.enumerated().prefix(4) {
        let angle = CGFloat(index) * 2 * .pi / CGFloat(max(1, inner.count))
        let offset = inner.count == 1 ? 0 : unit * 1.1
        let point = CGPoint(
          x: center.x + cos(angle) * offset,
          y: center.y + sin(angle) * offset)
        append(
          item, id: "\(side)/inner/\(index)", center: point,
          diameter: inner.count == 1 ? unit * 2.3 : unit * 1.2,
          unit: unit, order: order, compiledControls: compiledControls, to: &result)
      }
      var physicalSlot = 0
      for item in wheel["outer"]?.array ?? [] {
        guard physicalSlot < 8 else { break }
        let angle = -.pi / 2 + CGFloat(physicalSlot) * .pi / 4
        let id = "\(side)/outer/\(physicalSlot)"
        if let cluster = item.array {
          let middle = angle + .pi / 8
          let root = CGPoint(
            x: center.x + cos(middle) * outerRadius,
            y: center.y + sin(middle) * outerRadius)
          for (index, child) in cluster.enumerated().prefix(4) {
            let point: CGPoint
            if cluster.count == 1 {
              point = root
            } else if cluster.count == 2 {
              let shift = (CGFloat(index) - 0.5) * unit * 1.2
              point = .init(
                x: root.x + cos(middle + .pi / 2) * shift,
                y: root.y + sin(middle + .pi / 2) * shift)
            } else {
              let childAngle =
                middle + .pi + CGFloat(index) * 2 * .pi / CGFloat(cluster.count)
              point = .init(
                x: root.x + cos(childAngle) * unit * 0.78,
                y: root.y + sin(childAngle) * unit * 0.78)
            }
            append(
              child, id: "\(id)/\(index)", center: point,
              diameter: unit * 1.12, unit: unit, order: order,
              compiledControls: compiledControls, to: &result)
          }
          physicalSlot += 2
        } else {
          let point = CGPoint(
            x: center.x + cos(angle) * outerRadius,
            y: center.y + sin(angle) * outerRadius)
          append(
            item, id: id, center: point, diameter: unit * 1.12,
            unit: unit, order: order, compiledControls: compiledControls, to: &result)
          physicalSlot += 1
        }
      }
    }
    for (index, item) in (content["upper"]?["right"]?.array ?? []).enumerated() {
      append(
        item, id: "upper/right/\(index)",
        center: .init(
          x: available.maxX - unit * (CGFloat(index) + 0.6) * 1.25,
          y: available.minY + unit * 0.6),
        diameter: unit, unit: unit, order: 3, compiledControls: compiledControls, to: &result)
    }
    for side in ["leftCenter", "rightCenter"] {
      let items = content["lower"]?[side]?.array ?? []
      let anchorX =
        side == "leftCenter"
        ? available.midX - unit * 1.8 : available.midX + unit * 1.8
      for (index, item) in items.enumerated() {
        append(
          item, id: "lower/\(side)/\(index)",
          center: .init(
            x: anchorX + (CGFloat(index) - CGFloat(items.count - 1) / 2) * unit * 1.25,
            y: available.maxY - unit * 0.6),
          diameter: unit, unit: unit, order: 4, compiledControls: compiledControls, to: &result)
      }
    }
    if let item = content["lower"]?["center"] {
      append(
        item, id: "lower/center",
        center: .init(x: available.midX, y: available.maxY - unit * 0.6),
        diameter: unit, unit: unit, order: 4, compiledControls: compiledControls, to: &result)
    }
    return result
  }

  static func hitTest(
    _ point: CGPoint, sockets: [TouchControlSocket], includeRegions: Bool = true
  ) -> TouchControlSocket? {
    let candidates = sockets.filter {
      $0.control.visible && $0.contains(point, includeRegion: includeRegions)
    }
    let selectsRegionMarker = !includeRegions && candidates.contains { $0.inputRegion != nil }
    return candidates.min {
      if selectsRegionMarker {
        let first = hypot(point.x - $0.center.x, point.y - $0.center.y)
        let second = hypot(point.x - $1.center.x, point.y - $1.center.y)
        if first != second { return first < second }
      }
      // 融合仅排除当前按钮命中，不用整侧背景屏蔽其他指针。
      if ($0.inputRegion == nil) != ($1.inputRegion == nil) { return $0.inputRegion == nil }
      if $0.regionOrder != $1.regionOrder { return $0.regionOrder < $1.regionOrder }
      if $0.control.priority != $1.control.priority {
        return $0.control.priority > $1.control.priority
      }
      let first = hypot(point.x - $0.center.x, point.y - $0.center.y) / $0.collisionRadius
      let second = hypot(point.x - $1.center.x, point.y - $1.center.y) / $1.collisionRadius
      return first == second ? $0.id < $1.id : first < second
    }
  }

  /// 真实 pt 排布：紧凑手机维持 44pt；放大受可用空间约束，不缩小命中。
  private static func fusionSockets(
    _ sockets: [TouchControlSocket], available: CGRect, scale: Double
  ) -> [TouchControlSocket] {
    // 留半 pt 内边距，避免小数直径的 frame 因浮点舍入越过安全区。
    let available = available.insetBy(dx: 0.5, dy: 0.5)
    guard available.width >= 44, available.height >= 44 else { return [] }
    let diameter = max(44, min(56, CGFloat(48 * scale),
                               (available.width - 18) / 5, (available.height - 12) / 4))
    let radius = diameter / 2
    let column = diameter + 4
    let row = min(column, max(diameter, (available.height - diameter) / 3))
    let narrow = available.width < diameter + column * 5
    let bottomY = available.height - radius
    let shoulderY = bottomY - row * 2
    // 低矮窗口把内侧肩键放进下方空位，为系统三键留出独立顶行。
    let bumperY = shoulderY - row >= radius + diameter ? shoulderY - row : bottomY - row
    let leftX = radius + column
    let rightX = available.width - leftX
    let regionWidth = min(available.width * 0.44, available.width / 2 - 12, 260)
    let regionTop = min(diameter + 12, available.height - 1)
    let leftRegion = CGRect(x: available.minX, y: available.minY + regionTop,
                            width: regionWidth, height: max(1, available.height - regionTop))
    let rightRegion = CGRect(x: available.maxX - regionWidth, y: leftRegion.minY,
                             width: regionWidth, height: leftRegion.height)
    let positions: [String: CGPoint] = [
      "left/outer/0": .init(x: radius, y: shoulderY),
      "left/outer/1": .init(x: leftX, y: bumperY),
      "left/outer/2": .init(x: radius, y: bottomY),
      "left/outer/3": .init(x: leftX, y: shoulderY),
      "left/outer/4": .init(x: leftX, y: bottomY),
      "left/outer/5": .init(x: radius, y: bottomY - row),
      "left/outer/6": .init(x: leftX + column, y: bottomY - row),
      "right/outer/0": .init(x: available.width - radius, y: shoulderY),
      "right/outer/1": .init(x: rightX, y: bumperY),
      "right/outer/2": .init(x: available.width - radius, y: bottomY),
      "right/outer/3": .init(x: rightX, y: bottomY),
      "right/outer/4": .init(x: rightX + column, y: bottomY - row),
      // 窄竖屏把 X 提到 Y 同行，避开左侧方向键的真实 44pt 命中。
      "right/outer/5": .init(x: rightX - column, y: narrow ? shoulderY : bottomY - row),
      "right/outer/6": .init(x: rightX, y: shoulderY),
      "upper/right/0": .init(x: available.width - radius, y: radius),
      "upper/right/1": .init(x: available.width - radius - column, y: radius),
      "upper/right/2": .init(x: available.width - radius - column * 2, y: radius),
    ]
    return sockets.map { socket in
      let region = socket.id == "left/inner/0" ? leftRegion
        : (socket.id == "right/inner/0" ? rightRegion : nil)
      let point = positions[socket.id] ?? CGPoint(
        x: socket.id.hasPrefix("left/") ? regionWidth / 2 : available.width - regionWidth / 2,
        y: max(regionTop + 22, available.height * 0.42))
      return .init(control: socket.control,
                   center: .init(x: available.minX + point.x, y: available.minY + point.y),
                   diameter: region == nil ? diameter : 44,
                   unitSize: region == nil ? diameter : 88,
                   regionOrder: socket.regionOrder, inputRegion: region,
                   usesRectangularHitArea: socket.control.kind == .button)
    }
  }

  private static func append(
    _ item: TouchJSON, id: String, center: CGPoint, diameter: CGFloat,
    unit: CGFloat, order: Int, compiledControls: [String: TouchCompiledControl],
    to result: inout [TouchControlSocket]
  ) {
    guard let type = item["type"]?.string, let kind = TouchControlKind(rawValue: type)
    else { return }
    let compiled = item["_xbxrcControlId"]?.string.flatMap { compiledControls[$0] }
    let control = TouchControl(id: id, kind: kind, properties: item, compiled: compiled)
    guard control.visible else { return }
    result.append(
      .init(
        control: control, center: center,
        diameter: max(20, diameter * CGFloat(control.scale)), unitSize: unit,
        regionOrder: order))
  }
}
