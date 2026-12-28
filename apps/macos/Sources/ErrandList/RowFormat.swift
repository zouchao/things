// 行与分组标题上的文字。规则（今天到期、已过期、明天、按月）在这里集中，便于测试；
// 文案按资源键查 B4 的 Localizer（L10n）。

import ErrandCommands
import ErrandStore
import Foundation

public enum RowFormat {
    public struct Deadline: Equatable, Sendable {
        public let text: String
        /// 今天到期或已过期：整段用 `--deadline-text`，并且文字里写明（ui-design.md §9 第 4 条）。
        public let isDue: Bool
    }

    /// 1 = 周日 … 7 = 周六。
    private static func weekday(_ day: LocalDay) -> String { L10n["date.weekday.\(day.weekday)"] }

    public static func deadline(_ day: LocalDay, today: LocalDay) -> Deadline {
        if day < today { return Deadline(text: L10n.format("deadline.overdue", monthDay(day)), isDue: true) }
        if day == today { return Deadline(text: L10n["deadline.today"], isDue: true) }
        if day <= today.adding(days: 6) { return Deadline(text: weekday(day), isDue: false) }
        return Deadline(text: monthDay(day), isDue: false)
    }

    /// 侧边栏里项目的截止日能写成「还剩 N 天」的天数（L3）。Things 的 sidebar-deadlines-mac.png 里「4d left」旁边
    /// 是「5/16」「5/31」，截图看不出界限；取一周，和计划里逐日显示的天数一样。
    public static let sidebarDaysLeftLimit = 7

    /// 侧边栏项目行右边的截止日（L3，sidebar-deadlines-mac.png）：今天到期红字「今天」，已过期红字「已过 N 天」，
    /// 一周内灰字「还剩 N 天」，再往后灰色的短日期「5/16」。
    public static func sidebarDeadline(_ day: LocalDay, today: LocalDay) -> Deadline {
        let days = today.days(until: day)
        if days < 0 { return Deadline(text: L10n.format("sidebar.deadline_days_ago", -days), isDue: true) }
        if days == 0 { return Deadline(text: L10n["sidebar.deadline_today"], isDue: true) }
        if days <= sidebarDaysLeftLimit { return Deadline(text: L10n.format("sidebar.deadline_days_left", days), isDue: false) }
        return Deadline(text: monthDay(day), isDue: false)
    }

    /// 「有截止日期」（N17，deadlines-list-mac-user.png）行右边：到期、过期红字（「今天」「已过期 2 天」），
    /// 其余灰字「还剩 N 天」，和卡片截止日那一行后面的说法一样。
    public static func deadlineCountdown(_ day: LocalDay, today: LocalDay) -> Deadline {
        let days = today.days(until: day)
        return Deadline(text: days == 0 ? L10n["sidebar.deadline_today"] : daysLeft(until: day, today: today), isDue: days <= 0)
    }

    /// 标题都是普通粗体小字的列表（`plainTitle`）：「有截止日期」（N17，deadlines-list-mac-user.png）、
    /// 「已归档项目」（N34，logged-projects-mac.png）、日志（N34c，logbook-mac-months.png）。计划里的日子、月份是大号的。
    static func hasPlainTitles(_ view: ViewID?) -> Bool {
        switch view {
        case .deadlines, .loggedProjects, .logbook: true
        default: false
        }
    }

    /// 这些列表的分组标题（截图：「Today」「Tomorrow」「April」）：已过期、今天、明天，再往后一周内写星期
    /// （「Monday」），然后今年的月份写月名，别的年份写「2027年4月」，12 个月以后写年份。
    public static func plainTitle(of section: TaskSection.Kind, today: LocalDay) -> String {
        switch section {
        case .overdue: L10n["section.overdue"]
        case .day(let day) where day == today: L10n["section.today"]
        case .day(let day) where day > today.adding(days: 1):
            L10n["repeat.weekday.\(["SU", "MO", "TU", "WE", "TH", "FR", "SA"][day.weekday - 1])"]
        case .month(let first) where first.year == today.year: L10n["repeat.month_name.\(first.month)"]
        case .month(let first): L10n.format("section.month_year", L10n["repeat.month_name.\(first.month)"], first.year)
        case .year(let first): L10n.format("date.year", first.year)
        default: title(of: section, today: today)
        }
    }

    /// 列表自己的名字：窗口的大标题、读屏都用它。某一天的页（N34）是那一天，「Friday, Jan 1」「1月1日 周五」；
    /// 一年以后的写上年份。项目、领域、标签的名字在库里，这里只是种类（「项目」）。
    public static func listTitle(_ view: ViewID, today: LocalDay, in localizer: Localizer = L10n.current) -> String {
        switch view {
        case .day(let day):
            DateSuggestionText.longDate(day, key: day < today.adding(months: 12) ? "day_page.title" : "day_page.title_with_year",
                                        weekday: "repeat.weekday.\(["SU", "MO", "TU", "WE", "TH", "FR", "SA"][day.weekday - 1])", in: localizer)
        case .tomorrow, .deadlines, .repeating, .allProjects, .loggedProjects, .notes: localizer["jump.\(view)"]
        // 特殊列表（N44）：Things 只说「a special list」，没给名字，这个名字是 Errand 自己的。
        case .items: localizer["view.items"]
        default: localizer["view.\(view.description.split(separator: ":")[0])"]
        }
    }

    public static func title(of section: TaskSection.Kind, today: LocalDay) -> String {
        switch section {
        case .plain: ""
        case .evening: L10n["section.evening"]
        case .day(let day) where day == today.adding(days: 1): L10n["section.tomorrow"]
        case .day(let day): "\(monthDay(day)) \(weekday(day))"
        case .year(let first): L10n.format("date.year", first.year)
        case .overdue: L10n["section.overdue"]
        case .month(let first) where first.year == today.year: L10n.format("date.month", first.month)
        case .month(let first): L10n.format("date.year_month", first.year, first.month)
        case .closedOn(let day) where day == today: L10n["section.today"]
        case .closedOn: L10n["section.yesterday"]
        case .heading(_, let title): title
        case .container(_, _, let title), .eveningGroup(_, _, let title): title
        case .paused: L10n["section.paused"]
        // 领域页（N8）：和侧边栏的列表同名（Things 截图里就是「Upcoming」）。
        case .upcoming: L10n["view.upcoming"]
        case .someday: L10n["view.someday"]
        case .later, .logged, .activeProjects: ""
        }
    }

    /// 计划里某一天的标题（Things 的「19 Tomorrow」「20 Thursday」）：大号日子数字和后面的灰字。
    /// 明天写「明天」，其余写星期。
    public static func dayHeader(_ day: LocalDay, today: LocalDay) -> (number: String, detail: String) {
        ("\(day.day)", day == today.adding(days: 1) ? L10n["section.tomorrow"] : weekday(day))
    }

    /// 分组标题给读屏的说法：「12月20日，周日，没有任务」「明天，12月19日，2 项」「罗马度假，项目，3 项」。
    /// `title`：画出来的标题。
    public static func spokenHeader(of section: TaskSection.Kind, title drawn: String, today: LocalDay, count: Int) -> String {
        let name: String = switch section {
        case .day(let day) where day == today.adding(days: 1):
            L10n.format("section.spoken_pair", L10n["section.tomorrow"], monthDay(day))
        case .day(let day): L10n.format("section.spoken_pair", monthDay(day), weekday(day))
        case .container(.area, _, let title), .eveningGroup(.area, _, let title):
            L10n.format("section.spoken_pair", title, L10n["section.area"])
        case .container(.project, _, let title), .eveningGroup(.project, _, let title):
            L10n.format("section.spoken_pair", title, L10n["section.project"])
        default: drawn
        }
        let rows = count == 0 ? L10n["section.empty"] : L10n.format("section.count", count)
        return L10n.format("section.spoken_pair", name, rows)
    }

    /// 标题前的日期块（Things：「Thu」「Sep 2」）：一周内（明天起 6 天）写星期，今天写「今天」，其余（含已经过去的日子）月日。
    public static func dateChip(_ day: LocalDay, today: LocalDay) -> String {
        if day == today { return L10n["section.today"] }
        if day > today, day <= today.adding(days: 6) { return weekday(day) }
        return monthDay(day)
    }

    /// 日志、已归档项目里标题前的蓝字（N34c，Things 的「today」「Aug 13」「04/30/2024」）：今天、月日，别的年份写全。
    public static func closedDate(_ day: LocalDay, today: LocalDay) -> String {
        if day == today { return L10n["sidebar.deadline_today"] }
        return day.year == today.year ? DateSuggestionText.longDate(day, key: "row.closed_date") : deadlineDate(day)
    }

    static func monthDay(_ day: LocalDay) -> String { L10n.format("date.month_day", day.month, day.day) }

    /// 卡片日期行上的日期：「周二 11月11日」（Things 的「Tue, Nov 11」）。
    public static func cardDate(_ day: LocalDay) -> String { L10n.format("card.date", weekday(day), day.month, day.day) }

    /// 卡片截止日那一行后面的灰字：「还剩 17 天」「今天到期」「已过期 2 天」。
    public static func daysLeft(until deadline: LocalDay, today: LocalDay) -> String {
        let days = today.days(until: deadline)
        switch days {
        case ..<0: return L10n.format("card.days_overdue", -days)
        case 0: return L10n["card.due_today"]
        case 1: return L10n["card.day_left"]
        default: return L10n.format("card.days_left", days)
        }
    }
}
