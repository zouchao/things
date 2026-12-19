// 侧边栏视图（UI02）和移动弹窗（UI19）。规则在 SidebarModel / QuickMoveModel，这里只做 AppKit 接线。

import AppKit
import DaybookList
import DaybookStore

/// 侧边栏：一个单列 NSTableView。选中即切换列表；任务拖到某一项即移动（T08）。
@MainActor
public final class SidebarController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: TaskStore
    private var model: SidebarModel
    private let table = SidebarTableView()
    private var token: UInt64?
    private var dropRow: Int?

    public var onSelect: ((ViewID) -> Void)?
    public var onError: ((Error) -> Void)?
    public private(set) var selectedView: ViewID = .inbox

    public init(store: TaskStore, defaults: UserDefaults = .standard) {
        self.store = store
        model = SidebarModel(snapshot: (try? store.sidebar()) ?? SidebarSnapshot(counts: [:], projects: [], areas: []),
                             collapse: SidebarCollapseState(defaults: defaults))
        super.init(nibName: nil, bundle: nil)
        // 计数在命令提交后同步刷新，满足 T02 的 100ms
        token = store.subscribe { [weak self] _ in self?.reload() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    public func detach() {
        if let token { store.unsubscribe(token) }
        token = nil
    }

    public var items: [SidebarModel.Item] { model.items }

    public override func loadView() {
        let column = NSTableColumn(identifier: .init("item"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList
        table.rowHeight = 28 // §4.3
        table.backgroundColor = Theme.sidebar
        table.dataSource = self
        table.delegate = self
        table.owner = self
        table.registerForDraggedTypes([.daybookIDs])
        table.setAccessibilityLabel(L10n["sidebar.lists"])
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.sidebar
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        view = scroll
        table.reloadData()
        applySelection()
    }

    private func reload() {
        guard let snapshot = try? store.sidebar() else { return }
        model.update(snapshot)
        guard isViewLoaded else { return }
        table.reloadData()
        applySelection()
    }

    public func select(_ view: ViewID) {
        selectedView = view
        applySelection()
        onSelect?(view)
    }

    private func applySelection() {
        guard isViewLoaded, let row = model.items.firstIndex(where: { $0.view == selectedView }) else { return }
        if table.selectedRow != row { table.selectRowIndexes([row], byExtendingSelection: false) }
    }

    public func toggle(area: String) {
        model.toggle(area: area)
        table.reloadData()
        applySelection()
    }

    // MARK: NSTableView

    public func numberOfRows(in tableView: NSTableView) -> Int { model.items.count }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("SidebarItem")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? SidebarCellView) ?? SidebarCellView(identifier: id)
        let item = model.items[row]
        cell.configure(item, isDropTarget: dropRow == row)
        cell.onToggle = { [weak self] in
            if case .area(let a) = item.view { self?.toggle(area: a) }
        }
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0, model.items[row].view != selectedView else { return }
        selectedView = model.items[row].view
        onSelect?(selectedView)
    }

    /// ← / → 在领域上折叠 / 展开。
    func handleKey(_ event: NSEvent) -> Bool {
        let row = table.selectedRow
        guard row >= 0, case .area(let area) = model.items[row].view else { return false }
        let collapsed = model.items[row].isCollapsed
        switch event.keyCode {
        case 123 where !collapsed, 124 where collapsed:
            toggle(area: area)
            return true
        default:
            return false
        }
    }

    // MARK: 拖放目标

    public func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                          proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        // 只能放在某一项"上"，不能插在两项之间
        var target = row
        if op == .above { target = min(row, model.items.count - 1) }
        guard target >= 0, model.items.indices.contains(target), model.destination(for: model.items[target].view) != nil else {
            setDropRow(nil)
            return []
        }
        tableView.setDropRow(target, dropOperation: .on)
        setDropRow(target)
        return .move
    }

    public func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                          dropOperation: NSTableView.DropOperation) -> Bool {
        setDropRow(nil)
        let ids = (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: .daybookIDs) }
        guard model.items.indices.contains(row) else { return false }
        do {
            return try model.drop(ids, on: model.items[row].view, store: store)
        } catch {
            onError?(error)
            return false
        }
    }

    public func draggingExited(_ sender: NSDraggingInfo?) { setDropRow(nil) }

    /// 拖放目标高亮（UI02）。
    private func setDropRow(_ row: Int?) {
        guard row != dropRow else { return }
        let changed = IndexSet([row, dropRow].compactMap { $0 }.filter { model.items.indices.contains($0) })
        dropRow = row
        table.reloadData(forRowIndexes: changed, columnIndexes: [0])
    }

    var tableForTesting: NSTableView { table }
    var dropRowForTesting: Int? { dropRow }
}

final class SidebarTableView: NSTableView {
    weak var owner: SidebarController?

    override func keyDown(with event: NSEvent) {
        if owner?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        owner?.draggingExited(sender)
    }
}

final class SidebarCellView: NSTableCellView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "")
    private let disclosure = NSButton()
    private var leading: NSLayoutConstraint!
    var onToggle: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        layer?.cornerRadius = 6
        label.font = Theme.Font.body
        label.textColor = Theme.fg
        label.lineBreakMode = .byTruncatingTail
        badge.font = Theme.Font.meta
        badge.textColor = Theme.fg2
        disclosure.isBordered = false
        disclosure.imagePosition = .imageOnly
        disclosure.target = self
        disclosure.action = #selector(toggle)
        for view in [icon, label, badge, disclosure] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        leading = icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8)
        NSLayoutConstraint.activate([
            leading,
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 8),
            badge.trailingAnchor.constraint(equalTo: disclosure.leadingAnchor, constant: -4),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            disclosure.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            disclosure.centerYAnchor.constraint(equalTo: centerYAnchor),
            disclosure.widthAnchor.constraint(equalToConstant: 16),
        ])
        textField = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func toggle() { onToggle?() }

    func configure(_ item: SidebarModel.Item, isDropTarget: Bool) {
        label.stringValue = item.title
        leading.constant = 8 + CGFloat(item.depth) * 16
        icon.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
        icon.contentTintColor = switch item.view {
        case .today: Theme.today
        case .someday: Theme.someday
        case .logbook: Theme.logbook
        case .project: Theme.accent
        default: Theme.fg2
        }
        badge.isHidden = (item.count ?? 0) == 0
        badge.stringValue = item.count.map(String.init) ?? ""
        let isArea = if case .area = item.view { true } else { false }
        disclosure.isHidden = !isArea
        disclosure.image = NSImage(systemSymbolName: item.isCollapsed ? "chevron.right" : "chevron.down",
                                   accessibilityDescription: item.isCollapsed ? L10n["sidebar.expand"] : L10n["sidebar.collapse"])
        // 拖放目标：强调色描边（UI02）
        layer?.borderWidth = isDropTarget ? 2 : 0
        layer?.borderColor = Theme.accent.cgColor

        var spoken = item.title
        if let count = item.count, count > 0 { spoken += L10n.format("sidebar.count", count) }
        if let progress = item.progress { spoken += L10n.format("sidebar.progress", Int((progress * 100).rounded())) }
        if isArea { spoken += L10n[item.isCollapsed ? "sidebar.collapsed" : "sidebar.expanded"] }
        setAccessibilityLabel(spoken)
        if isArea { setAccessibilityExpanded(!item.isCollapsed) }
    }
}

// MARK: - 移动弹窗

/// ⇧⌘M 打开的移动弹窗（ui-design.md §5.15）。内容视图放进 NSPopover 显示；
/// 输入框持有焦点，↑↓ 和 Return 经 control(_:textView:doCommandBy:) 处理。
@MainActor
public final class QuickMoveController: NSViewController, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private var model: QuickMoveModel
    public let ids: [TaskID]
    private let onConfirm: ([TaskID], MoveDestination) -> Void
    private let onCancel: () -> Void
    let field = NSTextField()
    private let heading = NSTextField(labelWithString: "")
    private let list = NSTableView()

    public init(snapshot: SidebarSnapshot, ids: [TaskID], onConfirm: @escaping ([TaskID], MoveDestination) -> Void,
                onCancel: @escaping () -> Void = {}) {
        model = QuickMoveModel(snapshot: snapshot, count: ids.count)
        self.ids = ids
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    /// 导航弹窗（ui-design §5.17）复用这个组件：给定目标列表和标题。
    public init(model: QuickMoveModel, title: String, ids: [TaskID],
                onConfirm: @escaping ([TaskID], MoveDestination) -> Void, onCancel: @escaping () -> Void = {}) {
        self.model = model
        self.ids = ids
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        customHeading = title
        super.init(nibName: nil, bundle: nil)
    }

    private var customHeading: String?

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        heading.font = Theme.Font.meta
        heading.textColor = Theme.fg2
        heading.stringValue = customHeading ?? model.heading
        field.placeholderString = customHeading ?? L10n["move.placeholder"]
        field.font = Theme.Font.body
        field.delegate = self
        field.setAccessibilityLabel(model.heading)
        let column = NSTableColumn(identifier: .init("target"))
        list.addTableColumn(column)
        list.headerView = nil
        list.rowHeight = 28
        list.dataSource = self
        list.delegate = self
        list.refusesFirstResponder = true
        list.target = self
        list.doubleAction = #selector(clickConfirm)
        let scroll = NSScrollView()
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 300))
        for view in [heading, field, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            heading.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            field.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 8),
            field.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -4),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
        ])
        view = root
        reloadList()
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(field)
    }

    public var visibleTitles: [String] { model.visible.map(\.title) }
    public var highlightedTitle: String? { model.highlighted?.title }

    private func reloadList() {
        list.reloadData()
        if let i = model.highlightedIndex {
            list.selectRowIndexes([i], byExtendingSelection: false)
            list.scrollRowToVisible(i)
        } else {
            list.deselectAll(nil)
        }
    }

    private func isComposing(_ textView: NSTextView?) -> Bool {
        textView?.hasMarkedText() ?? false
    }

    public func controlTextDidChange(_ obj: Notification) {
        let editor = field.currentEditor() as? NSTextView
        // 组字期间不过滤；组字结束后（marked text 提交）会再触发一次
        model.setQuery(field.stringValue, composing: isComposing(editor))
        reloadList()
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if isComposing(textView) { return false }
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            model.moveHighlight(by: -1)
        case #selector(NSResponder.moveDown(_:)):
            model.moveHighlight(by: 1)
        case #selector(NSResponder.insertNewline(_:)):
            guard let destination = model.confirm(composing: false) else { return true }
            onConfirm(ids, destination)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel()
            return true
        default:
            return false
        }
        reloadList()
        return true
    }

    @objc private func clickConfirm() {
        guard list.clickedRow >= 0 else { return }
        model.highlight(list.clickedRow)
        if let destination = model.confirm(composing: false) { onConfirm(ids, destination) }
    }

    public func numberOfRows(in tableView: NSTableView) -> Int { model.visible.count }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let target = model.visible[row]
        let label = NSTextField(labelWithString: target.title)
        label.font = Theme.Font.body
        label.textColor = Theme.fg
        let cell = NSTableCellView()
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8 + CGFloat(target.depth) * 16),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        cell.textField = label
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        if list.selectedRow >= 0, list.selectedRow != model.highlightedIndex { model.highlight(list.selectedRow) }
    }
}
