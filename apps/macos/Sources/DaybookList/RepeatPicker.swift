// RepeatPicker（ui-design.md §5.7，⇧⌘R）的纯 Swift 部分：编辑状态 ↔ 规则文本、规则描述、预览文案。
// 预览的日期由核心算（CoreTaskStore.repeatPreview，与实际生成同一个纯函数），这里只排版。

import DaybookStore
import Foundation

/// 任务行的重复样式（§5.1）。
public enum RepeatStyle: Equatable, Sendable {
    /// 尚未生成的期次：虚线框。
    case forecast
    /// 已生成的副本：实线框。
    case copy
    /// 模板：循环箭头。
    case template

    init(_ badge: RepeatBadge) {
        switch badge {
        case .forecast: self = .forecast
        case .copy: self = .copy
        case .template: self = .template
        }
    }
}

public enum RepeatWeekday: Int, CaseIterable, Sendable, Comparable {
    case monday = 0, tuesday, wednesday, thursday, friday, saturday, sunday

    var code: String { ["MO", "TU", "WE", "TH", "FR", "SA", "SU"][rawValue] }
    /// `date.weekday.N` 的 N：1 = 周日 … 7 = 周六。
    var weekdayKey: Int { rawValue == 6 ? 1 : rawValue + 2 }

    init?(code: String) {
        guard let n = ["MO", "TU", "WE", "TH", "FR", "SA", "SU"].firstIndex(of: code) else { return nil }
        self.init(rawValue: n)
    }

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public struct RepeatPickerModel: Equatable, Sendable {
    public enum Unit: String, CaseIterable, Sendable { case day, week, month, year }

    /// 「按日程 + 月」的哪一天。
    public enum MonthDay: Equatable, Sendable {
        case day(Int)
        case last
        /// 第 N 个星期几；-1 = 最后一个。
        case weekday(ordinal: Int, RepeatWeekday)
    }

    public enum End: Equatable, Sendable {
        case never
        case until(LocalDay)
        case count(Int)
    }

    public var mode: RepeatMode = .schedule
    public var interval = 1
    public var unit: Unit = .week
    /// 只用于「按日程 + 周」；空 = 锚点所在的星期几。
    public var weekdays: Set<RepeatWeekday> = []
    public var monthDay: MonthDay
    public var end: End = .never
    /// 只用于固定日程；nil = 不设截止日。
    public var leadDays: Int?
    public var anchor: LocalDay?

    public init(today: LocalDay) {
        monthDay = .day(today.day)
        let weekday = RepeatWeekday(rawValue: (today.weekday + 5) % 7) ?? .monday
        weekdays = [weekday]
    }

    /// 编辑已有规则：`setting.rule` 不含 UNTIL / COUNT，结束条件另传（核心把它们存在单独的列里）。
    public init(today: LocalDay, setting: RepeatSetting, until: LocalDay?, count: Int?) {
        self.init(today: today)
        mode = setting.mode
        leadDays = setting.leadDays
        anchor = setting.anchor
        var byday: [String] = []
        var bymonthday: [Int] = []
        for part in setting.rule.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "FREQ": unit = ["DAILY": .day, "WEEKLY": .week, "MONTHLY": .month, "YEARLY": .year][kv[1]] ?? .week
            case "INTERVAL": interval = Int(kv[1]) ?? 1
            case "BYDAY": byday = kv[1].split(separator: ",").map(String.init)
            case "BYMONTHDAY": bymonthday = kv[1].split(separator: ",").compactMap { Int($0) }
            case "UNTIL": end = Self.parseUntil(kv[1]).map(End.until) ?? .never
            case "COUNT": end = Int(kv[1]).map(End.count) ?? .never
            default: break
            }
        }
        if unit == .week, !byday.isEmpty { weekdays = Set(byday.compactMap(RepeatWeekday.init(code:))) }
        if unit == .month {
            if let first = byday.first, let wd = RepeatWeekday(code: String(first.suffix(2))), let n = Int(first.dropLast(2)) {
                monthDay = .weekday(ordinal: n, wd)
            } else if let d = bymonthday.first {
                monthDay = d == -1 ? .last : .day(d)
            }
        }
        if let until { end = .until(until) }
        if let count { end = .count(count) }
    }

    private static func parseUntil(_ s: String) -> LocalDay? {
        let digits = s.prefix(8)
        guard digits.count == 8, let y = Int(digits.prefix(4)), let m = Int(digits.dropFirst(4).prefix(2)),
              let d = Int(digits.suffix(2)) else { return LocalDay(s) }
        return LocalDay(year: y, month: m, day: d)
    }

    /// 交给核心的设置。
    public var setting: RepeatSetting {
        var parts = ["FREQ=\(["day": "DAILY", "week": "WEEKLY", "month": "MONTHLY", "year": "YEARLY"][unit.rawValue]!)"]
        if interval > 1 { parts.append("INTERVAL=\(interval)") }
        if mode == .schedule {
            switch unit {
            case .week where !weekdays.isEmpty:
                parts.append("BYDAY=" + weekdays.sorted().map(\.code).joined(separator: ","))
            case .month:
                switch monthDay {
                case .day(let d): parts.append("BYMONTHDAY=\(d)")
                case .last: parts.append("BYMONTHDAY=-1")
                case .weekday(let n, let wd): parts.append("BYDAY=\(n)\(wd.code)")
                }
            default: break
            }
        }
        switch end {
        case .never: break
        case .until(let d): parts.append(String(format: "UNTIL=%04d%02d%02d", d.year, d.month, d.day))
        case .count(let n): parts.append("COUNT=\(n)")
        }
        return RepeatSetting(mode: mode, rule: parts.joined(separator: ";"), anchor: anchor,
                             leadDays: mode == .schedule ? leadDays : nil)
    }

    private func weekdayName(_ wd: RepeatWeekday) -> String { L10n["date.weekday.\(wd.weekdayKey)"] }

    /// 规则的描述（「每周一、周三」）。
    public var summary: String {
        let every: String = interval == 1 ? L10n["repeat.every_\(unit.rawValue)"]
            : L10n.format("repeat.every_n_\(unit.rawValue)", interval)
        guard mode == .schedule else { return every }
        switch unit {
        case .week where !weekdays.isEmpty:
            let days = weekdays.sorted().map(weekdayName).joined(separator: L10n["repeat.list_separator"])
            return L10n.format("repeat.on_weekdays", every, days)
        case .month:
            let which: String = switch monthDay {
            case .day(let d): L10n.format("repeat.month_day", d)
            case .last: L10n["repeat.last_day"]
            case .weekday(-1, let wd): L10n.format("repeat.last_weekday", weekdayName(wd))
            case .weekday(let n, let wd): L10n.format("repeat.nth_weekday", n, weekdayName(wd))
            }
            return L10n.format("repeat.on_month_day", every, which)
        default:
            return every
        }
    }

    /// 预览：固定日程「接下来：…」（出现日，有截止日时写明）；完成后「今天完成 → 下次出现在 X」。
    public func previewText(_ items: [RepeatPreviewItem]) -> String {
        guard !items.isEmpty else { return L10n["repeat.preview_none"] }
        if mode == .afterCompletion {
            return L10n.format("repeat.preview_after", RowFormat.monthDay(items[0].appear))
        }
        let dates = items.map { item -> String in
            let appear = RowFormat.monthDay(item.appear)
            guard let deadline = item.deadline, deadline != item.appear || leadDays != nil else { return appear }
            return L10n.format("repeat.preview_with_deadline", appear, RowFormat.monthDay(deadline))
        }
        return L10n.format("repeat.preview_next", dates.joined(separator: L10n["repeat.list_separator"]))
    }
}
