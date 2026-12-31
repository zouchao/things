// I2：移动菜单的视图（Things 的深色菜单，move-mac-basics-sheet.jpg）。规则在 MoveMenuModel，这里只做 AppKit。
// 深浅外观下都是深色圆角底（和卡片里标签的下拉列表 SuggestionListView 一样），顶上一个「移动」搜索框，
// 当前所在的那一行右边打勾，高亮的一行蓝底。输入框一直持有焦点：↑↓ 回车 Esc 经
// control(_:textView:doCommandBy:) 处理，点一行等于高亮它再回车。

import AppKit
import ErrandStore

@MainActor
public final class MoveMenuController: NSViewController, NSTextFieldDelegate, AnchoredPanelContent {
    private var model: MoveMenuModel
    private let onPick: (MoveTarget) -> Void
    private let onCancel: () -> Void
    let field = NSTextField()
    private let list = MoveMenuListView()
    private let scroll = NSScrollView()

    public static let width: CGFloat = 270
    static let fieldHeight: CGFloat = 34
    /// 行太多时滚动；Things 的菜单大约到窗口一半高。
    static let maxListHeight: CGFloat = 380

    public init(model: MoveMenuModel, onPick: @escaping (MoveTarget) -> Void, onCancel: @escaping () -> Void = {}) {
        self.model = model
        self.onPick = onPick
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        let root = MoveMenuBackground()
        // 深色底上的系统控件（光标、占位文字、滚动条）按深色外观画。
        root.appearance = NSAppearance(named: .darkAqua)
        let glass = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil) ?? NSImage())
        glass.contentTintColor = MoveMenuListView.dimText
        glass.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = MoveMenuListView.text
        field.placeholderAttributedString = NSAttributedString(string: L10n["move.search"], attributes: [
            .foregroundColor: MoveMenuListView.dimText, .font: NSFont.systemFont(ofSize: 13),
        ])
        field.cell?.usesSingleLineMode = true
        field.delegate = self
        field.setAccessibilityLabel(L10n["move.search"])
        let rule = MoveMenuRule()
        list.onPick = { [weak self] i in self?.click(i) }
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        for view in [glass, field, rule, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            glass.centerYAnchor.constraint(equalTo: root.topAnchor, constant: Self.fieldHeight / 2),
            field.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            field.centerYAnchor.constraint(equalTo: glass.centerYAnchor),
            rule.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.fieldHeight),
            rule.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rule.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: rule.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        reload()
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        focusInitialResponder()
    }

    public func focusInitialResponder() { view.window?.makeFirstResponder(field) }

    /// 内容高度：搜索框 + 行；行太多时滚动。
    public var fittingHeight: CGFloat { Self.fieldHeight + 1 + min(list.contentHeight, Self.maxListHeight) }

    public var titles: [String] { model.titles }
    public var highlightedTitle: String? { model.highlighted?.title }
    public var currentTitles: [String] { model.rows.filter(\.isCurrent).map(\.title) }
    var listForTesting: MoveMenuListView { list }

    private func reload() {
        list.rows = model.rows
        list.highlighted = model.highlightedIndex
        list.frame = NSRect(x: 0, y: 0, width: Self.width, height: list.contentHeight)
        preferredContentSize = NSSize(width: Self.width, height: fittingHeight)
        if let i = model.highlightedIndex { list.scrollToVisible(list.rowRect(i).insetBy(dx: 0, dy: -4)) }
    }

    private func isComposing(_ textView: NSTextView?) -> Bool { textView?.hasMarkedText() ?? false }

    public func controlTextDidChange(_ obj: Notification) {
        // 组字期间不过滤；组字结束后（marked text 提交）会再触发一次
        model.setQuery(field.stringValue, composing: isComposing(field.currentEditor() as? NSTextView))
        reload()
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if isComposing(textView) { return false }
        switch selector {
        case #selector(NSResponder.moveUp(_:)): model.moveHighlight(by: -1)
        case #selector(NSResponder.moveDown(_:)): model.moveHighlight(by: 1)
        case #selector(NSResponder.insertNewline(_:)): confirm()
        case #selector(NSResponder.cancelOperation(_:)): onCancel(); return true
        default: return false
        }
        reload()
        return true
    }

    private func confirm() {
        if let target = model.confirm(composing: false) { onPick(target) }
    }

    private func click(_ index: Int) {
        model.highlight(index)
        confirm()
        reload()
    }

    /// 测试用：点第几行。
    func clickRow(titled title: String) {
        if let i = model.rows.firstIndex(where: { $0.title == title }) { click(i) }
    }
}

/// 深色圆角底（Things 的菜单在浅色外观下也是深色）。
final class MoveMenuBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        MoveMenuListView.background.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
    }
}

final class MoveMenuRule: NSView {
    override func draw(_ dirtyRect: NSRect) {
        MoveMenuListView.separator.setFill()
        bounds.fill()
    }
}

/// 行：图标、名字（分组标题前面灰色的「项目 ›」）、当前所在的那一行右边打勾；高亮的一行蓝底。
final class MoveMenuListView: NSView {
    var rows: [MoveMenuModel.Row] = [] { didSet { needsDisplay = true } }
    var highlighted: Int? { didSet { needsDisplay = true } }
    var onPick: ((Int) -> Void)?

    static let rowHeight: CGFloat = 24
    static let separatorHeight: CGFloat = 9
    static let inset: CGFloat = 5
    static let background = NSColor(srgbRed: 0.17, green: 0.18, blue: 0.20, alpha: 0.97)
    static let text = NSColor(white: 0.96, alpha: 1)
    static let dimText = NSColor(white: 0.62, alpha: 1)
    static let separator = NSColor(white: 1, alpha: 0.12)
    /// 菜单在内容区上面：领域是绿色立方体、项目是蓝色进度饼（K3，move-mac-basics-sheet.jpg）。
    static let iconPlace: ListIcon.Place = .content
    private static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let smallFont = NSFont.systemFont(ofSize: 12)

    override var isFlipped: Bool { true }

    var contentHeight: CGFloat {
        rows.reduce(2 * Self.inset) { $0 + height(of: $1) }
    }

    /// 搜索出来的分组标题两行：名字，下面灰色的项目名（Things 的「Vacation in Rome / Planning」反过来，
    /// 分组在上、项目在下，名字不被截断）。
    static let twoLineHeight: CGFloat = 36

    private func height(of row: MoveMenuModel.Row) -> CGFloat {
        if row.kind == .separator { return Self.separatorHeight }
        return row.context != nil && isHeading(row) ? Self.twoLineHeight : Self.rowHeight
    }

    private func isHeading(_ row: MoveMenuModel.Row) -> Bool {
        if case .heading = row.target { true } else { false }
    }

    func rowRect(_ index: Int) -> NSRect {
        var y = Self.inset
        for i in 0..<index { y += height(of: rows[i]) }
        return NSRect(x: Self.inset, y: y, width: bounds.width - 2 * Self.inset, height: height(of: rows[index]))
    }

    override func draw(_ dirtyRect: NSRect) {
        for (i, row) in rows.enumerated() {
            let r = rowRect(i)
            guard r.intersects(dirtyRect) else { continue }
            if row.kind == .separator {
                Self.separator.setFill()
                NSRect(x: r.minX + 6, y: r.midY, width: r.width - 12, height: 1).fill()
                continue
            }
            if i == highlighted {
                Theme.pickerSelection.setFill()
                NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            }
            let x = r.minX + 7 + CGFloat(row.depth) * 16
            if case .showMore = row.kind {
                draw(row.title, at: NSPoint(x: x + 22, y: r.midY), font: Self.smallFont, color: Self.dimText)
                continue
            }
            let twoLines = r.height == Self.twoLineHeight
            let titleY = twoLines ? r.minY + 12 : r.midY
            let iconRect = NSRect(x: x, y: titleY - 7, width: 14, height: 14)
            if let progress = row.progress {
                ProgressPie.draw(fraction: progress, color: ListIcon.project.color(in: Self.iconPlace), in: iconRect,
                                 dashed: row.isSomeday)
            } else {
                icon(for: row)?.draw(in: iconRect)
            }
            let maxX = r.maxX - (row.isCurrent ? 24 : 8)
            draw(row.title, at: NSPoint(x: x + 22, y: titleY), font: Self.font, color: Self.text, maxX: maxX)
            if twoLines, let context = row.context {
                draw(context, at: NSPoint(x: x + 22, y: r.minY + 27), font: Self.smallFont,
                     color: i == highlighted ? Self.text.withAlphaComponent(0.75) : Self.dimText, maxX: maxX)
            }
            if row.isCurrent, let check = Self.symbol("checkmark", color: i == highlighted ? Self.text : Theme.accent) {
                check.draw(in: NSRect(x: r.maxX - 20, y: r.midY - 6, width: 12, height: 12))
            }
        }
    }

    /// 收件箱、领域、项目用列表图标（I1）；无项目是 ✕，分组标题是一条横线，新建项目是 ＋。
    private func icon(for row: MoveMenuModel.Row) -> NSImage? {
        switch row.target {
        case .inbox: ListIcon.inbox.image(size: 14)
        case .area: ListIcon.area.image(size: 14, place: Self.iconPlace)
        case .project: ListIcon.project.image(size: 14, place: Self.iconPlace)
        case .noProject: Self.symbol("xmark", color: Self.dimText)
        case .heading: Self.symbol("text.alignleft", color: Self.dimText)
        case .newProject: Self.symbol("plus", color: Self.dimText)
        case nil: nil
        }
    }

    private static func symbol(_ name: String, color: NSColor) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [color])))
    }

    @discardableResult
    private func draw(_ text: String, at point: NSPoint, font: NSFont, color: NSColor, maxX: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
        let size = (text as NSString).size(withAttributes: attrs)
        let width = min(size.width, max(maxX - point.x, 0))
        (text as NSString).draw(in: NSRect(x: point.x, y: point.y - size.height / 2, width: width, height: size.height),
                                withAttributes: attrs)
        return point.x + width
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let i = rows.indices.first(where: { rowRect($0).contains(p) }), rows[i].isSelectable else { return }
        onPick?(i)
    }

    // 读屏：读高亮的那一行（焦点一直在搜索框里，↑↓ 换行时重读）。
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityValue() -> Any? {
        highlighted.map { rows[$0] }.map { row in (row.context.map { "\($0) › " } ?? "") + row.title }
    }
}

/// 移走的项原来的位置上的一条灰底「1 项已移出收件箱」，右边一个「好」（list-inbox.jpg）。
final class MovedOutView: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    let okButton = NSButton()
    var onOK: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.lineBreakMode = .byTruncatingTail
        okButton.title = L10n["move.ok"]
        // Things：灰条右边一块深一点的灰底圆角「OK」（底在 draw 里画）。
        okButton.isBordered = false
        okButton.font = .systemFont(ofSize: 14, weight: .semibold)
        okButton.target = self
        okButton.action = #selector(ok)
        for view in [label, okButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ListMetrics.leading + 10),
            label.trailingAnchor.constraint(lessThanOrEqualTo: okButton.leadingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -Self.below - Self.barHeight / 2),
            okButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ListMetrics.trailing - 5),
            okButton.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            okButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 41),
            okButton.heightAnchor.constraint(equalToConstant: 24),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// 灰条的高度和它下面的空；行高（TaskListModel.noticeHeight）剩下的是上面的空。
    static let barHeight: CGFloat = 34
    static let below: CGFloat = 14

    func configure(title: String) {
        // 数字是粗的（「**2** to-dos moved out of the Inbox」）。
        let text = NSMutableAttributedString(string: title, attributes: [.font: Theme.Font.body, .foregroundColor: Theme.fg])
        let digits = (title as NSString).rangeOfCharacter(from: .decimalDigits)
        if digits.location != NSNotFound {
            let run = (title as NSString).substring(from: digits.location).prefix { $0.isNumber }.utf16.count
            text.addAttribute(.font, value: Theme.Font.heading, range: NSRange(location: digits.location, length: run))
        }
        label.attributedStringValue = text.singleLine
        okButton.title = L10n["move.ok"]
        setAccessibilityLabel(title)
        needsDisplay = true
    }

    var title: String { label.stringValue }

    override func draw(_ dirtyRect: NSRect) {
        Theme.line.setFill()
        let bar = NSRect(x: ListMetrics.leading, y: isFlipped ? bounds.height - Self.below - Self.barHeight : Self.below,
                         width: bounds.width - ListMetrics.leading - ListMetrics.trailing, height: Self.barHeight)
        NSBezierPath(roundedRect: bar, xRadius: 8, yRadius: 8).fill()
        Theme.controlBorder.withAlphaComponent(0.35).setFill()
        NSBezierPath(roundedRect: okButton.frame, xRadius: 6, yRadius: 6).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    @objc private func ok() { onOK?() }
}
