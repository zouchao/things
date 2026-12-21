// RepeatPicker（Things 的 Repeat 对话框，I4）的纯 Swift 部分：编辑状态 ↔ 规则文本、顶部的实时描述、
// 截止日说明行、预览文案。
// - 第一项选择：「完成后」或每天 / 每周 / 每月 / 每年（Things 一样）。
// - 每周、每月、每年下面是一列日期规则，＋ 加一条、– 去掉一条：周一…周五、每月第三个周二、
//   每月最后一个工作日、每年 3月15日。规则文本每条一行，核心取并集（数字日合在一行）。
// - 结束：永不 / 于某天 / 重复 N 次后（次数是 C1 已有的，放在结束日之后）；只用于固定日程。
// - 「添加截止日期」+「提前 N 天」：重复日是截止日，提前这么多天出现；只用于固定日程。
// 预览的日期由核心算（CoreTaskStore.repeatPreview，与实际生成同一个纯函数），这里只排版。

import DaybookStore
import Foundation

/// 任务行的重复样式（§5.1）。
public enum RepeatStyle: Equatable, Sendable {
    /// 尚未生成的期次：虚线框。
    case forecast
    /// 已生成的副本：实线框。
    case copy
    /// 模板：标题前蓝色的循环箭头（Things）。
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

    /// `LocalDay.weekday`（1 = 周日）对应的星期几。
    init(_ day: LocalDay) { self = Self(rawValue: (day.weekday + 5) % 7) ?? .monday }

    /// 全称（「周一」「Monday」），描述和日期规则行用。
    public var name: String { L10n["repeat.weekday.\(code)"] }

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public struct RepeatPickerModel: Equatable, Sendable {
    /// 第一项选择（Things 的 Repeat 弹出菜单）。
    public enum Kind: String, CaseIterable, Sendable {
        case afterCompletion = "after_completion", daily, weekly, monthly, yearly

        public var title: String { L10n["repeat.kind.\(rawValue)"] }
    }

    /// 完成后模式的单位（「完成后 [1] [周]」）。
    public enum Unit: String, CaseIterable, Sendable { case day, week, month, year }

    /// 「第三个 [周二]」的后半：天、工作日、周末日、某个星期几。
    public enum DayKind: Hashable, Sendable, CaseIterable {
        case day, workday, weekendDay
        case weekday(RepeatWeekday)

        public static var allCases: [DayKind] { [.day, .workday, .weekendDay] + RepeatWeekday.allCases.map(DayKind.weekday) }

        public var title: String {
            switch self {
            case .day: L10n["repeat.daykind.day"]
            case .workday: L10n["repeat.daykind.workday"]
            case .weekendDay: L10n["repeat.daykind.weekend_day"]
            case .weekday(let wd): wd.name
            }
        }
    }

    /// 日期规则列表的一行。
    public indirect enum DayRule: Hashable, Sendable {
        /// 每周的某一天。
        case weekday(RepeatWeekday)
        /// 每月第 N 天；-1 = 最后一天。
        case monthDay(Int)
        /// 每月第 N 个（-1 = 最后一个）天 / 工作日 / 周末日 / 星期几。
        case nth(Int, DayKind)
        /// 每年某月的某天（里面是 monthDay 或 nth）。
        case yearDay(month: Int, DayRule)
    }

    public enum End: Equatable, Sendable {
        case never
        case until(LocalDay)
        case count(Int)
    }

    /// 结束的三种选择，顺序就是弹出菜单的顺序：结束日在次数前面（Things 只有结束日）。
    public enum EndChoice: CaseIterable, Sendable { case never, onDate, afterCount }

    public var kind: Kind = .weekly {
        didSet { if kind != oldValue { dayRules = Self.defaultRules(kind, today: today) } }
    }
    public var interval = 1
    /// 只用于完成后模式。
    public var afterUnit: Unit = .week
    /// 只用于每周、每月、每年；至少一条。
    public var dayRules: [DayRule]
    public var end: End = .never
    /// 「添加截止日期」：重复日是截止日。
    public var addsDeadline = false
    /// 「提前 N 天」出现（0…365）。
    public var leadDays = 0
    /// 副本的提醒时刻 `HH:MM`。
    public var reminderTime: String?
    public var anchor: LocalDay?
    public let today: LocalDay

    public init(today: LocalDay) {
        self.today = today
        dayRules = Self.defaultRules(.weekly, today: today)
    }

    static func defaultRules(_ kind: Kind, today: LocalDay) -> [DayRule] {
        switch kind {
        case .weekly: [.weekday(RepeatWeekday(today))]
        case .monthly: [.monthDay(today.day)]
        case .yearly: [.yearDay(month: today.month, .monthDay(today.day))]
        case .afterCompletion, .daily: []
        }
    }

    public var showsDayRules: Bool { [.weekly, .monthly, .yearly].contains(kind) }
    /// 结束日、截止日只用于固定日程（Things：「after completion」没有这些选项）。
    public var showsEnd: Bool { kind != .afterCompletion }
    public var showsDeadline: Bool { kind != .afterCompletion }
    public var canRemoveDayRule: Bool { dayRules.count > 1 }

    /// ＋：在第 `index` 条后面加一条同类的「下一个」（周一 → 周二，第三个周二 → 第四个周二，15 日 → 16 日）。
    public mutating func addDayRule(after index: Int) {
        guard showsDayRules else { return }
        let i = min(max(index, 0), dayRules.count - 1)
        let base = dayRules.isEmpty ? Self.defaultRules(kind, today: today)[0] : dayRules[i]
        dayRules.insert(Self.next(after: base), at: dayRules.isEmpty ? 0 : i + 1)
    }

    /// –：去掉一条；只剩一条时不能去掉。
    public mutating func removeDayRule(at index: Int) {
        guard canRemoveDayRule, dayRules.indices.contains(index) else { return }
        dayRules.remove(at: index)
    }

    static func next(after rule: DayRule) -> DayRule {
        switch rule {
        case .weekday(let wd): .weekday(RepeatWeekday(rawValue: (wd.rawValue + 1) % 7)!)
        case .monthDay(let d): .monthDay(d == -1 || d >= 31 ? 1 : d + 1)
        case .nth(let n, let k): .nth(n == -1 || n >= 5 ? 1 : n + 1, k)
        case .yearDay(let m, let inner): .yearDay(month: m % 12 + 1, inner)
        }
    }

    // MARK: 规则文本

    /// 编辑已有规则：`setting.rule` 不含 UNTIL / COUNT，结束条件另传（核心把它们存在单独的列里）。
    public init(today: LocalDay, setting: RepeatSetting, until: LocalDay?, count: Int?) {
        self.init(today: today)
        anchor = setting.anchor
        reminderTime = setting.reminderTime
        addsDeadline = setting.leadDays != nil
        leadDays = setting.leadDays ?? 0
        var freq = "WEEKLY"
        var rules: [DayRule] = []
        for line in setting.rule.split(separator: "\n") {
            var parts: [String: String] = [:]
            for part in line.split(separator: ";") {
                let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { parts[kv[0]] = kv[1] }
            }
            freq = parts["FREQ"] ?? freq
            interval = parts["INTERVAL"].flatMap(Int.init) ?? interval
            if let u = parts["UNTIL"], let day = Self.parseUntil(u) { end = .until(day) }
            if let c = parts["COUNT"].flatMap(Int.init) { end = .count(c) }
            rules += Self.dayRules(freq: freq, parts)
        }
        let byFreq: [String: Kind] = ["DAILY": .daily, "WEEKLY": .weekly, "MONTHLY": .monthly, "YEARLY": .yearly]
        if setting.mode == .afterCompletion {
            kind = .afterCompletion
            afterUnit = ["DAILY": .day, "WEEKLY": .week, "MONTHLY": .month, "YEARLY": .year][freq] ?? .week
        } else {
            kind = byFreq[freq] ?? .weekly
            // 没写 BY* 的规则按锚点算：编辑时显示成锚点那一天。
            let start = setting.anchor ?? today
            dayRules = rules.isEmpty ? Self.defaultRules(kind, today: start) : rules
        }
        if let until { end = .until(until) }
        if let count { end = .count(count) }
    }

    private static func dayRules(freq: String, _ parts: [String: String]) -> [DayRule] {
        let byday = parts["BYDAY"].map { $0.split(separator: ",").map(String.init) } ?? []
        let monthDays = parts["BYMONTHDAY"].map { $0.split(separator: ",").compactMap { Int($0) } } ?? []
        let setpos = parts["BYSETPOS"].flatMap(Int.init)
        let plain = byday.compactMap(RepeatWeekday.init(code:))
        func inMonth() -> [DayRule] {
            if let setpos {
                let set = Set(plain)
                let kind: DayKind = set == Self.workdays ? .workday : set == [.saturday, .sunday] ? .weekendDay
                    : .weekday(plain.first ?? .monday)
                return [.nth(setpos, kind)]
            }
            let nth: [DayRule] = byday.compactMap { item in
                guard let wd = RepeatWeekday(code: String(item.suffix(2))), let n = Int(item.dropLast(2)) else { return nil }
                return .nth(n, .weekday(wd))
            }
            return nth + monthDays.map(DayRule.monthDay)
        }
        switch freq {
        case "WEEKLY": return plain.map(DayRule.weekday)
        case "MONTHLY": return inMonth()
        case "YEARLY":
            guard let month = parts["BYMONTH"].flatMap(Int.init) else { return [] }
            return inMonth().map { .yearDay(month: month, $0) }
        default: return []
        }
    }

    private static func parseUntil(_ s: String) -> LocalDay? {
        let digits = s.prefix(8)
        guard digits.count == 8, let y = Int(digits.prefix(4)), let m = Int(digits.dropFirst(4).prefix(2)),
              let d = Int(digits.suffix(2)) else { return LocalDay(s) }
        return LocalDay(year: y, month: m, day: d)
    }

    static let workdays: Set<RepeatWeekday> = [.monday, .tuesday, .wednesday, .thursday, .friday]

    /// 交给核心的设置。
    public var setting: RepeatSetting {
        let freq: String = switch kind {
        case .afterCompletion: ["day": "DAILY", "week": "WEEKLY", "month": "MONTHLY", "year": "YEARLY"][afterUnit.rawValue]!
        case .daily: "DAILY"
        case .weekly: "WEEKLY"
        case .monthly: "MONTHLY"
        case .yearly: "YEARLY"
        }
        var head = "FREQ=\(freq)"
        if interval > 1 { head += ";INTERVAL=\(interval)" }
        var lines = kind == .afterCompletion || kind == .daily ? [""] : bodies
        if lines.isEmpty { lines = [""] }
        let tail: String = switch (kind, end) {
        case (.afterCompletion, _), (_, .never): ""
        case (_, .until(let d)): String(format: ";UNTIL=%04d%02d%02d", d.year, d.month, d.day)
        case (_, .count(let n)): ";COUNT=\(n)"
        }
        let rule = lines.map { head + $0 + tail }.joined(separator: "\n")
        let schedule = kind != .afterCompletion
        return RepeatSetting(mode: schedule ? .schedule : .afterCompletion, rule: rule, anchor: anchor,
                             leadDays: schedule && addsDeadline ? leadDays : nil, reminderTime: reminderTime)
    }

    /// 日期规则各自的 BY* 部分（以 `;` 开头）。每周的几天合成一行；每月（每年同一个月）的数字日合成一行。
    private var bodies: [String] {
        if kind == .weekly {
            let days = Set(dayRules.compactMap { if case .weekday(let wd) = $0 { wd } else { nil } })
            return days.isEmpty ? [] : [";BYDAY=" + days.sorted().map(\.code).joined(separator: ",")]
        }
        var out: [String] = []
        var monthDays: [String: [Int]] = [:]
        var monthDayLine: [String: Int] = [:]
        func add(_ prefix: String, _ rule: DayRule) {
            switch rule {
            case .monthDay(let d):
                addDay(prefix, d)
            case .nth(let n, .day):
                addDay(prefix, n)
            case .nth(let n, .weekday(let wd)):
                out.append(prefix + ";BYDAY=\(n)\(wd.code)")
            case .nth(let n, .workday):
                out.append(prefix + ";BYDAY=MO,TU,WE,TH,FR;BYSETPOS=\(n)")
            case .nth(let n, .weekendDay):
                out.append(prefix + ";BYDAY=SA,SU;BYSETPOS=\(n)")
            case .weekday, .yearDay:
                break
            }
        }
        func addDay(_ prefix: String, _ d: Int) {
            if monthDayLine[prefix] == nil {
                monthDayLine[prefix] = out.count
                out.append("")
            }
            if !(monthDays[prefix] ?? []).contains(d) { monthDays[prefix, default: []].append(d) }
        }
        for rule in dayRules {
            switch (kind, rule) {
            case (.monthly, _): add("", rule)
            case (.yearly, .yearDay(let m, let inner)): add(";BYMONTH=\(m)", inner)
            default: break
            }
        }
        for (prefix, line) in monthDayLine {
            out[line] = prefix + ";BYMONTHDAY=" + (monthDays[prefix] ?? []).map(String.init).joined(separator: ",")
        }
        return out
    }

    // MARK: 文案

    public static let ordinalChoices = [1, 2, 3, 4, 5, -1]
    /// 「15 日」「15th」。
    static func ordinalDay(_ d: Int) -> String {
        let suffix = (11...13).contains(d % 100) ? "th" : ["th", "st", "nd", "rd"][d % 10 < 4 ? d % 10 : 0]
        return L10n.format("repeat.ordinal_day", d, suffix)
    }
    public static func ordinalTitle(_ n: Int) -> String { L10n["repeat.ordinal_word.\(n)"] }
    public static func monthDayTitle(_ d: Int) -> String { d == -1 ? L10n["repeat.last_day_option"] : L10n.format("repeat.month_day", d) }
    public static func monthTitle(_ m: Int) -> String { L10n.format("date.month", m) }
    /// 描述里的月份（「3月」「March」）。
    static func monthName(_ m: Int) -> String { L10n["repeat.month_name.\(m)"] }

    private func ruleText(_ rule: DayRule) -> String {
        switch rule {
        case .weekday(let wd): wd.name
        case .monthDay(-1), .nth(-1, .day): L10n["repeat.last_day"]
        case .monthDay(let d), .nth(let d, .day): L10n.format("repeat.month_day", d)
        case .nth(let n, let k): L10n.format("repeat.nth", Self.ordinalTitle(n), k.title)
        case .yearDay(let m, .monthDay(let d)) where d > 0: L10n.format("repeat.year_day", Self.monthName(m), d)
        case .yearDay(let m, let inner): L10n.format("repeat.year_rule", Self.monthTitle(m), ruleText(inner))
        }
    }

    /// 顶部的实时描述（Things：「每月第三个周二」「Every month on the third Tuesday」）。
    public var summary: String {
        let base: String
        switch kind {
        case .afterCompletion:
            let unit = L10n[interval == 1 ? "repeat.unit_one.\(afterUnit.rawValue)" : "repeat.unit.\(afterUnit.rawValue)"]
            return L10n.format("repeat.summary.after", interval, unit)
        case .daily:
            base = interval == 1 ? L10n["repeat.every_day"] : L10n.format("repeat.every_n_day", interval)
        case .weekly, .monthly, .yearly:
            let unit = ["weekly": "week", "monthly": "month", "yearly": "year"][kind.rawValue]!
            let days = Set(dayRules.compactMap { if case .weekday(let wd) = $0 { wd } else { nil } })
            var list = kind == .weekly && days == Self.workdays && dayRules.count == 5 ? L10n["repeat.workdays"]
                : dayRules.map(ruleText).joined(separator: L10n["repeat.list_separator"])
            // 中文：「每月第三个周二」紧挨着，「每月 15 日」数字前空一格。
            if list.first?.isNumber == true { list = L10n.format("repeat.before_number", list) }
            base = interval == 1 ? L10n.format("repeat.summary.every_\(unit)", list)
                : L10n.format("repeat.summary.every_n_\(unit)", interval, list)
        }
        switch end {
        case .never: return base
        case .until(let d): return L10n.format("repeat.summary.until", base, L10n.format("date.full", d.year, d.month, d.day))
        case .count(let n): return L10n.format("repeat.summary.count", base, n)
        }
    }

    /// 截止日的说明行（Things 的例子：每月 15 日、提前 5 天 → 10 日出现、15 日截止）。没勾时为 nil。
    public var deadlineExplanation: String? {
        guard showsDeadline, addsDeadline else { return nil }
        if leadDays == 0 { return L10n["repeat.deadline_same_day"] }
        if kind == .monthly, dayRules.count == 1, case .monthDay(let d) = dayRules[0], d > leadDays {
            return L10n.format("repeat.deadline_month_day", Self.ordinalDay(d), Self.ordinalDay(d - leadDays))
        }
        return L10n.format("repeat.deadline_lead", leadDays)
    }

    /// 预览：固定日程「接下来：…」（出现日，有截止日时写明）；完成后「今天完成 → 下次出现在 X」。
    public func previewText(_ items: [RepeatPreviewItem]) -> String {
        guard !items.isEmpty else { return L10n["repeat.preview_none"] }
        if kind == .afterCompletion {
            return L10n.format("repeat.preview_after", RowFormat.monthDay(items[0].appear))
        }
        let dates = items.map { item -> String in
            let appear = RowFormat.monthDay(item.appear)
            guard let deadline = item.deadline, deadline != item.appear || addsDeadline else { return appear }
            return L10n.format("repeat.preview_with_deadline", appear, RowFormat.monthDay(deadline))
        }
        return L10n.format("repeat.preview_next", dates.joined(separator: L10n["repeat.list_separator"]))
    }
}
