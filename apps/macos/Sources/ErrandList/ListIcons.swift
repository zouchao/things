// I1：Things 的彩色列表图标（sidebar-icons-colored.jpg、sidebar-project-mac.png）。侧边栏、列表标题、移动弹窗、
// 快速查找、菜单栏菜单都从这里取，同一个视图同一个图标。J1 起用 Things 官方符号（ThingsSymbol）画；
// 垃圾箱 Things 没有符号，项目在侧边栏和标题上是实时的进度饼（ProgressPie），这两个仍是自己画的。
// N34：平时不在侧边栏里的列表（明天、重复、已归档项目…）也都有图标，照 Things 的 Quick Find；某一天和笔记是 Errand 自己的。
//
// K3：领域和项目的颜色看位置（`Place`）：侧边栏里灰色，内容区（列表标题、分组标题、所有项目、移动菜单）
// 领域是绿色立方体、项目是蓝色进度饼。「所有项目」的两个叠着的蓝圈 Things 没有公开符号，按截图自己画。
//
// 颜色是 Theme 里的动态 token。图片用 drawingHandler：每次画的时候按当时的外观取色，
// 切深色 / 浅色后同一个 NSImage 重画即可，不缓存固定颜色。

import AppKit
import ErrandCommands
import ErrandStore

public enum ListIcon: String, CaseIterable, Sendable {
    // 原始值和 ListKind 一致，快速查找按它对应。
    case inbox, today, upcoming, anytime, someday, logbook, trash, area, project
    /// 「所有项目」（K3）：两个叠着的蓝色圆圈。
    case allProjects = "all_projects"
    /// 「有截止日期」（N17，deadlines-list-mac-user.png）：标题前红色的截止旗标。
    case deadlines
    /// 「明天」（N34）：Things 画的就是计划的粉色日历。
    case tomorrow
    /// 某一天的页（N34，Errand 自己的）：同一个日历，里面只有一格。
    case day
    /// 「重复」（N34）：浅蓝圆底上的深蓝循环箭头，和重复模板标题前的徽章同一个（N13，Things 的标题和 Quick Find）。
    case repeating
    /// 「已归档项目」（N34）：和「所有项目」同一叠，最前面的圆是实心的勾（Things）。
    case loggedProjects = "logged_projects"
    /// 「笔记」（N34，Errand 自己的）：一张折了角、有几行字的纸。
    case notes
    /// 「Jira」（N51，Errand 自己的）：Things 没有外部工单列表，画一张打了孔的标签（票据）。
    case jira
    /// 「Teams」（N65，Errand 自己的）：摄像机，和设置 › Teams 那一栏同一个 SF symbol（video）。
    case teams
    /// 「日历」（N65，Errand 自己的）：日历，和设置 › 日历事件那一栏同一个 SF symbol（calendar）。
    case calendar

    /// 图标画在哪里：侧边栏里领域、项目是灰色，内容区里是绿色、蓝色（K3）。
    public enum Place: Sendable { case sidebar, content }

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
        case .allProjects: self = .allProjects
        case .deadlines: self = .deadlines
        case .tomorrow: self = .tomorrow
        case .day: self = .day
        case .repeating: self = .repeating
        case .loggedProjects: self = .loggedProjects
        case .notes: self = .notes
        case .jira: self = .jira
        case .teams: self = .teams
        case .calendar: self = .calendar
        case .heading, .tag, .items: return nil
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

    /// 在某个位置的颜色：内容区里领域是绿色、项目是蓝色，别的图标在哪里都一样。
    public func color(in place: Place) -> NSColor {
        switch (self, place) {
        case (.area, .content): Theme.areaContent
        case (.project, .content): Theme.projectContent
        default: color
        }
    }

    /// 主色 token（侧边栏里的颜色）。
    public var color: NSColor {
        switch self {
        case .inbox: Theme.listInbox
        case .today: Theme.listToday
        case .upcoming, .tomorrow, .day: Theme.listUpcoming
        case .anytime: Theme.listAnytime
        case .someday: Theme.listSomeday
        case .logbook: Theme.listLogbook
        case .trash: Theme.listTrash
        case .area: Theme.listArea
        case .project: Theme.pie
        case .allProjects, .loggedProjects: Theme.projectContent
        case .repeating: Theme.onRepeatBadge
        case .notes: Theme.listNotes
        case .deadlines: Theme.deadlineIcon
        case .jira: Theme.listJira
        case .teams: Theme.listTeams
        case .calendar: Theme.listCalendar
        }
    }

    /// 画这个图标的 Things 符号；没有公开符号的自己画。
    public var symbol: ThingsSymbol? {
        switch self {
        case .inbox: .inbox
        case .today: .today
        case .upcoming, .tomorrow: .upcoming
        case .anytime: .anytime
        case .someday: .someday
        case .logbook: .logbook
        case .area: .area
        case .deadlines: .deadline
        case .trash, .project, .allProjects, .loggedProjects, .day, .repeating, .notes, .jira, .teams, .calendar: nil
        }
    }

    /// 用 SF symbol 画的图标（N65）：和设置页那几栏的图标同族（Jira 是 ticket、Teams 是 video、日历是 calendar）。
    /// 别的图标要么是 Things 官方符号（`symbol`），要么自己画。
    public var systemSymbol: String? {
        switch self {
        case .teams: "video"
        case .calendar: "calendar"
        default: nil
        }
    }

    /// 侧边栏 16pt，列表标题 24pt（Things 的「★ Today」）。
    public static let sidebarSize: CGFloat = 16
    public static let titleSize: CGFloat = 24

    /// 彩色（非模板）图片；画的时候按当前外观取色。默认是侧边栏的颜色。
    public func image(size: CGFloat, place: Place = .sidebar) -> NSImage {
        let icon = self
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            icon.draw(in: rect, place: place)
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
    private static let descriptionPrefix = "errand.list-icon."

    // MARK: 画法

    func draw(in rect: NSRect, place: Place = .sidebar) {
        let color = Self.resolve(self.color(in: place))
        if let symbol {
            symbol.draw(in: rect, color: color)
            return
        }
        if let name = systemSymbol { return drawSystemSymbol(name, in: rect, color: color) }
        if self == .repeating { return RepeatMarkImage.drawBadge(in: rect.insetBy(dx: rect.width / 16, dy: rect.height / 16)) }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // 自己画的：16×16 的网格，按 rect 缩放
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / 16, y: rect.height / 16)
        switch self {
        case .trash: drawBin(color)
        case .allProjects: drawStack(color, closed: false)
        case .loggedProjects: drawStack(color, closed: true)
        case .day: drawDay(color)
        case .notes: drawNote(color)
        case .jira: drawTicket(color)
        default: drawPie(color)
        }
        context.restoreGState()
    }

    /// 按当前的绘制外观解析动态颜色。
    private static func resolve(_ color: NSColor) -> NSColor { ThingsSymbol.resolve(color) }

    /// SF symbol（N65）：按字形自己的比例缩放、居中，四周留出 1/8 的边距（不贴边、不被裁），
    /// 再用这个图标的主色染一遍。染色在**另一张图**里做（sourceAtop 只染画到的像素），
    /// 免得把目标上下文里已经画好的东西一起染了。
    private func drawSystemSymbol(_ name: String, in rect: NSRect, color: NSColor) {
        let box = rect.insetBy(dx: rect.width / 8, dy: rect.height / 8)
        let config = NSImage.SymbolConfiguration(pointSize: box.height, weight: .regular)
        guard let glyph = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let size = glyph.size
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(box.width / size.width, box.height / size.height)
        let target = NSSize(width: size.width * scale, height: size.height * scale)
        let tinted = NSImage(size: target, flipped: false) { r in
            glyph.draw(in: r)
            color.set()
            r.fill(using: .sourceAtop)
            return true
        }
        tinted.cacheMode = .never
        tinted.draw(in: NSRect(x: box.midX - target.width / 2, y: box.midY - target.height / 2,
                              width: target.width, height: target.height))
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

    /// 所有项目（all-projects-mac.jpg）：左下一个完整的圆圈，右上两道露出来的弧，像一叠项目。
    /// 已归档项目：前面的圆是实心的勾，和完成的项目一样（Things 的 Logged Projects）。
    private func drawStack(_ color: NSColor, closed: Bool) {
        if closed { ProgressPie.drawClosed(color: color, in: NSRect(x: 0.2, y: 0.2, width: 12, height: 12)) }
        color.setStroke()
        if !closed {
            let front = NSBezierPath(ovalIn: NSRect(x: 1.2, y: 1.2, width: 10, height: 10))
            front.lineWidth = 1.5
            front.stroke()
        }
        for (n, offset) in [CGFloat(1.8), 3.6].enumerated() {
            let center = NSPoint(x: 6.2 + offset, y: 6.2 + offset)
            let arc = NSBezierPath()
            // 只画后面那一圈露在前一个圆外面的右上部分。
            arc.appendArc(withCenter: center, radius: 5, startAngle: n == 0 ? -10 : -5, endAngle: n == 0 ? 100 : 95)
            arc.lineWidth = 1.4
            arc.lineCapStyle = .round
            arc.stroke()
        }
    }

    /// 某一天：Things 的日历外框（计划符号去掉九格），中间一个实心的格子。
    private func drawDay(_ color: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // 符号的坐标是 32×32、y 向下。
        context.translateBy(x: 0, y: 16)
        context.scaleBy(x: 0.5, y: -0.5)
        context.addPath(ThingsSymbol.upcoming.calendarFrame)
        context.setFillColor(color.cgColor)
        context.fillPath(using: ThingsSymbol.upcoming.fillRule)
        context.addPath(CGPath(roundedRect: CGRect(x: 11.5, y: 13, width: 9, height: 9), cornerWidth: 2, cornerHeight: 2, transform: nil))
        context.fillPath()
    }

    /// 笔记：实心的纸，右上折角，三行字是镂空的（和 Things 的日志一样，底色透出来）。
    private func drawNote(_ color: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let page = CGMutablePath()
        page.move(to: CGPoint(x: 4.4, y: 0.9))
        page.addArc(tangent1End: CGPoint(x: 13.4, y: 0.9), tangent2End: CGPoint(x: 13.4, y: 11), radius: 1.8)
        page.addLine(to: CGPoint(x: 13.4, y: 11.2))
        page.addLine(to: CGPoint(x: 9.5, y: 15.1))
        page.addArc(tangent1End: CGPoint(x: 2.6, y: 15.1), tangent2End: CGPoint(x: 2.6, y: 1), radius: 1.8)
        page.addArc(tangent1End: CGPoint(x: 2.6, y: 0.9), tangent2End: CGPoint(x: 8, y: 0.9), radius: 1.8)
        page.closeSubpath()
        for (y, width) in [(9.0, 4.4), (6.4, 6.0), (3.8, 6.0)] {
            page.addPath(CGPath(roundedRect: CGRect(x: 5, y: y - 0.55, width: width, height: 1.1), cornerWidth: 0.55, cornerHeight: 0.55, transform: nil))
        }
        context.addPath(page)
        context.setFillColor(color.cgColor)
        context.fillPath(using: .evenOdd)
    }

    /// Jira（N51）：一张横着的标签，左端是尖的，靠尖的地方一个镂空的孔。
    /// Things 的侧边栏图标都是单色实心的简单字形（sidebar-icons-colored.jpg），这张照那个风格画。
    private func drawTicket(_ color: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let tag = CGMutablePath()
        tag.move(to: CGPoint(x: 5.6, y: 3.4))
        tag.addLine(to: CGPoint(x: 12.6, y: 3.4))
        tag.addArc(tangent1End: CGPoint(x: 14.4, y: 3.4), tangent2End: CGPoint(x: 14.4, y: 5.2), radius: 1.8)
        tag.addLine(to: CGPoint(x: 14.4, y: 10.8))
        tag.addArc(tangent1End: CGPoint(x: 14.4, y: 12.6), tangent2End: CGPoint(x: 12.6, y: 12.6), radius: 1.8)
        tag.addLine(to: CGPoint(x: 5.6, y: 12.6))
        tag.addLine(to: CGPoint(x: 1.8, y: 8))
        tag.closeSubpath()
        tag.addEllipse(in: CGRect(x: 5.1, y: 6.85, width: 2.3, height: 2.3))
        context.addPath(tag)
        context.setFillColor(color.cgColor)
        context.fillPath(using: .evenOdd)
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
    /// 侧边栏里领域、项目是灰色；列表标题、快速查找等内容区里是绿色、蓝色（K3）。
    public let place: ListIcon.Place

    public var icon: ListIcon? {
        didSet {
            guard icon != oldValue || image == nil else { return }
            image = icon?.image(size: side, place: place)
            setAccessibilityElement(false)
        }
    }

    public init(size: CGFloat, place: ListIcon.Place = .sidebar) {
        side = size
        self.place = place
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
