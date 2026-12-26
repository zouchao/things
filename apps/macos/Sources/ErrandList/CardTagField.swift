// 卡片里的标签输入（H3，照 Things 3 的 Mac 版，docs/things-reference/tags-create-mac-*.jpg、tags-remove-mac-frames.jpg）：
// - 标签输入框（TagInputBox）：没有标签时在右下角图标的位置，灰底、前面一个标签图标、占位「标签」；
//   有标签时放在标签行（CardTagRow）里最后一个胶囊后面，只有光标；
// - 下拉列表（TagSuggestionPanel）：输入框下面一个深色的菜单样式小窗，列出还没打上的标签，按输入过滤；
//   没有同名的标签时最后一行是「新建标签“电话”」；
// - 规则（TagSuggestions）是纯 Swift，不依赖 AppKit 的状态。
// 颜色来自 Theme；下拉列表和 Things 一样，浅色、深色外观下都是深色。

import AppKit
import ErrandStore

/// 下拉列表里的行和高亮。
struct TagSuggestions: Equatable {
    enum Item: Equatable {
        case tag(id: String, title: String)
        /// 「新建标签“…”」：输入的名字（去掉首尾空白）。
        case create(String)

        var title: String {
            switch self {
            case .tag(_, let title): title
            case .create(let name): L10n.format("card.tag_new", name)
            }
        }
    }

    private(set) var items: [Item] = []
    /// 高亮的一行；还没输入时没有（Things：点开时列表里没有蓝色的一行）。
    private(set) var highlighted: Int?

    /// 还没打上的标签，按输入过滤：不分大小写，前缀匹配的在前，其余包含输入的在后，各自保持标签窗口的顺序。
    /// 库里没有同名的标签时，最后一行是「新建标签」（Things：输入 Tra，Travel、Photography，再是 New Tag “Tra”，
    /// tags-tagginglists-mac.jpg，N29）。
    static func items(all: [TagInfo], applied: Set<String>, query: String) -> [Item] {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let available = all.filter { !applied.contains($0.id) }
        guard !name.isEmpty else { return available.map { .tag(id: $0.id, title: $0.title) } }
        let q = name.lowercased()
        let prefix = available.filter { $0.title.lowercased().hasPrefix(q) }
        let contains = available.filter { !$0.title.lowercased().hasPrefix(q) && $0.title.lowercased().contains(q) }
        let matches = (prefix + contains).map { Item.tag(id: $0.id, title: $0.title) }
        return all.contains { $0.title.lowercased() == q } ? matches : matches + [.create(name)]
    }

    mutating func update(all: [TagInfo], applied: Set<String>, query: String) {
        items = Self.items(all: all, applied: applied, query: query)
        let typed = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        highlighted = typed && !items.isEmpty ? 0 : nil
    }

    /// 鼠标点的那一行（标签面板，M1）。
    mutating func highlight(_ index: Int) {
        if items.indices.contains(index) { highlighted = index }
    }

    /// ↑ / ↓：没有高亮时 ↓ 从第一行开始；到头停住。
    mutating func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        guard let current = highlighted else {
            highlighted = delta > 0 ? 0 : nil
            return
        }
        highlighted = min(max(current + delta, 0), items.count - 1)
    }
}

/// 卡片里的标签胶囊（Things：实心浅绿底、深绿字）；选中时蓝底白字（tags-remove-mac-frames.jpg）。
/// 列表行上的标签仍是灰色描边的 TagPillView（E1）。
final class CardTagPill: NSView {
    static let font = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let hPadding: CGFloat = 7

    let title: String
    var isSelected = false { didSet { needsDisplay = true } }

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    static func width(of title: String) -> CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: font]).width) + 2 * hPadding
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        (isSelected ? Theme.pickerSelection : Theme.cardTagPill).setFill()
        path.fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: isSelected ? Theme.onAccent : Theme.onCardTagPill]
        let size = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(at: NSPoint(x: Self.hPadding, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// 标签输入框本身：回调交给卡片。输入法组字期间的文字和按键都不算（G1 标题的规则）。
final class TagTokenField: NSTextField, NSTextFieldDelegate {
    var onChange: ((String) -> Void)?
    var onMove: ((Int) -> Void)?
    var onReturn: (() -> Void)?
    var onCancel: (() -> Void)?
    /// ⌫ / ⌦：返回 true 表示卡片处理了（去掉选中的胶囊、选中最后一个），不再删字。
    var onDelete: (() -> Bool)?
    var onEnd: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        delegate = self
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        font = NSFont.systemFont(ofSize: 13)
        textColor = Theme.fg
        cell?.isScrollable = true
        cell?.wraps = false
        placeholderString = L10n["card.tags"]
        setAccessibilityLabel(L10n["card.tags"])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private var isComposing: Bool { (currentEditor() as? NSTextView)?.hasMarkedText() ?? false }

    /// 字段编辑器默认画一块文本背景（深色外观下是一条黑带）：输入框透明，只有光标和字。
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if let editor = currentEditor() as? NSTextView {
            editor.drawsBackground = false
            editor.insertionPointColor = Theme.fg
        }
        return ok
    }

    func controlTextDidChange(_ obj: Notification) {
        if isComposing { return }
        onChange?(stringValue)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        onEnd?()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // 组字期间的回车、Esc、方向键属于输入法。
        if textView.hasMarkedText() { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            onMove?(1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            onMove?(-1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            onReturn?()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)):
            return onDelete?() ?? false
        default:
            return false
        }
    }
}

/// 输入框的外框：在右下角图标栏里时灰底圆角、前面一个标签图标（Things 第一帧）；在标签行里时只有光标。
final class TagInputBox: NSView {
    let field = TagTokenField()
    private let icon = NSImageView()
    /// 图标栏里的宽度。
    static let dockedWidth: CGFloat = 140
    private lazy var dockedSize = [
        widthAnchor.constraint(equalToConstant: Self.dockedWidth),
        heightAnchor.constraint(equalToConstant: TaskListModel.dateRowHeight + 2),
    ]

    /// 在图标栏里（灰底 + 图标）还是在标签行里（只有光标）。
    private(set) var isDocked = true

    init() {
        super.init(frame: .zero)
        icon.image = NSImage(systemSymbolName: "tag", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        icon.contentTintColor = Theme.fg2
        addSubview(icon)
        addSubview(field)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// 放进图标栏（自动布局，固定大小）或交给标签行按 frame 摆放。
    func dock(_ docked: Bool) {
        isDocked = docked
        translatesAutoresizingMaskIntoConstraints = !docked
        if docked { NSLayoutConstraint.activate(dockedSize) } else { NSLayoutConstraint.deactivate(dockedSize) }
        icon.isHidden = !docked
        // 在标签行里只有光标（Things：胶囊后面没有「标签」两个字）。
        field.placeholderString = docked ? L10n["card.tags"] : nil
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let lead: CGFloat = isDocked ? 22 : 0
        icon.frame = NSRect(x: 5, y: (bounds.height - 14) / 2, width: 14, height: 14)
        let h = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(x: lead, y: (bounds.height - h) / 2, width: max(bounds.width - lead - 4, 10), height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isDocked else { return }
        Theme.line.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// 在标签行里打标签（H3 卡片，N29 项目页顶部）：输入框、下拉列表和按键的规则。用它的视图负责把输入框摆进标签行、
/// 记着是不是在编辑，写库经三个回调（一次一个撤销）。
@MainActor
final class TagFieldEditor {
    let input = TagInputBox()
    var isEditing = false
    /// 库里的全部标签（下拉列表从这里挑）。
    var choices: [TagInfo] = []
    /// 已经打上的标签，和标签行里的胶囊一一对应。
    var applied: [TagInfo] = []
    weak var row: CardTagRow?
    weak var panel: TagSuggestionPanel?
    var onApply: ((String) -> Void)?
    var onCreate: ((String) -> Void)?
    var onRemove: ((String) -> Void)?
    /// 结束编辑；true：焦点还在输入框里（Esc、空框里回车），要交还给列表。
    var onEnd: ((Bool) -> Void)?
    private var suggestions = TagSuggestions()

    init() {
        let field = input.field
        field.onChange = { [weak self] _ in
            self?.row?.selectedIndex = nil
            self?.updateSuggestions()
        }
        field.onMove = { [weak self] delta in
            self?.suggestions.move(delta)
            self?.showPanel()
        }
        field.onReturn = { [weak self] in
            guard let self else { return }
            if let i = suggestions.highlighted {
                pick(i)
            } else if field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
                // 空框里回车：结束编辑（和 Esc 一样，卡片不收起）。
                onEnd?(true)
            }
        }
        field.onCancel = { [weak self] in self?.onEnd?(true) }
        field.onDelete = { [weak self] in
            guard let self else { return false }
            if let selected = row?.selectedIndex {
                row?.selectedIndex = nil
                if selected < applied.count { onRemove?(applied[selected].id) }
                return true
            }
            // 空框里 ⌫：先选中最后一个胶囊，再按一次才去掉（Things）。
            let text = field.currentEditor()?.string ?? field.stringValue
            guard text.isEmpty, !applied.isEmpty else { return false }
            row?.selectedIndex = applied.count - 1
            return true
        }
        field.onEnd = { [weak self] in
            guard let self, isEditing else { return }
            onEnd?(false)
        }
    }

    /// 按输入框里（已上屏）的文字重新挑下拉列表的行，摆在输入框下面。
    func updateSuggestions() {
        let field = input.field
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
        let query = field.currentEditor()?.string ?? field.stringValue
        suggestions.update(all: choices, applied: Set(applied.map(\.id)), query: query)
        showPanel()
    }

    /// 光标放进输入框的末尾，下拉列表更新。
    func focus() {
        let field = input.field
        guard let window = field.window else { return }
        if field.currentEditor() == nil || window.firstResponder !== field.currentEditor() { window.makeFirstResponder(field) }
        if let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
        }
        updateSuggestions()
    }

    private func showPanel() {
        guard isEditing, let panel else {
            panel?.hide()
            return
        }
        input.window?.layoutIfNeeded()
        panel.onPick = { [weak self] i in self?.pick(i) }
        panel.show(suggestions, below: input)
    }

    private func pick(_ index: Int) {
        guard index < suggestions.items.count else { return }
        let item = suggestions.items[index]
        // 先清空：加上之后数据变化会重载这一行，输入框里不能还留着刚才的字。
        input.field.stringValue = ""
        input.field.currentEditor()?.string = ""
        switch item {
        case .tag(let id, _): onApply?(id)
        case .create(let name): onCreate?(name)
        }
    }
}

/// 输入框下面的深色下拉列表（Things 的菜单样式）。不抢焦点：键盘留在输入框里，↑↓ 回车由卡片转过来。
final class TagSuggestionPanel: NSPanel {
    private let list = SuggestionListView()
    var items: [TagSuggestions.Item] { list.items }
    var highlighted: Int? { list.highlighted }
    var titles: [String] { items.map(\.title) }
    /// 鼠标点了第几行。
    var onPick: ((Int) -> Void)? {
        get { list.onPick }
        set { list.onPick = newValue }
    }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 180, height: 40), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        contentView = list
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// 挂在 `anchor` 下面；没有行时收起。
    func show(_ suggestions: TagSuggestions, below anchor: NSView) {
        list.items = suggestions.items
        list.highlighted = suggestions.highlighted
        guard !suggestions.items.isEmpty, let parent = anchor.window else {
            hide()
            return
        }
        // 菜单大小：在图标栏里和输入框一样宽；在标签行里输入框占了一整行的剩余，下拉列表不跟着变宽。
        let docked = (anchor as? TagInputBox)?.isDocked ?? true
        let size = list.fittingSize(minWidth: docked ? max(anchor.bounds.width, 160) : 160)
        let rect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        setFrame(NSRect(x: rect.minX, y: rect.minY - 4 - size.height, width: size.width, height: size.height), display: true)
        if self.parent !== parent {
            self.parent?.removeChildWindow(self)
            parent.addChildWindow(self, ordered: .above)
        }
        orderFront(nil)
        list.needsDisplay = true
    }

    func hide() {
        parent?.removeChildWindow(self)
        orderOut(nil)
    }
}

/// 下拉列表的内容：深色圆角底，每行一个标签图标和名字；高亮的一行蓝底。卡片的下拉列表和标签面板（TagPickerController，
/// M1）共用：面板里每行右边还有勾（都有）或横线（部分有），底色由面板画。
final class SuggestionListView: NSView {
    var items: [TagSuggestions.Item] = [] { didSet { needsDisplay = true } }
    var highlighted: Int? { didSet { needsDisplay = true } }
    /// 标签面板：每行的勾选状态（新建那一行是 nil）；卡片的下拉列表没有。
    var marks: [TagPickerModel.Mark?] = [] { didSet { needsDisplay = true } }
    /// 卡片的下拉列表自己画深色圆角底；标签面板的底是 AnchoredPanel 的。
    var drawsBackground = true
    var onPick: ((Int) -> Void)?

    static let rowHeight: CGFloat = 24
    static let inset: CGFloat = 5
    /// 「新建标签」上面的分隔线占的高度（Things：匹配的标签和 New Tag 之间一条线）。
    static let separatorHeight: CGFloat = 9
    private static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    /// Things 的下拉列表在浅色外观下也是深色。
    private static let background = AnchoredPanel.darkBackground
    private static let text = NSColor(white: 0.96, alpha: 1)
    /// 右边勾、横线占的宽度。
    private static let markWidth: CGFloat = 22

    override var isFlipped: Bool { true }

    /// 匹配的标签后面还有「新建标签」时，它是第几行。
    private var separatedRow: Int? {
        guard items.count > 1, case .create? = items.last else { return nil }
        return items.count - 1
    }

    var contentHeight: CGFloat {
        CGFloat(items.count) * Self.rowHeight + (separatedRow == nil ? 0 : Self.separatorHeight) + 2 * Self.inset
    }

    func fittingSize(minWidth: CGFloat) -> NSSize {
        let widest = items.map { ceil(($0.title as NSString).size(withAttributes: [.font: Self.font]).width) }.max() ?? 0
        return NSSize(width: max(minWidth, widest + 46 + (marks.isEmpty ? 0 : Self.markWidth)), height: contentHeight)
    }

    func rowRect(_ i: Int) -> NSRect {
        NSRect(x: Self.inset, y: Self.inset + CGFloat(i) * Self.rowHeight + (i == separatedRow ? Self.separatorHeight : 0),
               width: bounds.width - 2 * Self.inset, height: Self.rowHeight)
    }

    private static func symbol(_ name: String, _ size: CGFloat, color: NSColor) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .semibold).applying(.init(paletteColors: [color])))
    }

    override func draw(_ dirtyRect: NSRect) {
        if drawsBackground {
            Self.background.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        }
        if let separatedRow {
            Self.text.withAlphaComponent(0.2).setFill()
            NSRect(x: Self.inset, y: rowRect(separatedRow).minY - Self.separatorHeight / 2 - 0.5,
                   width: bounds.width - 2 * Self.inset, height: 1).fill()
        }
        let tag = NSImage(systemSymbolName: "tag", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular).applying(.init(paletteColors: [Self.text])))
        for (i, item) in items.enumerated() {
            let r = rowRect(i)
            guard r.intersects(dirtyRect) else { continue }
            if i == highlighted {
                Theme.pickerSelection.setFill()
                NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            }
            tag?.draw(in: NSRect(x: r.minX + 7, y: r.midY - 7, width: 14, height: 14))
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: Self.text, .paragraphStyle: style]
            let size = (item.title as NSString).size(withAttributes: attrs)
            let maxX = r.maxX - (marks.isEmpty ? 6 : Self.markWidth)
            (item.title as NSString).draw(in: NSRect(x: r.minX + 28, y: r.midY - size.height / 2,
                                                     width: max(maxX - r.minX - 28, 0), height: size.height), withAttributes: attrs)
            // 勾和横线：和移动菜单里当前所在的那一行一样（强调色，高亮时白色）。
            let color = i == highlighted ? Self.text : Theme.accent
            let mark: NSImage? = switch i < marks.count ? marks[i] : nil {
            case .on: Self.symbol("checkmark", 11, color: color)
            case .mixed: Self.symbol("minus", 11, color: color)
            case .off, nil: nil
            }
            // 按符号自己的长宽比画（横线又扁又宽，塞进正方形会变成一块）。
            if let mark {
                mark.draw(in: NSRect(x: r.maxX - 12 - mark.size.width / 2, y: r.midY - mark.size.height / 2,
                                     width: mark.size.width, height: mark.size.height))
            }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let i = items.indices.first(where: { rowRect($0).contains(p) }) else { return }
        highlighted = i
        onPick?(i)
    }

    // 读屏：读高亮的那一行和它的状态（焦点一直在输入框里，↑↓ 换行时重读）。
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityValue() -> Any? {
        guard let i = highlighted, items.indices.contains(i) else { return nil }
        let state: String? = switch i < marks.count ? marks[i] : nil {
        case .on: L10n["tags.on"]
        case .mixed: L10n["tags.mixed"]
        case .off, nil: nil
        }
        return [items[i].title, state].compactMap { $0 }.joined(separator: ", ")
    }
}
