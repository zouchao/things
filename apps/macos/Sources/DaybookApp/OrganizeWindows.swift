// C3 的窗口层：关闭项目的询问框、清空垃圾箱确认、UX08 选新归属、Slim Mode 的导航弹窗、
// 标签编辑（多选混合态）与标签窗口、继续搜索结果页、列表头部（标签筛选条、隐藏以后的项、
// 已归档的分组、清空垃圾箱按钮）。规则都在核心与模型里，这里只画、只转交。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookList
import DaybookSidebar
import DaybookStore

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

// MARK: - 标签编辑（⇧⌘T、UX09）

/// 选中项的标签：勾选 / 混合 / 未选三态。只记用户改过的标签，未改动的保持原值；
/// 「应用」一次提交（一个撤销组，任一失败整组回滚）。
public struct TagEditorModel: Equatable, Sendable {
    public enum Mark: Equatable, Sendable { case on, mixed, off }

    public struct Row: Equatable, Sendable {
        public let tag: TagInfo
        public let depth: Int
        public var mark: Mark
        let original: Mark
    }

    public private(set) var rows: [Row]
    /// 顶部输入框（G2）：筛选已有标签；回车时名字不存在就新建。
    public var query = ""

    /// 回车做什么：输入框空着是应用勾选；只剩一个标签（或名字完全相同）是勾选它；否则用这个名字新建。
    public enum ReturnAction: Equatable, Sendable {
        case apply
        case toggle(String)
        case create(String)
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 按输入框筛选后的标签（不区分大小写，包含即可）。
    public var visibleRows: [Row] {
        let q = trimmedQuery
        guard !q.isEmpty else { return rows }
        return rows.filter { $0.tag.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    public var returnAction: ReturnAction {
        let q = trimmedQuery
        guard !q.isEmpty else { return .apply }
        let visible = visibleRows
        if let exact = visible.first(where: { $0.tag.title.compare(q, options: [.caseInsensitive]) == .orderedSame }) {
            return .toggle(exact.tag.id)
        }
        if visible.count == 1 { return .toggle(visible[0].tag.id) }
        return .create(q)
    }

    public init(tags: [TagInfo], states: [TagState]) {
        rows = tags.map { tag in
            let mark: Mark = states.first { $0.tagID == tag.id }.map { $0.isMixed ? .mixed : .on } ?? .off
            return Row(tag: tag, depth: tag.parentID == nil ? 0 : 1, mark: mark, original: mark)
        }
    }

    /// 点一下：混合或未选 → 全部选上；全部选上 → 全部去掉。
    public mutating func toggle(_ id: String) {
        guard let i = rows.firstIndex(where: { $0.tag.id == id }) else { return }
        rows[i].mark = rows[i].mark == .on ? .off : .on
    }

    /// 要提交的改动：没动过的标签（包括混合态）不出现。
    public var changes: (add: [String], remove: [String]) {
        let changed = rows.filter { $0.mark != $0.original }
        return (changed.filter { $0.mark == .on }.map(\.tag.id), changed.filter { $0.mark == .off }.map(\.tag.id))
    }
}

@MainActor
final class TagEditorController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate,
    AnchoredPanelContent {
    private(set) var model: TagEditorModel
    private let localizer: Localizer
    private let table = NSTableView()
    private let onApply: (TagEditorModel) -> Void
    /// 回车时名字不存在（G2）：新建这个标签并加到选中项上，已勾选的改动一起交出去。
    private let onCreate: (String, TagEditorModel) -> Void
    /// 顶部的搜索 / 新建框。
    let field = NSSearchField()
    /// 没有标签（或筛选后一个都不剩）时的说明。
    let emptyLabel = NSTextField(wrappingLabelWithString: "")

    init(model: TagEditorModel, localizer: Localizer, onApply: @escaping (TagEditorModel) -> Void,
         onCreate: @escaping (String, TagEditorModel) -> Void = { _, _ in }) {
        self.model = model
        self.localizer = localizer
        self.onApply = onApply
        self.onCreate = onCreate
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        table.addTableColumn(NSTableColumn(identifier: .init("tag")))
        table.headerView = nil
        table.rowHeight = 24
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        field.placeholderString = localizer["tags.search_or_create"]
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.setAccessibilityLabel(localizer["tags.search_or_create"])
        emptyLabel.stringValue = localizer["tags.editor_empty"]
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        let apply = NSButton(title: localizer["tags.apply"], target: self, action: #selector(applyChanges))
        let stack = NSStackView(views: [field, emptyLabel, scroll, apply])
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        view = stack
        view.frame = NSRect(x: 0, y: 0, width: 260, height: 300)
        preferredContentSize = view.frame.size
        refreshEmpty()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        focusInitialResponder()
    }

    func focusInitialResponder() { view.window?.makeFirstResponder(field) }

    private func refreshEmpty() {
        emptyLabel.isHidden = !model.visibleRows.isEmpty
    }

    func controlTextDidChange(_ obj: Notification) {
        model.query = field.stringValue
        table.reloadData()
        refreshEmpty()
    }

    /// 输入框里的回车由这里处理（不交给按钮），↑↓ 也不离开输入框。
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        commitField()
        return true
    }

    /// 回车：空着是应用；有同名或只剩一个是勾选它并清空输入框；否则新建并加到选中项上。
    func commitField() {
        model.query = field.stringValue
        switch model.returnAction {
        case .apply:
            applyChanges()
        case .toggle(let id):
            model.toggle(id)
            field.stringValue = ""
            model.query = ""
            table.reloadData()
            refreshEmpty()
        case .create(let name):
            onCreate(name, model)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { model.visibleRows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let r = model.visibleRows[row]
        let box = NSButton(checkboxWithTitle: (r.depth > 0 ? "    " : "") + r.tag.title, target: self, action: #selector(toggled(_:)))
        box.allowsMixedState = true
        box.state = switch r.mark { case .on: .on; case .mixed: .mixed; case .off: .off }
        box.tag = row
        if r.mark == .mixed { box.setAccessibilityHelp(localizer["tags.mixed"]) }
        if let s = r.tag.shortcut { box.toolTip = "⌃\(s.uppercased())" }
        return box
    }

    @objc private func toggled(_ sender: NSButton) {
        model.toggle(model.visibleRows[sender.tag].tag.id)
        table.reloadData(forRowIndexes: [sender.tag], columnIndexes: [0])
    }

    @objc private func applyChanges() { onApply(model) }
}

/// ⌃⌘T：标签窗口——新建、重命名、放到别的标签下、设快捷键、删除（T16）。
@MainActor
final class TagsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: CoreTaskStore
    private let localizer: Localizer
    private let table = NSTableView()
    private var tags: [TagInfo] = []
    private var token: UInt64?
    var onError: ((Error) -> Void)?

    init(store: CoreTaskStore, localizer: Localizer) {
        self.store = store
        self.localizer = localizer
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
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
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
        guard let tag = picked, let key = ask(localizer["tags.shortcut_prompt"], tag.shortcut ?? "") else { return }
        run { try store.setTagShortcut(tag.id, key.isEmpty ? nil : key) }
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
        /// 标题前的灰色日期块（J3，和列表里一样）：以后某天开始的任务写开始日，日志里的写完成日。
        public var dateChip: String?
    }

    public let query: String
    public let rows: [Row]
    /// 筛选条（K4）：筛选前的结果里出现的标签，含继承的；`selectedTag` 为 nil 是「全部」。
    public var tags: [TagInfo] = []
    public var selectedTag: String?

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
            if r.kind == "todo", let task = task(r.id),
               let day = TaskListModel.Row.dateChip(task, view: r.isLogged ? .logbook : .anytime, today: today) {
                row.dateChip = RowFormat.dateChip(day, today: today)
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
        return s
    }
}

@MainActor
final class SearchResultsController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private(set) var model: SearchPageModel
    private let table = NSTableView()
    private let onOpen: (SearchResult) -> Void
    private let localizer: Localizer
    /// 点筛选条上的标签：按它重查（nil 是「全部」）。
    private let reload: ((String?) -> SearchPageModel)?
    let tagBar: TagFilterBar
    private let empty = NSTextField(labelWithString: "")

    init(model: SearchPageModel, localizer: Localizer, reload: ((String?) -> SearchPageModel)? = nil,
         onOpen: @escaping (SearchResult) -> Void) {
        self.model = model
        self.localizer = localizer
        self.reload = reload
        self.onOpen = onOpen
        tagBar = TagFilterBar(allTitle: localizer["tags.filter_all"], moreTitle: localizer["tags.filter_more"])
        super.init(nibName: nil, bundle: nil)
        tagBar.onSelect = { [weak self] tag in self?.filter(tag) }
    }

    /// 按标签筛选结果（K4）。
    func filter(_ tag: String?) {
        guard let reload else { return }
        model = reload(tag)
        tagBar.update(tags: model.tags, selected: model.selectedTag)
        empty.isHidden = !model.rows.isEmpty
        table.reloadData()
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
        let title = NSTextField(labelWithString: String(format: localizer["search.results_title"], model.query))
        title.font = Theme.Font.heading
        empty.stringValue = localizer["search.empty"]
        empty.isHidden = !model.rows.isEmpty
        tagBar.update(tags: model.tags, selected: model.selectedTag)
        tagBar.isHidden = model.tags.isEmpty
        let stack = NSStackView(views: [title, tagBar, empty, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view = stack
        view.frame = NSRect(x: 0, y: 0, width: 520, height: 420)
        preferredContentSize = view.frame.size
    }

    func numberOfRows(in tableView: NSTableView) -> Int { model.rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let r = model.rows[row]
        let title = NSTextField(labelWithAttributedString: SearchPageModel.attributed(r.title))
        title.font = Theme.Font.body
        var titleLine: NSView = title
        if let chip = r.dateChip {
            let label = DateChipLabel()
            label.stringValue = chip
            let line = NSStackView(views: [label, title])
            line.spacing = 4
            titleLine = line
        }
        let views: [NSView] = [titleLine] + (r.detail.map { d -> NSView in
            let label = NSTextField(labelWithAttributedString: SearchPageModel.attributed(d))
            label.font = Theme.Font.meta
            label.textColor = Theme.fg2
            label.lineBreakMode = .byTruncatingTail
            return label
        }.map { [$0] } ?? [])
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.setAccessibilityLabel(([r.dateChip, r.result.title, r.result.snippet].compactMap { $0 }).joined(separator: ", "))
        return stack
    }

    @objc private func open() {
        guard model.rows.indices.contains(table.clickedRow) else { return }
        onOpen(model.rows[table.clickedRow].result)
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
    /// 「重复」列表的标题图标：蓝色的圆形循环箭头（I4，repeating-list-mac.jpg）。
    let repeatIcon = NSImageView()
    /// 领域、项目自己的标签（K4，Things：标签跟在列表名后面，灰色小字）；没有标签时隐藏。
    let tagLabel = NSTextField(labelWithString: "")
    /// 项目标题前的圆环可以点（L2，Things）：完成项目，已完成时重开。透明按钮盖在饼上。
    let pieButton = NSButton()
    var onTogglePie: (() -> Void)?
    /// 领域、项目的标题原地改名（L2）：回车或离开时提交；空标题恢复原名。
    var onRename: ((String) -> Void)?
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
        tagLabel.font = Theme.Font.meta
        tagLabel.textColor = Theme.fg2
        tagLabel.lineBreakMode = .byTruncatingTail
        tagLabel.isHidden = true
        tagLabel.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        pieButton.isBordered = false
        pieButton.title = ""
        pieButton.isTransparent = true
        pieButton.target = self
        pieButton.action = #selector(togglePie)
        pieButton.setAccessibilityRole(.checkBox)
        pieButton.isHidden = true
        label.delegate = self
        label.focusRingType = .none
        for view in [icon, pie, label, more, repeatIcon, tagLabel, pieButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let labelAfterIcon = label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18 + ListMetrics.leadingInset),
            icon.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: ListIcon.titleSize),
            icon.heightAnchor.constraint(equalToConstant: ListIcon.titleSize),
            pie.centerXAnchor.constraint(equalTo: icon.centerXAnchor),
            pie.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            pie.widthAnchor.constraint(equalToConstant: ListIcon.titleSize - 2),
            pie.heightAnchor.constraint(equalToConstant: ListIcon.titleSize - 2),
            labelAfterIcon,
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -40),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            more.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 6),
            more.centerYAnchor.constraint(equalTo: label.centerYAnchor, constant: 2),
            tagLabel.leadingAnchor.constraint(equalTo: more.trailingAnchor, constant: 8),
            tagLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            tagLabel.centerYAnchor.constraint(equalTo: label.centerYAnchor, constant: 2),
            pieButton.centerXAnchor.constraint(equalTo: pie.centerXAnchor),
            pieButton.centerYAnchor.constraint(equalTo: pie.centerYAnchor),
            pieButton.widthAnchor.constraint(equalToConstant: ListIcon.titleSize + 6),
            pieButton.heightAnchor.constraint(equalToConstant: ListIcon.titleSize + 6),
            repeatIcon.centerXAnchor.constraint(equalTo: icon.centerXAnchor),
            repeatIcon.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
        ])
        noIconLeading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18 + ListMetrics.leadingInset)
        withIconLeading = labelAfterIcon
    }

    private var noIconLeading: NSLayoutConstraint!
    private var withIconLeading: NSLayoutConstraint!

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// progress 只对项目有意义（饼图的份额）；`closed`：项目已完成（L2，蓝色实心勾）。
    /// `tags`：领域、项目自己的标签名（K4），别的视图为空。
    /// `repeating`：这是重复项目的模板（L4）：蓝色循环箭头代替饼图，和「重复」列表的标题一样；圆环不能点（L2）。
    /// `dashed`：打开的是某天的项目（L3）：标题的饼画虚线（完成的勾优先）。
    func update(view: ViewID, title: String, progress: Double?, closed: Bool = false, tags: [String] = [],
                repeating: Bool = false, dashed: Bool = false) {
        // 正在改名时不覆盖输入框里的字。
        if label.currentEditor() == nil { label.stringValue = title }
        label.invalidateIntrinsicContentSize()
        savedTitle = title
        tagLabel.stringValue = tags.joined(separator: "  ")
        tagLabel.isHidden = tags.isEmpty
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
        // 领域也有 ···（K4）：只有标签、重命名、删除，没有完成（领域是长期的）。
        more.isHidden = !isProject && !isArea
        more.setAccessibilityLabel(L10n[isArea ? "area.menu" : "project.menu"])
        repeatIcon.isHidden = view != .repeating && !(isProject && repeating)
        let hasIcon = icon.icon != nil || view == .repeating
        withIconLeading.isActive = hasIcon
        noIconLeading.isActive = !hasIcon
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(tags.isEmpty ? title : "\(title), \(tags.joined(separator: ", "))")
    }

    @objc private func showMore() { onMore?(more) }
    @objc private func togglePie() { onTogglePie?() }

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
@MainActor
final class ListHeaderBar: NSView {
    var onFilter: ((String?) -> Void)?
    var onRestoreHeading: ((String) -> Void)?
    var onEmptyTrash: (() -> Void)?
    private let stack = NSStackView()
    private let localizer: Localizer
    private(set) var buttons: [NSButton] = []
    /// 标签筛选条（F2）；这一页没有标签时不在视图层级里。
    let tagBar: TagFilterBar

    init(localizer: Localizer) {
        self.localizer = localizer
        tagBar = TagFilterBar(allTitle: localizer["tags.filter_all"], moreTitle: localizer["tags.filter_more"])
        super.init(frame: .zero)
        tagBar.onSelect = { [weak self] tag in self?.onFilter?(tag) }
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12 + ListMetrics.leadingInset),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            // 贴着上边：下面留出和 Things 一样的空隙，再到第一行。
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
        ])
    }

    /// 高度（含筛选条下面到第一行的空隙）。
    static let height: CGFloat = 38

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func update(header: ListHeader, isTrash: Bool, tagNames: [String: String]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        buttons = []
        var hasTags = false
        func button(_ text: String, _ handler: @escaping () -> Void, on: Bool = false) {
            let b = ClosureButton(title: text, handler: handler)
            b.bezelStyle = .inline
            b.setButtonType(.pushOnPushOff)
            b.state = on ? .on : .off
            stack.addArrangedSubview(b)
            buttons.append(b)
        }
        if !header.tags.isEmpty {
            tagBar.update(tags: header.tags, selected: header.selectedTag)
            stack.addArrangedSubview(tagBar)
            hasTags = true
        }
        for h in header.archivedHeadings {
            button("\(localizer["heading.archived_section"]): \(h.title) ↺") { [weak self] in self?.onRestoreHeading?(h.id) }
        }
        if isTrash { button(localizer["trash.empty_button"]) { [weak self] in self?.onEmptyTrash?() } }
        isHidden = buttons.isEmpty && !hasTags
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
    static let leading: CGFloat = 18 + ListMetrics.leadingInset
    static let trailing: CGFloat = 40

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
            editor.topAnchor.constraint(equalTo: topAnchor),
            editor.bottomAnchor.constraint(equalTo: bottomAnchor),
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
        let font = editor.markdownStyle.font
        let line = ceil(NSLayoutManager().defaultLineHeight(for: font))
        return max(MarkdownNotesView.height(of: editor.string, width: width, style: editor.markdownStyle), line)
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

    /// 点链接：`daybook://` 交给窗口（⌘ 点在新窗口打开，M2），别的用默认程序打开。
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
