// ReminderPicker（ui-design.md §5.8，⇧⌘A）的纯 Swift 部分：时间输入（精确到分钟）的校验与规范化、
// 常用时刻按钮、没有计划日期时的标题提示（设置提醒会同时安排到今天）。
// 以及列表上方的未覆盖 / 错过提示文案（design.md §4.6：显示未覆盖数量与最早未覆盖时间）。

import DaybookStore
import Foundation

public struct ReminderPickerModel: Equatable, Sendable {
    /// 常用时刻（§5.8）。
    public static let presets = ["09:00", "12:00", "15:00", "18:00", "20:00"]

    /// 输入框里的时间；选中项的提醒时刻都相同时从它开始，否则为空。
    public var time: String
    /// 有选中项没有 When 日期：设置提醒会同时把它们安排到今天，标题要提示。
    public let schedulesForToday: Bool
    /// 有选中项已有提醒：显示「移除提醒」。
    public let canRemove: Bool

    public init(rows: [TaskRow]) {
        let times = Set(rows.map(\.reminderTime))
        time = times.count == 1 ? (times.first ?? nil) ?? "" : ""
        schedulesForToday = rows.contains { if case .on = $0.when { false } else { true } }
        canRemove = rows.contains { $0.reminderTime != nil }
    }

    public var title: String { L10n[schedulesForToday ? "reminder.picker.title_today" : "reminder.picker.title"] }

    /// `9:30` `0930` `2000` `9` → `HH:MM`；不合法返回 nil。只接受 ASCII 数字。
    public static func normalise(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || $0 == ":" }) else { return nil }
        let (h, m): (Int?, Int?)
        let parts = t.split(separator: ":", omittingEmptySubsequences: false)
        switch parts.count {
        case 2 where parts[1].count == 2 && (1...2).contains(parts[0].count): (h, m) = (Int(parts[0]), Int(parts[1]))
        case 1 where t.count <= 2: (h, m) = (Int(t), 0)
        case 1 where t.count == 3 || t.count == 4: (h, m) = (Int(t.dropLast(2)), Int(t.suffix(2)))
        default: return nil
        }
        guard let h, let m, (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return String(format: "%02d:%02d", h, m)
    }
}

/// 「N 个提醒未能交给系统，最早 X」与错过汇总。时刻是本地墙钟 `YYYY-MM-DDTHH:MM`。
public enum ReminderBannerText {
    public static func uncovered(count: Int, earliest: String?, today: LocalDay) -> String? {
        guard count > 0 else { return nil }
        return L10n.format("reminder.banner.uncovered", count, when(earliest, today: today))
    }

    public static func missed(count: Int, earliest: String?, today: LocalDay) -> String? {
        guard count > 0 else { return nil }
        return L10n.format("reminder.banner.missed", count, when(earliest, today: today))
    }

    /// 今天 / 明天 / 月日，加 HH:MM。
    public static func when(_ fire: String?, today: LocalDay) -> String {
        guard let fire, let t = fire.split(separator: "T").last, let day = LocalDay(String(fire.prefix(10))) else { return "" }
        let date = day == today ? L10n["section.today"]
            : day == today.adding(days: 1) ? L10n["section.tomorrow"] : RowFormat.monthDay(day)
        return "\(date) \(t)"
    }
}
