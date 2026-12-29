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

    init(_ responses: [HTTPResponse]) { script = responses }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        nextResult(for: request)
    }

    private func nextResult(for request: URLRequest) -> HTTPResponse {
        lock.lock()
        defer { lock.unlock() }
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
}
