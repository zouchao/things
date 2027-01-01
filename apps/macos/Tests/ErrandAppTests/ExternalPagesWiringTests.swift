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
    private(set) var fetches = 0
    func fetchIssues() async throws -> [JiraIssue] {
        fetches += 1
        return stored
    }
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

    // MARK: N73 关闭即隐藏

    private func jumps(_ window: MainWindowController) -> [QuickJump] {
        window.quickFind.open(typing: nil)
        defer { window.quickFind.close() }
        return window.quickFind.model.items.compactMap { if case .quickJump(let j) = $0.destination { j } else { nil } }
    }

    /// 三个来源各自的开关只管自己那一项；新窗口一样。
    func testQuickFindOnlyOffersEnabledSources() throws {
        let f = try launched(jiraEnabled: false, teamsEnabled: false, calendarEnabled: false)
        let second = try XCTUnwrap(f.app.newWindow(showing: .today))
        let external: Set<QuickJump> = [.jira, .teams, .calendar]
        func check(_ expected: Set<QuickJump>, line: UInt = #line) {
            for window in [f.window, second] {
                XCTAssertEqual(Set(jumps(window)).intersection(external), expected, line: line)
                XCTAssertEqual(jumps(window).filter { !external.contains($0) }.count, 7, "别的跳转一项不少", line: line)
            }
        }
        check([])
        f.jira.setEnabled(true)
        check([.jira])
        f.jira.setEnabled(false)
        f.teams.setEnabled(true)
        check([.teams])
        f.teams.setEnabled(false)
        f.apple.setEnabled(true)
        check([.calendar])
    }

    /// 服务的订阅不留住应用：服务 → 订阅 → 应用 → 服务是个环，应用就永远放不掉
    /// （N73 整趟串行撞上过：上一个测试的应用还活着，它的角标回调打到已经销毁的宿主上）。
    func testTheSubscriptionsDoNotKeepTheAppAlive() throws {
        weak var app: ErrandApplication?
        try autoreleasepool {
            let f = try launched()
            app = f.app
            f.app.shutdown()
            for window in f.app.windows { window.close() }
            apps.removeAll()
        }
        let deadline = Date().addingTimeInterval(3)
        while app != nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertNil(app)
    }

    /// 快速查找正开着的时候开关集成：列表当场跟着变，不用关掉重开（每个窗口都算）。
    func testAnOpenQuickFindFollowsTheSwitch() throws {
        let f = try launched()
        let second = try XCTUnwrap(f.app.newWindow(showing: .today))
        let sources: [(QuickJump, (Bool) -> Void)] = [(.jira, f.jira.setEnabled), (.teams, f.teams.setEnabled),
                                                      (.calendar, f.apple.setEnabled)]
        for window in [f.window, second] { window.quickFind.open(typing: nil) }
        defer { for window in [f.window, second] { window.quickFind.close() } }
        for (jump, set) in sources {
            for on in [false, true] {
                set(on)
                for window in [f.window, second] {
                    XCTAssertEqual(window.quickFind.model.items.contains { $0.destination == .quickJump(jump) }, on, "\(jump) \(on)")
                }
            }
        }
    }

    /// 正停在那一页时关掉：每个窗口都切到收件箱；停在别处的窗口不动（Review Focus 3）。
    func testTurningASourceOffLeavesItsPageInEveryWindow() throws {
        let f = try launched()
        let second = try XCTUnwrap(f.app.newWindow(showing: .today))
        let bystander = try XCTUnwrap(f.app.newWindow(showing: .upcoming))
        let sources: [(ViewID, (Bool) -> Void)] = [(.jira, f.jira.setEnabled), (.teams, f.teams.setEnabled),
                                                   (.calendar, f.apple.setEnabled)]
        for (view, set) in sources {
            f.window.show(view)
            second.show(view)
            set(false)
            XCTAssertEqual(f.window.currentView, .inbox, "\(view)")
            XCTAssertEqual(second.currentView, .inbox, "第二个窗口也切走（\(view)）")
            XCTAssertEqual(bystander.currentView, .upcoming, "别的窗口不动（\(view)）")
            set(true)
            XCTAssertEqual(f.window.currentView, .inbox, "打开不会自己跳回去")
        }
        // 关掉的不是自己这一页：不动。
        f.window.show(.jira)
        f.teams.setEnabled(false)
        XCTAssertEqual(f.window.currentView, .jira)
    }

    /// 从设置窗口的左栏 switch 走一遍整条路。
    func testTheSettingsSwitchHidesThePage() throws {
        let f = try launched()
        f.window.show(.teams)
        f.window.onSettings?()
        let settings = try XCTUnwrap(f.app.settings)
        try setIntegration("teams", false, in: settings)
        XCTAssertEqual(f.window.currentView, .inbox)
        XCTAssertFalse(jumps(f.window).contains(.teams))
        try setIntegration("teams", true, in: settings)
        XCTAssertTrue(jumps(f.window).contains(.teams))
    }

    // MARK: N75 移出面板即关闭

    private func openSettings(_ f: Fixture) throws -> SettingsWindowController {
        f.window.onSettings?()
        let settings = try XCTUnwrap(f.app.settings)
        settings.presentIntegrationAddMenu = { _, _ in }   // popUp 是模态循环
        return settings
    }

    /// 像用户那样：选中那一行，按 −。
    private func pressMinus(_ id: String, in settings: SettingsWindowController) {
        settings.selectIntegration(id)
        let minus = settings.integrationRemoveButton
        XCTAssertTrue(minus.isEnabled, id)
        minus.sendAction(minus.action, to: minus.target)
    }

    /// 设置里选中 Jira 按 −：服务关了、再怎么刷新都不取数、快速查找里没有它、停在它那一页的窗口切到收件箱。
    func testRemovingJiraFromThePanelTurnsItOff() async throws {
        let f = try launched()
        let second = try XCTUnwrap(f.app.newWindow(showing: .today))
        let bystander = try XCTUnwrap(f.app.newWindow(showing: .upcoming))
        await f.jira.reloadAndWait()
        XCTAssertGreaterThanOrEqual(f.jiraStore.fetches, 1)
        let settings = try openSettings(f)
        f.window.show(.jira)
        second.show(.jira)
        pressMinus("jira", in: settings)

        XCTAssertFalse(f.jira.isEnabled)
        XCTAssertFalse(settings.integrationRows.contains { $0.pluginID == "jira" })
        XCTAssertEqual(f.window.currentView, .inbox)
        XCTAssertEqual(second.currentView, .inbox, "第二个窗口也切走")
        XCTAssertEqual(bystander.currentView, .upcoming, "停在别处的窗口不动")
        for window in [f.window, second, bystander] { XCTAssertFalse(jumps(window).contains(.jira)) }
        let before = f.jiraStore.fetches
        f.jira.reload()
        f.jira.listOpened()
        await f.jira.reloadAndWait()
        f.app.jiraClock(.tick, dayChanged: true)
        await spin()
        XCTAssertEqual(f.jiraStore.fetches, before, "移除以后不再取数")
        XCTAssertTrue(f.teams.isEnabled, "别的集成照旧")
        XCTAssertTrue(f.apple.isEnabled)
    }

    /// Teams 和日历走的是同一条路。
    func testRemovingTeamsAndCalendarFromThePanelTurnsThemOff() throws {
        let f = try launched()
        let settings = try openSettings(f)
        let sources: [(String, ViewID, QuickJump, () -> Bool)] = [
            ("teams", .teams, .teams, { f.teams.isEnabled }), ("calendar", .calendar, .calendar, { f.apple.isEnabled }),
        ]
        for (id, view, jump, isEnabled) in sources {
            f.window.show(view)
            pressMinus(id, in: settings)
            XCTAssertFalse(isEnabled(), id)
            XCTAssertEqual(f.window.currentView, .inbox, id)
            XCTAssertFalse(jumps(f.window).contains(jump), id)
        }
        XCTAssertTrue(f.jira.isEnabled, "没移除的照旧开着")
    }

    /// 从 ＋ 加回来：还是关着（switch 也是），站点、邮箱、JQL 和 token 都在；拨开 switch 就接着用。
    func testAddingJiraBackKeepsItOffWithItsConfiguration() async throws {
        let f = try launched()
        let secrets = f.app.services.secrets
        try secrets.set("tok", service: JiraRestStore.secretService, account: JiraRestStore.secretAccount)
        let settings = try openSettings(f)
        pressMinus("jira", in: settings)
        await spin()
        let before = f.jiraStore.fetches

        let plus = settings.integrationAddButton
        plus.sendAction(plus.action, to: plus.target)
        settings.addIntegrationFromMenu(try XCTUnwrap(settings.integrationAddMenu.items.first { $0.title == "Jira" }))
        XCTAssertEqual(settings.selectedIntegrationID, "jira")
        XCTAssertFalse(f.jira.isEnabled, "加回来不自动打开")
        XCTAssertEqual(try integrationSwitch("jira", in: settings).state, .off)
        XCTAssertFalse(jumps(f.window).contains(.jira))
        await spin()
        XCTAssertEqual(f.jiraStore.fetches, before, "没打开就不取数")
        XCTAssertEqual(settings.jiraSite.stringValue, "errand.atlassian.net")
        XCTAssertEqual(settings.jiraEmail.stringValue, "me@example.com")
        XCTAssertEqual(f.jira.preferences.jql, "assignee = currentUser()")
        XCTAssertEqual(secrets.get(service: JiraRestStore.secretService, account: JiraRestStore.secretAccount), "tok")

        try setIntegration("jira", true, in: settings)
        XCTAssertTrue(f.jira.isEnabled)
        XCTAssertTrue(jumps(f.window).contains(.jira))
        await settle { f.jiraStore.fetches > before }
        XCTAssertGreaterThan(f.jiraStore.fetches, before, "打开就接着用")
    }

    /// 旧入口（select(tab:)）把移除了的集成加回来时也不会顺手打开它。
    func testAnOldEntryThatBringsJiraBackLeavesItOff() throws {
        let f = try launched()
        let settings = try openSettings(f)
        pressMinus("jira", in: settings)
        settings.select(tab: "settings.tab.jira")
        XCTAssertEqual(settings.selectedIntegrationID, "jira")
        XCTAssertFalse(f.jira.isEnabled)
    }

    /// 关掉以后不管哪条路触发（DayClock、跨日、打开列表、手动刷新）都不取数、不读 EventKit；
    /// 今天／计划里的日历事件和会议也没了。
    func testNothingSyncsAfterTurningEverythingOff() async throws {
        let f = try launched()
        await settle { f.teamsStore.fetches >= 1 && f.jiraStore.fetches >= 1 }
        f.window.show(.today)
        XCTAssertEqual(f.window.list.modelForApp.rows.compactMap { $0.event?.title }, ["Teams 周会", "苹果的会"])
        f.jira.setEnabled(false)
        f.teams.setEnabled(false)
        f.apple.setEnabled(false)
        XCTAssertTrue(f.window.list.modelForApp.rows.allSatisfy { $0.event == nil }, "今天里也没有了")
        let before = (f.jiraStore.fetches, f.teamsStore.fetches, f.appleStore.fetches, f.appleStore.lists)
        for event in [SystemEvent.tick, .wake, .timeZoneChanged] { f.app.dayClockEvent(event) }
        f.app.jiraClock(.tick, dayChanged: true)
        f.app.teamsClock(.tick, dayChanged: true)
        f.apple.dayChanged()
        f.jira.reload(); f.jira.listOpened()
        f.teams.reload(); f.teams.dayListOpened()
        f.apple.reload(); f.apple.dayListOpened()
        f.window.show(.upcoming)
        f.window.show(.today)
        await spin()
        XCTAssertEqual(f.jiraStore.fetches, before.0, "Jira 不取")
        XCTAssertEqual(f.teamsStore.fetches, before.1, "Teams 不取")
        XCTAssertEqual(f.appleStore.fetches, before.2, "EventKit 事件不读")
        XCTAssertEqual(f.appleStore.lists, before.3, "EventKit 日历列表不读")
        XCTAssertTrue(f.window.list.modelForApp.rows.allSatisfy { $0.event == nil })
    }
}
