// I1：Things 的彩色列表图标（sidebar-icons-colored.jpg、sidebar-project-mac.png）。侧边栏、列表标题、移动弹窗、
// 快速查找、菜单栏菜单都从这里取，同一个视图同一个图标。J1 起用 Things 官方符号（ThingsSymbol）画；
// 垃圾箱 Things 没有符号，项目在侧边栏和标题上是实时的进度饼（ProgressPie），这两个仍是自己画的。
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

    /// 画这个图标的 Things 符号；垃圾箱和项目（空的进度圈）没有，自己画。
    public var symbol: ThingsSymbol? {
        switch self {
        case .inbox: .inbox
        case .today: .today
        case .upcoming: .upcoming
        case .anytime: .anytime
        case .someday: .someday
        case .logbook: .logbook
        case .area: .area
        case .trash, .project: nil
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

    // MARK: 画法

    func draw(in rect: NSRect) {
        let color = Self.resolve(self.color)
        if let symbol {
            symbol.draw(in: rect, color: color)
            return
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // 自己画的两个：16×16 的网格，按 rect 缩放
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / 16, y: rect.height / 16)
        if self == .trash { drawBin(color) } else { drawPie(color) }
        context.restoreGState()
    }

    /// 按当前的绘制外观解析动态颜色。
    private static func resolve(_ color: NSColor) -> NSColor { ThingsSymbol.resolve(color) }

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
