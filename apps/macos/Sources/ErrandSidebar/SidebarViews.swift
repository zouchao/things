// 侧边栏视图（UI02）和移动弹窗（UI19）。规则在 SidebarModel / QuickMoveModel，这里只做 AppKit 接线。

import AppKit
import ErrandCommands
import ErrandList
import ErrandStore

/// 侧边栏要的 Jira 输入（N51）：只读开关状态 ＋ 变更订阅。
/// ErrandSidebar 不依赖 ErrandApp，所以这里只要这三个成员；应用层的 `JiraService` 本来就都有
/// （后两个来自 `JiraIssuesProviding`）。
///
/// **用 subscribe/unsubscribe，不用 `onStatus`**：`onStatus` 只有一个槽，而主窗口可以开好几个（M2），
/// 每个侧边栏都要跟着开关变。挂同一个槽的话，后挂的覆盖先挂的，先关的那个窗口还会把别人的回调抹掉。
/// 订阅是多路的、按 token 退订，和这里订阅数据源的方式一致。
@MainActor
public protocol JiraSidebarSource: AnyObject {
    var isEnabled: Bool { get }
    func subscribe(_ handler: @escaping () -> Void) -> UInt64
    func unsubscribe(_ token: UInt64)
}

/// 侧边栏：一个单列 NSTableView，底部固定一条「+ 新建列表 / 设置」栏（H2，Things）。
/// 选中即切换列表；任务拖到某一项即移动（T08）。组与组之间是不能选的空行，自己的列表前面是不能选的横线。
@MainActor
public final class SidebarController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: TaskStore
    private var model: SidebarModel
    private let table = SidebarTableView()
    private let scroll = NSScrollView()
    private var token: UInt64?
    private var dropRow: Int?

    public var onSelect: ((ViewID) -> Void)?
    /// ⌘ 点项目、领域（M2，Things）：在新窗口打开，这个窗口的选中不变。
    public var onOpenInNewWindow: ((ViewID) -> Void)?
    public var onError: ((Error) -> Void)?
    /// 任务拖到今天、随时、某天（N27）：窗口层改日期，重复任务可能先问。没有设置时直接改。
    public var onRedateDropped: (([TaskID], RedateTarget) -> Void)?
    /// 底栏的按钮和菜单：project.create、area.create、app.settings（和菜单、快捷键同一条命令）。
    public var onCommand: ((String) -> Void)?
    /// 领域行右键菜单的「标签…」（K4）：窗口打开标签编辑器。
    public var onEditAreaTags: ((String) -> Void)?
    /// 领域行右键菜单的「重命名」「删除领域…」（L2）：窗口打开领域、开始编辑标题，或确认后删除。
    public var onRenameArea: ((String) -> Void)?
    public var onDeleteArea: ((String) -> Void)?
    /// 项目行右键菜单的「显示简介…」（N26），作用于被点的项目，不管选中的是哪一行。
    public var onShowInfo: ((String) -> Void)?
    /// 每一行右键菜单里的共享 ›（N26、N30、N37）：作用于被点的那个列表，由窗口给，和标题后面 ··· 里的是同一份。
    public var makeShareMenu: ((ViewID) -> NSMenu)?
    /// 新建项目、领域（N4）：名字回车后交给窗口写进库（这时才建，一次撤销）。空名字、Esc 不调。
    public var onCreate: ((SidebarModel.Draft, String) -> Void)?
    /// 原地改名（N4，双击项目、领域行，领域右键「重命名」）：名字变了才调。
    public var onRename: ((ViewID, String) -> Void)?
    /// 正在原地编辑的那一行：新建时是占位行，改名时是那个项目、领域；`original` 是原名（新建为空）。
    private var editing: (view: ViewID, original: String)?
    /// 回车、Esc 已经在处理：随后的结束编辑通知不再处理一次。
    private var finishingEdit = false
    /// 编辑期间到达的数据变更：结束后再重载（重载会重建正在编辑的单元格）。
    private var reloadDeferred = false
    public private(set) var selectedView: ViewID = .inbox

    /// 照 Things 量（list-today.jpg，按 13pt 的字换算，N38）：一行、组之间的空行。
    public static let itemHeight: CGFloat = 23
    public static let gapHeight: CGFloat = 15
    /// 横线那一行（N22）：线的上面、下面各是一个组间距。
    public static let separatorHeight: CGFloat = 2 * gapHeight + SidebarSeparatorView.thickness
    /// 红绿灯中心到收件箱行中心（N22）：Things 约 47pt（list-inbox.jpg）。
    static let inboxBelowLights: CGFloat = 47
    /// 列表上沿到第一行：至少这么多；没有红绿灯（全屏）时就是它。
    static let minTopInset: CGFloat = 10
    static let bottomInset: CGFloat = 8
    /// 和列表的底部工具栏一样高，两边的分隔线连成一条（Things）。
    public static let barHeight: CGFloat = 40

    public let newListButton = NSButton()
    public let settingsButton = NSButton()
    /// 「+ 新建列表」的弹窗（N14，Things）：按钮上面的深色面板，见 NewListMenu.swift。
    public let newListPanel = AnchoredPanel()

    /// Jira（N51）：本机偏好 → 侧边栏的新接线。开关拨动 → 服务通知 → 这里重建，全程不经核心。
    public var jira: JiraSidebarSource? {
        didSet {
            detachJira(from: oldValue)
            attachJira()
            reload()
        }
    }
    private var jiraToken: UInt64?

    public init(store: TaskStore, defaults: UserDefaults = .standard, jira: JiraSidebarSource? = nil) {
        self.store = store
        // 初始赋值放在 super.init 之前：不触发 didSet，接线只在下面做一次。
        self.jira = jira
        model = SidebarModel(snapshot: (try? store.sidebar()) ?? SidebarSnapshot(counts: [:], projects: [], areas: []),
                             collapse: SidebarCollapseState(defaults: defaults), today: store.today,
                             jiraEnabled: jira?.isEnabled ?? false)
        super.init(nibName: nil, bundle: nil)
        // 计数在命令提交后同步刷新，满足 T02 的 100ms
        token = store.subscribe { [weak self] _ in self?.reload() }
        attachJira()
    }

    private func attachJira() {
        guard let jira else { return }
        jiraToken = jira.subscribe { [weak self] in self?.reload() }
    }

    private func detachJira(from source: JiraSidebarSource?) {
        if let jiraToken { source?.unsubscribe(jiraToken) }
        jiraToken = nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    public func detach() {
        if let token { store.unsubscribe(token) }
        token = nil
        detachJira(from: jira)
    }

    public var items: [SidebarModel.Item] { model.items }

    public override func loadView() {
        let column = NSTableColumn(identifier: .init("item"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.selectionHighlightStyle = .regular // 选中行由 SidebarRowView 画圆角灰底（Things），不是系统蓝
        table.intercellSpacing = .zero
        table.rowHeight = Self.itemHeight
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.owner = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.registerForDraggedTypes([.errandIDs, .errandArea])
        // 项目行可以拖到别的领域上（K4，Things），领域、项目可以拖动排序（N6）：和列表一样拉开空隙。
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.draggingDestinationFeedbackStyle = .gap
        table.setAccessibilityLabel(L10n["sidebar.lists"])
        scroll.documentView = table
        // 底色只由根视图画一次，列表透明（N24）：滚动视图自己画的话，边距里露出的是系统的白底。
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        // 默认会自动调整，把边距盖成 0（N22）；标题栏由安全区让开，不靠它。
        // 边距设在 clip view 上，不设 `scroll.contentInsets`（N24）：Errand.app 里那样会把 clip view 缩小，
        // 行滚到边距处就被切掉。
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentView.automaticallyAdjustsContentInsets = false
        setInsets(top: Self.minTopInset)

        let root = ThemedBackgroundView(color: Theme.sidebar)
        let bar = makeBottomBar()
        for view in [scroll, bar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            bar.heightAnchor.constraint(equalToConstant: Self.barHeight),
        ])
        view = root
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(fullScreenChanged), name: name, object: nil)
        }
        table.reloadData()
        applySelection()
    }

    /// 进出全屏时最后一次布局可能早于 `styleMask` 的变化，这里再算一次上边距。
    @objc private func fullScreenChanged(_ note: Notification) {
        guard let window = view.window, note.object as? NSWindow === window else { return }
        updateTopInset()
    }

    /// 标题栏的高度、安全区随系统外观而变，所以上边距按红绿灯的实际位置算（N24）。
    public override func viewDidLayout() {
        super.viewDidLayout()
        updateTopInset()
    }

    private func updateTopInset() {
        var top = Self.minTopInset
        if let window = view.window, !window.styleMask.contains(.fullScreen), let light = window.standardWindowButton(.closeButton) {
            let gap = light.convert(light.bounds, to: nil).midY - scroll.convert(scroll.bounds, to: nil).maxY
            top = max(top, Self.inboxBelowLights - Self.itemHeight / 2 - gap)
        }
        if scroll.contentView.contentInsets.top != top { setInsets(top: top) }
    }

    /// 改上边距；列表停在最上面时，改完还在最上面。
    private func setInsets(top: CGFloat) {
        let clip = scroll.contentView
        let atTop = clip.bounds.minY <= 0.5 - clip.contentInsets.top
        clip.contentInsets = NSEdgeInsets(top: top, left: 0, bottom: Self.bottomInset, right: 0)
        if atTop { clip.scroll(to: NSPoint(x: 0, y: -top)) }
        scroll.reflectScrolledClipView(clip)
    }

    /// 底栏：分隔线 + 左边「+ 新建列表」（菜单：新建项目、新建领域）+ 右边设置图标。
    private func makeBottomBar() -> NSView {
        let bar = NSView()
        let separator = NSBox()
        separator.boxType = .separator
        newListButton.title = L10n["sidebar.new_list"]
        newListButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        newListButton.imagePosition = .imageLeading
        newListButton.isBordered = false
        newListButton.font = Theme.Font.sidebar
        newListButton.contentTintColor = Theme.fg2
        newListButton.target = self
        newListButton.action = #selector(showNewListMenu)
        settingsButton.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: L10n["command.app.settings"])
        settingsButton.imagePosition = .imageOnly
        settingsButton.isBordered = false
        settingsButton.contentTintColor = Theme.fg2
        settingsButton.toolTip = L10n["command.app.settings"]
        settingsButton.target = self
        settingsButton.action = #selector(openSettings)
        for view in [separator, newListButton, settingsButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(view)
        }
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: bar.topAnchor),
            separator.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            newListButton.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            newListButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            settingsButton.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            settingsButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ])
        return bar
    }

    /// 弹窗里的行：新建项目、新建领域，各带说明（N14）。
    public var newListRows: [NewListMenuRow] { NewListMenuRow.standard }

    /// 弹窗挂在按钮上面，左边和侧边栏的边对齐，和侧边栏一样宽（两边各留一点）。
    @objc private func showNewListMenu() {
        guard let window = view.window else { return }
        // 弹窗开着时点按钮：按下的那一下关掉弹窗、不传到按钮（PopupStack，N21）；键盘、读屏点它时这里关。
        if newListPanel.controller != nil {
            newListPanel.hide()
            return
        }
        let side = AnchoredPanel.margin
        let width = view.bounds.width - 2 * side
        let menu = NewListMenuController(rows: newListRows, width: width, onPick: { [weak self] id in
            self?.newListPanel.hide()
            self?.onCommand?(id)
        }, onCancel: { [weak self] in self?.newListPanel.hide() })
        _ = menu.view
        newListPanel.show(menu, in: window, placement: .above) { [weak self] in
            guard let self, let window = self.view.window else { return nil }
            let button = self.newListButton.convert(self.newListButton.bounds, to: nil)
            let sidebar = self.view.convert(self.view.bounds, to: nil)
            return window.convertToScreen(NSRect(x: sidebar.minX + side, y: button.minY, width: button.width, height: button.height))
        }
        newListPanel.onClose = { [weak self] in self?.newListPanel.hide() }
    }

    @objc private func openSettings() { onCommand?("app.settings") }

    private func reload() {
        if editing != nil {
            reloadDeferred = true
            return
        }
        reloadDeferred = false
        guard let snapshot = try? store.sidebar() else { return }
        // Jira 的显隐来自本机偏好（不是核心快照）：每次重载都读一遍当前的开关。
        model.jiraEnabled = jira?.isEnabled ?? false
        model.update(snapshot, today: store.today)
        guard isViewLoaded else { return }
        table.reloadData()
        applySelection()
    }

    public func select(_ view: ViewID) {
        selectedView = view
        follow()
        applySelection()
        onSelect?(view)
    }

    /// 选中的列表变了：空的垃圾箱这一行跟着出现或收起（N16），表格按新的行重载。
    private func follow() {
        let before = model.rows
        model.showing = selectedView
        if isViewLoaded, model.rows != before { table.reloadData() }
    }

    private func row(of view: ViewID) -> Int? {
        model.rows.firstIndex { $0.shape == .item(view) }
    }

    private func applySelection() {
        guard isViewLoaded else { return }
        // 打开的列表不在侧边栏里（明天、有截止日期…）：哪一行都不选中，点原来那一行才回得去（N34）。
        guard let row = row(of: selectedView) else { return table.deselectAll(nil) }
        if table.selectedRow != row { table.selectRowIndexes([row], byExtendingSelection: false) }
    }

    /// `flags`：点击时按着的键；⌘ 全部翻转、⌥⌘ 只展开这一个（K4，Things）。
    public func toggle(area: String, flags: NSEvent.ModifierFlags = []) {
        let mods = flags.intersection([.command, .option])
        let scope: SidebarModel.ToggleScope = mods == [.command, .option] ? .only : mods == .command ? .all : .one
        model.toggle(area: area, modifiers: scope)
        table.reloadData()
        applySelection()
    }

    // MARK: NSTableView

    public func numberOfRows(in tableView: NSTableView) -> Int { model.rows.count }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch model.rows[row].shape {
        case .item: Self.itemHeight
        case .gap: Self.gapHeight
        case .separator: Self.separatorHeight
        }
    }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        model.rows.indices.contains(row) && model.rows[row].item != nil
    }

    public func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { false }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SidebarRowView()
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let item = model.rows[row].item else {
            return model.rows[row].shape == .separator ? SidebarSeparatorView() : NSView()
        }
        let id = NSUserInterfaceItemIdentifier("SidebarItem")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? SidebarCellView) ?? SidebarCellView(identifier: id)
        cell.configure(item, isDropTarget: dropRow == row)
        cell.onToggle = { [weak self] in
            if case .area(let a) = item.view { self?.toggle(area: a, flags: NSApp.currentEvent?.modifierFlags ?? []) }
        }
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0, let item = model.rows[row].item, item.view != selectedView, !Self.isDraft(item.view) else { return }
        open(item.view, modifiers: NSApp.currentEvent?.type == .leftMouseDown ? NSApp.currentEvent?.modifierFlags ?? [] : [])
    }

    /// 点了一行：⌘ 点项目、领域在新窗口打开（选中退回原来那一行）；否则就在这个窗口切过去。
    public func open(_ view: ViewID, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command), Self.opensInNewWindow(view), let onOpenInNewWindow {
            applySelection()
            onOpenInNewWindow(view)
            return
        }
        guard view != selectedView else { return }
        selectedView = view
        follow()
        applySelection()
        onSelect?(view)
    }

    static func opensInNewWindow(_ view: ViewID) -> Bool {
        switch view {
        case .project, .area: true
        default: false
        }
    }

    /// ← / → 在领域上折叠 / 展开。
    func handleKey(_ event: NSEvent) -> Bool {
        let row = table.selectedRow
        guard row >= 0, let item = model.rows[row].item, case .area(let area) = item.view else { return false }
        let collapsed = item.isCollapsed
        switch event.keyCode {
        case 123 where !collapsed, 124 where collapsed:
            toggle(area: area)
            return true
        default:
            return false
        }
    }

    // MARK: 原地新建、改名（N4）

    static func isDraft(_ view: ViewID) -> Bool {
        view == SidebarModel.draftProject || view == SidebarModel.draftArea
    }

    /// 新建项目（放在这个领域最后，nil 是不属于领域的项目的最后）或领域（最后）：在那个位置放一行并选中，
    /// 光标放进这一行的名字里。名字回车时才经 `onCreate` 写进库。
    public func beginCreating(_ draft: SidebarModel.Draft) {
        _ = view
        endEditingQuietly()
        model.draft = draft
        table.reloadData()
        let view = draft == .area ? SidebarModel.draftArea : SidebarModel.draftProject
        guard let row = row(of: view) else { return }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
        startEditing(row: row, view: view, original: "")
    }

    /// 双击项目、领域行，领域右键「重命名」：在这一行里改名。返回 false 表示这一行不能改（系统列表）。
    @discardableResult
    public func beginRenaming(_ view: ViewID) -> Bool {
        _ = self.view
        guard Self.opensInNewWindow(view), !Self.isDraft(view), let row = row(of: view),
              let item = model.rows[row].item else { return false }
        endEditingQuietly()
        table.scrollRowToVisible(row)
        startEditing(row: row, view: view, original: item.title)
        return true
    }

    /// 测试与双击：这一行是项目或领域时开始改名。
    func doubleClick(row: Int) {
        guard model.rows.indices.contains(row), let item = model.rows[row].item else { return }
        // ⌘ 双击照旧是新窗口（单击已经处理了）。
        if NSApp.currentEvent?.modifierFlags.contains(.command) == true { return }
        beginRenaming(item.view)
    }

    @objc private func doubleClicked() { doubleClick(row: table.clickedRow) }

    private func startEditing(row: Int, view: ViewID, original: String) {
        guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView else { return }
        editing = (view, original)
        let placeholder: String? = switch view {
        case SidebarModel.draftProject: L10n["command.project.create"]
        case SidebarModel.draftArea: L10n["command.area.create"]
        default: nil
        }
        cell.beginEditing(placeholder: placeholder, delegate: self)
        self.view.window?.makeFirstResponder(cell.titleField)
        // 字段编辑器默认画白底：去掉，和这一行的底色一样（没有边框，L2 的标题也是这样）。
        (cell.titleField.currentEditor() as? NSTextView)?.drawsBackground = false
        cell.titleField.currentEditor()?.selectAll(nil)
    }

    /// 回车或离开：提交；Esc：放弃。新建时空名字等于放弃（什么都不留，没有撤销）；改名时空名字保留原名。
    private func finishEditing(commit: Bool) {
        guard let (view, original) = editing,
              let row = row(of: view),
              let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView else {
            editing = nil
            return
        }
        let title = cell.titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        finishingEdit = true
        if cell.titleField.currentEditor() != nil { self.view.window?.makeFirstResponder(table) }
        finishingEdit = false
        cell.endEditing()
        editing = nil
        let draft = model.draft
        model.draft = nil
        if let draft {
            table.reloadData()
            applySelection()
            if commit, !title.isEmpty { onCreate?(draft, title) }
        } else {
            cell.titleField.stringValue = original
            if commit, !title.isEmpty, title != original { onRename?(view, title) }
        }
        if reloadDeferred { reload() }
    }

    /// 换成别的编辑前：之前那一行照提交处理（和点到别处一样）。
    private func endEditingQuietly() {
        if editing != nil { finishEditing(commit: true) }
    }

    var editingFieldForTesting: NSTextField? {
        guard let editing, let row = row(of: editing.view) else { return nil }
        return (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView)?.titleField
    }

    var editingRowForTesting: Int? { editing.flatMap { row(of: $0.view) } }

    // MARK: 右键菜单

    /// 领域行的右键菜单（K4、L2）：标签…、重命名、删除领域…（和领域标题的 ··· 一样）。
    /// 项目行：显示简介…（N26）。每一行都有共享 ›（N26、N30、N37，Things：「control-click on the list in the sidebar
    /// and choose Share → Copy Link」）。
    func contextMenu(forRow row: Int) -> NSMenu? {
        guard model.rows.indices.contains(row), let view = model.rows[row].item?.view, !Self.isDraft(view) else { return nil }
        let menu = NSMenu()
        func add(_ key: String, _ action: Selector, _ object: Any, to menu: NSMenu) {
            let item = NSMenuItem(title: L10n[key], action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = object
            menu.addItem(item)
        }
        switch view {
        case .project(let project):
            add("command.todo.get_info", #selector(showInfo(_:)), project, to: menu)
        case .area(let area):
            add("menu.row.tags", #selector(editAreaTags(_:)), area, to: menu)
            add("menu.area.rename", #selector(renameArea(_:)), area, to: menu)
            add("menu.area.delete", #selector(deleteArea(_:)), area, to: menu)
        default: break
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let share = NSMenuItem(title: L10n["menu.row.share"], action: nil, keyEquivalent: "")
        share.submenu = makeShareMenu?(view)
        menu.addItem(share)
        return menu
    }

    @objc private func showInfo(_ sender: NSMenuItem) {
        if let project = sender.representedObject as? String { onShowInfo?(project) }
    }

    /// 这一行在表格里的位置：右键菜单打开的对话框挂在它下面（N26）。
    public func anchorRect(of view: ViewID) -> (NSView, NSRect)? {
        row(of: view).map { (table, table.rect(ofRow: $0)) }
    }

    @objc private func editAreaTags(_ sender: NSMenuItem) {
        if let area = sender.representedObject as? String { onEditAreaTags?(area) }
    }

    @objc private func renameArea(_ sender: NSMenuItem) {
        if let area = sender.representedObject as? String { onRenameArea?(area) }
    }

    @objc private func deleteArea(_ sender: NSMenuItem) {
        if let area = sender.representedObject as? String { onDeleteArea?(area) }
    }

    // MARK: 拖放

    /// 项目行、领域行都能拖（K4、N6）。项目用任务同一种类型（拖到领域上就移过去，列表也认得）；
    /// 领域用自己的类型，列表不接。
    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard model.rows.indices.contains(row), let view = model.rows[row].item?.view, !Self.isDraft(view),
              editing == nil else { return nil }
        let item = NSPasteboardItem()
        switch view {
        case .project(let id): item.setString(id, forType: .errandIDs)
        case .area(let id): item.setString(id, forType: .errandArea)
        default: return nil
        }
        return item
    }

    /// 拖的里面有项目（侧边栏的项目行，或列表里的项目行）。
    private func draggingProjects(_ info: NSDraggingInfo) -> Bool {
        (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: .errandIDs) }
            .contains { id in model.items.contains { $0.view == .project(id) } }
    }

    /// 拖的是不是侧边栏里的一个领域或一个项目（N6，可以插在两行之间排序）；几项、任务返回 nil。
    private func reordering(_ info: NSDraggingInfo) -> ViewID? {
        let items = info.draggingPasteboard.pasteboardItems ?? []
        guard items.count == 1 else { return nil }
        if let area = items[0].string(forType: .errandArea) { return .area(area) }
        guard let id = items[0].string(forType: .errandIDs), model.items.contains(where: { $0.view == .project(id) })
        else { return nil }
        return .project(id)
    }

    public func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                          proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        let dragged = reordering(info)
        // 拖到横线上（N22）：算它下面的第一个位置，插入线画在横线下面。
        var (row, op) = (row, op)
        if dragged != nil, model.rows.indices.contains(row), model.rows[row].shape == .separator {
            (row, op) = (row + 1, .above)
            tableView.setDropRow(row, dropOperation: op)
        }
        // 领域、项目插在两行之间（N6）：只在能放的地方出现插入线。
        if op == .above, let dragged, store is SidebarOrdering, model.insertion(of: dragged, above: row) != nil {
            setDropRow(nil)
            return .move
        }
        // 领域只能插在领域之间，不能放在任何一项"上"。
        if case .area? = dragged {
            setDropRow(nil)
            return []
        }
        // 任务、项目只能放在某一项"上"，不能插在两项之间
        var target = row
        if op == .above { target = min(row, model.rows.count - 1) }
        // 项目只能放到领域上（项目不能进项目，也不进收件箱、今天这些系统列表）。
        let projects = draggingProjects(info)
        guard target >= 0, model.rows.indices.contains(target), let item = model.rows[target].item,
              model.destination(for: item.view) != nil,
              !projects || { if case .area = item.view { true } else { false } }() else {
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
        if dropOperation == .above, let dragged = reordering(info), let ordering = store as? SidebarOrdering,
           let insertion = model.insertion(of: dragged, above: row) {
            do {
                switch insertion {
                case .area(let id, let after, let before):
                    try ordering.reorderArea(id, after: after, before: before)
                case .project(let id, let area, let after, let before):
                    try ordering.reorderProject(id, area: area, after: after, before: before)
                }
                return true
            } catch {
                onError?(error)
                return false
            }
        }
        let ids = (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: .errandIDs) }
        guard model.rows.indices.contains(row), let item = model.rows[row].item else { return false }
        if !ids.isEmpty, let onRedateDropped, let when = model.destination(for: item.view)?.when(today: store.today) {
            onRedateDropped(ids, .when(when))
            return true
        }
        do {
            return try model.drop(ids, on: item.view, store: store)
        } catch {
            onError?(error)
            return false
        }
    }

    public func draggingExited(_ sender: NSDraggingInfo?) { setDropRow(nil) }

    /// 拖放目标高亮（UI02）。
    private func setDropRow(_ row: Int?) {
        guard row != dropRow else { return }
        let changed = IndexSet([row, dropRow].compactMap { $0 }.filter { model.rows.indices.contains($0) })
        dropRow = row
        table.reloadData(forRowIndexes: changed, columnIndexes: [0])
    }

    var tableForTesting: NSTableView { table }
    var dropRowForTesting: Int? { dropRow }
    var rowsForTesting: [SidebarModel.Row] { model.rows }
}

extension SidebarController: NSTextFieldDelegate {
    public func controlTextDidEndEditing(_ obj: Notification) {
        guard !finishingEdit, editing != nil else { return }
        finishEditing(commit: true)
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard editing != nil, !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            finishEditing(commit: true)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            finishEditing(commit: false)
            return true
        default:
            return false
        }
    }
}

extension NSPasteboard.PasteboardType {
    /// 侧边栏里拖的领域（N6）：只有侧边栏认它，列表不接。
    static let errandArea = NSPasteboard.PasteboardType("app.errand.area")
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

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        return owner?.contextMenu(forRow: row)
    }
}

/// 选中行：左右各留一点边的圆角灰底（Things），不用系统的蓝色。
final class SidebarRowView: NSTableRowView {
    static let inset: CGFloat = 10

    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        var color = Theme.sidebarSelection
        effectiveAppearance.performAsCurrentDrawingAppearance { color = Theme.sidebarSelection.usingColorSpace(.sRGB) ?? color }
        color.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: Self.inset, dy: 0), xRadius: 5, yRadius: 5).fill()
    }

    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override func drawBackground(in dirtyRect: NSRect) {}

    override var isSelected: Bool {
        didSet { needsDisplay = true }
    }
}

/// 固定列表和自己的列表之间的横线（N22）：和选中行的灰底一样左右缩进，在这一行正中。
final class SidebarSeparatorView: NSView {
    static let thickness: CGFloat = 1

    var lineRect: NSRect {
        NSRect(x: SidebarRowView.inset, y: ((bounds.height - Self.thickness) / 2).rounded(),
               width: max(bounds.width - 2 * SidebarRowView.inset, 0), height: Self.thickness)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        lineRect.fill(using: .sourceOver)
    }
}

final class SidebarCellView: NSTableCellView {
    let icon = ListIconView(size: ListIcon.sidebarSize)
    let pie = ProgressPie()
    private let label = NSTextField(labelWithString: "")
    let duePill = DuePillLabel()
    /// 项目的截止日（L3，sidebar-deadlines-mac.png）：右对齐的小字，到期红色、否则灰色。
    let deadline = NSTextField(labelWithString: "")
    /// 灰色数字，在红色小块右边；没有时小块占它的位置（N36）。
    let badge = NSTextField(labelWithString: "")
    private var pillBeforeBadge: NSLayoutConstraint!
    private var pillAtEnd: NSLayoutConstraint!
    private let disclosure = NSButton()
    private var hovering = false { didSet { updateDisclosure() } }
    private var isArea = false
    private var tracking: NSTrackingArea?
    var onToggle: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        layer?.cornerRadius = 5
        label.font = Theme.Font.sidebar
        label.textColor = Theme.fg
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.font = Theme.Font.sidebar
        badge.textColor = Theme.fg2
        deadline.font = NSFont.systemFont(ofSize: 12)
        deadline.alignment = .right
        deadline.setContentCompressionResistancePriority(.required, for: .horizontal)
        disclosure.isBordered = false
        disclosure.imagePosition = .imageOnly
        disclosure.target = self
        disclosure.action = #selector(toggle)
        disclosure.contentTintColor = Theme.fg2
        for view in [icon, pie, label, duePill, badge, deadline, disclosure] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        pillBeforeBadge = duePill.trailingAnchor.constraint(equalTo: badge.leadingAnchor, constant: -6)
        pillAtEnd = duePill.trailingAnchor.constraint(equalTo: badge.trailingAnchor)
        // Things：图标一列在 20pt 处，名字紧跟；领域下的项目不再额外缩进（图标列对齐）。
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            pie.centerXAnchor.constraint(equalTo: icon.centerXAnchor),
            pie.centerYAnchor.constraint(equalTo: centerYAnchor),
            pie.widthAnchor.constraint(equalToConstant: 14),
            pie.heightAnchor.constraint(equalToConstant: 14),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            duePill.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 6),
            duePill.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 6),
            badge.trailingAnchor.constraint(equalTo: disclosure.leadingAnchor, constant: -2),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
            deadline.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 6),
            deadline.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            deadline.firstBaselineAnchor.constraint(equalTo: label.firstBaselineAnchor),
            disclosure.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            disclosure.centerYAnchor.constraint(equalTo: centerYAnchor),
            disclosure.widthAnchor.constraint(equalToConstant: 12),
        ])
        textField = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func toggle() { onToggle?() }

    var titleField: NSTextField { label }

    /// 原地编辑名字（N4）：就用这一行的标签，字体、缩进不变，没有边框（和 L2 的标题一样）。
    func beginEditing(placeholder: String?, delegate: NSTextFieldDelegate) {
        label.isEditable = true
        label.isSelectable = true
        label.focusRingType = .none
        label.placeholderString = placeholder
        label.delegate = delegate
        label.lineBreakMode = .byClipping
        // 名字后面的数字、截止日在编辑时让开，免得挡住输入。
        for view in [badge, duePill, deadline] as [NSView] { view.alphaValue = 0 }
    }

    func endEditing() {
        label.isEditable = false
        label.isSelectable = false
        label.placeholderString = nil
        label.delegate = nil
        label.lineBreakMode = .byTruncatingTail
        for view in [badge, duePill, deadline] as [NSView] { view.alphaValue = 1 }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    /// Things 没有展开箭头：领域的折叠箭头只在悬停时出现在右边；折叠着的领域一直显示，免得找不回来。
    private func updateDisclosure() {
        disclosure.isHidden = !isArea || !(hovering || disclosureCollapsed)
    }

    private var disclosureCollapsed = false

    func configure(_ item: SidebarModel.Item, isDropTarget: Bool) {
        if label.isEditable { endEditing() }
        label.stringValue = item.title
        isArea = if case .area = item.view { true } else { false }
        let isProject = if case .project = item.view { true } else { false }
        label.font = isArea ? Theme.Font.sidebarArea : Theme.Font.sidebar
        icon.isHidden = isProject
        pie.isHidden = !isProject
        pie.fraction = item.progress ?? 0
        pie.isClosed = item.isClosed
        icon.icon = item.icon
        let due = item.dueCount ?? 0
        duePill.isHidden = due == 0
        duePill.stringValue = String(due)
        badge.isHidden = (item.count ?? 0) == 0
        badge.stringValue = item.count.map(String.init) ?? ""
        pillAtEnd.isActive = false
        pillBeforeBadge.isActive = !badge.isHidden
        pillAtEnd.isActive = badge.isHidden
        deadline.isHidden = item.deadline == nil
        deadline.stringValue = item.deadline?.text ?? ""
        deadline.textColor = item.deadline?.isDue == true ? Theme.deadlineIcon : Theme.fg2
        disclosureCollapsed = item.isCollapsed
        updateDisclosure()
        disclosure.image = NSImage(systemSymbolName: item.isCollapsed ? "chevron.right" : "chevron.down",
                                   accessibilityDescription: item.isCollapsed ? L10n["sidebar.expand"] : L10n["sidebar.collapse"])
        // 拖放目标：强调色描边（UI02）
        layer?.borderWidth = isDropTarget ? 2 : 0
        layer?.borderColor = Theme.accent.cgColor

        var spoken = item.title
        if due > 0 { spoken += L10n.format("sidebar.due", due) }
        if let count = item.count, count > 0 { spoken += L10n.format(due > 0 ? "sidebar.count_more" : "sidebar.count", count) }
        if let progress = item.progress { spoken += L10n.format("sidebar.progress", Int((progress * 100).rounded())) }
        if let d = item.deadline { spoken += L10n.format("sidebar.deadline_spoken", d.text) }
        if isArea { spoken += L10n[item.isCollapsed ? "sidebar.collapsed" : "sidebar.expanded"] }
        setAccessibilityLabel(spoken)
        if isArea { setAccessibilityExpanded(!item.isCollapsed) }
    }
}

/// 收件箱、今天旁边的红色小块：白字数字，圆角胶囊（Things）。
final class DuePillLabel: NSTextField {
    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        alignment = .center
        font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        textColor = .white
        wantsLayer = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: max(size.width + 10, 18), height: 16)
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        var color = Theme.duePill.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { color = Theme.duePill.cgColor }
        layer?.backgroundColor = color
        layer?.cornerRadius = 8
    }

    override func draw(_ dirtyRect: NSRect) {
        // 文字垂直居中
        let text = attributedStringValue
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

// MARK: - 移动弹窗

/// ⇧⌘M 打开的移动弹窗（ui-design.md §5.15），现在只用作导航弹窗（K1）。内容视图放进 AnchoredPanel 显示；
/// 输入框持有焦点，↑↓ 和 Return 经 control(_:textView:doCommandBy:) 处理。
@MainActor
public final class QuickMoveController: NSViewController, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate,
    AnchoredPanelContent {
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
        // 导航弹窗放在深色面板上（K1）：表格不画自己的底，透出面板的颜色。
        list.backgroundColor = .clear
        let scroll = NSScrollView()
        scroll.documentView = list
        scroll.drawsBackground = false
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
        focusInitialResponder()
    }

    /// 输入框拿焦点（放在子面板里时 viewDidAppear 不一定来，面板显示后调用）。
    public func focusInitialResponder() { view.window?.makeFirstResponder(field) }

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
        // 和侧边栏同一个彩色图标（I1）
        let icon = ListIconView(size: ListIcon.sidebarSize)
        icon.icon = ListIcon(target.destination)
        for view in [icon, label] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8 + CGFloat(target.depth) * 16),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: ListIcon.sidebarSize),
            icon.heightAnchor.constraint(equalToConstant: ListIcon.sidebarSize),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        cell.textField = label
        return cell
    }

    var listForTesting: NSTableView { list }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        if list.selectedRow >= 0, list.selectedRow != model.highlightedIndex { model.highlight(list.selectedRow) }
    }
}
