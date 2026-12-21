// I1：Things 的彩色列表图标（sidebar-icons-colored.jpg、sidebar-project-mac.png），自己用矢量画，
// 不用 Things 的位图。侧边栏、列表标题、移动弹窗、快速查找、菜单栏菜单都从这里取，同一个视图同一个图标。
//
// 颜色是 Theme 里的动态 token。图片用 drawingHandler：每次画的时候按当时的外观取色，
// 切深色 / 浅色后同一个 NSImage 重画即可，不缓存固定颜色。

import AppKit
import DaybookCommands
import DaybookStore

public enum ListIcon: String, CaseIterable, Sendable {
    // 原始值和 ListKind 一致，快速查找按它对应。
    case inbox, today, upcoming, anytime, someday, logbook, trash, area, project

    public init?(_ view: ViewID) {
        switch view {
        case .inbox: self = .inbox
        case .today: self = .today
        case .upcoming: self = .upcoming
        case .anytime: self = .anytime
        case .someday: self = .someday
        case .logbook: self = .logbook
        case .trash: self = .trash
        case .area: self = .area
        case .project: self = .project
        case .heading, .tag, .repeating: return nil
        }
    }

    public init(_ destination: MoveDestination) {
        switch destination {
        case .inbox: self = .inbox
        case .today: self = .today
        case .anytime: self = .anytime
        case .someday: self = .someday
        case .trash: self = .trash
        case .project: self = .project
        case .area: self = .area
        }
    }

    public init?(_ kind: ListKind) {
        self.init(rawValue: kind.rawValue)
    }

    /// 主色 token。
    public var color: NSColor {
        switch self {
        case .inbox: Theme.listInbox
        case .today: Theme.listToday
        case .upcoming: Theme.listUpcoming
        case .anytime: Theme.listAnytime
        case .someday: Theme.listSomeday
        case .logbook: Theme.listLogbook
        case .trash: Theme.listTrash
        case .area: Theme.listArea
        case .project: Theme.pie
        }
    }

    /// 侧边栏 16pt，列表标题 24pt（Things 的「★ Today」）。
    public static let sidebarSize: CGFloat = 16
    public static let titleSize: CGFloat = 24

    /// 彩色（非模板）图片；画的时候按当前外观取色。
    public func image(size: CGFloat) -> NSImage {
        let icon = self
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            icon.draw(in: rect)
            return true
        }
        image.accessibilityDescription = Self.descriptionPrefix + rawValue
        image.isTemplate = false
        // 不缓存：缓存的位图是某一种外观下画的，切外观后颜色不变。
        image.cacheMode = .never
        return image
    }

    /// 这张图是哪个图标画的（测试和读屏用）；不是这里画的图返回 nil。
    public static func icon(of image: NSImage?) -> ListIcon? {
        guard let text = image?.accessibilityDescription, text.hasPrefix(descriptionPrefix) else { return nil }
        return ListIcon(rawValue: String(text.dropFirst(descriptionPrefix.count)))
    }

    /// 图片的读屏描述记下图标名；用图标的控件自己有文字标签，图片本身不朗读。
    private static let descriptionPrefix = "daybook.list-icon."

    // MARK: 画法：16×16 的网格，按 rect 缩放

    func draw(in rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / 16, y: rect.height / 16)
        let color = Self.resolve(self.color)
        let glyph = Self.resolve(Theme.listGlyph)
        switch self {
        case .inbox: drawInbox(color, glyph)
        case .today: drawStar(color)
        case .upcoming: drawCalendar(color, glyph)
        case .anytime: drawLayers(color)
        case .someday: drawArchive(color, glyph)
        case .logbook: drawBook(color, glyph)
        case .trash: drawBin(color)
        case .area: drawCube(color)
        case .project: drawPie(color)
        }
        context.restoreGState()
    }

    /// 按当前的绘制外观解析动态颜色。
    private static func resolve(_ color: NSColor) -> NSColor {
        var out = color
        NSAppearance.currentDrawing().performAsCurrentDrawingAppearance { out = color.usingColorSpace(.sRGB) ?? color }
        return out
    }

    /// 蓝色圆角方块，上半是白色托盘，中间一个向下的口。
    private func drawInbox(_ color: NSColor, _ glyph: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: 1, y: 1, width: 14, height: 14), xRadius: 3.2, yRadius: 3.2).fill()
        glyph.setFill()
        let tray = NSBezierPath(roundedRect: NSRect(x: 3.4, y: 8, width: 9.2, height: 4.8), xRadius: 1, yRadius: 1)
        tray.append(NSBezierPath(roundedRect: NSRect(x: 5.6, y: 5.6, width: 4.8, height: 3.4), xRadius: 0.8, yRadius: 0.8))
        tray.fill()
    }

    /// 黄色五角星，圆一点的角。
    private func drawStar(_ color: NSColor) {
        let center = NSPoint(x: 8, y: 7.6)
        let star = NSBezierPath()
        for i in 0..<10 {
            let radius: CGFloat = i % 2 == 0 ? 7.6 : 3.3
            let angle = CGFloat.pi / 2 + CGFloat(i) * .pi / 5
            let p = NSPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
            if i == 0 { star.move(to: p) } else { star.line(to: p) }
        }
        star.close()
        star.lineJoinStyle = .round
        star.lineWidth = 1
        color.setFill()
        color.setStroke()
        star.fill()
        star.stroke()
    }

    /// 红色日历：实心外框和顶栏，白色的日期区，里面是 4×2 的小格。
    private func drawCalendar(_ color: NSColor, _ glyph: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: 1.5, y: 1.5, width: 13, height: 13), xRadius: 2.6, yRadius: 2.6).fill()
        glyph.setFill()
        NSBezierPath(roundedRect: NSRect(x: 2.9, y: 2.9, width: 10.2, height: 8), xRadius: 1.1, yRadius: 1.1).fill()
        color.withAlphaComponent(0.75).setFill()
        for row in 0..<2 {
            for column in 0..<4 {
                NSRect(x: 4 + CGFloat(column) * 2.2, y: 4.3 + CGFloat(row) * 2.6, width: 1.4, height: 1.4).fill()
            }
        }
    }

    /// 青绿色的三层：最上一层是实心菱形，下面两层是越来越淡的折线。
    private func drawLayers(_ color: NSColor) {
        for (i, alpha) in [(2, 0.55), (1, 0.8)] as [(Int, CGFloat)] {
            let y = 9.6 - CGFloat(i) * 2.9
            let chevron = NSBezierPath()
            chevron.move(to: NSPoint(x: 1.2, y: y))
            chevron.line(to: NSPoint(x: 8, y: y - 3.6))
            chevron.line(to: NSPoint(x: 14.8, y: y))
            chevron.lineWidth = 1.7
            chevron.lineCapStyle = .round
            chevron.lineJoinStyle = .round
            color.withAlphaComponent(alpha).setStroke()
            chevron.stroke()
        }
        let top = NSBezierPath()
        top.move(to: NSPoint(x: 8, y: 14.4))
        top.line(to: NSPoint(x: 15, y: 10.4))
        top.line(to: NSPoint(x: 8, y: 6.4))
        top.line(to: NSPoint(x: 1, y: 10.4))
        top.close()
        top.lineJoinStyle = .round
        top.lineWidth = 0.8
        color.setFill()
        color.setStroke()
        top.fill()
        top.stroke()
    }

    /// 卡其色的档案盒：深一点的盖子，浅一点的盒身，中间一个把手槽。
    private func drawArchive(_ color: NSColor, _ glyph: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: 2, y: 1.5, width: 12, height: 8.6), xRadius: 1, yRadius: 1).fill()
        (color.shadow(withLevel: 0.15) ?? color).setFill()
        NSBezierPath(roundedRect: NSRect(x: 1, y: 10.4, width: 14, height: 3.8), xRadius: 1, yRadius: 1).fill()
        glyph.withAlphaComponent(0.9).setFill()
        NSBezierPath(roundedRect: NSRect(x: 5.8, y: 6.8, width: 4.4, height: 1.5), xRadius: 0.75, yRadius: 0.75).fill()
    }

    /// 绿色的书：左边深一点的书脊，封面上一个白色的勾。
    private func drawBook(_ color: NSColor, _ glyph: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: 2.5, y: 1, width: 11, height: 14), xRadius: 1.6, yRadius: 1.6).fill()
        (color.shadow(withLevel: 0.2) ?? color).setFill()
        NSBezierPath(roundedRect: NSRect(x: 2.5, y: 1, width: 2.4, height: 14), xRadius: 1.2, yRadius: 1.2).fill()
        let check = NSBezierPath()
        check.move(to: NSPoint(x: 6.4, y: 8.1))
        check.line(to: NSPoint(x: 8.3, y: 6.1))
        check.line(to: NSPoint(x: 11.4, y: 10.2))
        check.lineWidth = 1.6
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        glyph.setStroke()
        check.stroke()
    }

    /// 灰色垃圾桶描边：盖子、把手、桶身和两条竖线。
    private func drawBin(_ color: NSColor) {
        color.setStroke()
        let lid = NSBezierPath()
        lid.move(to: NSPoint(x: 2, y: 12.6))
        lid.line(to: NSPoint(x: 14, y: 12.6))
        lid.move(to: NSPoint(x: 6, y: 12.6))
        lid.line(to: NSPoint(x: 6.4, y: 14.4))
        lid.line(to: NSPoint(x: 9.6, y: 14.4))
        lid.line(to: NSPoint(x: 10, y: 12.6))
        let body = NSBezierPath()
        body.move(to: NSPoint(x: 3.4, y: 12.4))
        body.line(to: NSPoint(x: 4.3, y: 1.6))
        body.line(to: NSPoint(x: 11.7, y: 1.6))
        body.line(to: NSPoint(x: 12.6, y: 12.4))
        body.move(to: NSPoint(x: 6.6, y: 10))
        body.line(to: NSPoint(x: 6.8, y: 4))
        body.move(to: NSPoint(x: 9.4, y: 10))
        body.line(to: NSPoint(x: 9.2, y: 4))
        for path in [lid, body] {
            path.lineWidth = 1.3
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
        }
    }

    /// 绿色描边的立方体（Things 的领域）：六边形外框，三条棱交在中心。
    private func drawCube(_ color: NSColor) {
        let cube = NSBezierPath()
        let points = [NSPoint(x: 8, y: 15), NSPoint(x: 14.2, y: 11.6), NSPoint(x: 14.2, y: 4.4),
                      NSPoint(x: 8, y: 1), NSPoint(x: 1.8, y: 4.4), NSPoint(x: 1.8, y: 11.6)]
        cube.move(to: points[0])
        points.dropFirst().forEach { cube.line(to: $0) }
        cube.close()
        let center = NSPoint(x: 8, y: 8.2)
        cube.move(to: points[5])
        cube.line(to: center)
        cube.line(to: points[1])
        cube.move(to: center)
        cube.line(to: points[3])
        cube.lineWidth = 1.3
        cube.lineJoinStyle = .round
        color.setStroke()
        cube.stroke()
    }

    /// 项目：灰色细圆圈（进度在 ProgressPie 里画；这里是没有进度时的样子）。
    private func drawPie(_ color: NSColor) {
        let ring = NSBezierPath(ovalIn: NSRect(x: 1.6, y: 1.6, width: 12.8, height: 12.8))
        ring.lineWidth = 1.4
        color.setStroke()
        ring.stroke()
    }
}

/// 显示一个列表图标的视图：侧边栏（16pt）、列表标题（24pt）、移动弹窗和快速查找的行。
/// 外观变化时重画，颜色跟着变。
public final class ListIconView: NSImageView {
    public let side: CGFloat

    public var icon: ListIcon? {
        didSet {
            guard icon != oldValue || image == nil else { return }
            image = icon?.image(size: side)
            setAccessibilityElement(false)
        }
    }

    public init(size: CGFloat) {
        side = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        imageScaling = .scaleProportionallyUpOrDown
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    public override var intrinsicContentSize: NSSize { NSSize(width: side, height: side) }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
