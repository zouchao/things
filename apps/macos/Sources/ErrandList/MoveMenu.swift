// I2：Things 的移动菜单（move-mac-*-sheet.jpg，文章 9651894）。⇧⌘M、→ 工具栏按钮、卡片的移动按钮、
// 行的右键菜单、项目和分组的 ··· 菜单、快速添加的目标按钮都打开它。
// 纯 Swift 模型：行的顺序、当前目标打勾、长领域折起、搜索（含分组标题和跨词匹配）、「新建项目“…”」。
// 视图在 MoveMenuView.swift。

import ErrandStore
import Foundation

/// 菜单里要移动的是什么：任务、项目（只能去领域或无领域）、分组标题（只能去项目）、快速添加的草稿。
public enum MoveSubject: Equatable, Sendable {
    case todos
    case project
    case heading
    /// 快速添加：只选目标，存的时候才放进去；不能新建项目。「无项目」存成随时（J3，Things 的 Move → No Project）。
    case quickEntry
}

public struct MoveMenuModel: Sendable {
    public struct Row: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case target(MoveTarget)
            /// 「显示另外 N 个以后的项目」：点了在原地展开这个领域。
            case showMore(area: String, hidden: Int)
            case separator
        }

        public let kind: Kind
        public let title: String
        /// 分组标题行的项目名（灰字「项目 › 分组」的前半段）。
        public var context: String?
        public var depth = 0
        public var isCurrent = false
        /// 项目行的进度饼份额（K3：移动菜单里是蓝色的真实进度，move-mac-basics-sheet.jpg）；别的行 nil。
        public var progress: Double?
        /// 某天的项目（L3）：饼画虚线。
        public var isSomeday = false

        public var target: MoveTarget? { if case .target(let t) = kind { t } else { nil } }
        public var isSelectable: Bool { kind != .separator }
    }

    public struct Heading: Equatable, Sendable {
        public let id: String
        public let projectID: String
        public let title: String

        public init(id: String, projectID: String, title: String) {
            self.id = id
            self.projectID = projectID
            self.title = title
        }
    }


    public let subject: MoveSubject
    /// 当前所在的地方：这一行打勾。
    public let current: MoveTarget?
    private let snapshot: SidebarSnapshot
    private let headings: [Heading]
    public private(set) var query = ""
    public private(set) var rows: [Row] = []
    public private(set) var highlightedIndex: Int?
    private var expandedAreas: Set<String> = []

    public init(snapshot: SidebarSnapshot, headings: [Heading] = [], subject: MoveSubject = .todos, current: MoveTarget? = nil) {
        self.snapshot = snapshot
        self.headings = headings
        self.subject = subject
        self.current = current
        rebuild()
    }

    public var highlighted: Row? { highlightedIndex.map { rows[$0] } }
    public var titles: [String] { rows.map(\.title) }

    /// 输入变化。输入法组字期间不过滤（§5.11），组字结束再按最终文字过滤。
    public mutating func setQuery(_ text: String, composing: Bool) {
        guard !composing else { return }
        query = text
        rebuild()
    }

    public mutating func moveHighlight(by delta: Int) {
        guard let start = highlightedIndex else { return }
        var i = start
        repeat {
            let next = i + delta
            guard rows.indices.contains(next) else { return }
            i = next
        } while !rows[i].isSelectable
        highlightedIndex = i
    }

    public mutating func highlight(_ index: Int) {
        guard rows.indices.contains(index), rows[index].isSelectable else { return }
        highlightedIndex = index
    }

    /// Return 或点了一行：返回目标；点了「显示另外 N 个项目」就地展开、返回 nil。组字期间不响应。
    public mutating func confirm(composing: Bool) -> MoveTarget? {
        guard !composing, let row = highlighted else { return nil }
        switch row.kind {
        case .target(let target): return target
        case .showMore(let area, _):
            expandedAreas.insert(area)
            let at = highlightedIndex
            rebuild()
            // 展开后高亮停在原位置：就是第一个被折起来的项目。
            if let at, rows.indices.contains(at) { highlightedIndex = at }
            return nil
        case .separator: return nil
        }
    }

    // MARK: 行

    /// 现在的和以后的项目（L3）：搜索、进度都看全部。
    private var allProjects: [ProjectSummary] { snapshot.projects + snapshot.laterProjects }

    private var takesInbox: Bool { subject == .todos || subject == .quickEntry }
    private var takesNoProject: Bool { subject != .heading }
    private var takesAreas: Bool { subject != .heading }
    private var takesProjects: Bool { subject != .project }

    private func row(_ target: MoveTarget, _ title: String, depth: Int = 0, context: String? = nil) -> Row {
        var row = Row(kind: .target(target), title: title, context: context, depth: depth, isCurrent: target == current)
        if case .project(let id) = target, let p = allProjects.first(where: { $0.id == id }) {
            row.progress = ProjectProgress(open: p.openCount, done: p.doneCount).fraction
            row.isSomeday = p.isSomeday
        }
        return row
    }

    private mutating func rebuild() {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        rows = needle.isEmpty ? browseRows() : searchRows(needle)
        highlightedIndex = rows.firstIndex(where: \.isCurrent) ?? rows.firstIndex(where: \.isSelectable)
        if !needle.isEmpty { highlightedIndex = rows.firstIndex(where: \.isSelectable) }
    }

    /// 没有输入：收件箱、✕ 无项目，分隔线，不属于领域的项目，每个领域和它缩进的项目（领域之间一条分隔线）。
    private func browseRows() -> [Row] {
        var rows: [Row] = []
        if takesInbox { rows.append(row(.inbox, L10n["view.inbox"])) }
        if takesNoProject {
            rows.append(row(.noProject, L10n[subject == .project ? "move.no_area" : "move.no_project"]))
        }
        if takesProjects {
            let loose = snapshot.projects.filter { $0.areaID == nil }
            if !loose.isEmpty {
                if !rows.isEmpty { rows.append(Row(kind: .separator, title: "")) }
                rows += loose.map { row(.project($0.id), $0.title) }
            }
        }
        for area in snapshot.areas {
            let projects = takesProjects ? snapshot.projects.filter { $0.areaID == area.id } : []
            let later = takesProjects ? snapshot.laterProjects.filter { $0.areaID == area.id } : []
            guard takesAreas || !projects.isEmpty || !later.isEmpty else { continue }
            if !rows.isEmpty { rows.append(Row(kind: .separator, title: "")) }
            // 移动分组标题时只能去项目：不列领域行，项目不缩进。
            if takesAreas { rows.append(row(.area(area.id), area.title)) }
            let depth = takesAreas ? 1 : 0
            // Things（move-mac-basics-sheet.jpg）：现在的项目都在；以后的（某天、开始日在以后，L3）折在
            // 「显示另外 N 个以后的项目」后面，点了就地展开。
            let shown = expandedAreas.contains(area.id) ? projects + later : projects
            rows += shown.map { row(.project($0.id), $0.title, depth: depth) }
            let hidden = projects.count + later.count - shown.count
            if hidden > 0 {
                rows.append(Row(kind: .showMore(area: area.id, hidden: hidden),
                                title: L10n.format("list.show_later_projects", hidden), depth: depth))
            }
        }
        return rows
    }

    /// 有输入：不分大小写的包含匹配，每个词都要出现。分组标题只在搜索时出现，写成「项目 › 分组」，
    /// 词可以一部分落在项目名、一部分落在分组名（「far prep」→ Travel to Faroe Islands › Preparation）。
    /// 没有同名的目标时，最后一行是「新建项目“…”」。
    private func searchRows(_ needle: String) -> [Row] {
        let words = needle.split(whereSeparator: \.isWhitespace).map(String.init)
        func matches(_ text: String) -> Bool { words.allSatisfy { Self.contains(text, $0) } }
        var rows: [Row] = []
        if takesInbox, matches(L10n["view.inbox"]) { rows.append(row(.inbox, L10n["view.inbox"])) }
        let noTitle = L10n[subject == .project ? "move.no_area" : "move.no_project"]
        if takesNoProject, matches(noTitle) { rows.append(row(.noProject, noTitle)) }
        let areaTitles = Dictionary(snapshot.areas.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        var exact = false
        if takesAreas {
            for area in snapshot.areas where matches(area.title) {
                rows.append(row(.area(area.id), area.title))
                exact = exact || Self.same(area.title, needle)
            }
        }
        if takesProjects {
            // 按侧边栏的顺序：先不属于领域的，再按领域。
            let ordered = allProjects.filter { $0.areaID == nil }
                + snapshot.areas.flatMap { a in allProjects.filter { $0.areaID == a.id } }
            for p in ordered where matches(p.title) {
                rows.append(row(.project(p.id), p.title, context: p.areaID.flatMap { areaTitles[$0] }))
                exact = exact || Self.same(p.title, needle)
            }
            let projectTitles = Dictionary(allProjects.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
            for h in headings {
                guard let project = projectTitles[h.projectID] else { continue }
                let both = "\(project) \(h.title)"
                // 至少一个词要落在分组名上，否则项目名匹配的项目下面会把每个分组都列出来。
                guard matches(both), words.contains(where: { Self.contains(h.title, $0) }) else { continue }
                rows.append(row(.heading(id: h.id, project: h.projectID), h.title, context: project))
            }
        }
        if subject == .todos, !exact {
            rows.append(Row(kind: .target(.newProject(needle)), title: L10n.format("move.new_project", needle)))
        }
        return rows
    }

    static func contains(_ text: String, _ word: String) -> Bool {
        text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
    }

    static func same(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
    }
}

extension MoveTarget {
    /// 一行任务现在在哪里：所属项目的分组、项目、领域，或收件箱；都不是就是「无项目」。
    public static func current(of row: TaskRow) -> MoveTarget {
        switch row.container {
        case .project(let p): row.headingID.map { .heading(id: $0, project: p) } ?? .project(p)
        case .area(let a): .area(a)
        case .none: row.when == .inbox ? .inbox : .noProject
        }
    }
}

/// 行的右键菜单（⌃-点按，I2；N18 照 Things 补齐，context-menu-mac-user.png）：每一项是一条已有的命令。
/// 右边的快捷键由列表按菜单栏同一张键位表填上。笔记（N31）的菜单里没有截止日期、完成、重复、转换为项目，有「转换为任务」。
public enum RowContextMenu {
    public struct Item: Equatable, Sendable {
        /// 不是命令的项：共享（子菜单由列表按系统的共享服务生成）、问问 Siri（N41，捐赠给 Siri）。
        public enum Special: Equatable, Sendable { case share, askSiri }

        public let title: String
        /// nil 是分隔线、有子菜单的项或 `special` 项。
        public let command: String?
        public var submenu: [Item] = []
        public var special: Special? = nil

        public static let separator = Item(title: "", command: nil)
        public var isSeparator: Bool { command == nil && submenu.isEmpty && special == nil }
    }

    /// 选中的是什么，菜单据此变：标题里的「任务 / 项目 / N 个任务」，垃圾箱里只有「放回原处」。
    public struct Selection: Equatable, Sendable {
        public enum Container: Equatable, Sendable { case project, area }

        public var count = 1
        /// 其中有几个是项目行（项目不能再转换为项目，也不从项目中移除）。
        public var projects = 0
        /// 其中有几条是笔记（N31）。
        public var notes = 0
        /// 选中的任务有属于项目（优先）或领域的：才有「从项目 / 领域中移除」。
        public var container: Container? = nil
        /// 有任务不在它所属的项目或领域里显示着：才有「在项目 / 领域中显示」（截图里在项目自己里面，没有这一项）。
        public var revealable = false
        /// 全部已完成或取消（完成 › 里变成「标为未完成」）。
        public var closed = false
        public var trashed = false

        public init(count: Int = 1, projects: Int = 0, container: Container? = nil, revealable: Bool = false,
                    closed: Bool = false, trashed: Bool = false) {
            self.count = count
            self.projects = projects
            self.container = container
            self.revealable = revealable
            self.closed = closed
            self.trashed = trashed
        }
    }

    /// 共享 › 的第一项（N41）：Things 3.24.1「Added "Ask Siri" to the context menu when Control-clicking
    /// a to-do or project in a list」。文章和发布说明都没写它在菜单的哪一格、点了做什么，
    /// Errand 放在「共享 ›」里（往外送的那一组），点了把选中项捐给 Siri。
    public static var shareExtras: [Item] {
        [Item(title: L10n["menu.row.ask_siri"], command: nil, special: .askSiri)]
    }

    /// 快捷操作 ›：Things 快捷键文章「Edit dates」里不弹窗、直接改的那些，按文章的顺序。
    public static let shortcutGroups: [[String]] = [
        ["when.today", "when.evening", "when.anytime", "when.someday"],
        ["when.next_day", "when.prev_day", "when.next_week", "when.prev_week"],
        ["deadline.next_day", "deadline.prev_day", "deadline.next_week", "deadline.prev_week", "deadline.clear"],
    ]

    /// 转换为项目（N12 的命令 `todo.convert`）：命令目录里有了才亮，这里只放在 Things 的位置上。
    public static let convertCommand = "todo.convert"

    /// 和 Things 一样在「转换为项目」下面（N31，moving-mac-removing.mp4）。
    public static let convertToNoteCommand = "todo.convert_to_note"
    public static let convertToTodoCommand = "note.convert_to_todo"

    public static func items(for s: Selection) -> [Item] {
        let info = Item(title: L10n["command.todo.get_info"], command: "todo.get_info")
        let share = Item(title: L10n["menu.row.share"], command: nil, special: .share)
        if s.trashed {
            return [Item(title: L10n["command.todo.restore"], command: "todo.restore"), .separator, info, .separator, share]
        }
        var complete: [Item] = s.closed
            ? [Item(title: L10n["menu.row.complete.reopen"], command: "todo.reopen")]
            : [Item(title: L10n["menu.row.complete.done"], command: "todo.complete")]
        complete.append(Item(title: L10n["menu.row.complete.cancel"], command: "todo.cancel"))
        let onlyNotes = s.notes == s.count
        var shortcuts: [Item] = []
        for group in shortcutGroups where !(onlyNotes && group.contains("deadline.clear")) {
            if !shortcuts.isEmpty { shortcuts.append(.separator) }
            shortcuts += group.map { Item(title: L10n["command.\($0)"], command: $0) }
        }
        var items: [Item] = [
            Item(title: L10n["menu.row.when"], command: "when.jump_start"),
            Item(title: L10n["menu.row.move"], command: "todo.move"),
            Item(title: L10n["menu.row.tags"], command: "tags.edit"),
        ]
        if !onlyNotes {
            items += [Item(title: L10n["menu.row.deadline"], command: "deadline.set"),
                      Item(title: L10n["menu.row.complete"], command: nil, submenu: complete)]
        }
        items += [Item(title: L10n["menu.row.shortcuts"], command: nil, submenu: shortcuts), .separator]
        if !onlyNotes { items.append(Item(title: L10n["menu.row.repeat"], command: "repeat.set")) }
        items += [info, Item(title: title("duplicate", s), command: "todo.duplicate")]
        if onlyNotes {
            items.append(Item(title: convertTitle("menu.row.convert_to_todo", s), command: convertToTodoCommand))
        } else if s.projects == 0, s.notes == 0 {
            items += [Item(title: convertTitle("menu.row.convert_to_project", s), command: convertCommand),
                      Item(title: convertTitle("menu.row.convert_to_note", s), command: convertToNoteCommand)]
        }
        items.append(Item(title: title("delete", s), command: "todo.delete"))
        if s.projects == 0, let container = s.container {
            let area = container == .area
            items += [.separator, Item(title: L10n[area ? "menu.row.remove_from_area" : "command.todo.remove_from_project"],
                                       command: "todo.remove_from_project")]
            if s.revealable {
                items.append(Item(title: L10n[area ? "menu.row.show_in_area" : "menu.row.show_in_project"], command: "nav.reveal"))
            }
        }
        return items + [.separator, share]
    }

    /// 「复制任务」「删除项目」「删除 2 个任务」「删除 3 项」：Things 的标题跟着选中项。
    static func title(_ verb: String, _ s: Selection) -> String {
        if s.count == 1 { return L10n["menu.row.\(verb)\(s.projects == 1 ? "_project" : s.notes == 1 ? "_note" : "")"] }
        let noun = s.projects == s.count ? "projects" : s.notes == s.count ? "notes" : s.projects + s.notes == 0 ? "todos" : "items"
        return L10n.format("menu.row.\(verb)_\(noun)", s.count)
    }

    /// 「转换为笔记」「将 2 个任务转换为笔记」：几个一起时 `key` 加 `s`（N33 的写法）。
    private static func convertTitle(_ key: String, _ s: Selection) -> String {
        s.count == 1 ? L10n[key] : L10n.format("\(key)s", s.count)
    }
}
