// N69：右详情的配置字段「暂存 ＋ 保存／撤销」。启用开关仍即时（N68 行为不变），
// 配置字段（Jira 站点／邮箱／token／JQL、Teams client_id、日历勾选集合）编辑后先入暂存：
// 不写偏好、不写 Keychain、不重估状态；右下「保存」提交**选中那一个**插件的暂存，
// 「撤销」回到上次已保存值；没改动时两个按钮都禁用；切走选中插件＝丢弃暂存，不静默写盘。
// 全部用假的数据源＋内存秘密存储＋内存偏好：不出网、不碰系统日历、不碰用户的钥匙串（N66）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class IntegrationDraftTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 31)
    private var localizer: Localizer!
    private var settings: SettingsWindowController?

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
    }

    override func tearDown() {
        settings?.window?.close()
        settings = nil
        super.tearDown()
    }

    private struct Fixture {
        let settings: SettingsWindowController
        let core: CoreTaskStore
        let calendar: CalendarService
        let jira: JiraService
        let jiraStore: FakeJiraStore
        let teams: TeamsService
        let teamsStore: FakeTeamsStore
        let auth: FakeTeamsAuth
        let secrets: InMemorySecretStore
        let defaults: UserDefaults
        let events: FakeCalendarStore
    }

    /// 四个服务全给齐，偏好和秘密存储都是内存的。日历默认开着（勾选集合的用例要看事件真的停）。
    private func fixture(calendarEnabled: Bool = true, teamsEnabled: Bool = false) throws -> Fixture {
        let defaults = scratchDefaults()
        let store = try CoreTaskStore.inMemory(today: d)
        let events = FakeCalendarStore()
        events.access = .granted
        events.items = [CalendarInfo(id: "work", title: "工作", color: .fallback, sourceTitle: "iCloud"),
                        CalendarInfo(id: "home", title: "个人", color: .fallback, sourceTitle: "iCloud")]
        let calendarPreferences = CalendarPreferences(defaults: defaults)
        calendarPreferences.enabled = calendarEnabled
        let calendar = CalendarService(events: events, preferences: calendarPreferences)
        calendar.log = { _ in }
        let jiraPreferences = JiraPreferences(defaults: defaults)
        jiraPreferences.site = "errand.atlassian.net"
        jiraPreferences.email = "me@example.com"
        jiraPreferences.jql = "assignee = currentUser()"
        let jiraStore = FakeJiraStore()
        let secrets = InMemorySecretStore()
        try secrets.set("saved-token", service: JiraRestStore.secretService, account: JiraRestStore.secretAccount)
        let jira = JiraService(store: jiraStore, preferences: jiraPreferences)
        jira.log = { _ in }
        jira.openURL = { _ in true }
        let teamsStore = FakeTeamsStore()
        let auth = FakeTeamsAuth()
        auth.store = teamsStore
        let teamsPreferences = TeamsPreferences(defaults: defaults)
        teamsPreferences.enabled = teamsEnabled
        let teams = TeamsService(store: teamsStore, auth: auth, preferences: teamsPreferences)
        teams.log = { _ in }
        teams.openURL = { _ in true }
        let controller = SettingsWindowController(store: store, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                  localizer: localizer, calendar: calendar, jira: jira, teams: teams,
                                                  secrets: secrets, integrationDefaults: defaults)
        controller.presentIntegrationAddMenu = { _, _ in }
        settings = controller
        let window = try XCTUnwrap(controller.window)
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return Fixture(settings: controller, core: store, calendar: calendar, jira: jira, jiraStore: jiraStore,
                       teams: teams, teamsStore: teamsStore, auth: auth, secrets: secrets, defaults: defaults, events: events)
    }

    private func press(_ button: NSButton) { button.sendAction(button.action, to: button.target) }

    private func edit(_ field: NSTextField, _ text: String) {
        field.stringValue = text
        field.sendAction(field.action, to: field.target)
    }

    private func boxes(_ settings: SettingsWindowController) -> [NSButton] {
        settings.calendarList.arrangedSubviews.compactMap { row in
            (row as? NSStackView)?.arrangedSubviews.compactMap { $0 as? NSButton }.first
        }
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<500 where !done() { await Task.yield() }
    }

    // MARK: Jira：编辑入暂存，保存才写

    func testEditingJiraFieldsStagesThemWithoutWritingPreferences() throws {
        let f = try fixture()
        f.settings.select(tab: "settings.tab.jira")
        edit(f.settings.jiraSite, "  https://other.atlassian.net/  ")
        edit(f.settings.jiraEmail, " someone@example.com ")
        f.settings.jiraQuery.string = "project = OPS"
        f.settings.commitJiraQuery()
        XCTAssertEqual(f.jira.preferences.site, "errand.atlassian.net", "编辑不写偏好")
        XCTAssertEqual(f.jira.preferences.email, "me@example.com")
        XCTAssertEqual(f.jira.preferences.jql, "assignee = currentUser()")
        XCTAssertEqual(TeamsPreferences(defaults: f.defaults).clientID, "", "别的插件更没被写")
        // 暂存的值留在界面上（重画也不被已保存值盖掉）。
        f.settings.refreshJira()
        XCTAssertEqual(f.settings.jiraSite.stringValue, "https://other.atlassian.net/")
        XCTAssertEqual(f.settings.jiraEmail.stringValue, "someone@example.com")
        XCTAssertEqual(f.settings.jiraQuery.string, "project = OPS")
        XCTAssertTrue(f.settings.integrationSaveButton.isEnabled, "有改动：保存可点")
        XCTAssertTrue(f.settings.integrationRevertButton.isEnabled, "有改动：撤销可点")
    }

    func testSavingCommitsTheJiraDraftAndRefreshesOnce() async throws {
        let f = try fixture()
        f.settings.select(tab: "settings.tab.jira")
        f.jira.preferences.enabled = true
        await f.jira.reloadAndWait()
        let before = f.jiraStore.fetches
        edit(f.settings.jiraSite, "  https://other.atlassian.net/  ")
        edit(f.settings.jiraEmail, " someone@example.com ")
        f.settings.jiraQuery.string = " project = OPS "
        f.settings.commitJiraQuery()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(f.jiraStore.fetches, before, "编辑不取数")
        press(f.settings.integrationSaveButton)
        for _ in 0..<200 where f.jiraStore.fetches == before { await Task.yield() }
        XCTAssertEqual(f.jiraStore.fetches, before + 1, "保存刷一次，恰好一次")
        XCTAssertEqual(f.jira.preferences.site, "https://other.atlassian.net/", "两边空白去掉")
        XCTAssertEqual(f.jira.preferences.siteHost, "other.atlassian.net", "读的时候规范化")
        XCTAssertEqual(f.jira.preferences.email, "someone@example.com")
        XCTAssertEqual(f.jira.preferences.jql, "project = OPS")
        XCTAssertEqual(JiraPreferences(defaults: f.defaults).site, "https://other.atlassian.net/", "落在本机偏好里")
        XCTAssertEqual(f.settings.jiraSite.stringValue, "https://other.atlassian.net/")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled, "保存完没有改动了")
        XCTAssertFalse(f.settings.integrationRevertButton.isEnabled)
    }

    func testRevertingRestoresTheSavedJiraValues() throws {
        let f = try fixture()
        f.settings.select(tab: "settings.tab.jira")
        edit(f.settings.jiraSite, "other.atlassian.net")
        edit(f.settings.jiraEmail, "someone@example.com")
        f.settings.jiraQuery.string = "project = OPS"
        f.settings.commitJiraQuery()
        press(f.settings.integrationRevertButton)
        XCTAssertEqual(f.settings.jiraSite.stringValue, "errand.atlassian.net", "回到上次已保存值")
        XCTAssertEqual(f.settings.jiraEmail.stringValue, "me@example.com")
        XCTAssertEqual(f.settings.jiraQuery.string, "assignee = currentUser()")
        XCTAssertEqual(f.jira.preferences.site, "errand.atlassian.net", "撤销不写盘")
        XCTAssertEqual(f.jira.preferences.jql, "assignee = currentUser()")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled)
        XCTAssertFalse(f.settings.integrationRevertButton.isEnabled)
        // 撤销以后再编辑、再保存，写的还是新值（暂存不是粘住的）。
        edit(f.settings.jiraSite, "third.atlassian.net")
        press(f.settings.integrationSaveButton)
        XCTAssertEqual(f.jira.preferences.site, "third.atlassian.net")
    }

    /// token 也暂存：编辑不写 Keychain，保存才写；清空＋保存＝删掉。defaults 里始终没有 token。
    func testTheTokenIsStagedUntilSaveAndOnlyGoesToTheKeychain() throws {
        let f = try fixture()
        f.settings.select(tab: "settings.tab.jira")
        edit(f.settings.jiraToken, "brand-new-token")
        XCTAssertEqual(f.secrets.get(service: JiraRestStore.secretService, account: JiraRestStore.secretAccount),
                       "saved-token", "编辑不写 Keychain")
        XCTAssertTrue(f.settings.integrationSaveButton.isEnabled)
        press(f.settings.integrationSaveButton)
        XCTAssertEqual(f.secrets.get(service: JiraRestStore.secretService, account: JiraRestStore.secretAccount),
                       "brand-new-token", "保存才写 Keychain")
        XCTAssertEqual(f.settings.jiraToken.stringValue, "", "保存后秘密不留在界面上")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled)
        let keys = f.defaults.dictionaryRepresentation()
        XCTAssertFalse(keys.keys.contains { $0.lowercased().contains("token") }, "defaults 里没有 token 键")
        XCTAssertFalse(keys.values.contains { ($0 as? String)?.contains("brand-new-token") == true },
                       "defaults 里没有 token 明文")
        // 清空＋保存＝删掉它。
        edit(f.settings.jiraToken, "")
        XCTAssertTrue(f.settings.integrationSaveButton.isEnabled, "清空也是改动")
        press(f.settings.integrationSaveButton)
        XCTAssertNil(f.secrets.get(service: JiraRestStore.secretService, account: JiraRestStore.secretAccount))
        // 撤销把没保存的 token 也丢掉。
        edit(f.settings.jiraToken, "never-saved")
        press(f.settings.integrationRevertButton)
        XCTAssertEqual(f.settings.jiraToken.stringValue, "")
        XCTAssertNil(f.secrets.get(service: JiraRestStore.secretService, account: JiraRestStore.secretAccount),
                     "撤销不写 Keychain")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled)
    }

    // MARK: Teams：client_id 暂存

    func testEditingTheTeamsClientIDStagesItUntilSave() async throws {
        let f = try fixture(teamsEnabled: true)
        f.teamsStore.loggedIn = false
        f.auth.loggedIn = false
        f.auth.configured = false
        f.settings.select(tab: "settings.tab.teams")
        await f.teams.login()
        XCTAssertEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.needs_configuration"])
        edit(f.settings.teamsClientID, "  registered-id  ")
        XCTAssertEqual(f.teams.preferences.clientID, "", "编辑不写偏好")
        XCTAssertEqual(TeamsPreferences(defaults: f.defaults).clientID, "")
        XCTAssertEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.needs_configuration"],
                       "没保存就不重估状态")
        XCTAssertTrue(f.settings.integrationSaveButton.isEnabled)
        XCTAssertTrue(f.settings.integrationRevertButton.isEnabled)
        press(f.settings.integrationSaveButton)
        await settle { f.teams.status != .needsConfiguration }
        XCTAssertEqual(f.teams.preferences.clientID, "registered-id", "保存写规范化值")
        XCTAssertEqual(TeamsPreferences(defaults: f.defaults).clientID, "registered-id", "落在本机偏好里")
        XCTAssertEqual(f.settings.teamsClientID.stringValue, "registered-id", "重画显示规范化后的值")
        XCTAssertEqual(f.teams.status, .needsLogin)
        XCTAssertEqual(f.auth.logins, 0, "保存不登录（F2）")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled)
        // 清空＋保存也写得进去。
        edit(f.settings.teamsClientID, "")
        press(f.settings.integrationSaveButton)
        XCTAssertEqual(f.teams.preferences.clientID, "", "清空回到没填")
    }

    func testRevertingRestoresTheSavedTeamsClientID() throws {
        let f = try fixture()
        f.teams.preferences.clientID = "saved-id"
        f.settings.select(tab: "settings.tab.teams")
        f.settings.refreshTeams()
        XCTAssertEqual(f.settings.teamsClientID.stringValue, "saved-id")
        edit(f.settings.teamsClientID, "typed-id")
        press(f.settings.integrationRevertButton)
        XCTAssertEqual(f.settings.teamsClientID.stringValue, "saved-id", "回到上次已保存值")
        XCTAssertEqual(f.teams.preferences.clientID, "saved-id", "撤销不写盘")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled)
        XCTAssertFalse(f.settings.integrationRevertButton.isEnabled)
    }

    // MARK: 日历：勾选集合暂存

    func testUncheckingACalendarStagesTheSelectionUntilSave() throws {
        let f = try fixture()
        f.events.stored = [CalendarEvent(id: "e", title: "生日", start: Date(), end: Date().addingTimeInterval(3600),
                                         calendarID: "home", calendarTitle: "个人")]
        f.settings.select(tab: "settings.tab.calendar")
        XCTAssertFalse(f.calendar.events(on: LocalDay.today()).isEmpty, "先看得见")
        let home = try XCTUnwrap(boxes(f.settings).first { $0.title == "个人" })
        home.state = .off
        home.sendAction(home.action, to: home.target)
        XCTAssertTrue(f.calendar.preferences.isSelected("home"), "编辑不写偏好")
        XCTAssertFalse(f.calendar.events(on: LocalDay.today()).isEmpty, "没保存事件还在")
        XCTAssertTrue(f.settings.integrationSaveButton.isEnabled)
        XCTAssertTrue(f.settings.integrationRevertButton.isEnabled)
        press(f.settings.integrationSaveButton)
        XCTAssertFalse(f.calendar.preferences.isSelected("home"), "保存才落盘")
        XCTAssertTrue(f.calendar.events(on: LocalDay.today()).isEmpty, "保存后事件真的停了")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled)
        f.settings.refreshCalendar()
        XCTAssertEqual(try XCTUnwrap(boxes(f.settings).first { $0.title == "个人" }).state, .off)
    }

    func testRevertingRestoresTheSavedCalendarSelection() throws {
        let f = try fixture()
        f.settings.select(tab: "settings.tab.calendar")
        let home = try XCTUnwrap(boxes(f.settings).first { $0.title == "个人" })
        home.state = .off
        home.sendAction(home.action, to: home.target)
        XCTAssertEqual(try XCTUnwrap(boxes(f.settings).first { $0.title == "个人" }).state, .off, "暂存的勾选显示出来")
        press(f.settings.integrationRevertButton)
        XCTAssertEqual(try XCTUnwrap(boxes(f.settings).first { $0.title == "个人" }).state, .on, "回到上次已保存值")
        XCTAssertTrue(f.calendar.preferences.isSelected("home"))
        XCTAssertNil(f.calendar.preferences.selectedIDs, "撤销一个字节都没往偏好里写")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled)
    }

    // MARK: 按钮态

    func testBothButtonsAreDisabledUntilSomethingChanges() throws {
        let f = try fixture()
        for key in ["settings.tab.calendar", "settings.tab.jira", "settings.tab.teams", "settings.external_add.section"] {
            f.settings.select(tab: key)
            XCTAssertFalse(f.settings.integrationSaveButton.isEnabled, "\(key) 没改动：保存禁用")
            XCTAssertFalse(f.settings.integrationRevertButton.isEnabled, "\(key) 没改动：撤销禁用")
        }
        // 外部添加只有一个即时启用开关，没有暂存字段：拨它也不会让保存亮起来。
        f.settings.externalAddToggle.state = .on
        press(f.settings.externalAddToggle)
        XCTAssertTrue(try f.core.externalAddAllowed(), "启用开关仍即时")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled)
        XCTAssertFalse(f.settings.integrationRevertButton.isEnabled)
        // 什么都没选中时也一样。
        f.settings.selectIntegration(nil)
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled)
        XCTAssertFalse(f.settings.integrationRevertButton.isEnabled)
    }

    /// 敲回原值就不算改动（两边的空白不算）。
    func testTypingBackTheSavedValueIsNotAChange() throws {
        let f = try fixture()
        f.settings.select(tab: "settings.tab.jira")
        edit(f.settings.jiraSite, "errand.atlassian.net")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled, "和已保存值一样：不算改动")
        edit(f.settings.jiraSite, "  errand.atlassian.net  ")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled, "只差空白也不算")
        edit(f.settings.jiraSite, "other.atlassian.net")
        XCTAssertTrue(f.settings.integrationSaveButton.isEnabled)
        edit(f.settings.jiraSite, "errand.atlassian.net")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled, "改回去就又没改动了")
        // token 同理：和存着的一样不算改动。
        edit(f.settings.jiraToken, "saved-token")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled, "token 和存着的一样：不算改动")
    }

    // MARK: 切插件：丢弃暂存，不静默写盘

    func testSwitchingPluginsDiscardsTheDraftWithoutWriting() throws {
        let f = try fixture()
        f.settings.select(tab: "settings.tab.jira")
        edit(f.settings.jiraSite, "other.atlassian.net")
        edit(f.settings.jiraToken, "never-saved")
        XCTAssertTrue(f.settings.integrationSaveButton.isEnabled)
        f.settings.selectIntegration("teams")
        XCTAssertEqual(f.jira.preferences.site, "errand.atlassian.net", "切走不写盘")
        XCTAssertEqual(f.secrets.get(service: JiraRestStore.secretService, account: JiraRestStore.secretAccount),
                       "saved-token", "切走不写 Keychain")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled, "选中的 Teams 没有改动")
        // 切回来：字段是已保存值，暂存没了。
        f.settings.selectIntegration("jira")
        XCTAssertEqual(f.settings.jiraSite.stringValue, "errand.atlassian.net", "切回来是已保存值")
        XCTAssertEqual(f.settings.jiraToken.stringValue, "")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled)
        XCTAssertFalse(f.settings.integrationRevertButton.isEnabled)
        // 用旧的 select(tab:) 切也一样。
        edit(f.settings.jiraSite, "third.atlassian.net")
        f.settings.select(tab: "settings.tab.teams")
        XCTAssertEqual(f.jira.preferences.site, "errand.atlassian.net")
        f.settings.select(tab: "settings.tab.jira")
        XCTAssertEqual(f.settings.jiraSite.stringValue, "errand.atlassian.net")
    }

    /// 保存只提交**选中那一个**插件：Jira 的暂存不会顺手把 Teams／日历／外部添加写了。
    func testSavingOnlyCommitsTheSelectedPlugin() throws {
        let f = try fixture()
        f.settings.select(tab: "settings.tab.teams")
        edit(f.settings.teamsClientID, "typed-id")
        f.settings.select(tab: "settings.tab.calendar")
        let home = try XCTUnwrap(boxes(f.settings).first { $0.title == "个人" })
        home.state = .off
        home.sendAction(home.action, to: home.target)
        f.settings.select(tab: "settings.tab.jira")
        edit(f.settings.jiraSite, "other.atlassian.net")
        press(f.settings.integrationSaveButton)
        XCTAssertEqual(f.jira.preferences.site, "other.atlassian.net", "选中的 Jira 写了")
        XCTAssertEqual(f.teams.preferences.clientID, "", "Teams 的暂存切走时就丢了，保存不写它")
        XCTAssertTrue(f.calendar.preferences.isSelected("home"), "日历的勾选没被写")
        XCTAssertFalse(try f.core.externalAddAllowed(), "外部添加没被写")
    }

    /// 启用即时 vs 配置暂存：有暂存时拨总开关，开关立刻落盘，暂存仍未提交、按钮仍亮着。
    func testTheEnableSwitchStillAppliesImmediatelyWhileADraftIsPending() throws {
        let f = try fixture()
        f.settings.select(tab: "settings.tab.teams")
        edit(f.settings.teamsClientID, "typed-id")
        f.settings.teamsEnabled.state = .on
        press(f.settings.teamsEnabled)
        XCTAssertTrue(f.teams.isEnabled)
        XCTAssertTrue(TeamsPreferences(defaults: f.defaults).enabled, "开关即时落盘")
        XCTAssertEqual(f.teams.preferences.clientID, "", "配置还在暂存里")
        XCTAssertTrue(f.settings.integrationSaveButton.isEnabled, "暂存没被开关顺手提交")
        XCTAssertEqual(f.settings.teamsClientID.stringValue, "typed-id", "开关重画不盖掉暂存")
        // 左行的 switch 也一样即时。
        let row = try XCTUnwrap(f.settings.integrationRows.first { $0.pluginID == "teams" })
        row.toggle.state = .off
        row.toggle.sendAction(row.toggle.action, to: row.toggle.target)
        XCTAssertFalse(TeamsPreferences(defaults: f.defaults).enabled, "左行 switch 即时")
        XCTAssertEqual(f.teams.preferences.clientID, "")
        XCTAssertTrue(f.settings.integrationSaveButton.isEnabled)
        press(f.settings.integrationSaveButton)
        XCTAssertEqual(f.teams.preferences.clientID, "typed-id")
    }

    /// 没接服务时这一页照旧建得起来，两个按钮禁用（没地方写）。
    func testTheButtonsAreDisabledWithoutAService() throws {
        let core = try CoreTaskStore.inMemory(today: d)
        let controller = SettingsWindowController(store: core, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                  localizer: localizer, secrets: InMemorySecretStore(),
                                                  integrationDefaults: scratchDefaults())
        settings = controller
        for key in ["settings.tab.jira", "settings.tab.teams", "settings.tab.calendar"] {
            controller.select(tab: key)
            XCTAssertFalse(controller.integrationSaveButton.isEnabled, "\(key) 没服务：保存禁用")
            XCTAssertFalse(controller.integrationRevertButton.isEnabled)
        }
        controller.select(tab: "settings.tab.jira")
        edit(controller.jiraSite, "other.atlassian.net")
        press(controller.integrationSaveButton)
        press(controller.integrationRevertButton)
        XCTAssertFalse(controller.integrationSaveButton.isEnabled)
    }
}