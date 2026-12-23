// M1：卡片以外的标签编辑（行的右键 → 标签…、⇧⌘T、多选、项目和分组的 ··· → 标签…、侧边栏领域菜单「标签…」）。
// 和卡片里的标签输入同一个样子（tags-create-mac-*.jpg、move-mac-basics-sheet.jpg）：深色、没有箭头的面板
// （AnchoredPanel 的 .dark），顶上一个「标签」输入框，下面是卡片下拉列表的同一个视图（SuggestionListView）。
// - 列出全部标签，打字过滤（规则同卡片：TagSuggestions，前缀匹配在前）；没有同名标签时一行蓝色的「新建标签“…”」；
// - 每行右边：选中项都有的打勾，部分有的一条横线（核心算的三态，UX09）；
// - 点一行或回车立即写库，一次一个撤销（Things：Toggle tag on/off within popover，没有「应用」按钮）；
//   面板不关，接着点下一个；回车在新名字上新建并打上；↑↓ 移动高亮；Esc、点到别处关掉。
// 输入框一直持有焦点：↑↓ 回车 Esc 经 control(_:textView:doCommandBy:) 处理（和移动菜单一样）。

import AppKit
import DaybookStore

/// 面板的行：按输入过滤的标签（带勾选状态）和「新建标签」。纯 Swift。
public struct TagPickerModel: Equatable, Sendable {
    public enum Mark: Equatable, Sendable { case on, mixed, off }

    public private(set) var tags: [TagInfo]
    /// 每个标签的状态（没有出现的是 off）。
    public private(set) var marks: [String: Mark]
    public private(set) var query = ""
    private var suggestions = TagSuggestions()

    public init(tags: [TagInfo], states: [TagState]) {
        self.tags = tags
        marks = Self.marks(states)
        rebuild()
    }

    private static func marks(_ states: [TagState]) -> [String: Mark] {
        Dictionary(states.map { ($0.tagID, $0.isMixed ? Mark.mixed : .on) }, uniquingKeysWith: { a, _ in a })
    }

    var items: [TagSuggestions.Item] { suggestions.items }
    public var titles: [String] { items.map(\.title) }
    public var highlighted: Int? { suggestions.highlighted }
    /// 每行的状态；「新建标签」那一行是 nil。
    public var rowMarks: [Mark?] {
        items.map { if case .tag(let id, _) = $0 { marks[id] ?? .off } else { nil } }
    }

    /// 输入变化（输入法组字期间不调）。
    public mutating func setQuery(_ text: String) {
        query = text
        rebuild()
    }

    /// 写库以后按核心的结果重排（标签可能新建了，三态由核心算）。
    public mutating func reload(tags: [TagInfo], states: [TagState]) {
        self.tags = tags
        marks = Self.marks(states)
        rebuild()
    }

    public mutating func move(_ delta: Int) { suggestions.move(delta) }

    public mutating func highlight(_ index: Int) { suggestions.highlight(index) }

    /// 点了或回车的那一行做什么：给标签设成 on / off（混合、未选 → 全部打上；全部有 → 全部去掉），或新建。
    public enum Action: Equatable, Sendable {
        case set(tag: String, on: Bool)
        case create(String)
    }

    public func action(at index: Int) -> Action? {
        guard items.indices.contains(index) else { return nil }
        switch items[index] {
        case .tag(let id, _): return .set(tag: id, on: marks[id] != .on)
        case .create(let name): return .create(name)
        }
    }

    private mutating func rebuild() {
        // 和卡片的下拉列表同一套过滤；面板里打上的标签也列出来（打勾），所以 applied 是空的。
        suggestions.update(all: tags, applied: [], query: query)
    }
}

@MainActor
public final class TagPickerController: NSViewController, NSTextFieldDelegate, AnchoredPanelContent {
    private var model: TagPickerModel
    private let perform: (TagPickerModel.Action) -> Void
    private let reload: () -> (tags: [TagInfo], states: [TagState])?
    private let onCancel: () -> Void
    public let field = NSTextField()
    let listView = SuggestionListView()
    private let scroll = NSScrollView()
    /// 库里一个标签都没有时的说明。
    let hint = NSTextField(wrappingLabelWithString: "")

    public static let width: CGFloat = 240
    static let fieldHeight: CGFloat = 34
    static let maxListHeight: CGFloat = 340
    private static let text = NSColor(white: 0.96, alpha: 1)
    private static let dimText = NSColor(white: 0.62, alpha: 1)

    /// `perform` 写库（一次一个撤销组）；`reload` 读回核心算好的标签和三态。
    public init(model: TagPickerModel, perform: @escaping (TagPickerModel.Action) -> Void,
                reload: @escaping () -> (tags: [TagInfo], states: [TagState])?, onCancel: @escaping () -> Void) {
        self.model = model
        self.perform = perform
        self.reload = reload
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        let root = NSView()
        // 深色底上的系统控件（光标、占位文字、滚动条）按深色外观画；底色是 AnchoredPanel 的深色。
        root.appearance = NSAppearance(named: .darkAqua)
        let icon = NSImageView(image: NSImage(systemSymbolName: "tag", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = Self.dimText
        icon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = Self.text
        field.placeholderString = L10n["card.tags"]
        field.cell?.usesSingleLineMode = true
        field.delegate = self
        field.setAccessibilityLabel(L10n["card.tags"])
        let rule = MoveMenuRule()
        listView.drawsBackground = false
        listView.onPick = { [weak self] i in self?.click(i) }
        scroll.documentView = listView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        hint.stringValue = L10n["tags.editor_empty"]
        hint.textColor = Self.dimText
        hint.font = .systemFont(ofSize: 12)
        for view in [icon, field, rule, scroll, hint] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            icon.centerYAnchor.constraint(equalTo: root.topAnchor, constant: Self.fieldHeight / 2),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            field.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            rule.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.fieldHeight),
            rule.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rule.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: rule.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            hint.topAnchor.constraint(equalTo: rule.bottomAnchor, constant: 8),
            hint.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            hint.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
        ])
        view = root
        refresh()
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        focusInitialResponder()
    }

    public func focusInitialResponder() {
        view.window?.makeFirstResponder(field)
        // 字段编辑器默认画一块文本背景：输入框透明，只有光标和字（同卡片的 TagTokenField）。
        if let editor = field.currentEditor() as? NSTextView {
            editor.drawsBackground = false
            editor.insertionPointColor = Self.text
        }
    }

    public var titles: [String] { model.titles }
    public var marks: [TagPickerModel.Mark?] { model.rowMarks }
    public var highlighted: Int? { model.highlighted }

    private static let hintHeight: CGFloat = 40

    private func refresh() {
        listView.items = model.items
        listView.marks = model.rowMarks
        listView.highlighted = model.highlighted
        // 列表空着只有一种情况：库里没有标签、也还没输入。
        hint.isHidden = !model.items.isEmpty
        let height = model.items.isEmpty ? Self.hintHeight : min(listView.contentHeight, Self.maxListHeight)
        listView.frame = NSRect(x: 0, y: 0, width: Self.width, height: listView.contentHeight)
        preferredContentSize = NSSize(width: Self.width, height: Self.fieldHeight + 1 + height)
        if let i = model.highlighted { listView.scrollToVisible(listView.rowRect(i).insetBy(dx: 0, dy: -4)) }
    }

    private func isComposing(_ textView: NSTextView?) -> Bool { textView?.hasMarkedText() ?? false }

    public func controlTextDidChange(_ obj: Notification) {
        // 组字期间不过滤；组字结束后（marked text 提交）会再触发一次。
        if isComposing(field.currentEditor() as? NSTextView) { return }
        model.setQuery(field.stringValue)
        refresh()
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if isComposing(textView) { return false }
        switch selector {
        case #selector(NSResponder.moveUp(_:)): model.move(-1)
        case #selector(NSResponder.moveDown(_:)): model.move(1)
        case #selector(NSResponder.insertNewline(_:)):
            // 没有高亮的一行（还没输入）：回车关掉，和 Esc 一样什么都不写。
            guard let i = model.highlighted else { onCancel(); return true }
            run(i)
            return true
        case #selector(NSResponder.cancelOperation(_:)): onCancel(); return true
        default: return false
        }
        refresh()
        return true
    }

    private func click(_ index: Int) {
        model.highlight(index)
        run(index)
    }

    /// 写库，清空输入框，按核心的结果重画（面板不关，接着点下一个）。
    private func run(_ index: Int) {
        guard let action = model.action(at: index) else { return }
        perform(action)
        field.stringValue = ""
        field.currentEditor()?.string = ""
        model.setQuery("")
        if let fresh = reload() { model.reload(tags: fresh.tags, states: fresh.states) }
        refresh()
    }

    /// 测试用：点名字是 `title` 的那一行。
    func clickRow(titled title: String) {
        if let i = model.titles.firstIndex(of: title) { click(i) }
    }
}
