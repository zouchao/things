// N50 Task 5：Jira 服务。形状照 CalendarServiceTests：假数据源＋内存偏好，openURL 注入（不真开浏览器）。
// 钉住 Review Focus 1（401 保留上次缓存＋状态报错，不弹登录/浏览器）——协调者拍板的 F3。

import ErrandApp
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import Foundation
import XCTest

@MainActor
final class FakeJiraStore: JiraIssueStore {
    var configured = true
    var stored: [JiraIssue] = []
    var failure: Error?
    /// fetchIssues 被调了几次（轮询间隔有没有生效）。
    private(set) var fetches = 0

    var isConfigured: Bool { configured }

    func fetchIssues() async throws -> [JiraIssue] {
        fetches += 1
        if let failure { throw failure }
        return stored
    }
}

/// N63：按 URL 绝对串路由的假 HTTP（ErrandAppTests 内共用，设置页那个用例也用它）。
/// 没登记的 URL 一律 404——请求发错主机不会被宽容的替身掩盖。
final class JiraRoutingHTTP: HTTPPerforming, @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [String: HTTPResponse]
    private var recorded: [URLRequest] = []

    init(routes: [String: HTTPResponse]) { self.routes = routes }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        nextResult(for: request)
    }

    private func nextResult(for request: URLRequest) -> HTTPResponse {
        lock.lock(); defer { lock.unlock() }
        recorded.append(request)
        return routes[request.url?.absoluteString ?? ""] ?? HTTPResponse(status: 404, headers: [:], body: Data())
    }

    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return recorded }
    var probes: [URLRequest] { requests.filter { $0.url?.path == "/rest/api/2/serverInfo" } }
    var searches: [URLRequest] { requests.filter { $0.url?.path == "/rest/api/3/search/jql" } }

    static func ok(_ json: String) -> HTTPResponse {
        HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: Data(json.utf8))
    }
}

@MainActor
final class JiraServiceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var current = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        super.setUp()
        defaults = scratchDefaults()
        current = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private func issue(_ key: String) -> JiraIssue {
        JiraIssue(id: key, key: key, summary: "修一下 \(key)", statusName: "In Progress", statusCategory: "indeterminate")
    }

    /// 配置好、开关打开的服务。
    private func fixture(enabled: Bool = true) -> (FakeJiraStore, JiraService) {
        let fake = FakeJiraStore()
        let preferences = JiraPreferences(defaults: defaults)
        preferences.site = "x.atlassian.net"
        preferences.email = "me@example.com"
        preferences.jql = "assignee = currentUser()"
        preferences.enabled = enabled
        let service = JiraService(store: fake, preferences: preferences, now: { self.current })
        service.log = { _ in }
        service.openURL = { _ in true }
        return (fake, service)
    }

    private func settle() async {
        for _ in 0..<50 { await Task.yield() }
    }

    // MARK: 开关与缓存

    func testDisabledReturnsEmpty() async {
        let (fake, service) = fixture(enabled: false)
        fake.stored = [issue("PROJ-1")]
        XCTAssertFalse(service.isEnabled)
        XCTAssertEqual(service.status, .disabled)
        await service.reloadAndWait()
        XCTAssertTrue(service.issues().isEmpty)
        XCTAssertEqual(fake.fetches, 0, "关着的时候不发请求")
    }

    func testReloadPopulatesCacheAndReadyStatus() async {
        let (fake, service) = fixture()
        fake.stored = [issue("PROJ-1"), issue("PROJ-2")]
        await service.reloadAndWait()
        XCTAssertEqual(service.issues().map(\.key), ["PROJ-1", "PROJ-2"])
        XCTAssertEqual(service.status, .ready(count: 2))
        XCTAssertEqual(fake.fetches, 1)
    }

    func testDisablingHidesIssuesWithoutForgettingThem() async {
        let (fake, service) = fixture()
        fake.stored = [issue("PROJ-1")]
        await service.reloadAndWait()
        service.setEnabled(false)
        XCTAssertTrue(service.issues().isEmpty)
        XCTAssertEqual(service.status, .disabled)
        service.setEnabled(true)
        XCTAssertEqual(service.issues().map(\.key), ["PROJ-1"], "重新打开先显示上次的，再刷新")
    }

    // MARK: 出错（Review Focus 1 / F3）

    func testFailureKeepsCacheAndSetsError() async {
        let (fake, service) = fixture()
        fake.stored = [issue("PROJ-1")]
        await service.reloadAndWait()
        var statusChanges = 0
        service.onStatus = { statusChanges += 1 }
        fake.failure = JiraError.http(status: 401, message: "Unauthorized")
        await service.reloadAndWait()
        XCTAssertEqual(service.issues().map(\.key), ["PROJ-1"], "凭证过期也照常显示上次的数据")
        guard case let .error(message) = service.status else { return XCTFail("状态应该是 .error，实际 \(service.status)") }
        XCTAssertTrue(message.contains("凭证") || message.contains("登录"), "实际：\(message)")
        XCTAssertGreaterThan(statusChanges, 0, "设置页要能收到状态变化")
    }

    func testFailureWithNoCacheIsEmpty() async {
        let (fake, service) = fixture()
        fake.failure = JiraError.http(status: 401, message: "Unauthorized")
        await service.reloadAndWait()
        XCTAssertTrue(service.issues().isEmpty, "从来没成功过才空态")
        guard case .error = service.status else { return XCTFail("状态应该是 .error，实际 \(service.status)") }
    }

    func testFailureNeverOpensABrowserOrLogin() async {
        let (fake, service) = fixture()
        var opened: [URL] = []
        service.openURL = { opened.append($0); return true }
        fake.failure = JiraError.http(status: 401, message: "Unauthorized")
        await service.reloadAndWait()
        service.listOpened()
        await settle()
        XCTAssertTrue(opened.isEmpty, "凭证失效不自动弹登录，也不跳浏览器（F3）")
    }

    func testFailureNotifiesSubscribers() async {
        let (fake, service) = fixture()
        fake.stored = [issue("PROJ-1")]
        await service.reloadAndWait()
        var notified = 0
        _ = service.subscribe { notified += 1 }
        fake.failure = JiraError.network("offline")
        await service.reloadAndWait()
        XCTAssertEqual(notified, 1)
        XCTAssertEqual(service.issues().count, 1)
    }

    func testNotConfiguredReportsNeedsConfigurationWithoutFetching() async {
        let (fake, service) = fixture()
        fake.configured = false
        await service.reloadAndWait()
        XCTAssertEqual(service.status, .needsConfiguration)
        XCTAssertEqual(fake.fetches, 0)
    }

    func testRecoveryAfterErrorReplacesCache() async {
        let (fake, service) = fixture()
        fake.failure = JiraError.network("offline")
        await service.reloadAndWait()
        fake.failure = nil
        fake.stored = [issue("PROJ-9")]
        await service.reloadAndWait()
        XCTAssertEqual(service.issues().map(\.key), ["PROJ-9"])
        XCTAssertEqual(service.status, .ready(count: 1))
    }

    // MARK: 打开（只读）

    func testOpenRoutesToBrowser() {
        let (_, service) = fixture()
        var opened: [URL] = []
        service.openURL = { opened.append($0); return true }
        service.open(issue("PROJ-12"))
        XCTAssertEqual(opened.map(\.absoluteString), ["https://x.atlassian.net/browse/PROJ-12"])
    }

    func testOpenWithoutSiteDoesNothing() {
        let (_, service) = fixture()
        service.preferences.site = ""
        var opened: [URL] = []
        service.openURL = { opened.append($0); return true }
        service.open(issue("PROJ-12"))
        XCTAssertTrue(opened.isEmpty)
    }

    // MARK: 订阅

    func testSubscribeUnsubscribe() async {
        let (fake, service) = fixture()
        var notified = 0
        let token = service.subscribe { notified += 1 }
        fake.stored = [issue("PROJ-1")]
        await service.reloadAndWait()
        XCTAssertEqual(notified, 1)
        service.unsubscribe(token)
        await service.reloadAndWait()
        XCTAssertEqual(notified, 1, "退订以后不再通知")
    }

    // MARK: 轮询

    func testTickRespectsPollInterval() async {
        let (fake, service) = fixture()
        service.clock(.tick)
        await settle()
        XCTAssertEqual(fake.fetches, 1, "第一次 tick 就取")

        current = current.addingTimeInterval(100)
        service.clock(.tick)
        await settle()
        XCTAssertEqual(fake.fetches, 1, "没到 5 分钟不取")

        current = current.addingTimeInterval(200)   // 距上次 300 秒
        service.clock(.tick)
        await settle()
        XCTAssertEqual(fake.fetches, 2)
    }

    func testWakeAndTimeZoneChangedForceRefresh() async {
        let (fake, service) = fixture()
        service.clock(.tick)
        await settle()
        XCTAssertEqual(fake.fetches, 1)
        current = current.addingTimeInterval(5)
        service.clock(.wake)
        await settle()
        XCTAssertEqual(fake.fetches, 2, "唤醒立刻刷新")
        service.clock(.timeZoneChanged)
        await settle()
        XCTAssertEqual(fake.fetches, 3, "时区变了立刻刷新")
        service.clock(.launch)
        await settle()
        XCTAssertEqual(fake.fetches, 4)
    }

    func testClockDoesNothingWhileDisabled() async {
        let (fake, service) = fixture(enabled: false)
        service.clock(.tick)
        service.clock(.wake)
        service.dayChanged()
        service.listOpened()
        await settle()
        XCTAssertEqual(fake.fetches, 0)
    }

    func testCustomPollIntervalIsHonoured() async {
        let fake = FakeJiraStore()
        let preferences = JiraPreferences(defaults: defaults)
        preferences.enabled = true
        let service = JiraService(store: fake, preferences: preferences, now: { self.current }, pollInterval: 60)
        service.log = { _ in }
        service.clock(.tick)
        await settle()
        current = current.addingTimeInterval(61)
        service.clock(.tick)
        await settle()
        XCTAssertEqual(fake.fetches, 2)
    }

    func testDayChangedAndListOpenedReload() async {
        let (fake, service) = fixture()
        service.dayChanged()
        await settle()
        XCTAssertEqual(fake.fetches, 1)
        service.listOpened()
        await settle()
        XCTAssertEqual(fake.fetches, 2, "打开列表就刷新，不等轮询")
    }

    func testReloadSchedulesTheFetch() async {
        let (fake, service) = fixture()
        fake.stored = [issue("PROJ-1")]
        service.reload()
        await settle()
        XCTAssertEqual(fake.fetches, 1)
        XCTAssertEqual(service.issues().map(\.key), ["PROJ-1"])
    }

    func testSetEnabledNotifies() async {
        let (_, service) = fixture(enabled: false)
        var changes = 0
        service.onStatus = { changes += 1 }
        service.setEnabled(true)
        XCTAssertTrue(service.isEnabled)
        XCTAssertTrue(service.preferences.enabled)
        XCTAssertGreaterThan(changes, 0)
        service.setEnabled(false)
        XCTAssertFalse(service.isEnabled)
        XCTAssertFalse(JiraPreferences(defaults: defaults).enabled, "开关写进本机偏好")
    }

    // MARK: 规范主机与浏览链接（N63）

    /// 真实 JiraRestStore ＋ 假 HTTP：REST 走 serverInfo 的规范主机，浏览链接仍用用户配置的域名。
    private func customDomainFixture(_ http: JiraRoutingHTTP) throws -> JiraService {
        let preferences = JiraPreferences(defaults: defaults)
        preferences.site = "https://cloud.jira.example.com"
        preferences.email = "me@example.com"
        preferences.jql = "assignee = currentUser()"
        preferences.enabled = true
        let secrets = InMemorySecretStore()
        try secrets.set("tok", service: JiraRestStore.secretService, account: JiraRestStore.secretAccount)
        let service = JiraService(store: JiraRestStore(http: http, secrets: secrets, preferences: preferences),
                                  preferences: preferences)
        service.log = { _ in }
        service.openURL = { _ in true }
        return service
    }

    private func customDomainRoutes() -> [String: HTTPResponse] {
        [
            "https://cloud.jira.example.com/rest/api/2/serverInfo":
                JiraRoutingHTTP.ok(#"{"baseUrl":"https://acme.atlassian.net","displayUrl":"https://cloud.jira.example.com"}"#),
            "https://cloud.jira.example.com/rest/api/3/search/jql":
                JiraRoutingHTTP.ok(#"{"issues":[],"isLast":true}"#),
            "https://acme.atlassian.net/rest/api/3/search/jql":
                JiraRoutingHTTP.ok(#"{"issues":[{"id":"1","key":"PROJ-1","fields":{"summary":"修登录超时","status":{"name":"进行中","statusCategory":{"key":"indeterminate"}}}}],"isLast":true}"#),
        ]
    }

    func testBrowseURLKeepsConfiguredDomainAfterCanonicalFetch() async throws {
        let http = JiraRoutingHTTP(routes: customDomainRoutes())
        let service = try customDomainFixture(http)
        await service.reloadAndWait()
        XCTAssertEqual(service.status, .ready(count: 1))
        XCTAssertEqual(service.issues().map(\.key), ["PROJ-1"])
        XCTAssertEqual(http.searches.map { $0.url?.host }, ["acme.atlassian.net"], "REST 走规范主机")
        XCTAssertEqual(http.probes.count, 1)

        // 浏览器里自定义域名是好的（＝serverInfo 的 displayUrl）：链接不跟着 REST 换主机。
        var opened: [URL] = []
        service.openURL = { opened.append($0); return true }
        service.open(try XCTUnwrap(service.issues().first))
        XCTAssertEqual(opened.map(\.absoluteString), ["https://cloud.jira.example.com/browse/PROJ-1"])
    }

    func testServerInfoCredentialsErrorReachesStatus() async throws {
        let routes = [
            "https://cloud.jira.example.com/rest/api/2/serverInfo":
                HTTPResponse(status: 401, headers: [:], body: Data(#"{"errorMessages":["token rejected"]}"#.utf8)),
            "https://cloud.jira.example.com/rest/api/3/search/jql":
                JiraRoutingHTTP.ok(#"{"issues":[],"isLast":true}"#),
        ]
        let service = try customDomainFixture(JiraRoutingHTTP(routes: routes))
        await service.reloadAndWait()
        let expected = JiraError.http(status: 401, message: "token rejected")
        XCTAssertEqual(service.lastError, expected, "serverInfo 的 401 不静默吞")
        XCTAssertEqual(service.status, .error(expected.userMessage))
        XCTAssertTrue(service.issues().isEmpty, "从来没成功过：空态，不是「0 条」的假成功")
    }

    // MARK: N73 取数途中关掉

    /// 挂住的取数：放行之前不返回；记下自己有没有被取消。
    @MainActor
    private final class HeldJiraStore: JiraIssueStore {
        var isConfigured: Bool { true }
        var stored: [JiraIssue] = []
        private(set) var fetches = 0
        private(set) var cancelled = 0
        private var gates: [CheckedContinuation<Void, Never>] = []
        func fetchIssues() async throws -> [JiraIssue] {
            fetches += 1
            await withCheckedContinuation { gates.append($0) }
            if Task.isCancelled { cancelled += 1; throw CancellationError() }
            return stored
        }
        var waiting: Int { gates.count }
        func release() { let g = gates; gates = []; g.forEach { $0.resume() } }
    }

    /// 关掉的那一刻正在取：那一趟被取消（429 退避也跟着停，不再接着发），回来也不把状态翻回「已连接」；
    /// 马上再打开就重新取一趟，不会被旧的那趟挡住或盖掉。
    func testTurningOffWhileFetchingCancelsItAndStaysOff() async throws {
        let store = HeldJiraStore()
        store.stored = [JiraIssue(id: "1", key: "P-1", summary: "x", statusName: "s", statusCategory: "new")]
        let service = JiraService(store: store, preferences: JiraPreferences(defaults: scratchDefaults()))
        service.log = { _ in }
        service.setEnabled(true)
        for _ in 0..<200 where store.waiting == 0 { await Task.yield() }
        XCTAssertEqual(store.fetches, 1)
        service.setEnabled(false)
        XCTAssertEqual(service.status, .disabled)
        store.release()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(store.cancelled, 1, "在途那一趟取消了")
        XCTAssertEqual(service.status, .disabled, "回来也还是关着")
        XCTAssertNil(service.lastError)
        // 关了马上开：旧的还没回来也照样重新取。
        service.setEnabled(true)
        for _ in 0..<200 where store.waiting == 0 { await Task.yield() }
        service.setEnabled(false)
        service.setEnabled(true)
        for _ in 0..<200 where store.waiting < 2 { await Task.yield() }
        XCTAssertEqual(store.waiting, 2, "新开的那一趟没被旧的挡住")
        store.release()
        for _ in 0..<200 where service.status == .loading { await Task.yield() }
        XCTAssertEqual(service.status, .ready(count: 1))
    }
}
