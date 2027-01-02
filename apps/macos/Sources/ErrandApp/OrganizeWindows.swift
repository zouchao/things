// C3 的窗口层：关闭项目的询问框、清空垃圾箱确认、UX08 选新归属、Slim Mode 的导航弹窗、
// 标签编辑（多选混合态）与标签窗口、继续搜索结果页、列表头部（标签筛选条、隐藏以后的项、
// 已归档的分组、清空垃圾箱按钮）。规则都在核心与模型里，这里只画、只转交。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandSidebar
import ErrandStore

// MARK: - 询问框

@MainActor
enum OrganizeAlerts {
    /// 关闭仍有未关闭子项的项目（requirements §2.3 末尾）：完成全部 / 全部标为取消 / 取消操作。
    static func confirmClose(remaining: Int, localizer: Localizer) -> RemainingChoice?? {
        let alert = NSAlert()
        alert.messageText = String(format: localizer[remaining == 1 ? "close.title_one" : "close.title_many"], remaining)
        alert.informativeText = localizer["close.info"]
        alert.addButton(withTitle: localizer["close.complete_all"])
        alert.addButton(withTitle: localizer["close.cancel_all"])
        let abort = alert.addButton(withTitle: localizer["close.abort"])
        abort.keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .some(.completeAll)
        case .alertSecondButtonReturn: return .some(.cancelAll)
        default: return .none
        }
    }

    /// 固定日程的重复任务挪到日程里没有的日子（N27，Things 3.23 的 Make Exception / Update Rule）。
    static func reschedule(_ q: RescheduleQuestion, localizer: Localizer) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = String(format: localizer["reschedule.title"], q.title.isEmpty ? localizer["row.untitled"] : q.title,
                                   RowFormat.cardDate(q.from), RowFormat.cardDate(q.to))
        alert.informativeText = localizer["reschedule.info"]
        alert.addButton(withTitle: localizer["reschedule.exception"])
        alert.addButton(withTitle: localizer["reschedule.update_rule"])
        // 标题和 AppKit 自己的「取消」一样时它会自动配 Esc；这里写明，不依赖两边的语言一致。
        alert.addButton(withTitle: localizer["settings.cancel"]).keyEquivalent = "\u{1b}"
        return alert
    }

    static func rescheduleAnswer(_ response: NSApplication.ModalResponse) -> RescheduleAnswer? {
        switch response {
        case .alertFirstButtonReturn: .exception
        case .alertSecondButtonReturn: .updateRule
        default: nil
        }
    }

    /// 标签快捷键有冲突（N77）：每个冲突一行。和命令冲突还能照样保存（另一种组合可能有用）；
    /// 别的标签已在用时核心会拒绝，只能换一个。
    static func tagShortcutConflict(_ conflicts: [TagShortcutConflict], tags: [TagInfo], catalog: CommandCatalog,
                                    localizer: Localizer) -> NSAlert {
        var taken = false
        let lines = conflicts.map { conflict -> String in
            switch conflict {
            case .command(let id, let combination, let chord):
                let key = combination == .toggle ? "tags.conflict.toggle" : "tags.conflict.filter"
                return String(format: localizer[key], chord.display, localizer[catalog[id]?.resourceKey ?? id])
            case .tag(let id):
                taken = true
                let tag = tags.first { $0.id == id }
                return String(format: localizer["tags.conflict.tag"], tag?.title ?? "", tag?.shortcut?.uppercased() ?? "")
            }
        }
        let alert = NSAlert()
        alert.messageText = localizer["tags.conflict.title"]
        alert.informativeText = lines.joined(separator: "\n")
        alert.addButton(withTitle: localizer["tags.conflict.change"])
        if !taken { alert.addButton(withTitle: localizer["tags.conflict.use"]) }
        return alert
    }

    static func confirmEmptyTrash(items: Int, headings: Int, localizer: Localizer) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(format: localizer["trash.empty_confirm"], items, headings)
        alert.informativeText = localizer["trash.empty_info"]
        alert.alertStyle = .critical
        alert.addButton(withTitle: localizer["trash.empty_button"])
        alert.addButton(withTitle: localizer["settings.cancel"])
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// UX08：原归属不存在时选新归属——无项目、收件箱，或从列表里挑一个项目或领域。
    static func chooseRestoreTarget(snapshot: SidebarSnapshot, localizer: Localizer) -> RestoreTarget? {
        let alert = NSAlert()
        alert.messageText = localizer["restore.choose_title"]
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26), pullsDown: false)
        var targets: [RestoreTarget] = [.noList, .inbox]
        popup.addItem(withTitle: localizer["restore.no_list"])
        popup.addItem(withTitle: localizer["restore.inbox"])
        for project in snapshot.projects where project.areaID == nil {
            popup.addItem(withTitle: project.title)
            targets.append(.project(project.id))
        }
        for area in snapshot.areas {
            popup.addItem(withTitle: area.title)
            targets.append(.area(area.id))
            for project in snapshot.projects where project.areaID == area.id {
                popup.addItem(withTitle: "    \(project.title)")
                targets.append(.project(project.id))
            }
        }
        alert.accessoryView = popup
        alert.addButton(withTitle: localizer["command.todo.restore"])
        alert.addButton(withTitle: localizer["settings.cancel"])
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return targets[popup.indexOfSelectedItem]
    }
}

// MARK: - 导航弹窗（Slim Mode，ui-design §5.17）

/// 导航弹窗复用移动弹窗的组件（§5.15）：列出系统视图、项目、领域，输入过滤，Return 跳转。
@MainActor
enum NavigationTargets {
    static func targets(_ snapshot: SidebarSnapshot) -> [(ViewID, String, Int)] {
        var out: [(ViewID, String, Int)] = ViewID.system.map { ($0, L10n["view.\($0.description)"], 0) }
        out += snapshot.projects.filter { $0.areaID == nil }.map { (.project($0.id), $0.title, 0) }
        for area in snapshot.areas {
            out.append((.area(area.id), area.title, 0))
            out += snapshot.projects.filter { $0.areaID == area.id }.map { (.project($0.id), $0.title, 1) }
        }
        return out
    }
}

/// ⌃⌘T：标签窗口——新建、重命名、放到别的标签下、设快捷键、删除（T16），共享 › 拷贝链接（N37）。
@MainActor
final class TagsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: CoreTaskStore
    private let localizer: Localizer
    private let dispatcher: KeyDispatcher
    private let table = NSTableView()
    private var tags: [TagInfo] = []
    private var token: UInt64?
    var onError: ((Error) -> Void)?
    var onCopyLink: ((String) -> Void)?
    /// 输入框怎么问：模态。测试换成直接填字。
    var runPrompt: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }

    init(store: CoreTaskStore, localizer: Localizer, dispatcher: KeyDispatcher) {
        self.store = store
        self.localizer = localizer
        self.dispatcher = dispatcher
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 380),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = localizer["tags.window_title"]
        super.init(window: window)
        table.addTableColumn(NSTableColumn(identifier: .init("tag")))
        table.headerView = nil
        table.rowHeight = 24
        table.dataSource = self
        table.delegate = self
        let menu = NSMenu()
        for (key, action) in [("command.tag.rename", #selector(rename)), ("command.tag.set_parent", #selector(nest)),
                              ("command.tag.set_shortcut", #selector(shortcut)), ("command.tag.delete", #selector(delete))] {
            let item = NSMenuItem(title: localizer[key], action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let share = NSMenuItem(title: localizer["menu.row.share"], action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: share.title)
        submenu.addItem(ClosureMenuItem(title: localizer["command.edit.copy_link"]) { [weak self] in
            if let self, let tag = self.picked { self.onCopyLink?(tag.id) }
        })
        share.submenu = submenu
        menu.addItem(share)
        table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        let add = NSButton(title: localizer["command.tag.create"], target: self, action: #selector(create))
        let stack = NSStackView(views: [scroll, add])
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        window.contentView = stack
        token = store.subscribe { [weak self] _ in self?.reload() }
        reload()
    }

    /// 打开它的主窗口关掉时（M2）退订。
    func detach() {
        if let token { store.unsubscribe(token) }
        token = nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func reload() {
        tags = (try? store.tags()) ?? []
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tags.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let t = tags[row]
        let text = (t.parentID == nil ? "" : "    ") + t.title + (t.shortcut.map { "    ⌃\($0.uppercased())" } ?? "")
        return NSTextField(labelWithString: text)
    }

    private var picked: TagInfo? { tags.indices.contains(table.clickedRow) ? tags[table.clickedRow] : nil }

    private func ask(_ prompt: String, _ value: String = "") -> String? {
        let alert = NSAlert()
        alert.messageText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = value
        alert.accessoryView = field
        alert.addButton(withTitle: localizer["tags.apply"])
        alert.addButton(withTitle: localizer["settings.cancel"])
        alert.window.initialFirstResponder = field
        return runPrompt(alert) == .alertFirstButtonReturn ? field.stringValue : nil
    }

    private func run(_ body: () throws -> Void) {
        do { try body() } catch { onError?(error) }
    }

    @objc private func create() {
        guard let title = ask(localizer["tags.new_placeholder"]) else { return }
        run { _ = try store.createTag(title) }
    }

    @objc private func rename() {
        guard let tag = picked, let title = ask(localizer["command.tag.rename"], tag.title) else { return }
        run { try store.renameTag(tag.id, to: title) }
    }

    @objc private func nest() {
        guard let tag = picked else { return }
        let alert = NSAlert()
        alert.messageText = localizer["command.tag.set_parent"]
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 220, height: 26), pullsDown: false)
        let parents = tags.filter { $0.parentID == nil && $0.id != tag.id }
        popup.addItem(withTitle: localizer["tags.parent_none"])
        parents.forEach { popup.addItem(withTitle: $0.title) }
        alert.accessoryView = popup
        alert.addButton(withTitle: localizer["tags.apply"])
        alert.addButton(withTitle: localizer["settings.cancel"])
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let parent = popup.indexOfSelectedItem == 0 ? nil : parents[popup.indexOfSelectedItem - 1].id
        run { try store.setTagParent(tag.id, parent: parent) }
    }

    @objc private func shortcut() {
        if let tag = picked { askShortcut(tag, tag.shortcut ?? "") }
    }

    /// 问快捷键；和命令或别的标签冲突时在这个窗口上提示，「换一个」再问一次（N77）。
    private func askShortcut(_ tag: TagInfo, _ value: String) {
        guard let window, let key = ask(localizer["tags.shortcut_prompt"], value) else { return }
        let save = { [weak self] () -> Void in
            self?.run { try self?.store.setTagShortcut(tag.id, key.isEmpty ? nil : key) }
        }
        let conflicts = dispatcher.tagShortcutConflicts(key, for: tag.id, tags: tags.map { ($0.id, $0.shortcut) })
        guard !conflicts.isEmpty else {
            save()
            return
        }
        OrganizeAlerts.tagShortcutConflict(conflicts, tags: tags, catalog: dispatcher.catalog, localizer: localizer)
            .beginSheetModal(for: window) { [weak self] response in
                switch response {
                // 等提示收起来再开输入框。不用主队列：输入框是模态的，在主队列的任务里开会把核心的回调堵到它关掉为止。
                case .alertFirstButtonReturn:
                    RunLoop.main.perform { MainActor.assumeIsolated { self?.askShortcut(tag, key) } }
                case .alertSecondButtonReturn: save()
                default: break
                }
            }
    }

    @objc private func delete() {
        guard let tag = picked else { return }
        run { try store.deleteTag(tag.id) }
    }
}

// MARK: - 继续搜索结果页（T20）

/// 结果页的行：标题与正文高亮都来自核心（字素边界上的 UTF-16 范围），这里只排版。
public struct SearchPageModel: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public let text: String
        public let ranges: [NSRange]
    }

    public struct Row: Equatable, Sendable {
        public let result: SearchResult
        public let title: Line
        /// 正文命中的那一行；在日志里的前面标「日志」。
        public let detail: Line?
        /// 标题前的灰色日期块（J3，和列表里一样）：以后某天开始的任务写开始日。
        public var dateChip: String?
        /// 日志里的项标题前的蓝字：完成日（N34c，continuesearch-mac-logbook-hit.png）。
        public var closedDate: String?
    }

    public let query: String
    public let rows: [Row]
    /// 筛选条（K4）：筛选前的结果里出现的标签，含继承的；`selectedTags` 为空是「全部」（N44 可以有几个）。
    public var tags: [TagInfo] = []
    public var selectedTags: [String] = []

    /// `task`：按 ID 读任务（日期块要开始日、关闭日）；读不到时没有日期块。
    public init(query: String, results: [SearchResult], localizer: Localizer, today: LocalDay = .today(),
                task: (String) -> TaskRow? = { _ in nil }) {
        self.query = query
        rows = results.map { r in
            var detail = r.snippet.map { Line(text: $0, ranges: r.snippetRanges) }
            if r.isLogged {
                let prefix = localizer["search.in_logbook"] + (detail == nil ? "" : " · ")
                let shift = (prefix as NSString).length
                detail = Line(text: prefix + (detail?.text ?? ""),
                              ranges: (detail?.ranges ?? []).map { NSRange(location: $0.location + shift, length: $0.length) })
            }
            var row = Row(result: r, title: Line(text: r.title, ranges: r.titleRanges), detail: detail)
            if r.kind == "todo" || r.kind == "note", let task = task(r.id) {
                let line = TaskListModel.Row(task, view: r.isLogged ? .logbook : .anytime, today: today)
                row.dateChip = line.dateChip
                row.closedDate = line.closedDate
            }
            return row
        }
    }

    @MainActor
    static func attributed(_ line: Line) -> NSAttributedString {
        let s = NSMutableAttributedString(string: line.text)
        for range in line.ranges where NSMaxRange(range) <= (line.text as NSString).length {
            s.addAttribute(.backgroundColor, value: NSColor.findHighlightColor, range: range)
        }
        return s.singleLine
    }
}

/// 结果页（Things，continuesearch-mac-*.png）：顶上「搜索」大标题，下面是可以改的查找框，改了就重查；
/// 然后是标签筛选条和结果。焦点在查找框里：↑↓ 选结果，回车打开，Esc 关掉。双击也打开。
@MainActor
final class SearchResultsController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate,
    AnchoredPanelContent {
    private(set) var model: SearchPageModel
    private let table = NSTableView()
    private let field = NSSearchField()
    private let onOpen: (SearchResult) -> Void
    private let localizer: Localizer
    /// 按查询和标签重查（标签空数组是「全部」，几个是交集，N44）：查找框改了、点了筛选条上的标签。
    private let reload: ((String, [String]) -> SearchPageModel)?
    let tagBar: TagFilterBar
    private let empty = NSTextField(labelWithString: "")
    /// Esc：关掉结果页。
    var onCancel: (() -> Void)?
    /// 结果页是 key 时主窗口收不到快捷键：先交给窗口（⌘P，N35），返回 true 表示处理了。
    var onShortcut: ((KeyPress) -> Bool)?

    init(model: SearchPageModel, localizer: Localizer, reload: ((String, [String]) -> SearchPageModel)? = nil,
         onOpen: @escaping (SearchResult) -> Void) {
        self.model = model
        self.localizer = localizer
        self.reload = reload
        self.onOpen = onOpen
        tagBar = TagFilterBar(allTitle: localizer["tags.filter_all"], moreTitle: localizer["tags.filter_more"])
        super.init(nibName: nil, bundle: nil)
        tagBar.onPick = { [weak self] pick in self?.pick(pick) }
    }

    /// 按标签筛选结果（K4）：几个标签是交集（N44）。
    func filter(_ tags: [String]) {
        guard let reload else { return }
        show(reload(model.query, tags))
    }

    /// 筛选条上的一次点按（N44）：普通点按只按这一个，⌘-点按加选 / 取消这一个。
    func pick(_ pick: TagFilterPick) {
        switch pick {
        case .all: filter([])
        case .tag(let id, additive: false): filter([id])
        case .tag(let id, additive: true):
            let now = model.selectedTags
            filter(now.contains(id) ? now.filter { $0 != id } : now + [id])
        }
    }

    /// 查找框改了（N9）：按新的查询重查，筛选回到「全部」；组字时不查。
    func controlTextDidChange(_ obj: Notification) {
        guard let reload, !((field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false) else { return }
        let query = field.stringValue
        guard query != model.query else { return }
        show(reload(query, []))
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.moveUp(_:)): select(table.selectedRow - 1)
        case #selector(NSResponder.moveDown(_:)): select(table.selectedRow + 1)
        case #selector(NSResponder.insertNewline(_:)):
            guard model.rows.indices.contains(table.selectedRow) else { return true }
            onOpen(model.rows[table.selectedRow].result)
        case #selector(NSResponder.cancelOperation(_:)): onCancel?()
        default: return false
        }
        return true
    }

    private func show(_ next: SearchPageModel) {
        model = next
        tagBar.update(tags: model.tags, selected: model.selectedTags)
        tagBar.isHidden = model.tags.isEmpty
        empty.isHidden = !model.rows.isEmpty || model.query.trimmingCharacters(in: .whitespaces).isEmpty
        table.reloadData()
        select(0)
    }

    private func select(_ row: Int) {
        guard !model.rows.isEmpty else { return }
        let row = min(max(row, 0), model.rows.count - 1)
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        table.addTableColumn(NSTableColumn(identifier: .init("hit")))
        table.headerView = nil
        table.rowHeight = 40
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(open)
        table.setAccessibilityLabel(String(format: localizer["search.results_title"], model.query))
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        let title = NSTextField(labelWithString: localizer["search.title"])
        title.font = Theme.Font.heading
        field.stringValue = model.query
        field.placeholderString = localizer["quickfind.placeholder"]
        field.setAccessibilityLabel(localizer["search.title"])
        field.delegate = self
        field.focusRingType = .none
        field.sendsSearchStringImmediately = true
        empty.stringValue = localizer["search.empty"]
        empty.isHidden = !model.rows.isEmpty
        tagBar.update(tags: model.tags, selected: model.selectedTags)
        tagBar.isHidden = model.tags.isEmpty
        let stack = ShortcutStackView(views: [title, field, tagBar, empty, scroll])
        stack.onShortcut = { [weak self] in self?.onShortcut?($0) ?? false }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
        view = stack
        view.frame = NSRect(x: 0, y: 0, width: 520, height: 420)
        preferredContentSize = view.frame.size
        select(0)
    }

    func focusInitialResponder() {
        guard let window = view.window, field.currentEditor() == nil else { return }
        window.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { model.rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let r = model.rows[row]
        let title = NSTextField(labelWithAttributedString: SearchPageModel.attributed(r.title))
        title.font = Theme.Font.body
        var titleLine: NSView = title
        if let date = r.closedDate ?? r.dateChip {
            let label = r.closedDate == nil ? DateChipLabel() : ClosedDateLabel()
            label.stringValue = date
            let line = NSStackView(views: [label, title])
            if r.closedDate != nil { line.alignment = .firstBaseline }
            line.spacing = r.closedDate == nil ? 4 : 8
            titleLine = line
        }
        let views: [NSView] = [titleLine] + (r.detail.map { d -> NSView in
            let label = NSTextField(labelWithAttributedString: SearchPageModel.attributed(d))
            label.font = Theme.Font.meta
            label.textColor = Theme.fg2
            return label
        }.map { [$0] } ?? [])
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.setAccessibilityLabel(([r.closedDate ?? r.dateChip, r.result.title, r.detail?.text].compactMap { $0 }).joined(separator: ", "))
        return stack
    }

    @objc private func open() {
        guard model.rows.indices.contains(table.clickedRow) else { return }
        onOpen(model.rows[table.clickedRow].result)
    }

    func openForTesting(row: Int) { onOpen(model.rows[row].result) }
    var fieldForTesting: NSSearchField { field }
    var selectedRowForTesting: Int { table.selectedRow }
}

/// 面板里的内容，快捷键先问它。
private final class ShortcutStackView: NSStackView {
    var onShortcut: ((KeyPress) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, let press = KeyPress(event), onShortcut?(press) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - 列表头部

/// 列表顶上的大标题：彩色图标 + 列表名（I1，Things 的「★ Today」，list-today.jpg）。
/// 项目用进度饼图（和侧边栏同一个），标签等没有图标的视图只显示名字。
@MainActor
final class ListTitleView: NSView {
    /// 内容区的颜色（K3）：领域是绿色立方体，项目是蓝色进度饼。
    let icon = ListIconView(size: ListIcon.titleSize, place: .content)
    let pie = ProgressPie()
    let label = TitleField(labelWithString: "")
    /// 项目标题后面的 ···（I2，Things 的项目菜单）；别的视图不显示。
    let more = NSButton()
    var onMore: ((NSView) -> Void)?
    /// 重复项目标题前的蓝色循环箭头，代替进度饼（L4）。
    let repeatIcon = NSImageView()
    /// 项目标题前的圆环可以点（L2，Things）：完成项目，已完成时重开。透明按钮盖在饼上。
    let pieButton = NSButton()
    var onTogglePie: (() -> Void)?
    /// 领域、项目的标题原地改名（L2）：回车或离开时提交；空标题恢复原名。
    var onRename: ((String) -> Void)?
    /// 正在改标题时按下的快捷键；返回 true 表示窗口处理了（⇧⌘T 跳到标签行，N29）。
    var onShortcut: ((KeyPress) -> Bool)?
    private var savedTitle = ""

    static let height: CGFloat = 40

    init() {
        super.init(frame: .zero)
        more.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
        more.isBordered = false
        more.contentTintColor = Theme.fg2
        more.target = self
        more.action = #selector(showMore)
        more.isHidden = true
        label.font = Theme.Font.title
        label.textColor = Theme.fg
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        repeatIcon.image = ThingsSymbol.repeat.image(size: ListIcon.titleSize - 2)
        repeatIcon.contentTintColor = Theme.repeatArrow
        repeatIcon.isHidden = true
        pie.color = Theme.projectContent
        pieButton.isBordered = false
        pieButton.title = ""
        pieButton.isTransparent = true
        pieButton.target = self
        pieButton.action = #selector(togglePie)
        pieButton.setAccessibilityRole(.checkBox)
        pieButton.isHidden = true
        label.delegate = self
        label.focusRingType = .none
        for view in [icon, pie, label, more, repeatIcon, pieButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let labelAfterIcon = label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ListMetrics.leading),
            icon.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: ListIcon.titleSize),
            icon.heightAnchor.constraint(equalToConstant: ListIcon.titleSize),
            pie.centerXAnchor.constraint(equalTo: icon.centerXAnchor),
            pie.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            pie.widthAnchor.constraint(equalToConstant: ListIcon.titleSize - 2),
            pie.heightAnchor.constraint(equalToConstant: ListIcon.titleSize - 2),
            labelAfterIcon,
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -ListMetrics.trailing),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            more.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 6),
            more.centerYAnchor.constraint(equalTo: label.centerYAnchor, constant: 2),
            pieButton.centerXAnchor.constraint(equalTo: pie.centerXAnchor),
            pieButton.centerYAnchor.constraint(equalTo: pie.centerYAnchor),
            pieButton.widthAnchor.constraint(equalToConstant: ListIcon.titleSize + 6),
            pieButton.heightAnchor.constraint(equalToConstant: ListIcon.titleSize + 6),
            repeatIcon.centerXAnchor.constraint(equalTo: icon.centerXAnchor),
            repeatIcon.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
        ])
        noIconLeading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ListMetrics.leading - 2)
        withIconLeading = labelAfterIcon
    }

    private var noIconLeading: NSLayoutConstraint!
    private var withIconLeading: NSLayoutConstraint!

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// progress 只对项目有意义（饼图的份额）；`closed`：项目已完成（L2，蓝色实心勾）。
    /// 领域、项目自己的标签不在这一行，在下面单独一行（N15，ProjectHeaderFields）。
    /// `repeating`：这是重复项目的模板（L4）：蓝色循环箭头代替饼图；圆环不能点（L2）。
    /// `dashed`：打开的是某天的项目（L3）：标题的饼画虚线（完成的勾优先）。
    func update(view: ViewID, title: String, progress: Double?, closed: Bool = false,
                repeating: Bool = false, dashed: Bool = false) {
        // 正在改名时不覆盖输入框里的字。
        if label.currentEditor() == nil { label.stringValue = title }
        label.invalidateIntrinsicContentSize()
        savedTitle = title
        icon.icon = ListIcon(view)
        let isProject = if case .project = view { true } else { false }
        icon.isHidden = icon.icon == nil || isProject
        pie.isHidden = !isProject || repeating
        pie.fraction = progress ?? 0
        pie.isClosed = isProject && closed
        pieButton.isHidden = !isProject || repeating
        pieButton.setAccessibilityLabel(L10n[closed ? "title.reopen_project" : "title.complete_project"])
        pieButton.setAccessibilityValue(closed ? 1 : 0)
        pie.isDashed = isProject && dashed
        let isArea = if case .area = view { true } else { false }
        label.isEditable = isProject || isArea
        label.isSelectable = isProject || isArea
        // 领域也有 ···（K4）：标签、重命名、删除、共享，没有完成（领域是长期的）。标签页只有共享（N30）；
        // 特殊列表（N44）也只有共享。
        let shareOnly: Bool = switch view { case .tag, .items: true; default: false }
        more.isHidden = !isProject && !isArea && !shareOnly
        more.setAccessibilityLabel(L10n[isArea ? "area.menu" : shareOnly ? "tag.menu" : "project.menu"])
        repeatIcon.isHidden = !(isProject && repeating)
        let hasIcon = icon.icon != nil
        withIconLeading.isActive = hasIcon
        noIconLeading.isActive = !hasIcon
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(title)
    }

    @objc private func showMore() { onMore?(more) }
    @objc private func togglePie() { onTogglePie?() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if label.currentEditor() != nil, let press = KeyPress(event), onShortcut?(press) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// 菜单的「重命名」：光标放进标题，全选。
    func beginRenaming() {
        guard label.isEditable, let window else { return }
        window.makeFirstResponder(label)
        label.currentEditor()?.selectAll(nil)
    }

    /// 提交标题：去掉首尾空白；空的或没改恢复原名，不发命令。
    func commitTitle() {
        let title = label.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        label.stringValue = title.isEmpty ? savedTitle : title
        guard !title.isEmpty, title != savedTitle else { return }
        savedTitle = title
        onRename?(title)
    }
}

/// 可以原地改名的标题（L2）：可编辑的 NSTextField 没有固有宽度，会撑满，··· 就跑到最右边；这里按文字算宽度，
/// 输入时跟着变，··· 一直紧跟在标题后面。
final class TitleField: NSTextField {
    override var intrinsicContentSize: NSSize {
        let text = currentEditor()?.string ?? stringValue
        let width = (text as NSString).size(withAttributes: [.font: font ?? Theme.Font.title]).width
        return NSSize(width: ceil(width) + 6, height: super.intrinsicContentSize.height)
    }

    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        invalidateIntrinsicContentSize()
    }
}

extension ListTitleView: NSTextFieldDelegate {
    func controlTextDidEndEditing(_ obj: Notification) { commitTitle() }

    /// 回车提交并把焦点还给列表；Esc 放弃修改。
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            label.stringValue = savedTitle
            window?.makeFirstResponder(nil)
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            window?.makeFirstResponder(nil)
            return true
        }
        return false
    }
}

/// Slim Mode（侧边栏收起）时窗口标题栏正中的「列表名 ⌃⌄」（K1，Things：文章 3238254 的视频）：灰色小字，
/// 悬停时浅灰圆角底，点它打开导航弹窗。侧边栏看得见时不显示。挂在标题栏所在的视图上，点击不会变成拖窗口。
@MainActor
final class SlimTitleButton: NSButton {
    private(set) var isHovered = false { didSet { updateLayer() } }
    private var tracking: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        imagePosition = .imageTrailing
        imageHugsTitle = true
        image = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        contentTintColor = Theme.fg2
        setAccessibilityRole(.popUpButton)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func update(title: String) {
        self.title = title
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: Theme.fg2,
        ])
        setAccessibilityLabel(title)
    }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 14, height: 22)
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        var color = NSColor.clear.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { color = (isHovered ? Theme.sidebarSelection : .clear).cgColor }
        layer?.backgroundColor = color
        layer?.cornerRadius = 5
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
}

/// 列表标题下方的一行：标签筛选条、已归档的分组、清空垃圾箱（以后的项的开关在列表里，L3）。
/// N65：三个外部页（Jira／Teams／日历）在这一行左边多一个按标题筛选的搜索框。
@MainActor
final class ListHeaderBar: NSView, NSSearchFieldDelegate {
    var onFilter: ((TagFilterPick) -> Void)?
    var onRestoreHeading: ((String) -> Void)?
    var onEmptyTrash: (() -> Void)?
    /// 页内筛选框里的字改了（N65）：窗口交给列表按标题客户端过滤。
    var onSearch: ((String) -> Void)?
    private let stack = NSStackView()
    private let localizer: Localizer
    private(set) var buttons: [NSButton] = []
    /// 标签筛选条（F2）；这一页没有标签时不在视图层级里。
    let tagBar: TagFilterBar
    /// 页内筛选框（N65）：只在这三个外部页在视图层级里。**重画这一行时它留在原位**，
    /// 正在打的字、光标和输入法组字都不被打断。
    private let searchField = NSSearchField()
    private var hasSearchField = false

    init(localizer: Localizer) {
        self.localizer = localizer
        tagBar = TagFilterBar(allTitle: localizer["tags.filter_all"], moreTitle: localizer["tags.filter_more"])
        super.init(frame: .zero)
        tagBar.onPick = { [weak self] pick in self?.onFilter?(pick) }
        searchField.delegate = self
        searchField.placeholderString = localizer["external.filter_placeholder"]
        searchField.sendsWholeSearchString = false
        searchField.sendsSearchStringImmediately = true
        searchField.setAccessibilityLabel(localizer["external.filter_placeholder"])
        searchField.widthAnchor.constraint(equalToConstant: Self.searchWidth).isActive = true
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ListMetrics.leading),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -ListMetrics.trailing),
            stackCenter,
            height,
        ])
    }

    /// 高度：到列表上沿的空也算在里面。没有筛选条时只剩那段空，列表往上提（list-today.jpg、all-projects-mac.jpg）。
    private lazy var height = heightAnchor.constraint(equalToConstant: Self.emptyHeight)
    private lazy var stackCenter = stack.centerYAnchor.constraint(equalTo: topAnchor, constant: Self.barCenter)
    private static let barCenter: CGFloat = 16
    private static let barToList: CGFloat = 43
    private static let emptyHeight: CGFloat = 17
    /// 上面是项目的备注：筛选条离备注再远一点（headings-project-mac.jpg）。
    private static let afterNotes: CGFloat = 14
    /// 页内筛选框的宽度（N65）：够打一个标题，又不把标签筛选条挤出去。
    private static let searchWidth: CGFloat = 220

    /// 筛选框在不在视图层级里（测试用）。
    var searchFieldForTesting: NSSearchField? { hasSearchField ? searchField : nil }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// `search`：这一页的页内筛选文字（nil 表示这一页没有筛选框）。
    func update(header: ListHeader, isTrash: Bool, afterNotes: Bool, tagNames: [String: String], search: String? = nil) {
        // 筛选框不参与这次重建：留着它，正在打的字和光标才不会被打断。
        stack.arrangedSubviews.filter { $0 !== searchField }.forEach { $0.removeFromSuperview() }
        buttons = []
        var hasTags = false
        hasSearchField = search != nil
        if let search {
            if searchField.superview !== stack { stack.insertArrangedSubview(searchField, at: 0) }
            // 只有外面的值和框里不一样、而且没人在框里打字时才写回去（重查会走到这里）。
            if searchField.stringValue != search, searchField.currentEditor() == nil { searchField.stringValue = search }
        } else if searchField.superview != nil {
            searchField.removeFromSuperview()
        }
        func button(_ text: String, _ handler: @escaping () -> Void, on: Bool = false) {
            let b = ClosureButton(title: text, handler: handler)
            b.bezelStyle = .inline
            b.setButtonType(.pushOnPushOff)
            b.state = on ? .on : .off
            stack.addArrangedSubview(b)
            buttons.append(b)
        }
        if !header.tags.isEmpty {
            tagBar.update(tags: header.tags, selected: header.selectedTags)
            stack.addArrangedSubview(tagBar)
            hasTags = true
        }
        for h in header.archivedHeadings {
            button("\(localizer["heading.archived_section"]): \(h.title) ↺") { [weak self] in self?.onRestoreHeading?(h.id) }
        }
        if isTrash { button(localizer["trash.empty_button"]) { [weak self] in self?.onEmptyTrash?() } }
        isHidden = buttons.isEmpty && !hasTags && !hasSearchField
        stackCenter.constant = Self.barCenter + (afterNotes ? Self.afterNotes : 0)
        height.constant = isHidden ? Self.emptyHeight : stackCenter.constant + Self.barToList
    }

    /// 打字就筛选（N65）；输入法组字期间不筛，上屏后再来一次（照继续搜索页的查找框）。
    func controlTextDidChange(_ obj: Notification) {
        guard !((searchField.currentEditor() as? NSTextView)?.hasMarkedText() ?? false) else { return }
        onSearch?(searchField.stringValue)
    }

    /// Esc 清空筛选（不是关掉这一页）。
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)), !textView.hasMarkedText() else { return false }
        guard !searchField.stringValue.isEmpty else { return false }
        searchField.stringValue = ""
        onSearch?("")
        return true
    }
}

/// 带闭包的菜单项。
final class ClosureMenuItem: NSMenuItem {
    private var handler: (() -> Void)?

    convenience init(title: String, handler: @escaping () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: "")
        self.handler = handler
        target = self
    }

    @objc private func fire() { handler?() }
}

/// 带闭包的按钮，省掉每个按钮一个 @objc 方法。
final class ClosureButton: NSButton {
    private var handler: (() -> Void)?

    convenience init(title: String, handler: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        self.handler = handler
        target = self
        action = #selector(fire)
    }

    @objc private func fire() { handler?() }
}

/// 项目标题下面的备注（J2，Things：project-notes-poster-mac.jpg）：正文字号、次要文字色，空的时候是灰色的「备注」。
/// 点进去原地编辑，和卡片里同一个 Markdown 编辑器；停输一会儿、或离开备注时经 `store.edit`（todo.save_close）保存纯文本。
/// 不在编辑时跟着数据源（撤销、命令行改了备注）。别的列表没有这一块，高度为 0。
@MainActor
final class ProjectNotesView: NSView, NSTextViewDelegate {
    let editor = MarkdownNotesView()
    var saveDelay: Duration = .milliseconds(400)
    /// 高度变了（打字多了一行、换了项目）：窗口按 fittingHeight 改约束。
    var onHeightChange: (() -> Void)?
    var onOpenLink: ((URL, NSEvent.ModifierFlags) -> Bool)?
    var onError: ((Error) -> Void)?
    private let store: CoreTaskStore
    private(set) var projectID: String?
    private var saved = ""
    private var timer: Task<Void, Never>?
    private var token: UInt64?
    /// 文字左边和标题行的图标对齐（Things）。
    static let leading = ProjectHeaderFields.leading
    static let trailing = ProjectHeaderFields.trailing
    /// 上面到标题（或最后一条线）、下面的空（headings-project-mac.jpg、natural-language-mac-sheet.jpg）。
    private static let above: CGFloat = 4
    private static let below: CGFloat = 6

    init(store: CoreTaskStore) {
        self.store = store
        super.init(frame: .zero)
        editor.markdownStyle = MarkdownStyle(font: Theme.Font.body, color: Theme.fg2)
        editor.placeholderText = L10n["project.notes"]
        editor.setAccessibilityLabel(L10n["project.notes"])
        editor.drawsBackground = false
        editor.insertionPointColor = Theme.fg
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.isVerticallyResizable = false
        editor.delegate = self
        editor.translatesAutoresizingMaskIntoConstraints = false
        addSubview(editor)
        NSLayoutConstraint.activate([
            editor.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.leading),
            editor.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.trailing),
            editor.topAnchor.constraint(equalTo: topAnchor, constant: Self.above),
            editor.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.below),
        ])
        isHidden = true
        token = store.subscribe { [weak self] _ in self?.reloadIfIdle() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// 换到 `view`：项目就显示它的备注，别的列表藏起来。换项目前先保存正在写的；还是同一个项目时不动（标题刷新也走这里）。
    func show(_ view: ViewID) {
        let id: String? = if case .project(let p) = view { p } else { nil }
        guard id != projectID || isHidden != (id == nil) else { return }
        commit()
        projectID = id
        isHidden = id == nil
        reload(force: true)
    }

    private var isEditing: Bool { window?.firstResponder === editor }

    private func reloadIfIdle() {
        guard projectID != nil, !isEditing else { return }
        reload(force: false)
    }

    private func reload(force: Bool) {
        let notes = projectID.flatMap { try? store.task($0).notes } ?? ""
        guard force || notes != editor.string else { return }
        saved = notes
        editor.setMarkdown(notes)
        onHeightChange?()
    }

    /// 窗口给这一块的高度：一行起（空的时候是提示），跟着排出来的行数长；不是项目时 0。
    var fittingHeight: CGFloat {
        guard !isHidden else { return 0 }
        let width = max(bounds.width - Self.leading - Self.trailing, 200)
        return Self.above + max(MarkdownNotesView.height(of: editor.string, width: width, style: editor.markdownStyle), TaskListModel.notesLineHeight) + Self.below
    }

    override func layout() {
        super.layout()
        onHeightChange?()
    }

    func textDidChange(_ notification: Notification) {
        onHeightChange?()
        // 组字时的拼音不是输入（和卡片一样）
        if editor.hasMarkedText() { return }
        timer?.cancel()
        let delay = saveDelay
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.commit()
        }
    }

    func textDidEndEditing(_ notification: Notification) {
        commit()
    }

    /// 点链接：`errand://` 交给窗口（⌘ 点在新窗口打开，M2），别的用默认程序打开。
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) else { return false }
        if onOpenLink?(url, NSApp.currentEvent?.modifierFlags ?? []) == true { return true }
        NSWorkspace.shared.open(url)
        return true
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        // Esc：结束编辑，焦点回列表（保存在 textDidEndEditing）
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            window?.makeFirstResponder(nil)
            return true
        }
        return false
    }

    /// 把编辑器里的文字存进项目（没变就不存，不多一步撤销）。
    /// 当前项目写了备注（别的列表是 false）。
    var hasText: Bool { projectID != nil && !editor.string.isEmpty }

    func commit() {
        timer?.cancel()
        timer = nil
        guard let id = projectID, !editor.hasMarkedText(), editor.string != saved else { return }
        let text = editor.string
        do {
            try store.edit(id, title: nil, notes: text)
            saved = text
        } catch {
            onError?(error)
        }
    }

    func detach() {
        if let token { store.unsubscribe(token) }
        token = nil
    }
}
