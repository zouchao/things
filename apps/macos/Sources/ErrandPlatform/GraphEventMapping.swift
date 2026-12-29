// Graph calendarView 的 event JSON → CalendarEvent（N52）。会议复用日历的事件行，
// 所以这里只把 Graph 的形状翻成现有的值类型：calendarID "teams"、日历名 "Teams"、Teams 紫。
//
// 时区（Review Focus 3）：Graph 的 start/end 是**无偏移**的 dateTime ＋独立的 timeZone 字段。
// 数据源总带 `Prefer: outlook.timezone="UTC"`，所以正常情况 timeZone=="UTC"，解析简单；
// 这里仍兼容 IANA 名（Asia/Shanghai）和 dateTime 自带偏移的写法。认不出的名字（Windows 名，
// 如 "China Standard Time"）按 UTC 算——我们请求的就是 UTC，宁可这样也不要整条会议丢掉。
//
// 已拒绝/已取消**只打标**：隐藏是 CalendarDay.events 的事（和 Apple 日历同一条规则）。

import ErrandStore
import Foundation

/// Teams 会议在日历里的身份：只有一个虚拟日历。
public enum GraphCalendar {
    public static let id = "teams"
    public static let title = "Teams"
    public static let color = CalendarColor(red: 0.38, green: 0.40, blue: 0.78)
}

public enum GraphEventMapping {
    /// 一条会议。缺 id/subject/start 或时间解析不出来 → nil（跳过，不崩）。
    public static func event(from json: [String: Any]) -> CalendarEvent? {
        guard let id = json["id"] as? String, !id.isEmpty,
              let subject = json["subject"] as? String,
              let start = instant(json["start"]) else { return nil }
        let end = instant(json["end"]) ?? start
        return CalendarEvent(
            // Graph 的 event id：重复会议的每一次出现各不相同，别按 seriesMaster 合并。
            id: id, title: subject, start: start, end: end,
            isAllDay: json["isAllDay"] as? Bool ?? false,
            calendarID: GraphCalendar.id, calendarTitle: GraphCalendar.title, color: GraphCalendar.color,
            isDeclined: (json["responseStatus"] as? [String: Any])?["response"] as? String == "declined",
            isCancelled: json["isCancelled"] as? Bool ?? false)
    }

    /// 一页响应里的 `value[]`。
    public static func events(from json: [String: Any]) -> [CalendarEvent] {
        (json["value"] as? [[String: Any]] ?? []).compactMap(event)
    }

    /// 点开用的链接：优先 Teams 的 joinUrl，没有就退回 Outlook 的 webLink。
    /// `CalendarEvent` 没有 URL 字段（不能改 ErrandStore 的既有契约），所以链接单独给出，由数据源按 id 存。
    /// 只跟 https：不认的 scheme 一律不跟，免得点了行去启动别的东西。
    public static func link(from json: [String: Any]) -> URL? {
        let join = (json["onlineMeeting"] as? [String: Any])?["joinUrl"] as? String
        for text in [join, json["webLink"] as? String] {
            guard let text, let url = URL(string: text), url.scheme?.lowercased() == "https" else { continue }
            return url
        }
        return nil
    }

    /// 一页响应里 event id → 链接（没有链接的会议不进表）。
    public static func links(from json: [String: Any]) -> [String: URL] {
        var result: [String: URL] = [:]
        for raw in json["value"] as? [[String: Any]] ?? [] {
            guard let id = raw["id"] as? String, !id.isEmpty, let url = link(from: raw) else { continue }
            result[id] = url
        }
        return result
    }

    // MARK: 时间

    /// `{dateTime, timeZone}` → 绝对时刻。
    private static func instant(_ field: Any?) -> Date? {
        guard let field = field as? [String: Any],
              let raw = field["dateTime"] as? String else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if hasOffset(text) {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter.date(from: text)
        }
        // 无偏移：按 timeZone 字段解释。秒的小数部分对会议显示没有意义，直接去掉
        // （Graph 常回 ".0000000"，DateFormatter 对 7 位小数的处理不可靠）。
        let base = text.split(separator: ".").first.map(String.init) ?? text
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        formatter.isLenient = false
        formatter.timeZone = zone(field["timeZone"] as? String)
        return formatter.date(from: base)
    }

    /// dateTime 自己带偏移（Z 或 ±HH:mm）时以它为准，忽略 timeZone 字段。
    private static func hasOffset(_ text: String) -> Bool {
        guard let marker = text.firstIndex(where: { $0 == "T" || $0 == "t" }) else { return false }
        let time = text[text.index(after: marker)...]
        return time.hasSuffix("Z") || time.hasSuffix("z") || time.contains("+") || time.contains("-")
    }

    private static func zone(_ name: String?) -> TimeZone {
        guard let name, !name.isEmpty, let zone = TimeZone(identifier: name) else {
            return TimeZone(identifier: "UTC")!
        }
        return zone
    }
}
