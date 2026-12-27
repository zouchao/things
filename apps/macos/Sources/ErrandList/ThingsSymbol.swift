// J1：Things 官方符号（docs/things-reference/symbols/*.svg，用户下载的，只用在这个自用的克隆里）。
// SVG 作为资源打包（Symbols/ 链到 docs），运行时把 path 解析成 CGPath 再画：NSImage 读 SVG 在 macOS 13
// 上不可靠，这些符号又都是 32×32 的单条路径，只用到 M L H V C S Z，自己解析最稳。SVG 仍是唯一的来源。
//
// 彩色的符号（收件箱、今天、计划、随时、某天、日志、今晚）用 Theme 里的颜色 token，画的时候按当时的外观取色；
// #414750 的单色符号（领域、项目、截止日、重复、When）是模板图，由用的地方按 Theme token 着色（深色下也看得清）。

import AppKit

public enum ThingsSymbol: String, CaseIterable, Sendable {
    case inbox, today, upcoming, anytime, someday, logbook, evening
    case area, project, deadline, `repeat`, when

    /// 彩色符号的颜色 token；单色符号是 nil（模板图，由用的地方着色）。
    public var color: NSColor? {
        switch self {
        case .inbox: Theme.listInbox
        case .today: Theme.listToday
        case .upcoming: Theme.listUpcoming
        case .anytime: Theme.listAnytime
        case .someday: Theme.listSomeday
        case .logbook: Theme.listLogbook
        case .evening: Theme.evening
        case .area, .project, .deadline, .repeat, .when: nil
        }
    }

    /// 日期面板等处原来用的 SF Symbol 名对应的 Things 符号；箭头、＋ 之类没有对应的，返回 nil。
    public init?(systemName: String) {
        switch systemName {
        case "star.fill", "star": self = .today
        case "moon.fill", "moon": self = .evening
        case "archivebox.fill", "archivebox": self = .someday
        case "calendar": self = .upcoming
        case "flag.fill", "flag": self = .deadline
        case "tray.full", "square.stack.3d.up.fill": self = .anytime
        case "arrow.clockwise.circle.fill", "arrow.clockwise": self = .repeat
        default: return nil
        }
    }

    /// SVG 坐标里的路径（32×32，y 向下）。资源读不到时是空路径（什么也不画，不崩）。
    public var path: CGPath { Self.shapes[self]?.path ?? CGMutablePath() }
    public var fillRule: CGPathFillRule { Self.shapes[self]?.rule ?? .winding }

    /// 计划符号的外框（N34，某一天的图标）：去掉中间九个日子，留下框和上面的两个圆环。
    var calendarFrame: CGPath {
        let out = CGMutablePath()
        for part in path.componentsSeparated(using: fillRule) where part.boundingBox.width > 10 { out.addPath(part) }
        return out
    }

    /// 彩色符号用自己的颜色；单色符号是模板图（NSImageView / NSButton 的 contentTintColor 着色）。
    public func image(size: CGFloat) -> NSImage {
        color.map { image(size: size, tint: $0, template: false) } ?? template(size: size)
    }

    /// 模板图：用的地方着色（今天那格的 ★ 选中时变白之类）。
    public func template(size: CGFloat) -> NSImage {
        image(size: size, tint: .black, template: true)
    }

    /// 用指定的颜色 token 画（不是模板图）；画的时候按当时的外观解析颜色。
    public func image(size: CGFloat, tint: NSColor) -> NSImage {
        image(size: size, tint: tint, template: false)
    }

    private func image(size: CGFloat, tint: NSColor, template: Bool) -> NSImage {
        let symbol = self
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            symbol.draw(in: rect, color: Self.resolve(tint))
            return true
        }
        image.accessibilityDescription = Self.descriptionPrefix + rawValue
        image.isTemplate = template
        // 不缓存：缓存的位图是某一种外观下画的，切外观后颜色不变。
        image.cacheMode = .never
        return image
    }

    /// 这张图是哪个符号画的（测试和读屏用）；不是这里画的图返回 nil。
    public static func symbol(of image: NSImage?) -> ThingsSymbol? {
        guard let text = image?.accessibilityDescription, text.hasPrefix(descriptionPrefix) else { return nil }
        return ThingsSymbol(rawValue: String(text.dropFirst(descriptionPrefix.count)))
    }

    static let descriptionPrefix = "errand.things-symbol."

    /// 把 32×32 的符号缩放画进 rect（当前上下文翻转与否都行）。
    func draw(in rect: NSRect, color: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = min(rect.width, rect.height) / 32
        context.saveGState()
        if NSGraphicsContext.current?.isFlipped == true {
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: scale, y: scale)
        } else {
            // SVG 的 y 向下：翻过来
            context.translateBy(x: rect.minX, y: rect.minY + 32 * scale)
            context.scaleBy(x: scale, y: -scale)
        }
        context.addPath(path)
        context.setFillColor(color.cgColor)
        context.fillPath(using: fillRule)
        context.restoreGState()
    }

    /// 按当前的绘制外观解析动态颜色。
    static func resolve(_ color: NSColor) -> NSColor {
        var out = color
        NSAppearance.currentDrawing().performAsCurrentDrawingAppearance { out = color.usingColorSpace(.sRGB) ?? color }
        return out
    }

    // MARK: 读 SVG

    private struct Shape {
        let path: CGPath
        let rule: CGPathFillRule
    }

    /// 第一次用时读全部符号；之后只读不写。
    nonisolated(unsafe) private static let shapes: [ThingsSymbol: Shape] = {
        var out: [ThingsSymbol: Shape] = [:]
        for symbol in allCases {
            guard let url = Bundle.module.url(forResource: symbol.rawValue, withExtension: "svg", subdirectory: "Symbols"),
                  let text = try? String(contentsOf: url, encoding: .utf8),
                  let shape = parse(svg: text) else { continue }
            out[symbol] = shape
        }
        return out
    }()

    /// 文件里所有 `<path d="…">` 合成一条路径（When 是两条：外框和日期格）；有 evenodd 就按 evenodd 填。
    private static func parse(svg: String) -> Shape? {
        let combined = CGMutablePath()
        var rest = svg[...]
        while let start = rest.range(of: " d=\"") {
            rest = rest[start.upperBound...]
            guard let end = rest.firstIndex(of: "\"") else { return nil }
            guard let path = SVGPath.parse(String(rest[..<end])) else { return nil }
            combined.addPath(path)
            rest = rest[end...]
        }
        guard !combined.isEmpty else { return nil }
        return Shape(path: combined, rule: svg.contains("fill-rule=\"evenodd\"") ? .evenOdd : .winding)
    }
}

/// SVG 路径数据（`d` 属性）的解析：M L H V C S Q T Z，大小写都认；弧线（A）不认，返回 nil。
enum SVGPath {
    static func parse(_ data: String) -> CGPath? {
        var scanner = NumberScanner(Array(data.utf8))
        let path = CGMutablePath()
        var current = CGPoint.zero
        var start = CGPoint.zero
        var lastControl: CGPoint?
        var lastQuad: CGPoint?
        var command: UInt8 = 0
        while true {
            scanner.skipSeparators()
            guard let next = scanner.peek() else { break }
            if NumberScanner.isNumberStart(next) {
                // 省略命令：沿用上一个（M 之后是 L）
                guard command != 0 else { return nil }
                if command == UInt8(ascii: "M") { command = UInt8(ascii: "L") }
                if command == UInt8(ascii: "m") { command = UInt8(ascii: "l") }
            } else {
                command = next
                scanner.advance()
            }
            let relative = command >= UInt8(ascii: "a")
            let base = relative ? current : .zero
            func point() -> CGPoint? {
                guard let x = scanner.number(), let y = scanner.number() else { return nil }
                return CGPoint(x: base.x + x, y: base.y + y)
            }
            var control: CGPoint?
            var quad: CGPoint?
            switch command | 0x20 {
            case UInt8(ascii: "m"):
                guard let p = point() else { return nil }
                path.move(to: p)
                current = p
                start = p
            case UInt8(ascii: "l"):
                guard let p = point() else { return nil }
                path.addLine(to: p)
                current = p
            case UInt8(ascii: "h"):
                guard let x = scanner.number() else { return nil }
                current = CGPoint(x: base.x + x, y: current.y)
                path.addLine(to: current)
            case UInt8(ascii: "v"):
                guard let y = scanner.number() else { return nil }
                current = CGPoint(x: current.x, y: base.y + y)
                path.addLine(to: current)
            case UInt8(ascii: "c"):
                guard let c1 = point(), let c2 = point(), let p = point() else { return nil }
                path.addCurve(to: p, control1: c1, control2: c2)
                control = c2
                current = p
            case UInt8(ascii: "s"):
                let c1 = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                guard let c2 = point(), let p = point() else { return nil }
                path.addCurve(to: p, control1: c1, control2: c2)
                control = c2
                current = p
            case UInt8(ascii: "q"):
                guard let c = point(), let p = point() else { return nil }
                path.addQuadCurve(to: p, control: c)
                quad = c
                current = p
            case UInt8(ascii: "t"):
                let c = lastQuad.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                guard let p = point() else { return nil }
                path.addQuadCurve(to: p, control: c)
                quad = c
                current = p
            case UInt8(ascii: "z"):
                path.closeSubpath()
                current = start
            default:
                return nil
            }
            lastControl = control
            lastQuad = quad
        }
        return path.isEmpty ? nil : path
    }

    /// 数字：可带符号、小数点、指数；「1.5-2」「.5.5」这种紧挨着的也拆得开。
    private struct NumberScanner {
        let bytes: [UInt8]
        var index = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        func peek() -> UInt8? { index < bytes.count ? bytes[index] : nil }
        mutating func advance() { index += 1 }

        static func isNumberStart(_ b: UInt8) -> Bool {
            (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9")) || b == UInt8(ascii: "-") || b == UInt8(ascii: "+")
                || b == UInt8(ascii: ".")
        }

        mutating func skipSeparators() {
            while let b = peek(), b == UInt8(ascii: " ") || b == UInt8(ascii: ",") || b == 0x0A || b == 0x0D || b == 0x09 {
                advance()
            }
        }

        mutating func number() -> CGFloat? {
            skipSeparators()
            let begin = index
            if let b = peek(), b == UInt8(ascii: "-") || b == UInt8(ascii: "+") { advance() }
            var digits = false
            var dot = false
            while let b = peek() {
                if b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") {
                    digits = true
                } else if b == UInt8(ascii: "."), !dot {
                    dot = true
                } else {
                    break
                }
                advance()
            }
            if digits, let b = peek(), b == UInt8(ascii: "e") || b == UInt8(ascii: "E") {
                advance()
                if let s = peek(), s == UInt8(ascii: "-") || s == UInt8(ascii: "+") { advance() }
                while let b = peek(), b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") { advance() }
            }
            guard digits, let value = Double(String(decoding: bytes[begin..<index], as: UTF8.self)) else { return nil }
            return CGFloat(value)
        }
    }
}
