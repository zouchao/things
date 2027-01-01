// N50 Task 4：Jira REST 数据源。假的 HTTPPerforming 回 canned JSON，不出网。
// 钉住 Review Focus 2（400 透传 Jira 的 errorMessages 且不重试）和 4（nextPageToken 翻页到 isLast／上限即停）。

import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import Foundation
import XCTest

/// 按脚本回应的假 performer，记下每一个请求（含请求体）。
private final class FakeHTTP: HTTPPerforming, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [HTTPResponse]
    private(set) var requests: [URLRequest] = []
    /// 脚本用完还被调用：记一笔，回一个空的最后一页（死循环会在这里露出来）。
    private(set) var extraCalls = 0
    /// N63：serverInfo 探测另走一条路——不占搜索脚本，也不进 requests/bodies/callCount。
    /// 老用例钉的是**搜索请求本身**（URL、请求体、发了几次），语义一个字不改；默认回 404，
    /// 于是它们全部走「探测失败 → 退回 siteHost」那条路，与 N63 之前逐字相同（revert-check）。
    private let serverInfoResponse: HTTPResponse
    private(set) var serverInfoRequests: [URLRequest] = []

    init(_ responses: [HTTPResponse],
         serverInfo: HTTPResponse = HTTPResponse(status: 404, headers: [:], body: Data())) {
        script = responses
        serverInfoResponse = serverInfo
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        nextResult(for: request)
    }

    private func nextResult(for request: URLRequest) -> HTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        if request.url?.path == "/rest/api/2/serverInfo" {
            serverInfoRequests.append(request)
            return serverInfoResponse
        }
        requests.append(request)
        guard !script.isEmpty else {
            extraCalls += 1
            return HTTPResponse(status: 200, headers: [:], body: Data(#"{"issues":[],"isLast":true}"#.utf8))
        }
        return script.removeFirst()
    }

    var callCount: Int { lock.lock(); defer { lock.unlock() }; return requests.count }
    var bodies: [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return requests.map { request in
            guard let data = request.httpBody,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
            return json
        }
    }
}

/// 按 URL 绝对串路由的假 performer（N63）：同一个路径在不同主机上回不同的东西，
/// 这正是企业自定义域名的实测形状。**没登记的 URL 一律 404**——请求发错主机不会被宽容的替身掩盖。
private final class RoutingHTTP: HTTPPerforming, @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [String: HTTPResponse]
    /// 这些 URL 抛传输层错误（不出网）。
    private let offline: Set<String>
    private var recorded: [URLRequest] = []

    init(routes: [String: HTTPResponse], offline: Set<String> = []) {
        self.routes = routes
        self.offline = offline
    }

    func route(_ url: String, _ response: HTTPResponse) {
        lock.lock(); defer { lock.unlock() }
        routes[url] = response
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        try nextResult(for: request)
    }

    private func nextResult(for request: URLRequest) throws -> HTTPResponse {
        lock.lock(); defer { lock.unlock() }
        recorded.append(request)
        let key = request.url?.absoluteString ?? ""
        if offline.contains(key) { throw URLError(.notConnectedToInternet) }
        return routes[key] ?? HTTPResponse(status: 404, headers: [:], body: Data())
    }

    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return recorded }
    var probes: [URLRequest] { requests.filter { $0.url?.path == "/rest/api/2/serverInfo" } }
    var searches: [URLRequest] { requests.filter { $0.url?.path == "/rest/api/3/search/jql" } }
    var urls: [String] { requests.map { $0.url?.absoluteString ?? "?" } }
}

@MainActor
final class JiraRestStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var secrets: InMemorySecretStore!
    private var preferences: JiraPreferences!

    override func setUp() {
        super.setUp()
        defaults = scratchDefaults()
        secrets = InMemorySecretStore()
        preferences = JiraPreferences(defaults: defaults)
        preferences.enabled = true
        preferences.site = "x.atlassian.net"
        preferences.email = "me@example.com"
        preferences.jql = "project = PROJ ORDER BY updated DESC"
        try? secrets.set("tok", service: "jira", account: "token")
    }

    private func store(_ http: HTTPPerforming, pageLimit: Int = 200) -> JiraRestStore {
        JiraRestStore(http: http, secrets: secrets, preferences: preferences, pageLimit: pageLimit)
    }

    private func ok(_ json: String) -> HTTPResponse {
        HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: Data(json.utf8))
    }

    /// 一条字段齐全的工单 JSON。
    private func issueJSON(_ key: String, summary: String = "修一下登录", due: String? = "2026-12-30") -> String {
        let dueField = due.map { "\"\($0)\"" } ?? "null"
        return """
        {"id":"10001","key":"\(key)","fields":{
          "summary":"\(summary)",
          "status":{"name":"In Progress","statusCategory":{"key":"indeterminate"}},
          "assignee":{"displayName":"张三"},
          "duedate":\(dueField),
          "priority":{"name":"High"},
          "issuetype":{"name":"Task"},
          "project":{"key":"PROJ"}}}
        """
    }

    private func page(_ issues: [String], isLast: Bool, next: String? = nil) -> String {
        let token = next.map { "\"\($0)\"" } ?? "null"
        return "{\"issues\":[\(issues.joined(separator: ","))],\"isLast\":\(isLast),\"nextPageToken\":\(token)}"
    }

    // MARK: 映射

    func testMapsFieldsAndDueDate() async throws {
        let http = FakeHTTP([ok(page([issueJSON("PROJ-1")], isLast: true))])
        let issues = try await store(http).fetchIssues()
        XCTAssertEqual(issues.count, 1)
        let issue = try XCTUnwrap(issues.first)
        XCTAssertEqual(issue.id, "10001")
        XCTAssertEqual(issue.key, "PROJ-1")
        XCTAssertEqual(issue.summary, "修一下登录")
        XCTAssertEqual(issue.statusName, "In Progress")
        XCTAssertEqual(issue.statusCategory, "indeterminate")
        XCTAssertEqual(issue.assignee, "张三")
        XCTAssertEqual(issue.dueDate, LocalDay(year: 2026, month: 12, day: 30))
        XCTAssertEqual(issue.priority, "High")
        XCTAssertEqual(issue.issueType, "Task")
        XCTAssertEqual(issue.projectKey, "PROJ")
    }

    func testMissingOptionalFieldsBecomeNil() async throws {
        let json = #"{"issues":[{"id":"2","key":"PROJ-2","fields":{"summary":"没指派","status":{"name":"To Do","statusCategory":{"key":"new"}},"assignee":null,"duedate":null}}],"isLast":true}"#
        let issues = try await store(FakeHTTP([ok(json)])).fetchIssues()
        let issue = try XCTUnwrap(issues.first)
        XCTAssertNil(issue.assignee)
        XCTAssertNil(issue.dueDate)
        XCTAssertNil(issue.priority)
        XCTAssertNil(issue.issueType)
        XCTAssertNil(issue.projectKey)
        XCTAssertEqual(issue.statusCategory, "new")
    }

    func testEmptyResultIsNotAnError() async throws {
        let issues = try await store(FakeHTTP([ok(page([], isLast: true))])).fetchIssues()
        XCTAssertTrue(issues.isEmpty)
    }

    // MARK: 请求形状

    func testSendsExplicitFieldsAndBasicAuth() async throws {
        let http = FakeHTTP([ok(page([issueJSON("PROJ-1")], isLast: true))])
        _ = try await store(http).fetchIssues()
        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://x.atlassian.net/rest/api/3/search/jql")
        XCTAssertEqual(request.httpMethod, "POST")
        let expected = "Basic " + Data("me@example.com:tok".utf8).base64EncodedString()
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), expected)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(http.bodies.first)
        XCTAssertEqual(body["jql"] as? String, "project = PROJ ORDER BY updated DESC")
        let fields = try XCTUnwrap(body["fields"] as? [String])
        XCTAssertEqual(Set(fields), Set(["summary", "status", "assignee", "duedate", "priority", "issuetype", "project"]),
                       "fields 必须显式列，否则 Jira 只回 id")
        XCTAssertEqual(body["maxResults"] as? Int, 100)
        XCTAssertNil(body["nextPageToken"], "第一页不带 token")
    }

    func testSiteWithSchemeAndSlashStillBuildsOneURL() async throws {
        preferences.site = "https://x.atlassian.net/"
        let http = FakeHTTP([ok(page([], isLast: true))])
        _ = try await store(http).fetchIssues()
        XCTAssertEqual(http.requests.first?.url?.absoluteString, "https://x.atlassian.net/rest/api/3/search/jql")
    }

    // MARK: 翻页（Review Focus 4）

    func testPaginatesUntilIsLast() async throws {
        let http = FakeHTTP([
            ok(page([issueJSON("PROJ-1")], isLast: false, next: "t2")),
            ok(page([issueJSON("PROJ-2")], isLast: true)),
        ])
        let issues = try await store(http).fetchIssues()
        XCTAssertEqual(issues.map(\.key), ["PROJ-1", "PROJ-2"])
        XCTAssertEqual(http.callCount, 2)
        XCTAssertEqual(http.bodies.last?["nextPageToken"] as? String, "t2")
        XCTAssertEqual(http.extraCalls, 0)
    }

    func testIsLastStopsEvenWhenATokenComesBack() async throws {
        // isLast 是终止条件本身：就算响应里还带着 token 也不再翻。
        let http = FakeHTTP([ok(page([issueJSON("PROJ-1")], isLast: true, next: "t2")),
                             ok(page([issueJSON("PROJ-2")], isLast: true))])
        let issues = try await store(http).fetchIssues()
        XCTAssertEqual(issues.map(\.key), ["PROJ-1"])
        XCTAssertEqual(http.callCount, 1)
    }

    func testStopsAtPageLimit() async throws {
        // 永远 isLast=false：到上限就停，不再请求，也不死循环。
        let endless = (1...50).map { issueJSON("PROJ-\($0)") }
        // token 每页都前进（不前进会被当成卡住，另有用例）。
        let pages = (1...20).map { ok(page(endless, isLast: false, next: "more\($0)")) }
        let http = FakeHTTP(pages)
        let issues = try await store(http, pageLimit: 120).fetchIssues()
        XCTAssertEqual(issues.count, 120, "累计到上限即停并截断")
        XCTAssertEqual(http.callCount, 3, "50+50 还不够 120，第三页取完就停")
        XCTAssertEqual(http.extraCalls, 0)

        // 正好落在上限：不再多请求一页。
        let exact = FakeHTTP(pages)
        let bounded = try await store(exact, pageLimit: 100).fetchIssues()
        XCTAssertEqual(bounded.count, 100)
        XCTAssertEqual(exact.callCount, 2)
    }

    func testStopsWhenServerRepeatsTheSameToken() async throws {
        let http = FakeHTTP(Array(repeating: ok(page([issueJSON("PROJ-1")], isLast: false, next: "same")), count: 10))
        let issues = try await store(http).fetchIssues()
        XCTAssertEqual(http.callCount, 2, "token 不前进就停，别死循环")
        XCTAssertEqual(issues.count, 2)
    }

    func testStopsWhenPageIsEmpty() async throws {
        let http = FakeHTTP(Array(repeating: ok(page([], isLast: false, next: "t")), count: 10))
        _ = try await store(http).fetchIssues()
        XCTAssertEqual(http.callCount, 1)
    }

    // MARK: 错误（Review Focus 2）

    func test400ThrowsServerMessage() async throws {
        let http = FakeHTTP([HTTPResponse(status: 400, headers: [:],
                                          body: Data(#"{"errorMessages":["JQL syntax error near 'foo'"],"errors":{}}"#.utf8))])
        do {
            _ = try await store(http).fetchIssues()
            XCTFail("400 应该抛错")
        } catch let error as JiraError {
            guard case let .http(status, message) = error else { return XCTFail("应该是 .http，实际 \(error)") }
            XCTAssertEqual(status, 400)
            XCTAssertTrue(message.contains("JQL syntax error"), "实际：\(message)")
            XCTAssertTrue(error.userMessage.contains("JQL syntax error"))
        }
        XCTAssertEqual(http.callCount, 1, "400 不重试：狂重试会招来 CAPTCHA")
        XCTAssertEqual(http.extraCalls, 0)
    }

    func test401ThrowsWithoutRetrying() async throws {
        let http = FakeHTTP([HTTPResponse(status: 401, headers: [:], body: Data("Unauthorized".utf8))])
        do {
            _ = try await store(http).fetchIssues()
            XCTFail("401 应该抛错")
        } catch let error as JiraError {
            guard case let .http(status, _) = error else { return XCTFail("应该是 .http，实际 \(error)") }
            XCTAssertEqual(status, 401)
        }
        XCTAssertEqual(http.callCount, 1)
    }

    func testErrorWithoutMessagesFallsBackToStatusText() async throws {
        let http = FakeHTTP([HTTPResponse(status: 500, headers: [:], body: Data())])
        do {
            _ = try await store(http).fetchIssues()
            XCTFail("500 应该抛错")
        } catch let error as JiraError {
            guard case let .http(status, message) = error else { return XCTFail("应该是 .http，实际 \(error)") }
            XCTAssertEqual(status, 500)
            XCTAssertFalse(message.isEmpty)
        }
    }

    func test429BacksOffThenSucceeds() async throws {
        let http = FakeHTTP([
            HTTPResponse(status: 429, headers: ["Retry-After": "0"], body: Data()),
            ok(page([issueJSON("PROJ-1")], isLast: true)),
        ])
        let issues = try await store(http).fetchIssues()
        XCTAssertEqual(issues.map(\.key), ["PROJ-1"])
        XCTAssertEqual(http.callCount, 2, "429 按 Retry-After 退避后重试")
    }

    func testUnparseableBodyIsADecodingError() async throws {
        let http = FakeHTTP([ok("not json at all")])
        do {
            _ = try await store(http).fetchIssues()
            XCTFail("坏 JSON 应该抛错")
        } catch let error as JiraError {
            guard case .decoding = error else { return XCTFail("应该是 .decoding，实际 \(error)") }
        }
    }

    // MARK: 配置

    func testNotConfiguredThrows() async throws {
        try secrets.delete(service: "jira", account: "token")
        let http = FakeHTTP([ok(page([], isLast: true))])
        let s = store(http)
        XCTAssertFalse(s.isConfigured)
        do {
            _ = try await s.fetchIssues()
            XCTFail("没 token 应该抛 notConfigured")
        } catch let error as JiraError {
            XCTAssertEqual(error, .notConfigured)
        }
        XCTAssertEqual(http.callCount, 0, "没配置就别发请求")
        XCTAssertEqual(http.serverInfoRequests.count, 0, "没配置连 serverInfo 也不发")
    }

    func testMissingSiteOrEmailOrJQLIsNotConfigured() async throws {
        XCTAssertTrue(store(FakeHTTP([])).isConfigured)
        preferences.site = "   "
        XCTAssertFalse(store(FakeHTTP([])).isConfigured, "site 空着就不算配置好")
        preferences.site = "x.atlassian.net"
        preferences.email = ""
        XCTAssertFalse(store(FakeHTTP([])).isConfigured, "email 空着就不算配置好")
        preferences.email = "me@example.com"
        preferences.jql = ""
        XCTAssertFalse(store(FakeHTTP([])).isConfigured, "jql 空着就不算配置好")
    }

    // MARK: 规范主机（N63）

    /// 企业自定义域名：serverInfo 的 baseUrl 是规范域名，displayUrl 是用户填的那个。
    private func serverInfoJSON(baseURL: String, displayURL: String? = nil) -> String {
        let display = displayURL.map { ",\"displayUrl\":\"\($0)\"" } ?? ""
        return "{\"baseUrl\":\"\(baseURL)\"\(display),\"deploymentType\":\"Cloud\"}"
    }

    private func probeURL(_ host: String) -> String { "https://\(host)/rest/api/2/serverInfo" }
    private func searchURL(_ host: String) -> String { "https://\(host)/rest/api/3/search/jql" }

    /// N63 之前 fetchIssues 造的那个搜索请求（照抄旧实现）：探测失败时应当与它逐字相同。
    private func legacySearchRequest(pageToken: String? = nil) throws -> URLRequest {
        let url = try XCTUnwrap(URL(string: "https://\(preferences.siteHost)/rest/api/3/search/jql"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Basic " + Data("\(preferences.email):tok".utf8).base64EncodedString(),
                         forHTTPHeaderField: "Authorization")
        var body: [String: Any] = [
            "jql": preferences.jql,
            "maxResults": 100,
            "fields": ["summary", "status", "assignee", "duedate", "priority", "issuetype", "project"],
        ]
        if let pageToken { body["nextPageToken"] = pageToken }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// 整个请求逐字对照：URL、方法、全部头、请求体。
    /// 请求体先按 `sortedKeys` 规范化再比字节：JSON 对象的键序由 Foundation 枚举字典的顺序决定，
    /// **跨进程不稳定**（同一份内容能排出不同的字节序），那不是行为的一部分；规范化之后
    /// 逐字节相等＝每个键、每个值、数组顺序全都相同。另加一次逐字段对照，红的时候更好读。
    private func assertVerbatim(_ actual: URLRequest, _ expected: URLRequest,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(actual.url?.absoluteString, expected.url?.absoluteString, file: file, line: line)
        XCTAssertEqual(actual.httpMethod, expected.httpMethod, file: file, line: line)
        XCTAssertEqual(actual.allHTTPHeaderFields ?? [:], expected.allHTTPHeaderFields ?? [:], file: file, line: line)
        let actualJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(actual.httpBody)) as? NSDictionary)
        let expectedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(expected.httpBody)) as? NSDictionary)
        XCTAssertEqual(actualJSON, expectedJSON, file: file, line: line)
        XCTAssertEqual(try JSONSerialization.data(withJSONObject: actualJSON, options: [.sortedKeys]),
                       try JSONSerialization.data(withJSONObject: expectedJSON, options: [.sortedKeys]),
                       "请求体规范化后逐字节相同", file: file, line: line)
    }

    func testSearchUsesServerInfoBaseURLHost() async throws {
        preferences.site = "https://cloud.jira.example.com/"
        let http = RoutingHTTP(routes: [
            probeURL("cloud.jira.example.com"): ok(serverInfoJSON(baseURL: "https://acme.atlassian.net",
                                                                 displayURL: "https://cloud.jira.example.com")),
            // 转发层对 api3 搜索不转发凭据：200 但静默空。
            searchURL("cloud.jira.example.com"): ok(page([], isLast: true)),
            searchURL("acme.atlassian.net"): ok(page([issueJSON("PROJ-1")], isLast: true)),
        ])
        let issues = try await store(http).fetchIssues()
        XCTAssertEqual(issues.map(\.key), ["PROJ-1"], "自定义域名静默回空；规范域名才有工单")
        XCTAssertEqual(http.urls, [probeURL("cloud.jira.example.com"), searchURL("acme.atlassian.net")],
                       "先探规范主机，再把搜索发去 baseUrl 的主机")

        let probe = try XCTUnwrap(http.probes.first)
        XCTAssertEqual(probe.httpMethod, "GET")
        let authorization = "Basic " + Data("me@example.com:tok".utf8).base64EncodedString()
        XCTAssertEqual(probe.value(forHTTPHeaderField: "Authorization"), authorization, "探测带同样的 Basic 认证")
        let search = try XCTUnwrap(http.searches.first)
        XCTAssertEqual(search.httpMethod, "POST")
        XCTAssertEqual(search.value(forHTTPHeaderField: "Authorization"), authorization)
        XCTAssertEqual(search.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(search.httpBody)) as? [String: Any])
        XCTAssertEqual(body["jql"] as? String, "project = PROJ ORDER BY updated DESC", "JQL 一个字不改")
    }

    func testServerInfoFailureFallsBackToSiteHostVerbatim() async throws {
        // 探测失败的各种形状：都退回 siteHost，搜索请求与 N63 之前逐字相同。
        let failures: [(String, HTTPResponse)] = [
            ("404", HTTPResponse(status: 404, headers: [:], body: Data())),
            ("500", HTTPResponse(status: 500, headers: [:], body: Data())),
            ("坏 JSON", ok("not json at all")),
            ("没有 baseUrl", ok(#"{"deploymentType":"Cloud"}"#)),
            ("baseUrl 空", ok(serverInfoJSON(baseURL: ""))),
            ("baseUrl 不是 URL", ok(serverInfoJSON(baseURL: "not a url"))),
            ("baseUrl 没有主机", ok(serverInfoJSON(baseURL: "https://"))),
        ]
        for (name, response) in failures {
            let http = RoutingHTTP(routes: [
                probeURL("x.atlassian.net"): response,
                searchURL("x.atlassian.net"): ok(page([issueJSON("PROJ-1")], isLast: true)),
            ])
            let issues = try await store(http).fetchIssues()
            XCTAssertEqual(issues.map(\.key), ["PROJ-1"], "\(name)：退回 siteHost 后照常取到工单")
            XCTAssertEqual(http.urls, [probeURL("x.atlassian.net"), searchURL("x.atlassian.net")], name)
            try assertVerbatim(XCTUnwrap(http.searches.first), legacySearchRequest())
        }

        // 传输层失败（连不上）同样退回。
        let offline = RoutingHTTP(routes: [searchURL("x.atlassian.net"): ok(page([issueJSON("PROJ-1")], isLast: true))],
                                  offline: [probeURL("x.atlassian.net")])
        let issues = try await store(offline).fetchIssues()
        XCTAssertEqual(issues.map(\.key), ["PROJ-1"])
        try assertVerbatim(XCTUnwrap(offline.searches.first), legacySearchRequest())

        // 翻页也一样：第二页的请求体（含 nextPageToken）与旧实现逐字相同。
        let paging = FakeHTTP([ok(page([issueJSON("PROJ-1")], isLast: false, next: "t2")),
                               ok(page([issueJSON("PROJ-2")], isLast: true))])
        let paged = try await store(paging).fetchIssues()
        XCTAssertEqual(paged.map(\.key), ["PROJ-1", "PROJ-2"])
        try assertVerbatim(XCTUnwrap(paging.requests.first), legacySearchRequest())
        try assertVerbatim(XCTUnwrap(paging.requests.last), legacySearchRequest(pageToken: "t2"))
    }

    func testServerInfoSameHostLeavesSearchURLAlone() async throws {
        // 普通 atlassian.net 站点：baseUrl 就是配置的主机，请求与旧行为逐字相同。
        let http = RoutingHTTP(routes: [
            probeURL("x.atlassian.net"): ok(serverInfoJSON(baseURL: "https://x.atlassian.net",
                                                          displayURL: "https://x.atlassian.net")),
            searchURL("x.atlassian.net"): ok(page([issueJSON("PROJ-1")], isLast: true)),
        ])
        _ = try await store(http).fetchIssues()
        XCTAssertEqual(http.urls, [probeURL("x.atlassian.net"), searchURL("x.atlassian.net")])
        try assertVerbatim(XCTUnwrap(http.searches.first), legacySearchRequest())
    }

    func testCanonicalHostIsCachedAcrossFetches() async throws {
        let http = FakeHTTP([ok(page([issueJSON("PROJ-1")], isLast: true)),
                             ok(page([issueJSON("PROJ-2")], isLast: true))],
                            serverInfo: ok(serverInfoJSON(baseURL: "https://acme.atlassian.net")))
        let s = store(http)
        _ = try await s.fetchIssues()
        _ = try await s.fetchIssues()
        XCTAssertEqual(http.serverInfoRequests.count, 1, "同一 site 只探一次")
        XCTAssertEqual(http.requests.map { $0.url?.host }, ["acme.atlassian.net", "acme.atlassian.net"])
        XCTAssertEqual(http.extraCalls, 0)
    }

    func testCacheIsInvalidatedWhenSiteChanges() async throws {
        let http = RoutingHTTP(routes: [
            probeURL("cloud.jira.example.com"): ok(serverInfoJSON(baseURL: "https://acme.atlassian.net")),
            searchURL("acme.atlassian.net"): ok(page([issueJSON("PROJ-1")], isLast: true)),
            probeURL("other.jira.example.com"): ok(serverInfoJSON(baseURL: "https://other.atlassian.net")),
            searchURL("other.atlassian.net"): ok(page([issueJSON("PROJ-2")], isLast: true)),
        ])
        preferences.site = "cloud.jira.example.com"
        let s = store(http)
        let first = try await s.fetchIssues()
        XCTAssertEqual(first.map(\.key), ["PROJ-1"])
        preferences.site = "other.jira.example.com"
        let second = try await s.fetchIssues()
        XCTAssertEqual(second.map(\.key), ["PROJ-2"], "换了 site 就不能再用上一个站点的主机")
        XCTAssertEqual(http.urls, [probeURL("cloud.jira.example.com"), searchURL("acme.atlassian.net"),
                                   probeURL("other.jira.example.com"), searchURL("other.atlassian.net")])
    }

    func testCacheKeyIsTheNormalizedSite() async throws {
        // 用户把 scheme/斜杠补上或去掉：还是同一个站点，不该再探一次。
        let http = FakeHTTP([ok(page([issueJSON("PROJ-1")], isLast: true)),
                             ok(page([issueJSON("PROJ-2")], isLast: true))],
                            serverInfo: ok(serverInfoJSON(baseURL: "https://acme.atlassian.net")))
        preferences.site = "https://x.atlassian.net/"
        let s = store(http)
        _ = try await s.fetchIssues()
        preferences.site = "x.atlassian.net"
        _ = try await s.fetchIssues()
        XCTAssertEqual(http.serverInfoRequests.count, 1)
        XCTAssertEqual(http.serverInfoRequests.first?.url?.absoluteString, probeURL("x.atlassian.net"))
    }

    func testProbeFailureIsNotCached() async throws {
        // 探测失败不许粘住：下一次取数再探，探通了就用规范主机。
        let http = RoutingHTTP(routes: [searchURL("x.atlassian.net"): ok(page([issueJSON("PROJ-1")], isLast: true))])
        let s = store(http)
        let beforeProbe = try await s.fetchIssues()
        XCTAssertEqual(beforeProbe.map(\.key), ["PROJ-1"])
        http.route(probeURL("x.atlassian.net"), ok(serverInfoJSON(baseURL: "https://acme.atlassian.net")))
        http.route(searchURL("acme.atlassian.net"), ok(page([issueJSON("PROJ-2")], isLast: true)))
        let afterProbe = try await s.fetchIssues()
        XCTAssertEqual(afterProbe.map(\.key), ["PROJ-2"])
        XCTAssertEqual(http.probes.count, 2)
        XCTAssertEqual(http.searches.map { $0.url?.host }, ["x.atlassian.net", "acme.atlassian.net"])
    }

    func testServerInfo401WithSilentlyEmptySearchThrowsCredentials() async throws {
        // 别静默吞：探测说凭据不行，退回后搜索又是「200 但空」——不能报成「0 条」。
        let http = RoutingHTTP(routes: [
            probeURL("cloud.jira.example.com"): HTTPResponse(
                status: 401, headers: [:], body: Data(#"{"errorMessages":["token rejected"]}"#.utf8)),
            searchURL("cloud.jira.example.com"): ok(page([], isLast: true)),
        ])
        preferences.site = "cloud.jira.example.com"
        do {
            _ = try await store(http).fetchIssues()
            XCTFail("探测 401 ＋ 搜索静默空应该抛错，不是 0 条")
        } catch let error as JiraError {
            guard case let .http(status, message) = error else { return XCTFail("应该是 .http，实际 \(error)") }
            XCTAssertEqual(status, 401)
            XCTAssertEqual(message, "token rejected", "把 serverInfo 自己的话交出去")
            XCTAssertEqual(error.userMessage, JiraError.http(status: 401, message: "").userMessage)
        }
        XCTAssertEqual(http.searches.count, 1, "仍然退回 siteHost 试了一次")
    }

    func testProbeAuthErrorDoesNotLeakIntoLaterFetches() async throws {
        let http = RoutingHTTP(routes: [
            probeURL("cloud.jira.example.com"): HTTPResponse(
                status: 401, headers: [:], body: Data(#"{"errorMessages":["token rejected"]}"#.utf8)),
            searchURL("cloud.jira.example.com"): ok(page([], isLast: true)),
        ])
        preferences.site = "cloud.jira.example.com"
        let s = store(http)
        do {
            _ = try await s.fetchIssues()
            XCTFail("探测 401 ＋ 静默空应该抛错")
        } catch let error as JiraError {
            guard case .http(401, _) = error else { return XCTFail("应该是 401，实际 \(error)") }
        }
        // 探测通了、搜索确实是空：这就是真的 0 条，不能再拿上一次的 401 报错。
        http.route(probeURL("cloud.jira.example.com"), ok(serverInfoJSON(baseURL: "https://acme.atlassian.net")))
        http.route(searchURL("acme.atlassian.net"), ok(page([], isLast: true)))
        let issues = try await s.fetchIssues()
        XCTAssertTrue(issues.isEmpty)
    }

    func testProbeAuthErrorIsClearedWhenReturningToACachedSite() async throws {
        // A 正常（主机已缓存）→ B 凭证无效 → 换回 A：A 命中缓存、不再探测，B 的 401 也不能算到它头上。
        let http = RoutingHTTP(routes: [
            probeURL("x.atlassian.net"): ok(serverInfoJSON(baseURL: "https://acme.atlassian.net")),
            searchURL("acme.atlassian.net"): ok(page([], isLast: true)),
            probeURL("cloud.jira.example.com"): HTTPResponse(
                status: 401, headers: [:], body: Data(#"{"errorMessages":["token rejected"]}"#.utf8)),
            searchURL("cloud.jira.example.com"): ok(page([], isLast: true)),
        ])
        let s = store(http)
        let first = try await s.fetchIssues()
        XCTAssertTrue(first.isEmpty)
        preferences.site = "cloud.jira.example.com"
        do {
            _ = try await s.fetchIssues()
            XCTFail("探测 401 ＋ 静默空应该抛错")
        } catch let error as JiraError {
            guard case .http(401, _) = error else { return XCTFail("应该是 401，实际 \(error)") }
        }
        preferences.site = "x.atlassian.net"
        let back = try await s.fetchIssues()
        XCTAssertTrue(back.isEmpty, "真的 0 条，不是凭证失效")
        XCTAssertEqual(http.probes.count, 2, "回到 A 用缓存的主机，不再探测")
    }

    func testServerInfo401ThenSearch401ReportsSearchError() async throws {
        let http = RoutingHTTP(routes: [
            probeURL("x.atlassian.net"): HTTPResponse(
                status: 401, headers: [:], body: Data(#"{"errorMessages":["probe said no"]}"#.utf8)),
            searchURL("x.atlassian.net"): HTTPResponse(
                status: 401, headers: [:], body: Data(#"{"errorMessages":["search said no"]}"#.utf8)),
        ])
        do {
            _ = try await store(http).fetchIssues()
            XCTFail("401 应该抛错")
        } catch let error as JiraError {
            guard case let .http(status, message) = error else { return XCTFail("应该是 .http，实际 \(error)") }
            XCTAssertEqual(status, 401)
            XCTAssertEqual(message, "search said no", "搜索自己的错误照旧优先（文案语义不变）")
        }
        XCTAssertEqual(http.searches.count, 1, "401 不重试")
        XCTAssertEqual(http.probes.count, 1)
    }

    func testServerInfo401WithWorkingSearchStillReturnsIssues() async throws {
        // 探测失败只是退回：搜索真取到了工单就照常给，不把成功变成错误。
        let http = RoutingHTTP(routes: [
            probeURL("x.atlassian.net"): HTTPResponse(status: 401, headers: [:], body: Data()),
            searchURL("x.atlassian.net"): ok(page([issueJSON("PROJ-1")], isLast: true)),
        ])
        let issues = try await store(http).fetchIssues()
        XCTAssertEqual(issues.map(\.key), ["PROJ-1"])
    }

    func testPaginationStaysOnCanonicalHost() async throws {
        let http = FakeHTTP([ok(page([issueJSON("PROJ-1")], isLast: false, next: "t2")),
                             ok(page([issueJSON("PROJ-2")], isLast: true))],
                            serverInfo: ok(serverInfoJSON(baseURL: "https://acme.atlassian.net")))
        let issues = try await store(http).fetchIssues()
        XCTAssertEqual(issues.map(\.key), ["PROJ-1", "PROJ-2"])
        XCTAssertEqual(http.requests.map { $0.url?.absoluteString },
                       [searchURL("acme.atlassian.net"), searchURL("acme.atlassian.net")], "翻页不再探、也不换主机")
        XCTAssertEqual(http.serverInfoRequests.count, 1)
        XCTAssertEqual(http.bodies.last?["nextPageToken"] as? String, "t2")
    }

    func testProbeBacksOffOn429ThenFallsBack() async throws {
        // 探测走同一个退避客户端：429 按 Retry-After 重试，试完仍失败就退回 siteHost。
        let http = FakeHTTP([ok(page([issueJSON("PROJ-1")], isLast: true))],
                            serverInfo: HTTPResponse(status: 429, headers: ["Retry-After": "0"], body: Data()))
        let issues = try await store(http).fetchIssues()
        XCTAssertEqual(issues.map(\.key), ["PROJ-1"])
        XCTAssertEqual(http.serverInfoRequests.count, 4, "maxAttempts=4")
        XCTAssertEqual(http.requests.first?.url?.absoluteString, searchURL("x.atlassian.net"))
    }
}
