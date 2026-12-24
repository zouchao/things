// 列表上方的未覆盖 / 错过提醒的提示文案（design.md §4.6：显示未覆盖数量与最早未覆盖时间）。

import ErrandStore
import Foundation

/// 「<原因>，N 个提醒……，最早 X」与错过汇总。`reason` 是 ReminderGap 的原始值（permission_off、not_asked、rejected）。
/// 时刻是本地墙钟 `YYYY-MM-DDTHH:MM`。
public enum ReminderBannerText {
    public static func uncovered(count: Int, earliest: String?, reason: String, today: LocalDay) -> String? {
        guard count > 0 else { return nil }
        return L10n.format("reminder.banner.uncovered.\(reason)", count, when(earliest, today: today))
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
