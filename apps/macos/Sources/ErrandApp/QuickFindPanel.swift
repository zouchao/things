// 快速查找面板（ui-design §5.13、UI 的 B4 §6 第 3 条）：⌘F、工具栏放大镜或在列表里直接打字打开。
// 规则（分组、请求序号、组字）都在 B4 的 QuickFindModel / QuickFindController，这里只画和转交按键。

import AppKit
import ErrandCommands
import ErrandList
import ErrandQuickFind

@MainActor
public final class QuickFindPanelController: NSViewController, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate,
    AnchoredPanelContent {
    public let controller: QuickFindController
    private let localizer: Localizer
    private let field = QuickFindField()
    private let table = NSTableView()
    private lazy var fieldBox = PanelFieldBox(field: field, radius: PanelFieldBox.height / 2, clearLabel: localizer["jump_start.clear"])
    private var refresh: Timer?
    // N38（quickfind-mac-poster.jpg，按正文 14pt 换算）。
    static let width: CGFloat = 278
    private static let inset: CGFloat = 7
    private static let listTop = inset + PanelFieldBox.height + 7
    private static let bottom: CGFloat = 8
    private static let maxListHeight: CGFloat = 380
    /// 关闭时（Esc、跳转、点到外面）通知窗口。
    public var onClose: (() -> Void)?

    public init(controller: QuickFindController, localizer: Localizer) {
        self.controller = controller
        self.localizer = localizer
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// ⌘Return：在新窗口打开选中的结果（M2，Things）。组字时交给输入法。
    func commandReturn() -> Bool {
        let composing = (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        guard controller.returnPressed(composing: composing, inNewWindow: true) else { return false }
        onClose?()
        return true
    }

    public override func loadView() {
        field.onCommandReturn = { [weak self] in self?.commandReturn() ?? false }
        field.placeholderString = localizer["quickfind.placeholder"]
        field.stringValue = controller.model.query
        field.delegate = self
        field.setAccessibilityLabel(localizer["quickfind.placeholder"])
        fieldBox.refresh()
        fieldBox.onClear = { [weak self] in self?.textChanged(composing: false) }
        table.addTableColumn(NSTableColumn(identifier: .init("item")))
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        view = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.listTop + Self.bottom))
        for sub in [fieldBox, scroll] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            fieldBox.topAnchor.constraint(equalTo: view.topAnchor, constant: Self.inset),
            fieldBox.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Self.inset),
            fieldBox.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Self.inset),
            scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: Self.listTop),
            scroll.leadingAnchor.constraint(equalTo: fieldBox.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: fieldBox.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Self.bottom),
        ])
        reload()
        resize()
    }

    public func focusInitialResponder() {
        // Errand.app 里面板一成为 key，系统就把焦点给了输入框、全选了打的字（N34）：不再聚焦一次，只把光标放到末尾。
        if field.currentEditor() == nil { view.window?.makeFirstResponder(field) }
        guard let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
        editor.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        focusInitialResponder()
        reload()
        // 搜索结果异步到达：短周期轮询模型变化（结果表很小，开销可以忽略）。
        refresh = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    public override func viewWillDisappear() {
        super.viewWillDisappear()
        refresh?.invalidate()
        refresh = nil
    }

    private var rows: [Row] = []

    private enum Row: Equatable {
        /// 组和组之间的一条细线（Things 没有组名）。
        case separator
        case item(Int, QuickFindModel.Item)
    }

    private func reload() {
        var next: [Row] = []
        var index = 0
        for section in controller.model.sections where !section.items.isEmpty {
            if !next.isEmpty { next.append(.separator) }
            for item in section.items {
                next.append(.item(index, item))
                index += 1
            }
        }
        guard next != rows || selectedRow != table.selectedRow else { return }
        rows = next
        table.reloadData()
        resize()
        if let row = selectedRow { table.selectRowIndexes([row], byExtendingSelection: false); table.scrollRowToVisible(row) }
    }

    /// 面板和各行加起来一样高（Things）；行太多时滚动。
    private func resize() {
        let height = rows.reduce(0) { $0 + self.height(of: $1) }
        preferredContentSize = NSSize(width: Self.width, height: Self.listTop + min(height, Self.maxListHeight) + Self.bottom)
    }

    private func height(of row: Row) -> CGFloat {
        switch row {
        case .separator: 11
        case .item(_, let item): item.detail == nil ? 23 : 38
        }
    }

    private var selectedRow: Int? {
        rows.firstIndex { if case .item(let i, _) = $0 { i == controller.model.selectedIndex } else { false } }
    }

    // MARK: 输入

    public func controlTextDidChange(_ obj: Notification) {
        fieldBox.refresh()
        textChanged(composing: (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false)
    }

    private func textChanged(composing: Bool) {
        controller.textDidChange(field.stringValue, composing: composing)
        reload()
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let composing = textView.hasMarkedText()
        switch selector {
        case #selector(NSResponder.moveUp(_:)) where !composing:
            controller.moveSelection(by: -1)
        case #selector(NSResponder.moveDown(_:)) where !composing:
            controller.moveSelection(by: 1)
        case #selector(NSResponder.insertNewline(_:)):
            guard controller.returnPressed(composing: composing) else { return false }
            onClose?()
        case #selector(NSResponder.cancelOperation(_:)) where !composing:
            controller.close()
            onClose?()
        default:
            return false
        }
        reload()
        return true
    }

    @objc private func clicked() {
        guard rows.indices.contains(table.clickedRow), case .item(let i, _) = rows[table.clickedRow] else { return }
        controller.moveSelection(by: i - controller.model.selectedIndex)
        let newWindow = NSApp.currentEvent?.modifierFlags.contains(.command) ?? false
        if controller.returnPressed(composing: false, inNewWindow: newWindow) { onClose?() }
    }

    // MARK: 表格

    public func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .item = rows[row] { return true }
        return false
    }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { height(of: rows[row]) }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { QuickFindTableRowView() }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .separator: QuickFindSeparatorView()
        case .item(_, let item): QuickFindRowView(item, icon: Self.iconView(for: item))
        }
    }

    /// 每一行都有图标（Things）：列表是彩色的，标签、任务、继续搜索是单色的。
    private static func iconView(for item: QuickFindModel.Item) -> NSImageView {
        if let icon = icon(for: item.destination) ?? (item.isNote ? .notes : nil) {
            let view = ListIconView(size: ListIcon.sidebarSize, place: .content)
            view.icon = icon
            return view
        }
        let (symbol, size): (String, CGFloat) = switch item.destination {
        case .tag: ("tag", 13)
        case .todo: ("square", 12)
        case .heading: ("text.alignleft", 12)
        case .continueSearch: ("magnifyingglass", 13)
        default: ("gearshape.fill", 13)
        }
        let view = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        view.symbolConfiguration = .init(pointSize: size, weight: .regular)
        view.contentTintColor = item.destination == .quickJump(.settings) ? Theme.fg2 : Theme.fg
        return view
    }

    /// 列表、领域、项目的结果带上彩色图标（I1）；平时不在侧边栏里的列表、某一天也是（N34，Things 一样）。
    static func icon(for destination: QuickFindDestination) -> ListIcon? {
        switch destination {
        case .list(let kind): ListIcon(kind)
        case .quickJump(let jump): ListIcon(rawValue: jump.rawValue)
        case .day: .day
        case .area: .area
        case .project: .project
        default: nil
        }
    }

    var tableForTesting: NSTableView { table }
    var fieldForTesting: NSTextField { field }
    var fieldBoxForTesting: PanelFieldBox { fieldBox }
}

/// 结果的一行：图标、名字，右边灰色的快捷键；任务、分组标题下面灰色的项目名。
final class QuickFindRowView: NSView {
    let icon: NSImageView
    let title: NSTextField
    let detail: NSTextField
    let shortcut: NSTextField

    init(_ item: QuickFindModel.Item, icon: NSImageView) {
        self.icon = icon
        title = NSTextField(labelWithString: item.title)
        detail = NSTextField(labelWithString: item.detail ?? "")
        shortcut = NSTextField(labelWithString: item.shortcut ?? "")
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: 13)
        title.textColor = Theme.fg
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = Theme.fg2
        detail.lineBreakMode = .byTruncatingTail
        detail.isHidden = item.detail == nil
        shortcut.font = .systemFont(ofSize: 12)
        shortcut.textColor = Theme.fg2
        for view in [icon, title, detail, shortcut] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            icon.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 25),
            title.centerYAnchor.constraint(equalTo: topAnchor, constant: 11.5),
            title.trailingAnchor.constraint(lessThanOrEqualTo: shortcut.leadingAnchor, constant: -6),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            detail.centerYAnchor.constraint(equalTo: title.centerYAnchor, constant: 15),
            shortcut.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            shortcut.centerYAnchor.constraint(equalTo: title.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
}

private final class QuickFindSeparatorView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.midY - 0.5, width: bounds.width, height: 1).fill()
    }
}

/// 选中的一行是浅蓝的圆角块，字不变白（Things）。
private final class QuickFindTableRowView: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        Theme.findSelection.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}

/// 查找框：⌘Return 不是换行，字段编辑器收不到，在按键等价的阶段截住它。
final class QuickFindField: NSTextField {
    var onCommandReturn: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           currentEditor() != nil, onCommandReturn?() == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
