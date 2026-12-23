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

/// 行的右键菜单（⌃-点按，I2，Things 的 move-mac-removing-sheet.jpg）：每一项是一条已有的命令。
/// Things 有、我们还没有的（快捷指令、显示简介、转换为项目、转换为笔记）不列出来。
public enum RowContextMenu {
    public struct Item: Equatable, Sendable {
        public let title: String
        /// nil 是分隔线或有子菜单的项。
        public let command: String?
        public var submenu: [Item] = []

        public static let separator = Item(title: "", command: nil)
        public var isSeparator: Bool { command == nil && submenu.isEmpty }
    }

    /// `inProject`：选中的项属于某个项目或领域（才有「从项目中移除」「在项目中显示」）。
    /// `closed`：全部已完成或取消（完成 › 里变成「标为未完成」）。
    public static func items(inProject: Bool, closed: Bool) -> [Item] {
        var complete: [Item] = closed
            ? [Item(title: L10n["menu.row.complete.reopen"], command: "todo.reopen")]
            : [Item(title: L10n["menu.row.complete.done"], command: "todo.complete"),
               Item(title: L10n["menu.row.complete.cancel"], command: "todo.cancel")]
        if closed { complete.append(Item(title: L10n["menu.row.complete.cancel"], command: "todo.cancel")) }
        var items: [Item] = [
            Item(title: L10n["menu.row.when"], command: "when.jump_start"),
            Item(title: L10n["menu.row.move"], command: "todo.move"),
            Item(title: L10n["menu.row.tags"], command: "tags.edit"),
            Item(title: L10n["menu.row.deadline"], command: "deadline.set"),
            Item(title: L10n["menu.row.complete"], command: nil, submenu: complete),
            .separator,
            Item(title: L10n["menu.row.repeat"], command: "repeat.set"),
            Item(title: L10n["menu.row.duplicate"], command: "todo.duplicate"),
            Item(title: L10n["command.todo.convert"], command: "todo.convert"),
            Item(title: L10n["menu.row.delete"], command: "todo.delete"),
        ]
        if inProject {
            items += [
                .separator,
                Item(title: L10n["command.todo.remove_from_project"], command: "todo.remove_from_project"),
                Item(title: L10n["menu.row.show_in_project"], command: "nav.reveal"),
            ]
        }
        return items
    }
}
