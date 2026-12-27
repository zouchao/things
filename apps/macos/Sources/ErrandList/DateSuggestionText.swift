// When / 截止日输入框的建议行怎么写（I3，照 Things：move-and-dates-mac-detail.jpg、natural-language-mac-sheet.jpg）。
// 左边是识别出的结果，右边灰字是另一种写法：
// - 日期：左「周二 3月17日 2026」（Things「Tue, Mar 17, 2026」），右「127 天后」；
// - 相对的（10w、2个月后）：左「10 周后」，右「2027年2月26日 周五」；今天、明天、今晚的右边也是日期；
// - 带时间：左边跟着时间；截止日丢掉的时间在右边说明。

import ErrandCommands
import ErrandStore
import Foundation

public struct DateSuggestionText: Equatable, Sendable {
    public let title: String
    public let detail: String

    public init(_ c: DateCandidate, today: LocalDay) {
        let day: LocalDay? = if case .on(let d, _) = c.when { d } else { nil }
        var title: String
        // 年份只在不是今年时写（Things 的「Tue, Mar 17」「Tue, Jan 5, 2027」）。
        let key = { (base: String, d: LocalDay) in d.year == today.year ? "\(base)_this_year" : base }
        var detail = day.map { Self.longDate($0, key: key("date_field.date_detail", $0)) } ?? ""
        switch c.label {
        case .today: title = L10n["when.label.today"]
        case .tomorrow: title = L10n["section.tomorrow"]
        case .evening: title = L10n["when.label.evening"]
        case .someday: title = L10n["when.label.someday"]
        case .anytime: title = L10n["when.label.anytime"]
        case .offset(let count, let unit):
            title = count == 1 ? L10n["date_field.offset.\(unit)_one"] : L10n.format("date_field.offset.\(unit)", count)
        case .date:
            title = day.map { Self.longDate($0, key: key("date_field.date_title", $0)) } ?? ""
            detail = day.map { Self.inDays(today.days(until: $0)) } ?? ""
        }
        if let time = c.time { title = L10n.format("date_field.at_time", title, time) }
        if c.timeIgnored { detail = L10n.format("date_field.detail_join", detail, L10n["date_field.no_time"]) }
        self.title = title
        self.detail = detail
    }

    private static func inDays(_ n: Int) -> String {
        switch n {
        case 0: L10n["when.label.today"]
        case 1: L10n["date_field.in_one_day"]
        default: L10n.format("date_field.in_days", n)
        }
    }

    /// 资源里的模板：{weekday}（周二 / Tue）、{mon}（Mar）、{month}、{day}、{year}。
    /// `weekday`：星期几用哪个资源，不传是短的那一套。
    static func longDate(_ day: LocalDay, key: String, weekday: String? = nil, in localizer: Localizer = L10n.current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: localizer.chain.first ?? "en")
        let mon = f.shortMonthSymbols.indices.contains(day.month - 1) ? f.shortMonthSymbols[day.month - 1] : "\(day.month)"
        return localizer[key]
            .replacingOccurrences(of: "{weekday}", with: localizer[weekday ?? "date.weekday.\(day.weekday)"])
            .replacingOccurrences(of: "{mon}", with: mon)
            .replacingOccurrences(of: "{month}", with: "\(day.month)")
            .replacingOccurrences(of: "{day}", with: "\(day.day)")
            .replacingOccurrences(of: "{year}", with: "\(day.year)")
    }
}

public extension RowFormat {
    /// 卡片截止日期行里的日期：「2026年1月19日」（Things「Deadline: Jan 19, 2026」）。
    static func deadlineDate(_ day: LocalDay) -> String { DateSuggestionText.longDate(day, key: "card.deadline_date") }
}
