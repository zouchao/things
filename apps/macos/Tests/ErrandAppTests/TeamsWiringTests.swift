// N53 Task 7：Teams 接进应用。工厂、构造、composite 注入列表、DayClock、设置页。
// 走真实启动路径，只把会碰到系统的部分换成替身；Teams 数据源和登录都是假的，不出网、不开浏览器、
// 不碰用户的钥匙串。**Jira（N51）的接线照旧**：Teams 是加上去的，不是替换。

import AppKit
import AuthenticationServices
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
final class TeamsWiringTests: XCTestCase {
    private var apps: [ErrandApplication] = []
    private var dirs: [URL] = []
    private let d = LocalDay.today()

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
        let dir = URL(fileURLWithPath: "/tmp/n53-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        return dir
    }

    private func at(_ day: LocalDay, _ hour: Int) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: hour))!
    }

    private struct Fixture {
        let app: ErrandApplication
        let service: TeamsService
        let store: FakeTeamsStore
        let auth: FakeTeamsAuth
        let apple: CalendarService
        let appleStore: FakeCalendarStore
        let advance: (TimeInterval) -> Void
    }

    private func launched(enabled: Bool = false, arguments: [String] = ["Errand", "--no-window-state"]) throws -> Fixture {
        let dir = try directory()
        let store = FakeTeamsStore()
        store.stored = [CalendarEvent(id: "t1", title: "Teams 周会", start: at(d, 9), end: at(d, 10),
                                      calendarID: GraphCalendar.id, calendarTitle: GraphCalendar.title,
                                      color: GraphCalendar.color)]
        store.links["t1"] = URL(string: "https://teams.microsoft.com/l/meetup-join/t1")!
        let auth = FakeTeamsAuth()
        auth.loggedIn = true
        auth.store = store
        let preferences = TeamsPreferences(defaults: scratchDefaults(), library: dir)
        preferences.enabled = enabled
        var current = at(d, 12)
        let service = TeamsService(store: store, auth: auth, preferences: preferences, now: { current })
        service.log = { _ in }
        service.openURL = { _ in true }

        let appleStore = FakeCalendarStore()
        appleStore.access = .granted
        appleStore.items = [CalendarInfo(id: "work", title: "工作", color: .fallback, sourceTitle: "iCloud")]
        appleStore.stored = [CalendarEvent(id: "a1", title: "苹果的会", start: at(d, 11), end: at(d, 12),
                                           calendarID: "work", calendarTitle: "工作")]
        let applePreferences = CalendarPreferences(defaults: scratchDefaults(), library: dir)
        applePreferences.enabled = true
        let apple = CalendarService(events: appleStore, preferences: applePreferences)
        apple.log = { _ in }

        var services = AppServices()
        services.defaults = scratchDefaults()
        services.hotKeys = FakeHotKeys()
        services.statusItem = { FakeStatusItem() }
        services.loginItem = FakeLoginItem()
        services.reminders = { ReminderService(center: FakeCenter(), library: $0) }
        services.secrets = InMemorySecretStore()
        services.installsMenu = false
        services.calendars = { _ in apple }
        services.teams = { _, _ in service }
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
        return Fixture(app: app, service: service, store: store, auth: auth, apple: apple, appleStore: appleStore,
                       advance: { current = current.addingTimeInterval($0) })
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(nanoseconds: 2_000_000) }
    }

    private func spin() async {
        for _ in 0..<50 { await Task.yield() }
    }

    // MARK: 工厂

    func testServicesFactoryBuildsTeams() {
        let services = AppServices()
        // 试用库：偏好带库前缀，读不到用户真实的开关。
        let trial = services.teams(URL(fileURLWithPath: "/tmp/n53-factory-lib"), { nil })
        XCTAssertFalse(trial.isEnabled, "默认关")
        XCTAssertNotNil(services.teams(nil, { nil }))
    }

    /// client_id：建造期占位，真实值经环境注入（不进偏好、不进会同步的核心设置表）。
    func testClientIDIsAPlaceholderUntilItIsInjected() {
        XCTAssertEqual(AppServices.teamsClientID(environment: [:]), AppServices.teamsClientIDPlaceholder)
        XCTAssertEqual(AppServices.teamsClientID(environment: ["ERRAND_TEAMS_CLIENT_ID": "abc-123"]), "abc-123")
        XCTAssertEqual(AppServices.teamsClientID(environment: ["ERRAND_TEAMS_CLIENT_ID": "   "]),
                       AppServices.teamsClientIDPlaceholder)
        XCTAssertNotEqual(AppServices.teamsClientIDPlaceholder, "")
    }

    // MARK: 注入

    func testWireInjectsComposite() throws {
        let f = try launched()
        let window = try XCTUnwrap(f.app.main)
        XCTAssertTrue(window.list.calendar is CombinedEventsProvider, "列表接的是合并后的 provider")
        XCTAssertTrue(window.list.calendar === f.app.combinedCalendars)
        XCTAssertTrue(f.app.teams === f.service)
        // 多开的窗口接同一个 composite。
        let second = try XCTUnwrap(f.app.newWindow(showing: .today))
        XCTAssertTrue(second.list.calendar === f.app.combinedCalendars)
        // Jira 的列表接线没被动过（N65 起侧边栏没有 Jira 入口）。
        XCTAssertTrue(window.list.jira === f.app.jira)
        XCTAssertFalse(window.sidebar.items.contains { $0.view == .jira })
    }

    /// Teams 会议和 Apple 事件在同一个事件块里（今天页），按时间排。
    func testTeamsMeetingsMergeIntoTheCalendarBlock() async throws {
        let f = try launched(enabled: true)
        let window = try XCTUnwrap(f.app.main)
        await settle { f.store.fetches >= 1 }
        window.show(.today)
        let events = window.list.modelForTesting.rows.filter { $0.kind == .event }
        XCTAssertEqual(events.compactMap { $0.event?.title }, ["Teams 周会", "苹果的会"])
        XCTAssertEqual(events.first?.eventBlock, .first, "两行在同一个灰底块里")
        XCTAssertEqual(events.last?.eventBlock, .last)
        XCTAssertEqual(events.first?.eventColor, GraphCalendar.color, "Teams 紫点区分来源")
    }

    /// Teams 关着时 Apple 事件照旧（没把日历弄坏）。
    func testAppleEventsStillShowWhileTeamsIsOff() throws {
        let f = try launched()
        let window = try XCTUnwrap(f.app.main)
        window.show(.today)
        let events = window.list.modelForTesting.rows.filter { $0.kind == .event }
        XCTAssertEqual(events.compactMap { $0.event?.title }, ["苹果的会"])
    }

    /// 点 Teams 那一行跳 joinUrl（composite 路由在真实应用里也成立）。
    func testOpeningATeamsRowUsesTheJoinURL() async throws {
        let f = try launched(enabled: true)
        await settle { f.store.fetches >= 1 }
        var opened: [URL] = []
        f.service.openURL = { opened.append($0); return true }
        f.apple.openURL = { opened.append($0); return true }
        let composite = try XCTUnwrap(f.app.combinedCalendars)
        let meeting = try XCTUnwrap(f.store.stored.first)
        composite.open(meeting)
        XCTAssertEqual(opened.map(\.host), ["teams.microsoft.com"])
        let appleEvent = try XCTUnwrap(f.appleStore.stored.first)
        composite.open(appleEvent)
        XCTAssertEqual(opened.last?.scheme, "ical")
    }

    // MARK: DayClock

    func testDayClockTickDrivesTeams() async throws {
        let f = try launched(enabled: true)
        await settle { f.store.fetches >= 1 }
        let afterLaunch = f.store.fetches
        f.app.dayClockEvent(.tick)
        await spin()
        XCTAssertEqual(f.store.fetches, afterLaunch, "间隔没到不取")
        f.advance(301)
        f.app.dayClockEvent(.tick)
        await settle { f.store.fetches > afterLaunch }
        XCTAssertEqual(f.store.fetches, afterLaunch + 1)
        let before = f.store.fetches
        f.app.dayClockEvent(.wake)
        await settle { f.store.fetches > before }
        XCTAssertEqual(f.store.fetches, before + 1)
    }

    func testDayClockDoesNothingWhileTeamsIsOff() async throws {
        let f = try launched()
        f.app.dayClockEvent(.tick)
        f.app.dayClockEvent(.wake)
        await spin()
        XCTAssertEqual(f.store.fetches, 0)
        XCTAssertEqual(f.auth.logins, 0, "DayClock 不登录（F2）")
    }

    /// 过了零点：即使轮询间隔还没到也要重新抓（窗口滚到新的一天）。
    func testCrossDayTellsTeams() async throws {
        let f = try launched(enabled: true)
        await settle { f.store.fetches >= 1 }
        let before = f.store.fetches
        f.app.teamsClock(.tick, dayChanged: false)
        await spin()
        XCTAssertEqual(f.store.fetches, before)
        f.app.teamsClock(.tick, dayChanged: true)
        await settle { f.store.fetches > before }
        XCTAssertEqual(f.store.fetches, before + 1)
    }

    // MARK: 设置页

    func testSettingsGetsTheSameService() async throws {
        let f = try launched()
        let window = try XCTUnwrap(f.app.main)
        window.onSettings?()
        let settings = try XCTUnwrap(f.app.settings)
        settings.select(tab: "settings.tab.teams")
        XCTAssertEqual(settings.teamsEnabled.state, .off)
        settings.teamsEnabled.state = .on
        settings.teamsEnabled.sendAction(settings.teamsEnabled.action, to: settings.teamsEnabled.target)
        XCTAssertTrue(f.service.isEnabled)
        await settle { f.store.fetches >= 1 }
        window.show(.today)
        XCTAssertEqual(window.list.modelForTesting.rows.filter { $0.kind == .event }.compactMap { $0.event?.title },
                       ["Teams 周会", "苹果的会"], "设置页打开开关，列表跟着出现 Teams 会议")
        XCTAssertEqual(f.auth.logins, 0, "开关不登录（F2）")
    }

    /// 浏览器会话的 presentation anchor：macOS 上 ASWebAuthenticationSession 必须挂在窗口上，
    /// 工厂传的是设置窗口。这里只造会话、**不 start()**：不开浏览器、不抢前台。
    /// 真正的 Microsoft 登录端到端要用户的 Entra client_id，留给发布前。
    func testTheSettingsWindowAnchorsTheMicrosoftSignIn() throws {
        let f = try launched()
        let window = try XCTUnwrap(f.app.main)
        window.onSettings?()
        let settings = try XCTUnwrap(f.app.settings)
        let anchorWindow = try XCTUnwrap(settings.window)
        let config = OAuthConfig(clientID: AppServices.teamsClientID(environment: [:]))
        let url = GraphAuthURL.authorize(config: config, challenge: PKCE.generate().challenge, state: "st")
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: config.callbackScheme) { _, _ in }
        let web = ASWebAuthenticator(anchor: { anchorWindow })
        XCTAssertTrue(web.presentationAnchor(for: session) === anchorWindow)
        XCTAssertEqual(config.callbackScheme, "msauth.app.errand.dev", "回调 scheme 要和 Info.plist 里注册的一致")
        XCTAssertEqual(config.authority, "common")
        XCTAssertTrue(config.scopes.contains("offline_access"))
        XCTAssertTrue(config.scopes.contains("Calendars.Read"))
    }

    /// `--smoke`：不构造 Teams（不读钥匙串、不出网），和日历、Jira、提醒一样。
    func testSmokeSkipsTheRealConstruction() throws {
        var built = 0
        let dir = try directory()
        var services = AppServices()
        services.defaults = scratchDefaults()
        services.hotKeys = FakeHotKeys()
        services.statusItem = { FakeStatusItem() }
        services.loginItem = FakeLoginItem()
        services.installsMenu = false
        services.teams = { _, _ in
            built += 1
            return TeamsService(store: FakeTeamsStore(), auth: FakeTeamsAuth(),
                                preferences: TeamsPreferences(defaults: self.scratchDefaults()))
        }
        let app = ErrandApplication(paths: AppPaths(directory: dir), localizer: Localizer(languages: ["zh-Hans"]),
                                    arguments: ["Errand", "--smoke"], services: services)
        apps.append(app)
        app.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
        XCTAssertEqual(built, 0)
        XCTAssertNil(app.teams)
        XCTAssertNil(app.combinedCalendars)
    }

    // MARK: N67 client_id 存偏好（GUI 从 Finder 启动拿不到 shell 环境）

    /// 读序：偏好非空 → 环境变量 → 占位。空白当作没填。
    func testClientIDReadsPreferencesBeforeTheEnvironment() {
        let defaults = scratchDefaults()
        let library = URL(fileURLWithPath: "/tmp/n67-read-order")
        let preferences = TeamsPreferences(defaults: defaults, library: library)
        let env = ["ERRAND_TEAMS_CLIENT_ID": "env-id"]
        XCTAssertEqual(AppServices.teamsClientID(library: library, defaults: defaults, environment: env), "env-id",
                       "没填偏好时环境变量照旧管用（dev／测试）")
        preferences.clientID = "pref-id"
        XCTAssertEqual(AppServices.teamsClientID(library: library, defaults: defaults, environment: env), "pref-id",
                       "偏好优先于环境变量")
        XCTAssertEqual(AppServices.teamsClientID(library: library, defaults: defaults, environment: [:]), "pref-id",
                       "没有环境变量也拿得到——从 Finder／Dock 启动就是这样")
        preferences.clientID = "   "
        XCTAssertEqual(AppServices.teamsClientID(library: library, defaults: defaults, environment: env), "env-id",
                       "空白当作没填")
        preferences.clientID = ""
        XCTAssertEqual(AppServices.teamsClientID(library: library, defaults: defaults, environment: [:]),
                       AppServices.teamsClientIDPlaceholder)
    }

    /// 占位只有一处定义（ErrandPlatform 的 OAuthConfig），AppServices 那个是它的别名。
    func testThereIsOnlyOnePlaceholderDefinition() {
        XCTAssertEqual(AppServices.teamsClientIDPlaceholder, OAuthConfig.placeholderClientID)
    }

    /// 工厂给 OAuth 的 config 读的是偏好，而且**用的时候**才读：填完 client_id 不用重启就能登录。
    func testTheFactorysOAuthConfigFollowsThePreference() {
        let defaults = scratchDefaults()
        let library = URL(fileURLWithPath: "/tmp/n67-factory-config")
        let config = AppServices.teamsOAuthConfig(library: library, defaults: defaults, environment: [:])
        XCTAssertEqual(config.clientID, AppServices.teamsClientIDPlaceholder)
        XCTAssertFalse(config.isConfigured, "没填就是占位，登录会被挡下来")
        TeamsPreferences(defaults: defaults, library: library).clientID = "registered-id"
        XCTAssertEqual(config.clientID, "registered-id", "同一个 config 就看到新值，不是构造时定死的")
        XCTAssertTrue(config.isConfigured)
        let url = GraphAuthURL.authorize(config: config, challenge: "ch", state: "st")
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "client_id" }?.value
        XCTAssertEqual(id, "registered-id")
        XCTAssertEqual(config.callbackScheme, "msauth.app.errand.dev", "回调 scheme 没被动过")
    }

}