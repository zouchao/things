// Teams 会议的数据源（N52）：GET /me/calendarView 抓进缓存，列表同步读缓存。
// 形状照 SystemCalendarStore（CalendarEventStore 五成员），但权限不是系统弹窗而是 OAuth 登录，
// events(from:to:) 不发请求——网络绝不阻塞主线程。
//
// 几个硬约束：
// - 用 calendarView（展开后的实例），**不用** /me/events（那给 seriesMaster）；
// - `Prefer: outlook.timezone="UTC"` 让 start/end 回 UTC，解析简单；$top ≤ 1000；
// - @odata.nextLink 翻页到上限即停（重复的链接、空页也停，别死循环）；
// - 429 走 N50 的 RetryingHTTPClient 退避；**调用方已经包过就不再包**；
// - 401 抛错，**不清缓存**（F3：上层保留上次数据＋设置页报错）；
// - requestAccess() 会开浏览器，但 **N53 的 TeamsService 不自动调它**（F2：登录只由设置页按钮触发）。

import ErrandStore
import Foundation

/// Graph 请求自己的错误。userMessage 是给设置页的兜底文案（N53 按分支接 en/zh-Hans）。
public enum TeamsGraphError: Error, Equatable {
    case http(status: Int, message: String)
    case decoding(String)

    public var userMessage: String {
        switch self {
        case .http(let status, let message):
            switch status {
            case 401, 403: return "Microsoft 登录已过期或权限不足，请在设置里重新登录。"
            case 429: return "Teams 请求被限流，稍后再试。"
            default: return "读取 Teams 日历失败（HTTP \(status)）：\(message)"
            }
        case .decoding(let message):
            return "Teams 返回的数据无法解析：\(message)"
        }
    }
}

@MainActor
public final class TeamsGraphStore: CalendarEventStore {
    /// Graph 单页上限。
    private static let maxPageSize = 1000

    private let http: HTTPPerforming
    private let auth: GraphAuthenticator
    private let zone: TimeZone
    private let eventLimit: Int
    /// 抓到的会议（按开始时间排）。读它是同步的。
    private var cache: [CalendarEvent] = []
    /// event id → 点开用的链接。CalendarEvent 没有 URL 字段，所以链接存在这里（N53 的 open 用它路由）。
    private var links: [String: URL] = [:]
    private var changeHandler: (() -> Void)?

    public init(http: HTTPPerforming, auth: GraphAuthenticator, zone: TimeZone = .current, eventLimit: Int = 1000) {
        // 调用方已经包过退避就别再包一层（两层会把尝试次数乘起来）。
        self.http = http is RetryingHTTPClient ? http : RetryingHTTPClient(inner: http)
        self.auth = auth
        self.zone = zone
        self.eventLimit = max(1, eventLimit)
    }

    // MARK: CalendarEventStore

    /// 登录了就算「有权限」。没登录是 notDetermined（不是 denied：用户还没决定过）。
    public var access: CalendarAccess { auth.isLoggedIn ? .granted : .notDetermined }

    /// 唯一的浏览器入口。**只应由设置页的登录按钮显式调用**（F2）；用户取消不抛错，照旧 notDetermined。
    public func requestAccess() async -> CalendarAccess {
        try? await auth.login()
        return access
    }

    /// 只有一个虚拟日历。
    public func calendars() -> [CalendarInfo] {
        [CalendarInfo(id: GraphCalendar.id, title: GraphCalendar.title,
                      color: GraphCalendar.color, sourceTitle: "Microsoft Teams")]
    }

    /// 读缓存：跨进这段范围的也算。已拒绝/已取消**只打标**，隐藏交给 CalendarDay.events。
    public func events(from: Date, to: Date) -> [CalendarEvent] {
        cache.filter { $0.start < to && $0.end > from }
    }

    public func onChange(_ handler: @escaping () -> Void) {
        changeHandler = handler
    }

    // MARK: 取数

    /// 抓 [from, to) 的会议进缓存，完成后通知一次。失败原样抛（缓存不动，也不通知）。
    public func fetch(from: Date, to: Date) async throws {
        let token = try await auth.accessToken()
        var url = try viewURL(from: from, to: to)
        var collected: [CalendarEvent] = []
        var freshLinks: [String: URL] = [:]
        var seenLinks: Set<String> = []
        while true {
            let response = try await send(url, token: token)
            guard response.isSuccess else {
                throw TeamsGraphError.http(status: response.status, message: Self.serverMessage(response))
            }
            guard let json = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any] else {
                throw TeamsGraphError.decoding("calendarView 响应不是 JSON 对象")
            }
            let page = GraphEventMapping.events(from: json).map(anchored)
            collected.append(contentsOf: page)
            freshLinks.merge(GraphEventMapping.links(from: json)) { _, new in new }
            // 到上限、没有下一页、这一页是空的、或者服务器把同一个链接又给回来：都停。
            guard collected.count < eventLimit,
                  let next = json["@odata.nextLink"] as? String, !next.isEmpty,
                  !page.isEmpty, !seenLinks.contains(next),
                  let nextURL = URL(string: next) else { break }
            seenLinks.insert(next)
            url = nextURL
        }
        merge(Array(collected.prefix(eventLimit)), links: freshLinks, from: from, to: to)
        changeHandler?()
    }

    /// 点开一行用哪个链接（Teams joinUrl，没有就 Outlook webLink）。N53 的 TeamsService.open 用它。
    public func joinURL(for eventID: String) -> URL? { links[eventID] }

    // MARK: 缓存合并

    /// 只替换这次抓的范围：别的天留着（F1 会按需补抓窗口外的日期）。同一个 id 以新数据为准。
    private func merge(_ events: [CalendarEvent], links freshLinks: [String: URL], from: Date, to: Date) {
        var byID: [String: CalendarEvent] = [:]
        for event in cache where !(event.start < to && event.end > from) { byID[event.id] = event }
        for event in events { byID[event.id] = event }
        cache = byID.values.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        let ids = Set(cache.map(\.id))
        links = links.filter { ids.contains($0.key) }.merging(freshLinks) { _, new in new }
    }

    /// 全天会议：Graph 按我们请求的 UTC 回午夜，那是「日历上的那一天」。换算成用户时区那一天的午夜，
    /// 否则在 +08 这样的时区里一条全天会议会跨进两天。有时刻的会议不动（绝对时刻本来就对）。
    private func anchored(_ event: CalendarEvent) -> CalendarEvent {
        guard event.isAllDay else { return event }
        let utc = TimeZone(identifier: "UTC")!
        let start = CalendarDay.bounds(CalendarDay.day(of: event.start, in: utc), in: zone).start
        let end = CalendarDay.bounds(CalendarDay.day(of: event.end, in: utc), in: zone).start
        guard start != event.start || end != event.end else { return event }
        return CalendarEvent(id: event.id, title: event.title, start: start, end: end, isAllDay: true,
                             calendarID: event.calendarID, calendarTitle: event.calendarTitle, color: event.color,
                             isDeclined: event.isDeclined, isCancelled: event.isCancelled)
    }

    // MARK: 请求

    private func viewURL(from: Date, to: Date) throws -> URL {
        var components = URLComponents(string: "https://graph.microsoft.com/v1.0/me/calendarView")!
        components.queryItems = [
            URLQueryItem(name: "startDateTime", value: Self.timestamp(from)),
            URLQueryItem(name: "endDateTime", value: Self.timestamp(to)),
            URLQueryItem(name: "$top", value: String(min(Self.maxPageSize, eventLimit))),
        ]
        guard let url = components.url else { throw TeamsGraphError.decoding("calendarView 的 URL 拼不出来") }
        return url
    }

    private func send(_ url: URL, token: String) async throws -> HTTPResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        // 让 Graph 回 UTC：start/end 的 timeZone 就是 "UTC"，映射不用维护 Windows 时区名表。
        request.setValue("outlook.timezone=\"UTC\"", forHTTPHeaderField: "Prefer")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await http.send(request)
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    /// 设置页要显示 Graph 自己的话。
    private static func serverMessage(_ response: HTTPResponse) -> String {
        if let json = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
           let error = json["error"] as? [String: Any] {
            if let message = error["message"] as? String, !message.isEmpty { return message }
            if let code = error["code"] as? String, !code.isEmpty { return code }
        }
        return HTTPURLResponse.localizedString(forStatusCode: response.status)
    }
}
