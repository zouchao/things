// 行与分组标题上的文字。规则（今天到期、已过期、明天、按月）在这里集中，便于测试；
// 文案按资源键查 B4 的 Localizer（L10n）。

import DaybookStore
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

    public static func title(of section: TaskSection.Kind, today: LocalDay) -> String {
        switch section {
        case .plain: ""
        case .evening: L10n["section.evening"]
        case .day(let day) where day == today.adding(days: 1): L10n["section.tomorrow"]
        case .day(let day): "\(monthDay(day)) \(weekday(day))"
        case .month(let first) where first.year == today.year: L10n.format("date.month", first.month)
        case .month(let first): L10n.format("date.year_month", first.year, first.month)
        case .closedOn(let day) where day == today: L10n["section.today"]
        case .closedOn(let day): monthDay(day)
        case .heading(_, let title): title
        }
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
