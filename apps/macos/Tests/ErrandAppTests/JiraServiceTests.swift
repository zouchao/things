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
}
