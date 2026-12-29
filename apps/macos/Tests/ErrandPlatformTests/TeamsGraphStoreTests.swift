// N52 Task 4：TeamsGraphStore——GET /me/calendarView 抓进缓存，同步读缓存，CalendarEventStore 形状。
// 假 http（按主机分流：token 端点 / Graph）＋真的 GraphAuthenticator（假 web＋InMemorySecretStore）。
// 钉住：401 抛错但缓存留着（F3 交给 N53 的服务）、@odata.nextLink 翻页到上限即停、429 退避不重复包装。

import ErrandPlatform
import ErrandStore
import Foundation
import XCTest

/// 按脚本回应的假 performer。token 端点单独应付，Graph 请求按脚本走并记下来。
private final class FakeHTTP: HTTPPerforming, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [HTTPResponse]
    private var requests: [URLRequest] = []
    private(set) var extraCalls = 0

    init(_ responses: [HTTPResponse]) { script = responses }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        nextResult(for: request)
    }

    /// 锁只在同步函数里用：NSLock.unlock 在 async 上下文里不可用。
    private func nextResult(for request: URLRequest) -> HTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
        if request.url?.host == "login.microsoftonline.com" {
            return HTTPResponse(status: 200, headers: [:],
                                body: Data(#"{"access_token":"tok","refresh_token":"ref","expires_in":3600}"#.utf8))
        }
        guard !script.isEmpty else {
            extraCalls += 1
            return HTTPResponse(status: 200, headers: [:], body: Data(#"{"value":[]}"#.utf8))
        }
        return script.removeFirst()
    }

    var graphRequests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests.filter { $0.url?.host == "graph.microsoft.com" }
    }

    var graphCallCount: Int { graphRequests.count }
}

/// 假的浏览器会话：照抄 state 回一个 code（真的 ASWebAuthenticationSession 不在单测里跑）。
@MainActor
private final class FakeWeb: WebAuthenticating {
    private(set) var urls: [URL] = []
    var cancelled = false

    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        urls.append(url)
        if cancelled { throw GraphAuthError.cancelled }
        let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "state" }?.value ?? ""
        return URL(string: "msauth.app.errand.dev://auth?code=code-1&state=\(state)")!
    }
}

@MainActor
final class TeamsGraphStoreTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let config = OAuthConfig(clientID: "client-123")
    private var secrets: InMemorySecretStore!
    private var web: FakeWeb!
    private var http: FakeHTTP!
    private var changes = 0

    override func setUp() {
        super.setUp()
        secrets = InMemorySecretStore()
        web = FakeWeb()
        changes = 0
    }

    /// 造一个数据源；loggedIn 时直接塞一份有效 token（模拟上次登录留在 Keychain 里的）。
    private func makeStore(_ responses: [HTTPResponse], loggedIn: Bool = true, eventLimit: Int = 1000,
                           zone: TimeZone? = nil, retrying: Bool = false) -> TeamsGraphStore {
        http = FakeHTTP(responses)
        if loggedIn {
            try? secrets.set("tok", service: "teams", account: "access")
            try? secrets.set("ref", service: "teams", account: "refresh")
            try? secrets.set(String(Date().addingTimeInterval(3600).timeIntervalSince1970),
                             service: "teams", account: "expires")
        }
        let auth = GraphAuthenticator(tokenClient: GraphTokenClient(http: http, config: config),
                                      web: web, secrets: secrets, config: config)
        // retrying=true 模拟 N53 的工厂：调用方已经包过退避，数据源不该再包一层。
        let performer: HTTPPerforming = retrying
            ? RetryingHTTPClient(inner: http, maxAttempts: 2, wait: { _ in })
            : http
        let store = TeamsGraphStore(http: performer, auth: auth, zone: zone ?? utc, eventLimit: eventLimit)
        store.onChange { [weak self] in self?.changes += 1 }
        return store
    }

    private func ok(_ json: String) -> HTTPResponse {
        HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: Data(json.utf8))
    }

    private func utcDate(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: iso)!
    }

    private func eventJSON(_ id: String, start: String = "2026-12-29T10:00:00.0000000",
                           end: String = "2026-12-29T10:30:00.0000000", subject: String = "周会",
                           allDay: Bool = false, response: String = "accepted") -> String {
        """
        {"id":"\(id)","subject":"\(subject)",
         "start":{"dateTime":"\(start)","timeZone":"UTC"},
         "end":{"dateTime":"\(end)","timeZone":"UTC"},
         "isAllDay":\(allDay ? "true" : "false"),"isCancelled":false,
         "responseStatus":{"response":"\(response)"},
         "onlineMeeting":{"joinUrl":"https://teams.microsoft.com/l/meetup-join/\(id)"},
         "webLink":"https://outlook.office.com/calendar/item/\(id)"}
        """
    }

    private func page(_ events: [String], next: String? = nil) -> String {
        let link = next.map { ",\"@odata.nextLink\":\"\($0)\"" } ?? ""
        return "{\"value\":[\(events.joined(separator: ","))]\(link)}"
    }

    private var window: (from: Date, to: Date) {
        (utcDate("2026-12-29T00:00:00Z"), utcDate("2026-12-30T00:00:00Z"))
    }

    private func query(_ request: URLRequest, _ name: String) -> String? {
        guard let url = request.url else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == name }?.value
    }

    // MARK: 抓进缓存

    func testFetchPopulatesCacheAndFiresChange() async throws {
        let store = makeStore([ok(page([eventJSON("a")]))])
        try await store.fetch(from: window.from, to: window.to)
        let events = store.events(from: window.from, to: window.to)
        XCTAssertEqual(events.map(\.id), ["a"])
        XCTAssertEqual(events.first?.title, "周会")
        XCTAssertEqual(events.first?.calendarID, "teams")
        XCTAssertEqual(changes, 1)
    }

    func testEventsReadsCacheSynchronously() async throws {
        let store = makeStore([ok(page([eventJSON("a")]))])
        XCTAssertEqual(store.events(from: window.from, to: window.to).count, 0, "抓之前是空的")
        XCTAssertEqual(http.graphCallCount, 0, "读缓存不发请求")
        try await store.fetch(from: window.from, to: window.to)
        XCTAssertEqual(store.events(from: window.from, to: window.to).count, 1)
        XCTAssertEqual(http.graphCallCount, 1, "读缓存不发请求")
    }

    func testEventsFiltersByRange() async throws {
        let store = makeStore([ok(page([eventJSON("in"), eventJSON("later", start: "2027-01-05T10:00:00.0000000",
                                                                  end: "2027-01-05T11:00:00.0000000")]))])
        try await store.fetch(from: window.from, to: window.to)
        XCTAssertEqual(store.events(from: window.from, to: window.to).map(\.id), ["in"])
        XCTAssertEqual(store.events(from: utcDate("2027-01-05T00:00:00Z"), to: utcDate("2027-01-06T00:00:00Z")).map(\.id),
                       ["later"])
    }

    func testFetchSendsCalendarViewWithBearerAndUTCPrefer() async throws {
        let store = makeStore([ok(page([]))])
        try await store.fetch(from: window.from, to: window.to)
        let request = try XCTUnwrap(http.graphRequests.first)
        XCTAssertEqual(request.url?.host, "graph.microsoft.com")
        XCTAssertEqual(request.url?.path, "/v1.0/me/calendarView", "用 calendarView（展开实例），不是 /me/events")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Prefer"), "outlook.timezone=\"UTC\"")
        XCTAssertEqual(query(request, "startDateTime"), "2026-12-29T00:00:00Z")
        XCTAssertEqual(query(request, "endDateTime"), "2026-12-30T00:00:00Z")
        XCTAssertEqual(query(request, "$top"), "1000")
    }

    func testPageSizeNeverExceedsGraphLimit() async throws {
        let store = makeStore([ok(page([]))], eventLimit: 5000)
        try await store.fetch(from: window.from, to: window.to)
        let text = try XCTUnwrap(query(try XCTUnwrap(http.graphRequests.first), "$top"))
        let top = try XCTUnwrap(Int(text))
        XCTAssertLessThanOrEqual(top, 1000, "Graph 的 $top 上限是 1000")
    }

    // MARK: 翻页

    func testPaginatesNextLink() async throws {
        let next = "https://graph.microsoft.com/v1.0/me/calendarView?$skiptoken=page2"
        let store = makeStore([ok(page([eventJSON("a")], next: next)), ok(page([eventJSON("b")]))])
        try await store.fetch(from: window.from, to: window.to)
        XCTAssertEqual(store.events(from: window.from, to: window.to).map(\.id), ["a", "b"])
        XCTAssertEqual(http.graphCallCount, 2)
        XCTAssertEqual(http.graphRequests.last?.url?.absoluteString, next)
        XCTAssertEqual(http.graphRequests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer tok",
                       "翻页也要带 token")
        XCTAssertEqual(changes, 1, "全部翻完才通知一次")
    }

    func testStopsAtEventLimit() async throws {
        // 每页的 nextLink 都不同：只有上限能让它停下来。
        let store = makeStore([ok(page([eventJSON("a"), eventJSON("b")],
                                       next: "https://graph.microsoft.com/v1.0/me/calendarView?$skiptoken=p2")),
                               ok(page([eventJSON("c"), eventJSON("d")],
                                       next: "https://graph.microsoft.com/v1.0/me/calendarView?$skiptoken=p3")),
                               ok(page([eventJSON("e")]))],
                              eventLimit: 3)
        try await store.fetch(from: window.from, to: window.to)
        XCTAssertEqual(http.graphCallCount, 2, "到上限就停")
        XCTAssertEqual(store.events(from: window.from, to: window.to).count, 3)
    }

    func testStopsWhenNextLinkRepeats() async throws {
        let next = "https://graph.microsoft.com/v1.0/me/calendarView?$skiptoken=same"
        let store = makeStore([ok(page([eventJSON("a")], next: next)),
                               ok(page([eventJSON("b")], next: next)),
                               ok(page([eventJSON("c")], next: next))])
        try await store.fetch(from: window.from, to: window.to)
        XCTAssertEqual(http.graphCallCount, 2, "同一个 nextLink 不重复请求（别死循环）")
        XCTAssertEqual(store.events(from: window.from, to: window.to).map(\.id), ["a", "b"])
    }

    func testStopsWhenPageIsEmpty() async throws {
        let next = "https://graph.microsoft.com/v1.0/me/calendarView?$skiptoken=empty"
        let store = makeStore([ok(page([], next: next)), ok(page([eventJSON("a")]))])
        try await store.fetch(from: window.from, to: window.to)
        XCTAssertEqual(http.graphCallCount, 1, "空页就停")
    }

    // MARK: 登录状态与 CalendarEventStore 形状

    func testAccessReflectsLogin() async throws {
        let store = makeStore([ok(page([]))], loggedIn: false)
        XCTAssertEqual(store.access, .notDetermined)
        try await store.requestAccess()
        XCTAssertEqual(store.access, .granted)
    }

    func testRequestAccessCallsLoginAndSurvivesCancel() async throws {
        let store = makeStore([], loggedIn: false)
        web.cancelled = true
        let access = await store.requestAccess()
        XCTAssertEqual(access, .notDetermined, "用户取消不抛错、不崩")
        XCTAssertEqual(web.urls.count, 1)
        XCTAssertEqual(store.access, .notDetermined)
    }

    func testCalendarsIsTeams() {
        let store = makeStore([])
        let calendars = store.calendars()
        XCTAssertEqual(calendars.count, 1)
        XCTAssertEqual(calendars.first?.id, "teams")
        XCTAssertEqual(calendars.first?.title, "Teams")
        XCTAssertEqual(calendars.first?.color, GraphCalendar.color)
        XCTAssertEqual(calendars.first?.sourceTitle, "Microsoft Teams")
    }

    func testFetchWithoutLoginThrowsAndSendsNothing() async {
        let store = makeStore([ok(page([eventJSON("a")]))], loggedIn: false)
        do {
            try await store.fetch(from: window.from, to: window.to)
            XCTFail("没登录应该抛错")
        } catch let error as GraphAuthError {
            XCTAssertEqual(error, .noRefreshToken)
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
        XCTAssertEqual(http.graphCallCount, 0)
        XCTAssertTrue(web.urls.isEmpty, "取数不自动弹浏览器（F2）")
        XCTAssertEqual(changes, 0)
    }

    // MARK: 出错保留缓存（F3 的下半截：这里只负责抛，不清）

    func testFetchUnauthorizedThrows() async throws {
        let store = makeStore([ok(page([eventJSON("a")])),
                               HTTPResponse(status: 401, headers: [:],
                                            body: Data(#"{"error":{"code":"InvalidAuthenticationToken","message":"Access token has expired."}}"#.utf8))])
        try await store.fetch(from: window.from, to: window.to)
        do {
            try await store.fetch(from: window.from, to: window.to)
            XCTFail("401 应该抛错")
        } catch let error as TeamsGraphError {
            guard case .http(let status, let message) = error else { return XCTFail("应该是 http，实际 \(error)") }
            XCTAssertEqual(status, 401)
            XCTAssertTrue(message.contains("Access token has expired"))
        }
        XCTAssertEqual(store.events(from: window.from, to: window.to).map(\.id), ["a"], "抛错不清缓存")
        XCTAssertEqual(changes, 1, "失败不通知变更")
        XCTAssertEqual(http.graphCallCount, 2, "401 不重试")
    }

    func testBadJSONThrowsDecoding() async throws {
        let store = makeStore([ok("not json")])
        do {
            try await store.fetch(from: window.from, to: window.to)
            XCTFail("坏 JSON 应该抛错")
        } catch let error as TeamsGraphError {
            guard case .decoding = error else { return XCTFail("应该是 decoding，实际 \(error)") }
        }
        XCTAssertEqual(changes, 0)
    }

    func test429BacksOffThenSucceeds() async throws {
        let store = makeStore([HTTPResponse(status: 429, headers: ["Retry-After": "0"], body: Data()),
                               ok(page([eventJSON("a")]))])
        try await store.fetch(from: window.from, to: window.to)
        XCTAssertEqual(http.graphCallCount, 2, "429 退避后重试")
        XCTAssertEqual(store.events(from: window.from, to: window.to).map(\.id), ["a"])
    }

    func testDoesNotDoubleWrapRetryingClient() async throws {
        let store = makeStore([HTTPResponse(status: 429, headers: ["Retry-After": "0"], body: Data()),
                               HTTPResponse(status: 429, headers: ["Retry-After": "0"], body: Data()),
                               ok(page([eventJSON("a")]))],
                              retrying: true)
        do {
            try await store.fetch(from: window.from, to: window.to)
            XCTFail("调用方的退避客户端放弃后应该抛错")
        } catch let error as TeamsGraphError {
            guard case .http(429, _) = error else { return XCTFail("应该是 429，实际 \(error)") }
        }
        XCTAssertEqual(http.graphCallCount, 2, "调用方包过退避就别再包一层（2 次而不是 4 次）")
    }

    func testUserMessageExplainsExpiredLogin() {
        XCTAssertTrue(TeamsGraphError.http(status: 401, message: "expired").userMessage.contains("重新登录"))
        XCTAssertTrue(TeamsGraphError.http(status: 429, message: "slow down").userMessage.contains("限流"))
        XCTAssertTrue(TeamsGraphError.http(status: 500, message: "boom").userMessage.contains("boom"))
        XCTAssertFalse(TeamsGraphError.decoding("坏 JSON").userMessage.isEmpty)
    }

    // MARK: 按范围合并缓存（F1：N53 会按需补抓窗口外的天）

    func testRefetchKeepsOtherWindowsAndReplacesItsOwn() async throws {
        let store = makeStore([ok(page([eventJSON("a")])),
                               ok(page([eventJSON("far", start: "2027-01-05T10:00:00.0000000",
                                                  end: "2027-01-05T11:00:00.0000000")])),
                               ok(page([eventJSON("b")]))])
        try await store.fetch(from: window.from, to: window.to)
        let far = (utcDate("2027-01-05T00:00:00Z"), utcDate("2027-01-06T00:00:00Z"))
        try await store.fetch(from: far.0, to: far.1)
        XCTAssertEqual(store.events(from: window.from, to: window.to).map(\.id), ["a"], "补抓别的窗口不清掉这个窗口")
        // 再抓同一个窗口：旧的没了就该消失（会议被取消/挪走）。
        try await store.fetch(from: window.from, to: window.to)
        XCTAssertEqual(store.events(from: window.from, to: window.to).map(\.id), ["b"])
        XCTAssertEqual(store.events(from: far.0, to: far.1).map(\.id), ["far"])
    }

    func testRefetchUpdatesTheSameEventInPlace() async throws {
        let store = makeStore([ok(page([eventJSON("a", subject: "旧标题")])),
                               ok(page([eventJSON("a", subject: "新标题")]))])
        try await store.fetch(from: window.from, to: window.to)
        try await store.fetch(from: window.from, to: window.to)
        let events = store.events(from: window.from, to: window.to)
        XCTAssertEqual(events.count, 1, "同一个 id 不重复")
        XCTAssertEqual(events.first?.title, "新标题")
    }

    // MARK: 全天事件按用户时区落到那一天

    func testAllDayEventIsAnchoredToTheUserZone() async throws {
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        let store = makeStore([ok(page([eventJSON("holiday", start: "2026-12-29T00:00:00.0000000",
                                                  end: "2026-12-30T00:00:00.0000000", subject: "元旦假期",
                                                  allDay: true)]))],
                              zone: shanghai)
        try await store.fetch(from: window.from, to: window.to)
        let event = try XCTUnwrap(store.events(from: utcDate("2026-12-28T00:00:00Z"),
                                              to: utcDate("2026-12-31T00:00:00Z")).first)
        XCTAssertTrue(event.isAllDay)
        // 用户时区 12-29 的午夜，而不是 UTC 午夜（否则 +08 会跨到两天里）。
        XCTAssertEqual(event.start, utcDate("2026-12-28T16:00:00Z"))
        XCTAssertEqual(event.end, utcDate("2026-12-29T16:00:00Z"))
        let shown = CalendarDay.events([event], on: LocalDay(year: 2026, month: 12, day: 29), in: shanghai)
        XCTAssertEqual(shown.map(\.id), ["holiday"])
        XCTAssertEqual(CalendarDay.events([event], on: LocalDay(year: 2026, month: 12, day: 30), in: shanghai).count, 0)
    }

    func testTimedEventIsNotReAnchored() async throws {
        let store = makeStore([ok(page([eventJSON("a")]))], zone: TimeZone(identifier: "Asia/Shanghai")!)
        try await store.fetch(from: window.from, to: window.to)
        XCTAssertEqual(store.events(from: window.from, to: window.to).first?.start, utcDate("2026-12-29T10:00:00Z"))
    }

    // MARK: 点开用的链接

    func testJoinURLForEvent() async throws {
        let store = makeStore([ok(page([eventJSON("a")]))])
        try await store.fetch(from: window.from, to: window.to)
        XCTAssertEqual(store.joinURL(for: "a")?.absoluteString, "https://teams.microsoft.com/l/meetup-join/a")
        XCTAssertNil(store.joinURL(for: "unknown"))
    }

    func testDeclinedAndCancelledAreOnlyFlaggedNotDropped() async throws {
        let store = makeStore([ok(page([eventJSON("ok"), eventJSON("no", response: "declined")]))])
        try await store.fetch(from: window.from, to: window.to)
        let all = store.events(from: window.from, to: window.to)
        XCTAssertEqual(all.count, 2, "数据源不过滤，隐藏交给 CalendarDay.events")
        XCTAssertEqual(all.first { $0.id == "no" }?.isDeclined, true)
    }
}
