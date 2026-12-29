// N35：文件 › 打印…（Things 的 File › Print）要印的内容：列表名、项目自己的日期、标签、备注，然后是分组标题和行。
// 只决定印什么，不管怎么排（PrintLayout）。和屏幕上的列表用同一份查询、同一个 TaskListModel，不同的是：
// - 随时里「显示另外 N 项」折起来的行也印（Things 的「Entire List」）；用户藏起来的（以后的项、已归档的项）不印；
// - 截止日写日期，不写「还剩 N 天」；
// - 备注、清单整个印出来；标签只印这一项自己的（Things 3.21.6）。

import AppKit
import ErrandStore

/// 打印窗口里的选项（Things 的 Scope、Notes 和字号）；范围由 `PrintDocument.only(_:)` 做。
public struct PrintOptions: Equatable, Sendable {
    public enum Notes: String, CaseIterable, Sendable { case full, lines, none }
    public enum TextSize: String, CaseIterable, Sendable { case small, medium, large }

    /// 「最多 8 行」（Things 0.9.1）。
    public static let limitedNotesLines = 8

    public var notes: Notes
    public var textSize: TextSize

    public init(notes: Notes = .full, textSize: TextSize = .medium) {
        self.notes = notes
        self.textSize = textSize
    }
}

@MainActor
public struct PrintDocument {
    /// 分组标题：和屏幕上同一种样子。
    struct Header: Equatable {
        var style: SectionHeaderView.Style
        /// 项目里的分组标题是蓝字（N29）。
        var isHeading = false
        /// 项目组标题前的饼。
        var progress: Double = 0
    }

    /// 行最前面画什么。
    enum Glyph: Equatable {
        case checkbox(TaskStatus, dashed: Bool)
        case project(Double, closed: Bool, dashed: Bool)
        /// 重复项目的模板：循环箭头。
        case repeatingProject
        case note
        /// 搜索结果里的领域；分组、标签没有图标（nil）。
        case list(ListIcon?)
    }

    public struct Item: Equatable {
        let row: TaskListModel.Row
        var glyph: Glyph
        /// 写日期：「周三 12月16日」。
        var deadline: RowFormat.Deadline?
        var checklist: [ChecklistItem] = []

        var id: String { row.id }
        var notes: String { row.notes }
        var title: String { row.title.isEmpty ? L10n[row.isNote ? "row.untitled_note" : "row.untitled"] : row.title }

        init(row: TaskListModel.Row, glyph: Glyph) {
            self.row = row
            self.glyph = glyph
        }

        /// `checklist`：这一项的清单（没有清单时不调用）。
        @MainActor
        init(_ task: TaskRow, row: TaskListModel.Row, today: LocalDay, checklist: (TaskID) -> [ChecklistItem]) {
            self.row = row
            glyph = if task.isNote { .note } else if let progress = row.projectProgress {
                row.repeatStyle == .template ? .repeatingProject
                    : .project(progress.fraction, closed: row.status != .open, dashed: row.isSomeday)
            } else { .checkbox(row.status, dashed: row.isSomeday && row.status == .open) }
            deadline = task.deadline.map { .init(text: ProjectHeaderFields.deadlineDate($0, today: today), isDue: $0 <= today) }
            // 计划里还没生成的一期没有自己的清单，印模板的。
            if task.checklist != nil {
                self.checklist = checklist(task.repeatBadge?.isForecast == true ? task.repeatBadge?.templateID ?? task.id : task.id)
            }
        }
    }

    enum Block: Equatable {
        case header(Header)
        case item(Item)
    }

    /// 列表名下面的一行：项目的 When、截止日，项目、领域自己的标签，正在用的标签筛选。
    enum Detail: Equatable {
        case when(ThingsSymbol, String, reminder: String?)
        case deadline(RowFormat.Deadline)
        case tags([String])
        case filter(String)
    }

    public let title: String
    let icon: ListIcon?
    /// 标题前的饼（项目）。
    var glyph: Glyph?
    /// 每页右上角的日期。
    let date: String
    var details: [Detail] = []
    /// 项目的备注（Things 1.1.3）。
    var notes = ""
    var blocks: [Block]

    init(title: String, icon: ListIcon?, today: LocalDay, blocks: [Block]) {
        self.title = title
        self.icon = icon
        self.blocks = blocks
        date = DateSuggestionText.longDate(today, key: "day_page.title_with_year",
                                           weekday: "repeat.weekday.\(["SU", "MO", "TU", "WE", "TH", "FR", "SA"][today.weekday - 1])")
    }

    var items: [Item] { blocks.compactMap { if case .item(let item) = $0 { item } else { nil } } }

    /// 只留选中的项（Things 的 Scope › Selected Items）和它们上面的分组标题；项目的日期和备注不属于选中的项，不印。
    public func only(_ ids: Set<TaskID>) -> PrintDocument {
        var out = self
        out.notes = ""
        out.details = details.filter { if case .filter = $0 { true } else { false } }
        var kept: [Block] = []
        for block in blocks.reversed() {
            switch block {
            case .item(let item): if ids.contains(item.id) { kept.append(block) }
            case .header(let header):
                // 分组的今天里「今晚」后面跟的是组标题；别的标题后面要直接有行。
                switch (kept.last, header.style) {
                case (.item?, _), (.header?, .evening): kept.append(block)
                default: break
                }
            }
        }
        out.blocks = kept.reversed()
        return out
    }

    /// 搜索结果的一条：任务、项目、笔记印得和列表里一样，领域、分组、标签只有名字。
    public struct Hit {
        let title: String
        let kind: String
        let task: TaskRow?
        let isLogged: Bool

        public init(title: String, kind: String, isLogged: Bool, task: TaskRow?) {
            self.title = title
            self.kind = kind
            self.task = task
            self.isLogged = isLogged
        }
    }

    public static func search(title: String, hits: [Hit], today: LocalDay, tagTitles: [String: String], filter: String?,
                              checklist: (TaskID) -> [ChecklistItem]) -> PrintDocument {
        var document = PrintDocument(title: title, icon: nil, today: today, blocks: hits.enumerated().map { i, hit in
            guard let task = hit.task else {
                return .item(Item(row: .init(id: "hit:\(i)", title: hit.title), glyph: .list(hit.kind == "area" ? .area : nil)))
            }
            // 和标签页一样：写所属的项目，以后开始的写开始日；日志里的和日志一样，写完成日（N34c）。
            var row = TaskListModel.Row(task, view: hit.isLogged ? .logbook : .tag(""), today: today)
            row.tagTitles = task.tagIDs.compactMap { tagTitles[$0] }
            return .item(Item(task, row: row, today: today, checklist: checklist))
        })
        if let filter { document.details = [.filter(L10n.format("card.tags_spoken", filter))] }
        return document
    }
}

public extension TaskListController {
    /// 列表里没有可打印的行（N35）：分组标题、「显示…」开关、还没打字的新任务不算。
    var hasNoRowsToPrint: Bool { !modelForApp.rows.contains { $0.kind == .task && !TaskListModel.isPendingID($0.id) } }

    /// 当前列表要打印的内容；`listTags`：项目、领域自己的标签。先调用 `commitDraft()`。
    func printDocument(title: String, listTags: [String]) throws -> PrintDocument? {
        guard let store, let view = currentView else { return nil }
        let (result, tagTitles) = try loadPage(view, store: store)
        let folded = result.sections.filter { TaskListModel.folds($0, in: view) }.map(\.id)
        let model = TaskListModel(result: result, today: store.today, tagTitles: tagTitles, expandedGroups: expandedGroups.union(folded))
        let tasks = Dictionary(result.rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let progress = Self.progress(store: store, result: result)
        let checklist = { (id: TaskID) in (try? (store as? ListOrganizing)?.checklist(of: id)) ?? [] }
        var document = PrintDocument(title: title, icon: ListIcon(view), today: store.today, blocks: [])
        // 已归档的项没有标题，屏幕上靠「隐藏已归档的…」那一行和上面的分组隔开；纸上没有开关，写「日志」。
        let firstLogged = view == .loggedProjects ? nil : model.rows.first { $0.kind == .task && $0.section == .logged }?.id
        document.blocks = model.rows.flatMap { row -> [PrintDocument.Block] in
            switch row.kind {
            case .header:
                var header = PrintDocument.Header(style: SectionHeaderView.style(for: row.section, title: row.title, today: store.today, view: view))
                switch row.section {
                case .heading: header.isHeading = true
                case .container(.project, let id, _), .eveningGroup(.project, let id, _): header.progress = progress[id]?.fraction ?? 0
                default: break
                }
                return [.header(header)]
            case .task:
                guard let task = tasks[row.id] else { return [] }
                let item = PrintDocument.Block.item(.init(task, row: row, today: store.today, checklist: checklist))
                return row.id == firstLogged ? [.header(.init(style: .list(.logbook, L10n["view.logbook"]))), item] : [item]
            // 日历事件（N45）、Jira 工单（N51）不打印：这份文档是重新查出来的，本来就没有这些行。
            case .more, .notice, .toggle, .logNow, .event, .jira: return []
            }
        }
        if case .project(let id) = view {
            guard let project = try (store as? TaskReading)?.task(id) else { return document }
            document.notes = project.notes
            document.glyph = PrintDocument.Item(project, row: .init(project, view: view, today: store.today), today: store.today,
                                                checklist: { _ in [] }).glyph
            if let (symbol, text) = ProjectHeaderFields.whenText(project.when, today: store.today) {
                document.details.append(.when(symbol, text, reminder: project.status == .open ? project.reminderTime : nil))
            }
            if let day = project.deadline {
                document.details.append(.deadline(.init(text: ProjectHeaderFields.deadlineDate(day, today: store.today), isDue: day <= store.today)))
            }
        }
        if !listTags.isEmpty { document.details.append(.tags(listTags)) }
        let filterNames = header.selectedTags.compactMap { tagTitles[$0] }
        if !filterNames.isEmpty {
            document.details.append(.filter(L10n.format("card.tags_spoken", filterNames.joined(separator: " + "))))
        }
        return document
    }
}
