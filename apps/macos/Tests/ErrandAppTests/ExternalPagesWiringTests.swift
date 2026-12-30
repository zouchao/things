// N65：侧边栏不再有 Jira 独立组（用户拍板），Jira／Teams／日历改成快速查找里各有单独一页。
// 走真实启动路径，只把会碰到系统的部分换成替身：Jira／Teams 数据源、Apple 事件库、登录都是假的，
// 不出网、不开浏览器、不碰用户的钥匙串（secrets 一律注入 InMemorySecretStore，N66）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
@testable import ErrandQuickFind
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
private final class PagesJiraStore: JiraIssueStore {
    var stored: [JiraIssue] = []
    var isConfigured: Bool { true }
    func fetchIssues() async throws -> [JiraIssue] { stored }
}

@MainActor
final class ExternalPagesWiringTests: XCTestCase {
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

    private func directory() throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/n65-\(UUID().uuidString.prefix(8))", isDirectory: true)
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
        let window: MainWindowController
        let jira: JiraService
        let jiraStore: PagesJiraStore
        let teams: TeamsService
        let teamsStore: FakeTeamsStore
        let apple: CalendarService
        let appleStore: FakeCalendarStore
    }

    private func launched(jiraEnabled: Bool = true, teamsEnabled: Bool = true, calendarEnabled: Bool = true) throws -> Fixture {
        let dir = try directory()
        let jiraStore = PagesJiraStore()
        jiraStore.stored = [JiraIssue(id: "1", key: "PROJ-1", summary: "修登录超时", statusName: "进行中",
                                      statusCategory: "indeterminate")]
        let jiraPreferences = JiraPreferences(defaults: scratchDefaults(), library: dir)
        jiraPreferences.site = "errand.atlassian.net"
        jiraPreferences.email = "me@example.com"
        jiraPreferences.jql = "assignee = currentUser()"
        jiraPreferences.enabled = jiraEnabled
        let jira = JiraService(store: jiraStore, preferences: jiraPreferences)
        jira.log = { _ in }
        jira.openURL = { _ in true }

        let teamsStore = FakeTeamsStore()
        teamsStore.stored = [CalendarEvent(id: "t1", title: "Teams 周会", start: at(d, 9), end: at(d, 10),
                                           calendarID: GraphCalendar.id, calendarTitle: GraphCalendar.title,
                                           color: GraphCalendar.color)]
        teamsStore.links["t1"] = URL(string: "https://teams.microsoft.com/l/meetup-join/t1")!
        let auth = FakeTeamsAuth()
        auth.loggedIn = true
        auth.store = teamsStore
        let teamsPreferences = TeamsPreferences(defaults: scratchDefaults(), library: dir)
        teamsPreferences.enabled = teamsEnabled
        let noon = at(d, 12)
        let teams = TeamsService(store: teamsStore, auth: auth, preferences: teamsPreferences, now: { noon })
        teams.log = { _ in }
        teams.openURL = { _ in true }

        let appleStore = FakeCalendarStore()
        appleStore.access = .granted
        appleStore.items = [CalendarInfo(id: "work", title: "工作", color: .fallback, sourceTitle: "iCloud")]
        appleStore.stored = [CalendarEvent(id: "a1", title: "苹果的会", start: at(d, 11), end: at(d, 12),
                                           calendarID: "work", calendarTitle: "工作")]
        let applePreferences = CalendarPreferences(defaults: scratchDefaults(), library: dir)
        applePreferences.enabled = calendarEnabled
        let apple = CalendarService(events: appleStore, preferences: applePreferences)
        apple.log = { _ in }
        apple.openURL = { _ in true }

        var services = AppServices()
        services.defaults = scratchDefaults()
        services.hotKeys = FakeHotKeys()
        services.statusItem = { FakeStatusItem() }
        services.loginItem = FakeLoginItem()
        services.reminders = { ReminderService(center: FakeCenter(), library: $0) }
        services.secrets = InMemorySecretStore()
        services.installsMenu = false
        services.jira = { _ in jira }
        services.calendars = { _ in apple }
        services.teams = { _, _ in teams }
        let app = ErrandApplication(paths: AppPaths(directory: dir), localizer: Localizer(languages: ["zh-Hans"]),
                                    arguments: ["Errand", "--no-window-state"], services: services)
        app.launchPresentationDelay = 0
        app.services.activate = {}
        app.services.terminate = {}
        apps.append(app)
        app.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        return Fixture(app: app, window: try XCTUnwrap(app.main), jira: jira, jiraStore: jiraStore,
                       teams: teams, teamsStore: teamsStore, apple: apple, appleStore: appleStore)
    }

    private func jump(_ raw: String) throws -> QuickJump {
        try XCTUnwrap(QuickJump(rawValue: raw), "快速跳转里要有 \(raw)")
    }

    private func page(_ key: String) throws -> ViewID {
        try XCTUnwrap(ViewID(key: key), "\(key) 要是一个界面键")
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(nanoseconds: 2_000_000) }
    }

    /// 让排队的取数（如果有）跑一遍：断言「什么都没发生」用。
    private func spin() async {
        for _ in 0..<50 { await Task.yield() }
    }

    // MARK: 侧边栏去组

    /// 三个来源全打开，侧边栏也没有 Jira 那一行（用户拍板：外部源不占侧边栏）。
    func testTheSidebarHasNoJiraGroupEvenWhenEverythingIsEnabled() throws {
        let f = try launched()
        XCTAssertTrue(f.jira.isEnabled)
        XCTAssertTrue(f.teams.isEnabled)
        XCTAssertTrue(f.apple.isEnabled)
        XCTAssertFalse(f.window.sidebar.items.contains { $0.view == .jira })
        XCTAssertFalse(f.window.sidebar.rowsForTesting.contains { $0.shape == .item(.jira) })
        for key in ["teams", "calendar"] {
            let view = try page(key)
            XCTAssertFalse(f.window.sidebar.items.contains { $0.view == view }, "\(key) 也不在侧边栏")
        }
        // 多开的窗口一样。
        let second = try XCTUnwrap(f.app.newWindow(showing: .today))
        XCTAssertFalse(second.sidebar.items.contains { $0.view == .jira })
    }

    /// 拨动 Jira 开关：侧边栏一行都不变（组彻底去掉了，不是「关着才没有」）。
    func testTheSidebarRowsDoNotChangeWithTheJiraSwitch() throws {
        let f = try launched(jiraEnabled: false)
        _ = f.window.sidebar.view
        let table = f.window.sidebar.tableForTesting
        let before = table.numberOfRows
        let views = f.window.sidebar.items.map(\.view)
        f.jira.setEnabled(true)
        XCTAssertEqual(table.numberOfRows, before, "打开开关也不多一行")
        XCTAssertEqual(f.window.sidebar.items.map(\.view), views)
        f.jira.setEnabled(false)
        XCTAssertEqual(table.numberOfRows, before)
        XCTAssertEqual(f.window.sidebar.items.map(\.view), views)
    }

    /// ⌘1…⌘7 还是那七个系统视图。
    func testTheSevenShortcutsAreUntouched() {
        XCTAssertEqual((1...7).compactMap { SidebarModel.view(forShortcut: "\($0)") }, ViewID.system)
        XCTAssertNil(SidebarModel.view(forShortcut: "8"))
    }

    // MARK: 搜索里的三页

    /// 快速查找的三项回车就去那一页。
    func testQuickFindJumpsOpenTheThreePages() throws {
        let f = try launched()
        for (raw, key) in [("jira", "jira"), ("teams", "teams"), ("calendar", "calendar")] {
            f.window.jumpForTesting(.quickJump(try jump(raw)))
            XCTAssertEqual(f.window.currentView, try page(key), "\(raw) 打开 \(key)")
        }
    }

    /// 两页各自的数据源也接上了：Teams 页问 Teams，日历页问 Apple；今天／计划仍走合并源。
    func testWireInjectsTheTwoPageSources() throws {
        let f = try launched()
        XCTAssertTrue(f.window.list.calendar is CombinedEventsProvider)
        XCTAssertTrue(f.window.list.calendar === f.app.combinedCalendars)
        XCTAssertTrue(f.window.list.teams === f.app.teams)
        XCTAssertTrue(f.window.list.appleCalendar === f.app.calendar)
        let second = try XCTUnwrap(f.app.newWindow(showing: .today))
        XCTAssertTrue(second.list.teams === f.app.teams)
        XCTAssertTrue(second.list.appleCalendar === f.app.calendar)
    }

    /// 真的应用里三页各自显示自己那一侧的数据（假数据源，不出网）。
    func testThePagesShowTheirOwnEventsInTheRealApp() async throws {
        let f = try launched()
        await settle { f.teamsStore.fetches >= 1 }
        f.window.show(.teams)
        XCTAssertEqual(f.window.list.modelForApp.rows.compactMap { $0.event?.title }, ["Teams 周会"])
        f.window.show(.calendar)
        XCTAssertEqual(f.window.list.modelForApp.rows.compactMap { $0.event?.title }, ["苹果的会"])
        await f.jira.reloadAndWait()
        f.window.show(.jira)
        XCTAssertEqual(f.window.list.modelForApp.rows.map(\.title), ["修登录超时"])
    }

    /// 窗口复用：打开 Teams 页不多发一次取数（用的就是 TeamsService 已经抓暖的那个滚动窗口）。
    func testOpeningTheTeamsPageReusesTheWarmWindow() async throws {
        let f = try launched()
        await settle { f.teamsStore.fetches >= 1 }
        let before = f.teamsStore.fetches
        f.window.show(.teams)
        await spin()
        XCTAssertEqual(f.teamsStore.fetches, before, "窗口内的那一天不补抓")
        XCTAssertEqual(ExternalEventWindow.before, 1)
        XCTAssertEqual(ExternalEventWindow.after, 8)
    }

    /// 页内筛选框只在这三页出现（别的列表的头部一个字节没动）。
    func testTheHeaderSearchFieldIsOnlyOnTheThreePages() throws {
        let f = try launched()
        for key in ["jira", "teams", "calendar"] {
            f.window.show(try page(key))
            XCTAssertNotNil(f.window.headerBar.searchFieldForTesting, key)
        }
        for view in [ViewID.inbox, .today, .upcoming, .anytime, .someday, .logbook] {
            f.window.show(view)
            XCTAssertNil(f.window.headerBar.searchFieldForTesting, "\(view)")
        }
    }

    /// 页内筛选和快速查找用的是**同一套**折叠（全角、大小写、重音）：同一个字符串两边折出同一个结果。
    func testTheFilterFoldsExactlyLikeQuickFind() {
        for text in ["ＪＩＲＡ", "StandUp", "ÉCOLE", "日历", "  Teams  ", "ｶﾚﾝﾀﾞｰ", ""] {
            XCTAssertEqual(TextMatch.fold(text), fold(text), "「\(text)」两边折叠一致")
        }
        for (title, needle) in [("Weekly STANDUP", "ｓｔａｎｄｕｐ"), ("修登录超时", "登录"), ("ÉCOLE", "ecole")] {
            XCTAssertEqual(TextMatch.matches(title, TextMatch.fold(needle)), matches(title, fold(needle)),
                           "「\(title)」对「\(needle)」两边判定一致")
        }
    }

    /// 三页都是只读过滤视图：不能新建、不能粘贴、不能往里拖。
    func testTheThreePagesAreFilteredReadOnlyLists() throws {
        let f = try launched()
        let dispatcher = KeyDispatcher(catalog: .shared, keymap: .standard)
        for key in ["jira", "teams", "calendar"] {
            f.window.show(try page(key))
            XCTAssertEqual(f.window.listKind, .filtered, key)
            let context = FocusContext(view: f.window.listKind, pasteboardHasItems: true)
            XCTAssertEqual(dispatcher.disabledReason(for: "todo.create", in: context), .notInThisView, key)
            XCTAssertEqual(dispatcher.disabledReason(for: "edit.paste", in: context), .notInThisView, key)
            XCTAssertEqual(dispatcher.disabledReason(for: "todo.move_copied_here", in: context), .cannotTakeItems, key)
        }
    }
}