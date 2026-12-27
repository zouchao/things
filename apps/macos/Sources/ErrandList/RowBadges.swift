// 行上和卡片里的小部件（E1，对照 Things 3 的列表行和展开的卡片）：
// - 标签：灰色描边的胶囊（Errand、Phone），不是逗号分隔的文字；
// - 「某天」的虚线复选框；
// - 卡片里的标签行（H1、H3）：实心胶囊排成一行（放不下换行），点了在卡片里编辑标签；
// - 卡片底部的日期行：「📅 周二 11月11日 🔔 19:00」「⚑ 截止：周五 11月14日  还剩 17 天」，点了打开对应的编辑，× 移除。
// 颜色全部来自 Theme，在 draw 里按当时的外观解析。

import AppKit
import ErrandStore

/// 标签胶囊：圆角描边 + 小号灰字。
final class TagPillView: NSView {
    static let font = NSFont.systemFont(ofSize: 10.5)
    static let hPadding: CGFloat = 6
    static let height: CGFloat = 15

    let title: String

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize {
        let w = ceil((title as NSString).size(withAttributes: [.font: Self.font]).width)
        return NSSize(width: w + 2 * Self.hPadding, height: Self.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        border.lineWidth = 1
        Theme.controlBorder.withAlphaComponent(0.6).setStroke()
        border.stroke()
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: Theme.fg2]
        let size = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(at: NSPoint(x: Self.hPadding, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// 卡片里的标签行（H1、H3，Things 的卡片）：已打的标签是实心胶囊，在备注、清单下面，日期行上面；放不下时换行。
/// 编辑标签时输入框（TagInputBox）跟在最后一个胶囊后面。整行是一个按钮：点空白处（或 Tab 到这里按空格）开始编辑标签，
/// 点胶囊开始编辑并选中那个胶囊（onPillClick）；读屏读「标签：家、跑腿」。
final class CardTagRow: NSButton {
    private(set) var titles: [String] = []
    private(set) var pills: [CardTagPill] = []
    /// 选中的胶囊（蓝色），⌫ 去掉它。
    var selectedIndex: Int? {
        didSet { for (i, pill) in pills.enumerated() { pill.isSelected = i == selectedIndex } }
    }
    /// 编辑时放在最后一个胶囊后面的输入框；nil 表示不在这一行。
    private(set) var caret: NSView?
    var onPillClick: ((Int) -> Void)?
    private lazy var height = heightAnchor.constraint(equalToConstant: TaskListModel.tagRowHeight)

    /// 输入框在一行里至少要这么宽，不够就换到下一行。
    static let caretMinWidth: CGFloat = 60
    static let pillSpacing: CGFloat = 4

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        bezelStyle = .regularSquare
        title = ""
        imagePosition = .noImage
        identifier = NSUserInterfaceItemIdentifier("tags.edit")
        setAccessibilityRole(.button)
        height.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// 换成这些标签（按库里的顺序）。没变不重建胶囊。
    func show(_ titles: [String]) {
        setAccessibilityLabel(L10n.format("card.tags_spoken", titles.joined(separator: L10n["repeat.list_separator"])))
        toolTip = L10n["command.tags.edit"]
        guard titles != self.titles else { return }
        self.titles = titles
        pills.forEach { $0.removeFromSuperview() }
        pills = titles.map(CardTagPill.init)
        pills.forEach { addSubview($0) }
        if let selectedIndex, selectedIndex >= pills.count { self.selectedIndex = nil }
        needsLayout = true
    }

    /// 把输入框放进这一行（最后一个胶囊后面），nil 拿走。
    func setCaret(_ view: NSView?) {
        guard view !== caret else { return }
        if let caret, caret.superview === self { caret.removeFromSuperview() }
        caret = view
        if let view { addSubview(view) }
        needsLayout = true
    }

    /// 胶囊和输入框在宽 `width` 的一行里怎么摆（翻转坐标，从上往下），一共几行。卡片高度按同一个函数算（TaskListModel）。
    static func arrange(pillWidths: [CGFloat], caret: Bool, width: CGFloat) -> (pills: [NSRect], caret: NSRect?, lines: Int) {
        let lineHeight = TaskListModel.tagRowHeight
        let step = lineHeight + TaskListModel.tagLineSpacing
        var x: CGFloat = 0
        var line = 0
        var rects: [NSRect] = []
        for w in pillWidths {
            let w = min(w, width)
            if x > 0, x + w > width {
                line += 1
                x = 0
            }
            rects.append(NSRect(x: x, y: CGFloat(line) * step, width: w, height: lineHeight))
            x += w + pillSpacing
        }
        var caretRect: NSRect?
        if caret {
            if x > 0, width - x < caretMinWidth {
                line += 1
                x = 0
            }
            caretRect = NSRect(x: x, y: CGFloat(line) * step, width: max(width - x, caretMinWidth), height: lineHeight)
        }
        let lines = rects.isEmpty && caretRect == nil ? 0 : line + 1
        return (rects, caretRect, lines)
    }

    static func lines(titles: [String], caret: Bool, width: CGFloat) -> Int {
        arrange(pillWidths: titles.map(CardTagPill.width), caret: caret, width: width).lines
    }

    static func height(lines: Int) -> CGFloat {
        lines == 0 ? 0 : CGFloat(lines) * TaskListModel.tagRowHeight + CGFloat(lines - 1) * TaskListModel.tagLineSpacing
    }

    /// 按现在的宽度排出来有几行。
    var lineCount: Int { Self.lines(titles: titles, caret: caret != nil, width: bounds.width) }

    override func layout() {
        super.layout()
        let a = Self.arrange(pillWidths: titles.map(CardTagPill.width), caret: caret != nil, width: bounds.width)
        for (pill, rect) in zip(pills, a.pills) { pill.frame = rect }
        if let caret, let rect = a.caret { caret.frame = rect }
        let h = max(Self.height(lines: a.lines), TaskListModel.tagRowHeight)
        if height.constant != h { height.constant = h }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height.constant) }

    /// 胶囊是普通视图，点在胶囊上也算点这一行；输入框照常接收点击。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if let caret, hit === caret || hit.isDescendant(of: caret) { return hit }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let i = pills.firstIndex(where: { $0.frame.contains(p) }), let onPillClick {
            onPillClick(i)
            return
        }
        super.mouseDown(with: event)
    }
}

enum CheckboxImage {
    /// 「某天」里的任务：虚线方框（模板图，颜色由 contentTintColor 给）。
    static let dashed: NSImage = {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 2.5, dy: 2.5), xRadius: 3, yRadius: 3)
            path.lineWidth = 1.2
            path.setLineDash([2, 2], count: 2, phase: 0)
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()
}

/// 行标题前的重复标记（N13，Things 3.23）：模板和计划里的期次是浅蓝圆底上的深蓝循环箭头，
/// 生成的副本是一个小灰箭头（用 ThingsSymbol.repeat 着色，见 TaskCellView）。
public enum RepeatMark: Equatable, Sendable {
    case badge, copy
}

enum RepeatMarkImage {
    /// 圆底 + 箭头，两种颜色都按画的时候的外观取（不缓存）。
    static func badge(size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            drawBadge(in: rect)
            return true
        }
        image.cacheMode = .never
        // 画的是 Things 的 repeat 符号：ThingsSymbol.symbol(of:) 认得它。
        image.accessibilityDescription = ThingsSymbol.descriptionPrefix + ThingsSymbol.repeat.rawValue
        return image
    }

    /// 徽章本身（「重复」列表的图标也是它，N34）。
    static func drawBadge(in rect: NSRect) {
        ThingsSymbol.resolve(Theme.repeatBadge).setFill()
        NSBezierPath(ovalIn: rect).fill()
        ThingsSymbol.repeat.draw(in: rect.insetBy(dx: rect.width * 0.14, dy: rect.height * 0.14), color: ThingsSymbol.resolve(Theme.onRepeatBadge))
    }
}

/// 卡片底部的一行日期：图标 + 文字（+ 灰色补充，比如「还剩 17 天」），点文字打开编辑，× 移除。
final class CardDateRow: NSView {
    let button = NSButton()
    let detailLabel = NSTextField(labelWithString: "")
    let removeButton = NSButton()

    static let font = NSFont.systemFont(ofSize: 13, weight: .medium)

    init(command: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.identifier = NSUserInterfaceItemIdentifier(command)
        detailLabel.font = NSFont.systemFont(ofSize: 13)
        detailLabel.textColor = Theme.fg2
        removeButton.isBordered = false
        removeButton.bezelStyle = .regularSquare
        removeButton.imagePosition = .imageOnly
        removeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        removeButton.contentTintColor = Theme.fg2
        for view in [button, detailLabel, removeButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: TaskListModel.dateRowHeight),
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            detailLabel.leadingAnchor.constraint(equalTo: button.trailingAnchor, constant: 10),
            detailLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            removeButton.leadingAnchor.constraint(equalTo: detailLabel.trailingAnchor, constant: 8),
            removeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            removeButton.widthAnchor.constraint(equalToConstant: 16),
            removeButton.heightAnchor.constraint(equalToConstant: 16),
            removeButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// `text` 是读屏和按钮上的字；`detail` 为空时不占位置。
    /// `reminder`（HH:MM）跟在日期后面，前面一个小铃铛（Things：「Tue, Nov 11 🔔 19:00」，单色的铃铛）。
    /// 图标是 Things 的符号（J1）：彩色的（今天、今晚、计划、某天）自带颜色，单色的（截止日）按 `tint` 着色。
    func show(symbol: ThingsSymbol, tint: NSColor? = nil, text: String, reminder: String? = nil, detail: String = "",
              textColor: NSColor = Theme.fg, spoken: String, removeLabel: String) {
        button.image = symbol.image(size: 14)
        button.contentTintColor = tint
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: textColor]
        let title = NSMutableAttributedString(string: " \(text)", attributes: attrs)
        if let reminder { title.append(Self.reminderText(reminder, color: textColor, attributes: attrs)) }
        button.attributedTitle = title
        button.setAccessibilityLabel(spoken)
        detailLabel.stringValue = detail
        detailLabel.isHidden = detail.isEmpty
        removeButton.toolTip = removeLabel
        removeButton.setAccessibilityLabel(removeLabel)
    }
}

extension CardDateRow {
    /// 日期后面的「🔔 19:00」，和日期同一种字。项目页顶部的 When 行也用（N29）。
    static func reminderText(_ time: String, color: NSColor, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let bell = NSTextAttachment()
        bell.image = NSImage(systemSymbolName: "bell.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .regular).applying(.init(paletteColors: [color])))
        let text = NSMutableAttributedString(string: "  ", attributes: attributes)
        text.append(NSAttributedString(attachment: bell))
        text.append(NSAttributedString(string: " \(time)", attributes: attributes))
        return text
    }

    /// 卡片的 When 那一行（list-inbox.jpg）：今天、今晚、某天或「周二 11月11日」，带提醒时后面是铃铛和时刻。
    /// 收件箱、随时没有这一行，返回 false。快速添加面板也用（N19）。
    @discardableResult
    func showWhen(_ when: When, reminder: String?, today: LocalDay) -> Bool {
        switch when {
        case .on(let day, let evening):
            let (symbol, text): (ThingsSymbol, String) =
                if day <= today, evening { (.evening, L10n["section.evening"]) }
                else if day <= today { (.today, L10n["row.today"]) }
                else { (.upcoming, RowFormat.cardDate(day)) }
            let spoken = reminder.map { "\(text)，\(L10n.format("row.reminder_spoken", $0))" } ?? text
            show(symbol: symbol, text: text, reminder: reminder,
                 spoken: L10n.format("card.open_when", spoken), removeLabel: L10n.format("card.remove_when", text))
            return true
        case .someday:
            let text = L10n["view.someday"]
            show(symbol: .someday, text: text,
                 spoken: L10n.format("card.open_when", text), removeLabel: L10n.format("card.remove_when", text))
            return true
        case .inbox, .anytime:
            return false
        }
    }

    /// 截止日那一行：Things 的「Deadline: Jan 19, 2026  70 days left」（I3），到期、过期是红字。
    func showDeadline(_ deadline: LocalDay, today: LocalDay) {
        let date = RowFormat.deadlineDate(deadline)
        let detail = RowFormat.daysLeft(until: deadline, today: today)
        show(symbol: .deadline, tint: deadline <= today ? Theme.deadlineIcon : Theme.fg, text: L10n.format("card.deadline", date),
             detail: detail, textColor: deadline <= today ? Theme.deadlineText : Theme.fg,
             spoken: "\(L10n.format("card.open_deadline", date))，\(detail)", removeLabel: L10n.format("card.remove_deadline", date))
    }
}

/// 清单项右端的拖动把手 ☰：悬停在这一行时出现，按住上下拖改顺序（N5：项跟着指针在卡片里移动，别的项让开）。
/// 位置都是清单栈（checklistStack）坐标。按下 onBegin，拖动 onDrag，松开 onDrop；拖动中按 Esc 是 onCancel
/// （之后到松开为止都不再理会拖动）。
final class ChecklistDragHandle: NSImageView {
    var onBegin: ((NSPoint) -> Void)?
    var onDrag: ((NSPoint) -> Void)?
    var onDrop: ((NSPoint) -> Void)?
    var onCancel: (() -> Void)?
    /// 测试用：跟踪循环每取到一个事件先交给它（设了才顺带取 applicationDefined 事件，测试拿它在拖动中间看一眼）。
    static var onTrackingEventForTesting: ((NSEvent) -> Void)?

    init() {
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: L10n["command.checklist.reorder"])
        contentTintColor = Theme.fg2
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    /// 窗口不在前台时按住把手也直接开始拖（不先吃掉一下去激活窗口）。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        NSCursor.closedHand.push()
        defer { NSCursor.pop() }
        guard let window else { return }
        beginTracking(event)
        var mask: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseUp, .keyDown]
        if Self.onTrackingEventForTesting != nil { mask.insert(.applicationDefined) }
        // 自己跟踪鼠标直到松开（和系统的拖动排序一样，一次松手一次命令）。
        while let next = window.nextEvent(matching: mask) {
            Self.onTrackingEventForTesting?(next)
            if track(next) { return }
        }
    }

    /// 拖动中按过 Esc：到松开为止不再理会拖动。
    private var cancelled = false

    func beginTracking(_ event: NSEvent) {
        cancelled = false
        onBegin?(stackPoint(event))
    }

    /// 跟踪循环里的一个事件；返回 true 表示拖动结束（松开了）。
    func track(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseUp:
            if !cancelled { onDrop?(stackPoint(event)) }
            return true
        case .keyDown where event.keyCode == 53 && !cancelled:
            cancelled = true
            onCancel?()
        case .leftMouseDragged where !cancelled:
            onDrag?(stackPoint(event))
        default:
            break
        }
        return false
    }

    private func stackPoint(_ event: NSEvent) -> NSPoint {
        let space = superview?.superview ?? self
        return space.convert(event.locationInWindow, from: nil)
    }
}

/// 标题前的日期块（I4 repeating-list-mac.jpg、J3 sidebar-project-mac.png）：灰色圆角底、灰字，「Sep 2」「Thu」。
public final class DateChipLabel: NSTextField {
    public init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        font = NSFont.systemFont(ofSize: 11, weight: .medium)
        textColor = Theme.onDateChip
        alignment = .center
        wantsLayer = true
        layer?.cornerRadius = 4
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }

    override public var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 10, height: 17)
    }

    // 文字框默认的对齐边距左右各 2pt：灰底画满整个 frame，会比排版用的宽度两边各多出 2pt，贴上后面的标题。
    override public var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    override public func updateLayer() {
        super.updateLayer()
        layer?.backgroundColor = Theme.dateChip.cgColor
    }

    override public var wantsUpdateLayer: Bool { true }

    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// 日志里标题前的完成日期（N34c，logbook-mac-months.png 的「today」「Jul 3」）：和打勾的方框一样的蓝，没有底色。
public final class ClosedDateLabel: NSTextField {
    public init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        textColor = Theme.accent
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not used") }
}

/// 项目行标题后面的未完成数（K3，all-projects-mac.jpg、list-someday.jpg 的「21」）：浅灰描边的小方框、灰字。
final class CountBoxLabel: NSView {
    static let font = NSFont.systemFont(ofSize: 11)
    static let hPadding: CGFloat = 3.5
    static let height: CGFloat = 15

    var stringValue = "" {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize {
        let w = ceil((stringValue as NSString).size(withAttributes: [.font: Self.font]).width)
        return NSSize(width: max(w + 2 * Self.hPadding, Self.height), height: Self.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        var stroke = Theme.countBox, text = Theme.fg2
        effectiveAppearance.performAsCurrentDrawingAppearance {
            stroke = Theme.countBox.usingColorSpace(.sRGB) ?? stroke
            text = Theme.fg2.usingColorSpace(.sRGB) ?? text
        }
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 2.5, yRadius: 2.5)
        border.lineWidth = 1
        stroke.setStroke()
        border.stroke()
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: text]
        let size = (stringValue as NSString).size(withAttributes: attrs)
        (stringValue as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                                       withAttributes: attrs)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
