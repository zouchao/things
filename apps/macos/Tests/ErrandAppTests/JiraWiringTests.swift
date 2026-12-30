// N51 Task 10：Jira 接进应用。工厂、构造、注入（列表＋侧边栏）、DayClock、设置页。
// 走真实启动路径，只把会碰到系统的部分换成替身；Jira 数据源是假的，不出网、不碰用户的钥匙串。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandSidebar

@MainActor
private final class WiringJiraStore: JiraIssueStore {
    var stored: [JiraIssue] = []
    private(set) var fetches = 0
    var isConfigured: Bool { true }
    func fetchIssues() async throws -> [JiraIssue] {
        fetches += 1
        return stored
    }
}

@MainActor
final class JiraWiringTests: XCTestCase {
    private var apps: [ErrandApplication] = []
    private var dirs: [URL] = []
    private let d = LocalDay(year: 2026, month: 12, day: 29)

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        for app in apps { app.shutdown() }
        apps.removeAll()
        for dir in dirs { try? FileManager.default.removeItem(at: dir) }
        super.tearDown()
    }

    /// Unix socket 路径最长 104 字节：临时目录短一点。
    private func directory() throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/n51-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        return dir
    }

    private struct Fixture {
        let app: ErrandApplication
        let service: JiraService
        let store: WiringJiraStore
        let preferences: JiraPreferences
        let now: () -> Date
        let advance: (TimeInterval) -> Void
    }

    private func launched(enabled: Bool = false, arguments: [String] = ["Errand", "--no-window-state"]) throws -> Fixture {
        let dir = try directory()
        let fake = WiringJiraStore()
        fake.stored = [JiraIssue(id: "1", key: "PROJ-1", summary: "修登录超时", statusName: "进行中",
                                 statusCategory: "indeterminate")]
        let preferences = JiraPreferences(defaults: scratchDefaults(), library: dir)
        preferences.site = "errand.atlassian.net"
        preferences.email = "me@example.com"
        preferences.jql = "assignee = currentUser()"
        preferences.enabled = enabled
        var current = Date(timeIntervalSince1970: 1_800_000_000)
        let service = JiraService(store: fake, preferences: preferences, now: { current })
        service.log = { _ in }
        service.openURL = { _ in true }
        var services = AppServices()
        services.defaults = scratchDefaults()
        services.hotKeys = FakeHotKeys()
        services.statusItem = { FakeStatusItem() }
        services.loginItem = FakeLoginItem()
        services.reminders = { ReminderService(center: FakeCenter(), library: $0) }
        services.secrets = InMemorySecretStore()
        services.installsMenu = false
        services.jira = { _ in service }
        let app = ErrandApplication(paths: AppPaths(directory: dir), localizer: Localizer(languages: ["zh-Hans"]),
                                    arguments: arguments, services: services)
        app.launchPresentationDelay = 0
        app.services.activate = {}
        app.services.terminate = {}
        apps.append(app)
        app.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
        if !arguments.contains(where: { $0.hasPrefix("--smoke") }) {
            app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        }
        return Fixture(app: app, service: service, store: fake, preferences: preferences,
                       now: { current }, advance: { current = current.addingTimeInterval($0) })
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(nanoseconds: 2_000_000) }
    }

    /// 让排队的取数（如果有）跑一遍：断言「什么都没发生」用。
    private func spin() async {
        for _ in 0..<50 { await Task.yield() }
    }

    func testServicesFactoryBuildsJira() {
        let services = AppServices()
        // 试用库：偏好带库前缀，读不到用户真实的开关。
        let trial = services.jira(URL(fileURLWithPath: "/tmp/n51-factory-lib"))
        XCTAssertFalse(trial.isEnabled, "默认关")
        XCTAssertNotNil(services.jira(nil))
    }

    /// N65：只注入列表，侧边栏不再有 Jira 入口（那一组去掉了）。
    func testWireInjectsTheListOnly() throws {
        let f = try launched()
        let window = try XCTUnwrap(f.app.main)
        XCTAssertTrue(window.list.jira === f.app.jira)
        XCTAssertTrue(f.app.jira === f.service)
        XCTAssertFalse(window.sidebar.items.contains { $0.view == .jira })
        // 多开的窗口也接上列表，侧边栏一样没有 Jira。
        let second = try XCTUnwrap(f.app.newWindow(showing: .today))
        XCTAssertTrue(second.list.jira === f.app.jira)
        XCTAssertFalse(second.sidebar.items.contains { $0.view == .jira })
    }

    /// N65（取代 N51 Review Focus 5）：真的应用里拨动开关，侧边栏一行也不变；
    /// 这一页仍然开得了，行来自服务，核心一条都没查。
    func testTheSwitchLeavesTheSidebarAloneInTheRealApp() throws {
        let f = try launched()
        let window = try XCTUnwrap(f.app.main)
        let views = window.sidebar.items.map(\.view)
        XCTAssertFalse(views.contains(.jira))
        f.service.setEnabled(true)
        XCTAssertEqual(window.sidebar.items.map(\.view), views)
        // 点开这一页：行来自服务，核心一条都没查。
        window.show(.jira)
        XCTAssertEqual(window.list.modelForApp.rows.map(\.kind), [.notice], "还没取回来，先空态")
        f.service.setEnabled(false)
        XCTAssertEqual(window.sidebar.items.map(\.view), views)
    }

    func testTheJiraListShowsIssuesAfterAFetch() async throws {
        let f = try launched(enabled: true)
        let window = try XCTUnwrap(f.app.main)
        await f.service.reloadAndWait()
        window.show(.jira)
        XCTAssertEqual(window.list.modelForApp.rows.map(\.id), ["jira:PROJ-1"])
        XCTAssertEqual(window.list.modelForApp.rows.first?.title, "修登录超时")
    }

    /// DayClock：.tick 到了轮询间隔才取，.wake 立刻取（服务内部判断，应用只负责把事件转过去）。
    func testDayClockTickDrivesJira() async throws {
        let f = try launched(enabled: true)
        await settle { f.store.fetches >= 1 }
        let afterLaunch = f.store.fetches
        XCTAssertGreaterThanOrEqual(afterLaunch, 1, "启动那一下取过")
        // 间隔没到：不取。
        f.app.dayClockEvent(.tick)
        await spin()
        XCTAssertEqual(f.store.fetches, afterLaunch)
        // 过了 5 分钟：取。
        f.advance(301)
        f.app.dayClockEvent(.tick)
        await settle { f.store.fetches > afterLaunch }
        XCTAssertEqual(f.store.fetches, afterLaunch + 1)
        // 唤醒：立刻取，不等间隔。
        let before = f.store.fetches
        f.app.dayClockEvent(.wake)
        await settle { f.store.fetches > before }
        XCTAssertEqual(f.store.fetches, before + 1)
    }

    /// 关着的时候 DayClock 什么都不做（不发请求）。
    func testDayClockDoesNothingWhileJiraIsOff() async throws {
        let f = try launched()
        f.app.dayClockEvent(.tick)
        f.app.dayClockEvent(.wake)
        await spin()
        XCTAssertEqual(f.store.fetches, 0)
    }

    /// 过了零点：即使轮询间隔还没到，也要重新取（到期日按本地日显示）。
    /// 磁盘库跟着系统时钟走（advance 会被核心拒绝），所以这里直接给跨日的那一支喂 dayChanged。
    func testCrossDayTellsJira() async throws {
        let f = try launched(enabled: true)
        await settle { f.store.fetches >= 1 }
        let before = f.store.fetches
        // 间隔没到：光是 tick 不取。
        f.app.jiraClock(.tick, dayChanged: false)
        await spin()
        XCTAssertEqual(f.store.fetches, before)
        // 跨日：取。
        f.app.jiraClock(.tick, dayChanged: true)
        await settle { f.store.fetches > before }
        XCTAssertEqual(f.store.fetches, before + 1)
    }

    /// 设置页拿到同一个服务：在那里拨动开关，应用的服务跟着变。
    /// N65：侧边栏不再有 Jira 入口，所以开关不再改侧边栏一行；这一页仍然从快速查找进得去。
    func testSettingsGetsTheSameService() throws {
        let f = try launched()
        let window = try XCTUnwrap(f.app.main)
        let views = window.sidebar.items.map(\.view)
        window.onSettings?()
        let settings = try XCTUnwrap(f.app.settings)
        settings.select(tab: "settings.tab.jira")
        XCTAssertEqual(settings.jiraEnabled.state, .off)
        settings.jiraEnabled.state = .on
        settings.jiraEnabled.sendAction(settings.jiraEnabled.action, to: settings.jiraEnabled.target)
        XCTAssertTrue(f.service.isEnabled)
        XCTAssertEqual(window.sidebar.items.map(\.view), views, "开关不动侧边栏")
        window.show(.jira)
        XCTAssertEqual(window.currentView, .jira, "页仍然开得了")
    }

    /// `--smoke`：不构造 Jira（不读钥匙串、不出网），和日历、提醒一样。
    func testSmokeSkipsTheRealConstruction() throws {
        var built = 0
        let dir = try directory()
        var services = AppServices()
        services.defaults = scratchDefaults()
        services.hotKeys = FakeHotKeys()
        services.statusItem = { FakeStatusItem() }
        services.loginItem = FakeLoginItem()
        services.installsMenu = false
        services.jira = { _ in
            built += 1
            return JiraService(store: WiringJiraStore(), preferences: JiraPreferences(defaults: self.scratchDefaults()))
        }
        let app = ErrandApplication(paths: AppPaths(directory: dir), localizer: Localizer(languages: ["zh-Hans"]),
                                    arguments: ["Errand", "--smoke"], services: services)
        apps.append(app)
        app.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
        XCTAssertEqual(built, 0)
        XCTAssertNil(app.jira)
    }
}