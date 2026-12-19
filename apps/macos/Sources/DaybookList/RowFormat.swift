// 行与分组标题上的文字。规则（今天到期、已过期、明天、按月）在这里集中，便于测试；
// 文案先写中文，B4 的资源键接入后替换成本地化查找。

import DaybookStore
import Foundation

public enum RowFormat {
    public struct Deadline: Equatable, Sendable {
        public let text: String
        /// 今天到期或已过期：整段用 `--deadline-text`，并且文字里写明（ui-design.md §9 第 4 条）。
        public let isDue: Bool
    }

    private static let weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    public static func deadline(_ day: LocalDay, today: LocalDay) -> Deadline {
        if day < today { return Deadline(text: "已过期 \(monthDay(day))", isDue: true) }
        if day == today { return Deadline(text: "今天到期", isDue: true) }
        if day <= today.adding(days: 6) { return Deadline(text: weekdays[day.weekday - 1], isDue: false) }
        return Deadline(text: monthDay(day), isDue: false)
    }

    public static func title(of section: TaskSection.Kind, today: LocalDay) -> String {
        switch section {
        case .plain: ""
        case .evening: "今晚"
        case .day(let day) where day == today.adding(days: 1): "明天"
        case .day(let day): "\(monthDay(day)) \(weekdays[day.weekday - 1])"
        case .month(let first) where first.year == today.year: "\(first.month)月"
        case .month(let first): "\(first.year)年\(first.month)月"
        case .closedOn(let day) where day == today: "今天"
        case .closedOn(let day): monthDay(day)
        case .heading(_, let title): title
        }
    }

    static func monthDay(_ day: LocalDay) -> String { "\(day.month)月\(day.day)日" }
}
