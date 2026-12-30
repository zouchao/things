// C3 的列表能力（T15、T16、T07、T26d、ui-design §5.16、§5.18、§5.19）：
// - 列表页：顶部标签筛选、隐藏以后的项的数量与开关、已归档的分组一栏；数据来自核心的 list_page；
// - 分组标题：整组拖动（只改分组顺序）、键盘上移下移、··· 菜单（重命名、归档、转为项目）、归档按钮；
// - 卡片里的清单：显示、勾选、新增、粘贴列表变成清单（一次撤销）。
// 规则都在核心里，这里只决定显示什么、把操作翻译成数据源命令。数据源不支持 ListOrganizing 时
// （B3 的旧替身）这些都不出现，列表照旧工作。

import AppKit
import ErrandStore

public extension NSPasteboard.PasteboardType {
    /// 拖动分组标题时放进剪贴板的分组 ID。
    static let errandHeading = NSPasteboard.PasteboardType("app.errand.heading")
}

/// 列表头部：标签筛选条、隐藏以后的项、已归档的分组。
public struct ListHeader: Equatable, Sendable {
    public struct ArchivedHeading: Equatable, Sendable {
        public let id: String
        public let title: String
    }

    /// 这一页出现过的标签（加筛选前），按标签窗口的顺序。
    public var tags: [TagInfo] = []
    /// 筛选中的标签（N44 可以有几个，交集）；空数组是「全部」。
    public var selectedTags: [String] = []
    /// 项目、领域里以后的项（⇧⌘E）：开关是列表里的一行（L3），这里只记状态。
    public var isHidingLater = false
    public var laterCount = 0
    /// 项目底部「已归档的分组」一栏：标题带任务数。
    public var archivedHeadings: [ArchivedHeading] = []
}

/// 分组标题 ··· 菜单的一项。
public struct HeadingAction: Equatable, Sendable {
    public let id: String
    public let title: String
}

extension TaskListController {
    private var organizer: ListOrganizing? { store as? ListOrganizing }

    /// 读当前列表这一页：有组织能力时走 list_page（筛选、隐藏以后的项、头部），否则照旧 query。
    func loadPage(_ view: ViewID, store: TaskStore) throws -> (ViewResult, [String: String]) {
        // 外部数据页（N51 的 Jira、N65 的 Teams／日历）：核心不服务这些视图键，查它只会拿到 unknown("view") 的错。
        // 在碰核心之前短路，行由 TaskListModel 的 presentation 给，标题走 RowFormat.listTitle 的回退。
        if view.isExternalPage {
            header = ListHeader()
            headingInfo = []
            onHeaderChange?(header)
            return (ViewResult(view: view, title: "", sections: []), [:])
        }
        guard let organizer else {
            header = ListHeader()
            return (try store.query(view), [:])
        }
        let hide = hidesLater(in: view)
        let all = (try? organizer.tags()) ?? []
        // 删掉的标签退出筛选（N44）：留着它交集就永远命中不了，条上也没有它可点。
        tagFilters.removeAll { id in !all.contains { $0.id == id } }
        let page = try organizer.page(view, filter: ListFilter(tags: tagFilters, hideLater: hide))
        var next = ListHeader()
        next.tags = all.filter { page.tags.contains($0.id) }
        // 筛选中的标签即使在过滤后的页里不再出现，也留在筛选条上，好让用户退出。
        for id in tagFilters where !next.tags.contains(where: { $0.id == id }) {
            if let tag = all.first(where: { $0.id == id }) { next.tags.append(tag) }
        }
        next.selectedTags = tagFilters
        next.isHidingLater = hide
        next.laterCount = view.hasLaterItems ? page.hiddenLater : 0
        if case .project(let p) = view {
            headingInfo = (try? organizer.headings(in: p)) ?? []
            next.archivedHeadings = headingInfo.filter(\.isArchived).map {
                ListHeader.ArchivedHeading(id: $0.id, title: L10n.format("heading.archived_count", $0.title, $0.total))
            }
        } else {
            headingInfo = []
        }
        header = next
        allTags = all
        onHeaderChange?(next)
        return (page.result, Dictionary(all.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a }))
    }

    private func hidesLater(in view: ViewID) -> Bool {
        view.hasLaterItems && !showsLaterHere && ((try? organizer?.hideLater()) ?? false)
    }

    /// 共享一个列表时里面有哪些项（N37），按显示的顺序：打开着的列表照它的标签筛选；「隐藏以后的项」藏起来的不在里面，
    /// 别的收起的组在。项目是它自己（拷贝出来带着分组和任务）。
    public func items(in view: ViewID) throws -> [TaskID] {
        if case .project(let project) = view { return [project] }
        let isOpen = view == currentView
        let hide = isOpen ? hidesLater(in: view) : view.hasLaterItems && ((try? organizer?.hideLater()) ?? false)
        let filter = ListFilter(tags: isOpen ? tagFilters : [], hideLater: hide)
        return try organizer?.page(view, filter: filter).result.rows.map(\.id) ?? []
    }

    /// 列表里的「显示 / 隐藏…」一行（L3）：以后的项改全局偏好（和 ⇧⌘E 同一个），别的只记在这次会话里。
    public func toggle(_ row: TaskListModel.Row) {
        guard let toggle = row.toggle else { return }
        switch toggle {
        case .later: return toggleLater()
        case .logged, .activeProjects:
            flipGroup(toggle.rawValue)
        }
        refresh()
    }

    /// 重查当前页：库里没有变更通知、但显示要还原时由应用层调用（改日期取消了）。
    public func reloadPage() {
        refresh()
    }

    /// ⇧⌘E 和列表里那一行：看得见以后的项就隐藏，看不见就显示。链接只在这个列表里展开的（N30），收起时设置本来就是隐藏。
    public func toggleLater() {
        guard let organizer else { return }
        perform {
            let hidden = try organizer.hideLater() && !showsLaterHere
            showsLaterHere = false
            try organizer.setHideLater(!hidden)
        }
        refresh()
    }

    /// 只在这个列表里展开以后的项（N30）。
    public func showLaterHere() {
        showsLaterHere = true
        refresh()
    }

    /// 顶部标签筛选：只按这一个；nil 退出筛选（Esc / ⌃Esc）。
    public func setTagFilter(_ tag: String?) {
        setTagFilters(tag.map { [$0] } ?? [])
    }

    /// 顶部标签筛选（N44）：几个标签是交集，空数组退出筛选。
    public func setTagFilters(_ tags: [String]) {
        let next = tags.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        guard next != tagFilters else { return }
        tagFilters = next
        resetPages()
        refresh()
    }

    /// 筛选条上的一次点按（N44，Things：普通点按只按这一个，⌘-点按加选 / 取消这一个）。
    public func pickTagFilter(_ pick: TagFilterPick) {
        switch pick {
        case .all: setTagFilters([])
        case .tag(let id, additive: false): setTagFilters([id])
        case .tag(let id, additive: true):
            setTagFilters(tagFilters.contains(id) ? tagFilters.filter { $0 != id } : tagFilters + [id])
        }
    }

    // MARK: 分组标题

    private func headingRows() -> [(id: String, row: Int)] {
        modelForTesting.rows.enumerated().compactMap { i, r in
            if r.kind == .header, case .heading(let id, _) = r.section { (id, i) } else { nil }
        }
    }

    func headingPasteboardWriter(row: Int) -> NSPasteboardWriting? {
        guard row < modelForTesting.rows.count else { return nil }
        let r = modelForTesting.rows[row]
        guard organizer != nil, r.kind == .header, case .heading(let id, _) = r.section else { return nil }
        let item = NSPasteboardItem()
        item.setString(id, forType: .errandHeading)
        return item
    }

    /// 整组拖动：放在 `row` 处（NSTableView 的放置位置）。目标落在哪个分组里，就放到那个分组之后；
    /// 落在第一个分组之前则放到最前。组内任务的顺序不变（design.md §4.9、UI20）。
    @discardableResult
    public func dropHeading(_ id: String, atRow row: Int) -> Bool {
        guard let organizer else { return false }
        let headings = headingRows()
        guard headings.contains(where: { $0.id == id }) else { return false }
        let others = headings.filter { $0.id != id }
        // 放置位置之前最近的分组标题（不算自己）就是 after。
        let after = others.last { $0.row < row }?.id
        let before = after == nil ? others.first?.id : others.drop { $0.id != after }.dropFirst().first?.id
        let order = headings.map(\.id)
        let current = order.firstIndex(of: id)!
        let previous = current > 0 ? order[current - 1] : nil
        guard after != previous || (after == nil && before != order.dropFirst(current + 1).first) else { return true }
        perform { try organizer.moveHeading(id, after: after, before: before) }
        return true
    }

    /// 键盘等价：分组标题上移 / 下移一组（ui-design §9 第 3 条）。
    public func nudgeHeading(_ id: String, by direction: Int) {
        guard let organizer else { return }
        let order = headingRows().map(\.id)
        guard let i = order.firstIndex(of: id) else { return }
        let rest = order.filter { $0 != id }
        let target = i + direction
        guard target >= 0, target < order.count else { return }
        let after = target > 0 ? rest[target - 1] : nil
        let before = target < rest.count ? rest[target] : nil
        perform { try organizer.moveHeading(id, after: after, before: before) }
    }

    /// ··· 菜单：在这个分组最前面新建任务（G2，Things 一样）、重命名、移动到别的项目（I2）、归档分组及其任务、
    /// 转换为项目（ui-design §5.16）。
    public func headingActions(_ id: String) -> [HeadingAction] {
        guard organizer != nil else { return [] }
        return ["todo.create", "heading.rename", "heading.move", "heading.archive", "heading.convert"].map {
            HeadingAction(id: $0, title: L10n["command.\($0)"])
        }
    }

    /// 组内任务全部完成或取消后，标题右侧常驻「归档」按钮。
    public func headingShowsArchiveButton(_ id: String) -> Bool {
        guard let info = headingInfo.first(where: { $0.id == id }) else { return false }
        return info.open == 0 && info.total > 0
    }

    /// 执行 ··· 菜单的一项。重命名在那一行里原地改（N4）；归档还有未关闭任务时要问剩余项怎么处理，
    /// 由应用层的回调提供（返回 nil 即取消）。
    public func performHeadingAction(_ action: String, on id: String) {
        guard let organizer else { return }
        switch action {
        case "todo.create":
            selectHeading(id)
            createTask()
        case "heading.rename":
            // N4：在分组标题那一行里改名（不弹窗）。
            beginRenamingHeading(id)
        case "heading.archive":
            let open = headingInfo.first { $0.id == id }?.open ?? 0
            var remaining: RemainingChoice?
            if open > 0 {
                guard let answer = onConfirmRemaining?(open), let choice = answer else { return }
                remaining = choice
            }
            perform { try organizer.archiveHeading(id, remaining: remaining) }
        case "heading.convert":
            perform { _ = try organizer.convertHeading(id) }
        case "heading.move":
            // 移动菜单只列项目（I2）：由窗口打开，挂在这个分组的 ··· 按钮下面。
            let anchor = headingMoreButton(id)
            onMoveHeading?(id, anchor)
        default:
            break
        }
    }

    /// 分组标题那一行的 ··· 按钮（移动菜单挂在它下面）。
    func headingMoreButton(_ id: String) -> NSView? {
        guard let row = headingRows().first(where: { $0.id == id })?.row else { return nil }
        return (tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: false) as? HeadingHeaderView)?.more
    }

    /// 快速查找跳到分组标题：滚到它所在的位置。
    public func scrollToHeading(_ id: String) {
        if let row = headingRows().first(where: { $0.id == id })?.row { tableForTesting.scrollRowToVisible(row) }
    }

    public func restoreArchivedHeading(_ id: String) {
        guard let organizer else { return }
        perform { try organizer.restoreHeading(id) }
    }

    func headingHeaderView(_ item: TaskListModel.Row, id: String, tableView: NSTableView) -> NSView {
        let identifier = NSUserInterfaceItemIdentifier("HeadingHeader")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? HeadingHeaderView)
            ?? HeadingHeaderView(identifier: identifier)
        cell.configure(title: item.title, isDropTarget: isDropTarget(item.section), showsArchive: headingShowsArchiveButton(id),
                       actions: id == TaskListModel.pendingHeadingID ? [] : headingActions(id))
        cell.onAction = { [weak self] action in self?.performHeadingAction(action, on: id) }
        cell.onNudge = { [weak self] direction in self?.nudgeHeading(id, by: direction) }
        return cell
    }

    // MARK: 别的窗口拖来的任务（N3）

    /// 拖放板里不在这个列表里的任务（别的窗口拖来的）。
    private func foreignIDs(_ info: NSDraggingInfo) -> [TaskID] {
        let known = Set(modelForTesting.taskRows.map(\.id))
        return (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: .errandIDs) }
            .filter { !known.contains($0) }
    }

    /// 别的窗口拖来的都是还在的任务、不是项目（项目只能拖到侧边栏的领域上，K4），这个列表才接。
    func acceptsForeign(_ info: NSDraggingInfo) -> Bool {
        let foreign = foreignIDs(info)
        guard !foreign.isEmpty else { return true }
        guard let store = store as? TaskReading else { return false }
        return foreign.allSatisfy { id in (try? store.task(id)).map { !$0.isProject } ?? false }
    }

    /// 别的窗口拖来的、不在这个列表里的任务的当前值和它们在这个列表里的行。
    func foreignRows(_ ids: [TaskID]) -> [TaskListModel.Row] {
        guard let store, let reader = store as? TaskReading, let currentView else { return [] }
        let known = Set(modelForTesting.taskRows.map(\.id))
        let foreign = ids.filter { !known.contains($0) }.compactMap { try? reader.task($0) }
        for task in foreign { tasks[task.id] = task }
        return foreign.map { TaskListModel.Row($0, view: currentView, today: store.today) }
    }

    // MARK: 清单

    /// 展开的卡片里的清单项。总是属于当前展开的那一行（审查发现过：收起后新建，新卡片沿用了上一张卡片的清单）。
    public var cardChecklist: [ChecklistItem] {
        syncCardChecklist()
        return checklistItems
    }

    /// 展开的行变了（展开、收起、新建、选中别的行、重查后收起）就重读清单；没变不读库。
    /// 所有改动 `expandedID` 的地方都调它，`configureChecklist` 和 `cardChecklist` 也调，漏了一处也不会显示别人的清单。
    func syncCardChecklist() {
        let expanded = modelForTesting.expandedID
        guard expanded != checklistOwner else { return }
        reloadCardChecklist()
    }

    /// 无条件重读当前展开行的清单（数据变了时，refresh 调用）。
    func reloadCardChecklist() {
        let expanded = modelForTesting.expandedID
        // 换了一张卡（或收起）：正在新建的清单项不带过去。
        if expanded != checklistOwner { checklistPending = nil }
        checklistOwner = expanded
        // 备注框的高度也跟着展开的那一行（和它的草稿）走
        measureNotes()
        guard let organizer, let id = expanded, !TaskListModel.isPendingID(id) else {
            checklistItems = []
            // 没有展开的卡片：不占清单行；新建（还没入库）的卡片只留新建清单项那一格。
            setChecklistRows(organizer == nil || expanded == nil ? nil : 0)
            return
        }
        checklistItems = (try? organizer.checklist(of: id)) ?? []
        setChecklistRows(checklistItems.count)
    }

    /// 卡片里显示几行清单：每项一行，正在新建的那一项也占一行；一行都没有时不显示（nil）。
    func checklistRowsToShow(_ count: Int) -> Int? {
        let n = count + (checklistPending == nil ? 0 : 1)
        return n == 0 ? nil : n
    }

    func configureChecklist(in cell: TaskCellView) {
        guard organizer != nil, !openCardIsNote else {
            cell.configureChecklist(nil)
            return
        }
        syncCardChecklist()
        cell.configureChecklist(checklistItems, pending: checklistPending)
        cell.liveCell = { [weak self] in self?.expandedCell }
        cell.onPendingChecklistChange = { [weak self] pending in
            guard let self else { return }
            checklistPending = pending
            setChecklistRows(checklistItems.count)
        }
        cell.onChecklistToggle = { [weak self] id in self?.perform { try self?.organizer?.toggleChecklist(id) } }
        cell.onChecklistDelete = { [weak self] id in self?.perform { try self?.organizer?.deleteChecklist(id) } }
        cell.onChecklistMove = { [weak self] id, after, before in
            self?.perform { try self?.organizer?.moveChecklist(id, after: after, before: before) }
        }
        cell.onChecklistRename = { [weak self] id, title in
            self?.perform {
                if title.trimmingCharacters(in: .whitespaces).isEmpty {
                    try self?.organizer?.deleteChecklist(id)
                } else {
                    try self?.organizer?.renameChecklist(id, to: title)
                }
            }
        }
        cell.onChecklistAdd = { [weak self] title, after in self?.addChecklist([title], after: after) }
        cell.onPaste = { [weak self] text, target in self?.paste(text, into: target) ?? false }
    }

    /// ⇧⌘C 和清单图标：在打开的任务的清单最后新建一项（先放一个空行，输入后保存）。
    public func addChecklistToOpenCard() {
        guard !openCardIsNote else { return }
        expandedCell?.focusNewChecklistItem()
    }

    /// 打开的卡片是笔记（N31）：没有清单。
    private var openCardIsNote: Bool {
        modelForTesting.expandedID.flatMap { id in modelForTesting.rows.first { $0.id == id } }?.isNote ?? false
    }

    /// 展开的那一行现在的单元格。
    var expandedCell: TaskCellView? {
        guard let id = modelForTesting.expandedID, let row = modelForTesting.rows.firstIndex(where: { $0.id == id }) else { return nil }
        return tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView
    }

    /// 新建清单项；`after` 为 nil 放到最后。返回第一项的 ID。
    @discardableResult
    private func addChecklist(_ titles: [String], after: String? = nil) -> String? {
        guard let organizer, let id = modelForTesting.expandedID, !TaskListModel.isPendingID(id) else { return nil }
        commitDraft()
        var created: String?
        perform { created = try organizer.addChecklist(to: id, titles: titles, after: after) }
        return created
    }

    /// 粘贴（ui-design §5.19）：清单里多行每行一项；备注里只有带列表符号的多行才转成清单项；笔记没有清单，照常粘贴。
    /// 返回 false 表示照常粘贴文本。一次粘贴一个撤销组。
    @discardableResult
    public func paste(_ text: String, into target: PasteTarget) -> Bool {
        guard !openCardIsNote, let organizer, let lines = organizer.checklistLines(fromPaste: text, into: target) else { return false }
        addChecklist(lines)
        return true
    }

    private func perform(_ command: () throws -> Void) {
        do {
            try command()
        } catch {
            onError?(error)
            refresh()
        }
    }
}

/// 项目里的分组标题行：蓝字，下面一条和别的分组一样的灰线（N29，Things）；悬停时的 ···（菜单）、全部关闭时常驻「归档」按钮（ui-design §5.16）。
final class HeadingHeaderView: NSTableCellView {
    let label = NSTextField(labelWithString: "")
    let rule = NSBox()
    let more = NSButton()
    private let archive = NSButton()
    private var actions: [HeadingAction] = []
    var onAction: ((String) -> Void)?
    var onNudge: ((Int) -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.font = Theme.Font.heading
        label.textColor = Theme.projectContent
        rule.boxType = .custom
        rule.borderWidth = 0
        more.contentTintColor = Theme.projectContent
        more.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: L10n["heading.menu"])
        more.isBordered = false
        more.target = self
        more.action = #selector(showMenu)
        more.setAccessibilityLabel(L10n["heading.menu"])
        archive.title = L10n["heading.archive_button"]
        archive.bezelStyle = .inline
        archive.target = self
        archive.action = #selector(archiveNow)
        for view in [label, rule, more, archive] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ListMetrics.leading),
            label.centerYAnchor.constraint(equalTo: bottomAnchor, constant: SectionHeaderView.titleFromBottom),
            archive.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -6),
            archive.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            more.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ListMetrics.trailing),
            more.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            rule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ListMetrics.leading),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ListMetrics.trailing),
            rule.bottomAnchor.constraint(equalTo: bottomAnchor, constant: SectionHeaderView.ruleFromBottom),
            rule.heightAnchor.constraint(equalToConstant: 1),
        ])
        textField = label
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(title: String, isDropTarget: Bool, showsArchive: Bool, actions: [HeadingAction]) {
        if label.isEditable { endEditing() }
        label.stringValue = title
        // 字本来就是蓝的：拖动经过时线变成强调色。
        rule.fillColor = isDropTarget ? Theme.accent : Theme.line
        archive.isHidden = !showsArchive
        self.actions = actions
        more.isHidden = actions.isEmpty
        setAccessibilityLabel(L10n.format("section.spoken", title))
        // 读屏与键盘：菜单项也作为自定义动作暴露，拖动有上移 / 下移的等价操作（§9 第 3 条）。
        var custom = actions.map { a in
            NSAccessibilityCustomAction(name: a.title) { [weak self] in self?.onAction?(a.id); return true }
        }
        if !actions.isEmpty {
            custom.append(NSAccessibilityCustomAction(name: L10n["command.todo.move_up"]) { [weak self] in
                self?.onNudge?(-1); return true
            })
            custom.append(NSAccessibilityCustomAction(name: L10n["command.todo.move_down"]) { [weak self] in
                self?.onNudge?(1); return true
            })
        }
        setAccessibilityCustomActions(custom)
    }

    @objc private func showMenu() {
        let menu = NSMenu()
        for action in actions {
            let item = NSMenuItem(title: action.title, action: #selector(pick(_:)), keyEquivalent: "")
            item.representedObject = action.id
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for (key, direction) in [("command.todo.move_up", -1), ("command.todo.move_down", 1)] {
            let item = NSMenuItem(title: L10n[key], action: #selector(nudge(_:)), keyEquivalent: "")
            item.tag = direction
            item.target = self
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: more.frame.minX, y: more.frame.minY), in: self)
    }

    @objc private func pick(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { onAction?(id) }
    }

    /// 原地起名、改名（N4）：就用这一行的标签，分组标题的字体和缩进，没有边框；占位「新分组标题」（Things 的 New Heading）。
    func beginEditing(placeholder: String, delegate: NSTextFieldDelegate) {
        label.isEditable = true
        label.isSelectable = true
        label.focusRingType = .none
        label.placeholderString = placeholder
        label.delegate = delegate
        widthWhileEditing.isActive = true
    }

    func endEditing() {
        label.isEditable = false
        label.isSelectable = false
        label.placeholderString = nil
        label.delegate = nil
        widthWhileEditing.isActive = false
    }

    /// 编辑时输入框占满到 ··· 前面（空名字时也有地方点、看得见占位文字）。
    private lazy var widthWhileEditing = label.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -8)

    @objc private func nudge(_ sender: NSMenuItem) { onNudge?(sender.tag) }
    @objc private func archiveNow() { onAction?("heading.archive") }
}
