// N42：把核心算好的一页列表裁成小组件的内容。规则只有三条：
// 1. 顺序和成员完全跟核心（含标签筛选），小组件不自己排序、不自己判断谁属于今天。
// 2. 尺寸决定画几行、要不要所属副标题（Things：中尺寸不显示列表名，2023-12-19 起是设计如此）。
// 3. 计数是整页的，不是画出来的那几行；粉色圆圈里的是今天到期或已过期的未完成项。

import ErrandCommands
import ErrandList
import ErrandStore
import Foundation

/// 小组件要的数据源：查询 + 列表页（标签筛选）+ 标签表。CoreTaskStore 就是它。
public typealias WidgetStore = TaskStore & ListOrganizing

public enum WidgetContentBuilder {
    @MainActor
    public static func build(_ selection: WidgetSelection, size: WidgetSize, store: WidgetStore) throws -> WidgetContent {
        let today = store.today
        let page = try store.page(selection.view, filter: ListFilter(tags: selection.tag.map { [$0] } ?? []))
        var rows: [WidgetContent.Row] = []
        var total = 0
        var due = 0
        let limit = size.rowLimit(dayGrouped: selection.view == .upcoming || selection.view == .deadlines)
        for section in page.result.sections {
            for row in section.rows {
                total += 1
                if let deadline = row.deadline, deadline <= today, row.status == .open { due += 1 }
                guard rows.count < limit else { continue }
                rows.append(self.row(row, section: section.kind, view: selection.view, size: size, today: today))
            }
        }
        return WidgetContent(state: total == 0 ? .empty : .ready,
                             title: title(selection.view, store: store, today: today),
                             icon: icon(selection.view), rows: rows, totalCount: total, dueTodayCount: due,
                             selection: selection, size: size)
    }

    @MainActor
    private static func row(_ row: TaskRow, section: TaskSection.Kind, view: ViewID, size: WidgetSize,
                            today: LocalDay) -> WidgetContent.Row {
        WidgetContent.Row(
            id: row.id,
            title: row.title,
            subtitle: size.showsSubtitles ? row.containerTitle : nil,
            badge: badge(row, view: view),
            dayPrefix: dayPrefix(section, today: today),
            deadline: row.deadline.map { deadline($0, today: today) },
            isProject: row.isProject,
            progress: row.projectProgress?.fraction,
            openCount: row.projectProgress?.open,
            checklist: row.checklist.map { "\($0.done)/\($0.total)" },
            isCompleted: row.status != .open)
    }

    /// 小组件右边的截止日：和列表同一个口径（今天到期、已过期是红的），但写得更短
    /// （Things 的小组件写「today」「1d left」「4d left」，不写整句）。
    static func deadline(_ day: LocalDay, today: LocalDay) -> WidgetDeadline {
        let days = today.days(until: day)
        let text: String
        switch days {
        case ..<0: text = L10n.format("widget.days_overdue", -days)
        case 0: text = L10n["sidebar.deadline_today"]
        case 1: text = L10n["widget.day_left"]
        default: text = L10n.format("widget.days_left", days)
        }
        return WidgetDeadline(text: text, urgent: days <= 0)
    }

    /// 今晚的月亮在哪儿都画（Things 的今天小组件里也有）；黄星只在非今天的列表里。
    private static func badge(_ row: TaskRow, view: ViewID) -> WidgetBadge {
        if let repeatBadge = row.repeatBadge { return repeatBadge.isCopy ? .repeatCopy : .repeatTemplate }
        if row.isEveningToday { return .evening }
        if view != .today && row.isInToday { return .today }
        return .none
    }

    /// 按时间分组的列表在行首写日期（Things 的计划小组件：「Wed Prepare interview questions」）。
    /// 按领域、项目、分组标题分组的不写：那是所属，大尺寸放在标题下面。
    private static func dayPrefix(_ section: TaskSection.Kind, today: LocalDay) -> String? {
        switch section {
        case .day(let day): RowFormat.dateChip(day, today: today)
        case .month, .overdue, .year: RowFormat.plainTitle(of: section, today: today)
        default: nil
        }
    }

    /// 项目、领域、标签的名字在库里；别的列表用它们自己的名字。
    @MainActor
    static func title(_ view: ViewID, store: WidgetStore, today: LocalDay) -> String {
        switch view {
        case .project(let id):
            let sidebar = try? store.sidebar()
            return (sidebar?.projects ?? []).first { $0.id == id }?.title
                ?? (sidebar?.laterProjects ?? []).first { $0.id == id }?.title
                ?? fallbackTitle(view)
        case .area(let id):
            return ((try? store.sidebar())?.areas ?? []).first { $0.id == id }?.title ?? fallbackTitle(view)
        case .tag(let id):
            return ((try? store.tags()) ?? []).first { $0.id == id }?.title ?? fallbackTitle(view)
        default:
            return RowFormat.listTitle(view, today: today)
        }
    }

    /// 读不到库时也要有个标题：内置列表的名字照常，项目、领域、标签只能写种类。
    static func fallbackTitle(_ view: ViewID) -> String {
        RowFormat.listTitle(view, today: LocalDay.today())
    }

    static func icon(_ view: ViewID) -> WidgetIcon {
        ListIcon(view).map(WidgetIcon.list) ?? .tag
    }
}
