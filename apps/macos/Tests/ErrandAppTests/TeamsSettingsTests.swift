// N53 Task 7：设置 › Teams。总开关 ＋「登录 Microsoft」按钮 ＋ 账号/状态行 ＋ 刷新。
// 结构照 calendarPane / jiraPane。**登录只由这里显式触发**（F2）：拨开关不弹浏览器。
// 状态行按 TeamsStatus / lastError（TeamsGraphError、GraphAuthError）分支接 en/zh-Hans；
// 401/403 与 noRefreshToken 是「需要重新登录」，别的状态码原样透传服务端的话。
// 全部用假的数据源＋假的登录：不出网、不开浏览器、不碰用户的钥匙串。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp

@MainActor
final class TeamsSettingsTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 29)
    private var localizer: Localizer!

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
    }

    private struct Fixture {
        let settings: SettingsWindowController
        let service: TeamsService
        let store: FakeTeamsStore
        let auth: FakeTeamsAuth
        let preferences: TeamsPreferences
        let defaults: UserDefaults
    }

    private func at(_ hour: Int) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c.date(from: DateComponents(year: d.year, month: d.month, day: d.day, hour: hour))!
    }

    private func meeting(_ id: String, hour: Int = 9) -> CalendarEvent {
        CalendarEvent(id: id, title: id, start: at(hour), end: at(hour + 1),
                      calendarID: GraphCalendar.id, calendarTitle: GraphCalendar.title, color: GraphCalendar.color)
    }

    private func fixture(loggedIn: Bool = true, enabled: Bool = false,
                         languages: [String] = ["zh-Hans"]) throws -> Fixture {
        let defaults = scratchDefaults()
        let store = FakeTeamsStore()
        store.loggedIn = loggedIn
        store.stored = [meeting("周会")]
        let auth = FakeTeamsAuth()
        auth.loggedIn = loggedIn
        auth.store = store
        let preferences = TeamsPreferences(defaults: defaults)
        preferences.enabled = enabled
        let service = TeamsService(store: store, auth: auth, preferences: preferences)
        service.log = { _ in }
        service.openURL = { _ in true }
        let localizer = Localizer(languages: languages)
        L10n.current = localizer
        let core = try CoreTaskStore.inMemory(today: d)
        let settings = SettingsWindowController(store: core, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                localizer: localizer, teams: service, secrets: InMemorySecretStore())
        settings.select(tab: "settings.tab.teams")
        return Fixture(settings: settings, service: service, store: store, auth: auth,
                       preferences: preferences, defaults: defaults)
    }

    private func toggle(_ button: NSButton, _ on: Bool) {
        button.state = on ? .on : .off
        button.sendAction(button.action, to: button.target)
    }

    private func press(_ button: NSButton) {
        button.sendAction(button.action, to: button.target)
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<500 where !done() { await Task.yield() }
    }

    /// N68：集成页改成 master-detail，Teams 是左列表里的一行。N64 那版断言（三个分组节标题都在
    /// 同一个滚动页里）按新形状重锚，一条不放松：tab 集合精确、集成 item 的 label/image、
    /// 旧 key 落到集成 item **并选中 Teams 那一行**、行名仍是 "Teams"、行上有徽章和启用 switch、
    /// 登录按钮在右详情里且看得见；Jira 和日历仍在左列表里（Teams 是加上去的，不是替换），
    /// 各自的配置 pane 也都还在（选中它们时右详情就是它们）。
    func testTeamsTabExists() throws {
        let f = try fixture()
        let tabs = try XCTUnwrap(f.settings.tabsForTesting)
        // 这个 fixture 不给 quickAdd，「快速添加」那一页本来就不建（生产里给了才是 5 个，
        // 完整 5 个由 SettingsIntegrationsTabTests.testThereAreExactlyFiveTabsAndTheOldThreeAreGone 钉住）。
        XCTAssertEqual(tabs.tabViewItems.map { $0.identifier as? String },
                       ["settings.tab.general", "settings.tab.reminders", "settings.tab.integrations", "settings.tab.advanced"])
        let item = try XCTUnwrap(tabs.tabViewItems.first { $0.identifier as? String == "settings.tab.integrations" })
        XCTAssertEqual(item.label, "集成")
        XCTAssertNotNil(item.image)
        XCTAssertEqual(tabs.selectedTabViewItemIndex, tabs.tabViewItems.firstIndex(of: item), "旧 key 落到集成页")
        let window = try XCTUnwrap(f.settings.window)
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(f.settings.selectedIntegrationID, "teams", "旧 key 选中 Teams 那一行")
        let row = try XCTUnwrap(f.settings.integrationRows.first { $0.pluginID == "teams" })
        XCTAssertEqual(row.name.stringValue, "Teams", "行名复用旧 tab 的文案")
        XCTAssertEqual(row.badge.stringValue, localizer[IntegrationBadge.builtIn.nameKey])
        XCTAssertTrue(row.toggle is NSSwitch, "行上是滑动 switch 不是勾选框")
        XCTAssertNotNil(row.icon.image)
        try assertVisibleInDetail(row.name, "Teams 行名")
        try assertVisibleInDetail(f.settings.teamsLogin, "Teams 登录按钮")
        // Jira 和日历还在（Teams 是加上去的，不是替换）：左列表里各占一行，配置 pane 也还在。
        // 这个 fixture 的面板成员用的是宿主默认偏好，所以这里断言「三个都在、按目录顺序」，
        // 不钉整张名单（「默认恰四个」由 SettingsIntegrationsTabTests 在注入的偏好里钉住）。
        let present = f.settings.integrationRows.map(\.pluginID).filter { ["calendar", "jira", "teams"].contains($0) }
        XCTAssertEqual(present, ["calendar", "jira", "teams"])
        XCTAssertEqual(try XCTUnwrap(f.settings.integrationRows.first { $0.pluginID == "jira" }).name.stringValue, "Jira")
        XCTAssertEqual(try XCTUnwrap(f.settings.integrationRows.first { $0.pluginID == "calendar" }).name.stringValue,
                       localizer["settings.tab.calendar"])
        f.settings.select(tab: "settings.tab.jira")
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(viewDescendants(try integrationDetail(of: f.settings)).contains(f.settings.jiraSite), "Jira 站点输入框还在")
        f.settings.select(tab: "settings.tab.calendar")
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(viewDescendants(try integrationDetail(of: f.settings)).contains(f.settings.calendarEnabled), "日历总开关还在")
    }

    func testTheSwitchIsOffUntilTheUserTurnsItOn() throws {
        let f = try fixture()
        XCTAssertEqual(f.settings.teamsEnabled.state, .off)
        XCTAssertFalse(f.service.isEnabled)
        toggle(f.settings.teamsEnabled, true)
        XCTAssertTrue(f.service.isEnabled)
        XCTAssertTrue(f.preferences.enabled, "开关落在本机偏好里")
        toggle(f.settings.teamsEnabled, false)
        XCTAssertFalse(f.preferences.enabled)
    }

    /// F2：拨开关**不**登录、不弹浏览器。
    func testEnabledDoesNotAutoLogin() async throws {
        let f = try fixture(loggedIn: false)
        toggle(f.settings.teamsEnabled, true)
        await settle { f.service.status != .loading }
        // 排出去的 Task（如果有）也跑一遍：断言「什么都没发生」要等一等。
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(f.auth.logins, 0, "打开开关不登录（F2）")
        XCTAssertEqual(f.store.accessRequests, 0)
        XCTAssertEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.needs_login"])
    }

    /// 登录按钮是唯一的浏览器入口：点它才调 login。
    func testLoginButtonCallsLogin() async throws {
        let f = try fixture(loggedIn: false, enabled: true)
        XCTAssertEqual(f.auth.logins, 0)
        press(f.settings.teamsLogin)
        await settle { f.auth.logins >= 1 }
        XCTAssertEqual(f.auth.logins, 1)
        await settle { f.store.fetches >= 1 }
        XCTAssertEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.ready"])
        XCTAssertEqual(f.settings.teamsAccount.stringValue, localizer["settings.teams.account.signed_in"])
    }

    func testTheLoginButtonTitleFollowsTheLoginState() async throws {
        let out = try fixture(loggedIn: false)
        XCTAssertEqual(out.settings.teamsLogin.title, localizer["settings.teams.login"])
        let inside = try fixture(loggedIn: true)
        XCTAssertEqual(inside.settings.teamsLogin.title, localizer["settings.teams.relogin"])
        // 登录成功以后按钮变成「重新登录」。
        press(out.settings.teamsLogin)
        await settle { out.auth.logins >= 1 }
        XCTAssertEqual(out.settings.teamsLogin.title, localizer["settings.teams.relogin"])
    }

    func testTheAccountRowShowsWhetherWeAreSignedIn() throws {
        let out = try fixture(loggedIn: false)
        XCTAssertEqual(out.settings.teamsAccount.stringValue, localizer["settings.teams.account.signed_out"])
        let inside = try fixture(loggedIn: true)
        XCTAssertEqual(inside.settings.teamsAccount.stringValue, localizer["settings.teams.account.signed_in"])
    }

    func testStatusRowReflectsServiceStatus() async throws {
        let f = try fixture()
        XCTAssertEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.disabled"])
        // 开着但没登录。
        let out = try fixture(loggedIn: false, enabled: true)
        XCTAssertEqual(out.settings.teamsStatus.stringValue, localizer["settings.teams.status.needs_login"])
        // 取回来以后 ready。
        let on = try fixture(enabled: true)
        await on.service.reloadAndWait()
        XCTAssertEqual(on.settings.teamsStatus.stringValue, localizer["settings.teams.status.ready"])
        XCTAssertEqual(on.settings.teamsStatus.textColor, .secondaryLabelColor)
    }

    /// 401：「需要重新登录」那一档，不是「加载失败」；状态行标红。
    func testExpiredSignInSaysSignInAgain() async throws {
        let f = try fixture(enabled: true)
        f.store.failure = TeamsGraphError.http(status: 401, message: "Access token has expired")
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.credentials"])
        XCTAssertEqual(f.settings.teamsStatus.textColor, .systemRed)
        XCTAssertEqual(f.settings.teamsLogin.title, localizer["settings.teams.relogin"], "给「重新登录」入口")
        // 403 同一档。
        f.store.failure = TeamsGraphError.http(status: 403, message: "Forbidden")
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.credentials"])
    }

    /// 没有 refresh_token 也是「需要重新登录」。
    func testNoRefreshTokenSaysSignInAgain() async throws {
        let f = try fixture(enabled: true)
        f.store.failure = GraphAuthError.noRefreshToken
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.credentials"])
    }

    /// 别的状态码：服务端自己的话原样透传（排错要看 Graph 说了什么）。
    func testTheServerMessageIsShownVerbatim() async throws {
        let f = try fixture(enabled: true)
        let server = "The tenant administrator has restricted access to this application."
        f.store.failure = TeamsGraphError.http(status: 500, message: server)
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.teamsStatus.stringValue, L10n.format("settings.teams.status.http", 500, server))
    }

    func testStatusRowCoversRateLimitDecodingAndNetwork() async throws {
        let f = try fixture(enabled: true)
        f.store.failure = TeamsGraphError.http(status: 429, message: "slow down")
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.rate_limited"])
        f.store.failure = TeamsGraphError.decoding("不是 JSON")
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.teamsStatus.stringValue, L10n.format("settings.teams.status.decoding", "不是 JSON"))
        f.store.failure = URLError(.notConnectedToInternet)
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.teamsStatus.stringValue,
                       L10n.format("settings.teams.status.network", URLError(.notConnectedToInternet).localizedDescription))
    }

    /// 登录失败（回调带 error / 换取失败）：状态行带服务端的话。
    func testSignInFailureIsShown() async throws {
        let f = try fixture(enabled: true)
        f.auth.failure = GraphAuthError.callbackError("access_denied 用户拒绝")
        await f.service.login()
        XCTAssertEqual(f.settings.teamsStatus.stringValue,
                       L10n.format("settings.teams.status.callback", "access_denied 用户拒绝"))
        f.auth.failure = GraphAuthError.tokenExchange("AADSTS700016 应用没注册")
        await f.service.login()
        XCTAssertEqual(f.settings.teamsStatus.stringValue,
                       L10n.format("settings.teams.status.token_exchange", "AADSTS700016 应用没注册"))
    }

    /// 用户取消登录：状态行不是错误，回到「需要登录」。
    func testCancellingSignInIsNotAnError() async throws {
        let f = try fixture(loggedIn: false, enabled: true)
        f.auth.failure = GraphAuthError.cancelled
        await f.service.login()
        XCTAssertEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.needs_login"])
        XCTAssertEqual(f.settings.teamsStatus.textColor, .secondaryLabelColor)
    }

    /// 英文那一遍：状态行不是中文兜底文案。
    func testTheStatusRowIsLocalizedInEnglishToo() async throws {
        let f = try fixture(enabled: true, languages: ["en"])
        let english = Localizer(languages: ["en"])
        f.store.failure = TeamsGraphError.http(status: 401, message: "Unauthorized")
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.teamsStatus.stringValue, english["settings.teams.status.credentials"])
        XCTAssertNotEqual(f.settings.teamsStatus.stringValue,
                          TeamsGraphError.http(status: 401, message: "").userMessage)
        XCTAssertEqual(f.settings.teamsLogin.title, english["settings.teams.relogin"])
        XCTAssertEqual(f.settings.teamsEnabled.title, english["settings.teams.enabled"])
    }

    func testRefreshButtonReloads() async throws {
        let f = try fixture(enabled: true)
        await f.service.reloadAndWait()
        let before = f.store.fetches
        press(f.settings.teamsReload)
        await settle { f.store.fetches > before }
        XCTAssertEqual(f.store.fetches, before + 1)
        XCTAssertEqual(f.auth.logins, 0, "刷新不登录")
    }

    /// 秘密不进偏好：这一页只写 teams.enabled，token 由 GraphAuthenticator 存 Keychain（N52）。
    func testThePaneKeepsSecretsOutOfPreferences() async throws {
        let f = try fixture(enabled: true)
        await f.service.reloadAndWait()
        let keys = f.defaults.dictionaryRepresentation()
        XCTAssertEqual(keys.keys.filter { $0.contains("teams") }, ["teams.enabled"])
        XCTAssertFalse(keys.keys.contains { $0.lowercased().contains("token") })
        XCTAssertFalse(keys.values.contains { ($0 as? String)?.contains("Bearer") == true })
    }

    /// 没接 Teams（列表演示、旧测试）时这一页只说明功能，不崩。
    func testWithoutAServiceThePaneStillBuilds() throws {
        let core = try CoreTaskStore.inMemory(today: d)
        let settings = SettingsWindowController(store: core, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                localizer: localizer, secrets: InMemorySecretStore())
        settings.select(tab: "settings.tab.teams")
        XCTAssertEqual(settings.teamsEnabled.state, .off)
        XCTAssertFalse(settings.teamsStatus.stringValue.isEmpty)
        XCTAssertEqual(settings.teamsStatus.stringValue, localizer["settings.teams.status.no_service"])
        XCTAssertFalse(settings.teamsLogin.isEnabled)
        XCTAssertFalse(settings.teamsReload.isEnabled)
    }

    // MARK: N71 退出登录按钮（换账号用）

    /// 未登录时不摆退出按钮（空态整洁）；没接 Teams 的构建里也没有它。
    func testLogoutButtonHiddenWhenSignedOut() throws {
        let out = try fixture(loggedIn: false, enabled: true)
        XCTAssertTrue(out.settings.teamsLogout.isHidden)
        let core = try CoreTaskStore.inMemory(today: d)
        let bare = SettingsWindowController(store: core, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                            localizer: localizer, secrets: InMemorySecretStore())
        bare.select(tab: "settings.tab.teams")
        XCTAssertTrue(bare.teamsLogout.isHidden, "没接 Teams 时 signedIn=false，按钮自然藏着")
    }

    /// 已登录才出现，而且真的画在右详情里（登录、退出、刷新三个一排）。
    func testLogoutButtonShownWhenSignedIn() throws {
        let f = try fixture(enabled: true)
        XCTAssertFalse(f.settings.teamsLogout.isHidden)
        XCTAssertTrue(f.settings.teamsLogout.isEnabled)
        XCTAssertEqual(f.settings.teamsLogout.title, localizer["settings.teams.logout"])
        XCTAssertEqual(f.settings.teamsLogout.accessibilityIdentifier(), "settings.teams.logout")
        let window = try XCTUnwrap(f.settings.window)
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        try assertVisibleInDetail(f.settings.teamsLogout, "Teams 退出登录按钮")
        let english = try fixture(enabled: true, languages: ["en"])
        XCTAssertEqual(english.settings.teamsLogout.title, Localizer(languages: ["en"])["settings.teams.logout"])
        let englishWindow = try XCTUnwrap(english.settings.window)
        englishWindow.orderBack(nil)
        englishWindow.contentView?.layoutSubtreeIfNeeded()
        // 英文标题长得多（Sign in with Microsoft ／ Sign out ／ Refresh）：三个一排也不横向溢出。
        let clip = try XCTUnwrap(english.settings.teamsReload.enclosingScrollView?.contentView)
        let right = english.settings.teamsReload.convert(english.settings.teamsReload.bounds, to: clip)
        XCTAssertLessThanOrEqual(right.maxX, clip.bounds.maxX + 0.5, "英文下最右那个按钮也在可视区里")
    }

    /// 点退出：回到未登录态、按钮自己藏起来、账号行和登录按钮跟着变，**总开关留着**（退出≠关闭），
    /// 而且不开浏览器（F2）。随后可以用另一个账号重新登录。
    func testLogoutButtonPressSignsOut() async throws {
        let f = try fixture(enabled: true)
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.teamsAccount.stringValue, localizer["settings.teams.account.signed_in"])
        press(f.settings.teamsLogout)
        XCTAssertEqual(f.auth.logouts, 1)
        XCTAssertFalse(f.auth.loggedIn)
        XCTAssertFalse(f.service.isSignedIn)
        XCTAssertTrue(f.settings.teamsLogout.isHidden, "退出后按钮自己藏起来")
        XCTAssertEqual(f.settings.teamsAccount.stringValue, localizer["settings.teams.account.signed_out"])
        XCTAssertEqual(f.settings.teamsLogin.title, localizer["settings.teams.login"])
        XCTAssertEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.needs_login"])
        XCTAssertTrue(f.preferences.enabled, "退出不关总开关")
        XCTAssertEqual(f.settings.teamsEnabled.state, .on)
        XCTAssertEqual(f.auth.logins, 0, "退出不自动重登（F2）")
        XCTAssertEqual(f.store.accessRequests, 0)
        // 换另一个账号：登录按钮照旧是唯一入口，点了才登。
        f.store.stored = [meeting("乙的会")]
        press(f.settings.teamsLogin)
        await settle { f.service.status == .ready }
        XCTAssertEqual(f.auth.logins, 1)
        XCTAssertEqual(f.service.status, .ready)
        XCTAssertEqual(f.settings.teamsAccount.stringValue, localizer["settings.teams.account.signed_in"])
        XCTAssertFalse(f.settings.teamsLogout.isHidden, "重新登录后退出按钮回来")
    }

    /// 按钮自己重画，不靠服务那条 onStatus 回调（生产里它接着 refreshTeams，所以这里把它摘掉再点：
    /// 显式那次 refreshTeams 是 handler 自己的责任，照 teamsReloadPressed）。
    func testLogoutButtonRedrawsEvenWithoutTheStatusCallback() throws {
        let f = try fixture(enabled: true)
        f.service.onStatus = nil
        press(f.settings.teamsLogout)
        XCTAssertTrue(f.settings.teamsLogout.isHidden)
        XCTAssertEqual(f.settings.teamsAccount.stringValue, localizer["settings.teams.account.signed_out"])
        XCTAssertEqual(f.settings.teamsLogin.title, localizer["settings.teams.login"])
    }

    /// N69 的暂存不受退出影响：退出不提交 client_id、也不改保存按钮的可用态。
    func testLogoutLeavesTheClientIDDraftAlone() throws {
        let f = try fixture(enabled: true)
        let field = f.settings.teamsClientID
        field.stringValue = "draft-id"
        field.sendAction(field.action, to: field.target)
        XCTAssertTrue(f.settings.integrationSaveButton.isEnabled)
        press(f.settings.teamsLogout)
        XCTAssertEqual(field.stringValue, "draft-id", "退出不盖掉正在暂存的 client_id")
        XCTAssertTrue(f.settings.integrationSaveButton.isEnabled, "暂存还在，保存仍然可点")
        XCTAssertNotEqual(f.preferences.clientID, "draft-id", "退出也不顺手提交暂存")
    }

    // MARK: N67 没配置 client_id 时的状态行

    /// 引导文案（不是错误红字）；登录按钮仍可点，点了走这一档、不弹浏览器。
    func testTheStatusRowExplainsHowToGetAClientID() async throws {
        let f = try fixture(loggedIn: false, enabled: true)
        f.auth.configured = false
        press(f.settings.teamsLogin)
        await settle { f.service.status == .needsConfiguration }
        XCTAssertEqual(f.auth.logins, 0, "占位时点登录也不开浏览器")
        XCTAssertEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.needs_configuration"])
        XCTAssertEqual(f.settings.teamsStatus.textColor, .secondaryLabelColor)
        XCTAssertTrue(f.settings.teamsLogin.isEnabled, "按钮仍可点")
        XCTAssertNotEqual(localizer["settings.teams.status.needs_configuration"],
                          localizer["settings.teams.status.needs_login"], "两档不是同一句话")
    }

    /// 英文那一遍也不是中文兜底。
    func testTheNeedsConfigurationTextIsLocalizedInEnglishToo() async throws {
        let f = try fixture(loggedIn: false, enabled: true, languages: ["en"])
        let english = Localizer(languages: ["en"])
        f.auth.configured = false
        await f.service.login()
        XCTAssertEqual(f.settings.teamsStatus.stringValue, english["settings.teams.status.needs_configuration"])
        XCTAssertNotEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.needs_configuration"])
    }


    // MARK: N67 client_id 输入项

    /// 公开值：直接显示当前存着的那个，明文可编辑（不是密码框）。
    func testTheClientIDFieldShowsTheStoredValue() throws {
        let f = try fixture()
        XCTAssertEqual(f.settings.teamsClientID.identifier?.rawValue, "settings.teams.client_id")
        XCTAssertEqual(f.settings.teamsClientID.stringValue, "", "没填就是空的")
        XCTAssertEqual(f.settings.teamsClientID.placeholderString, localizer["settings.teams.client_id.placeholder"])
        XCTAssertTrue(f.settings.teamsClientID.isEditable)
        XCTAssertTrue(f.settings.teamsClientID.isEnabled)
        XCTAssertFalse(f.settings.teamsClientID is NSSecureTextField, "client_id 不是秘密，不打码")
        let stored = try fixture()
        stored.preferences.clientID = "11111111-2222-3333-4444-555555555555"
        stored.settings.refreshTeams()
        XCTAssertEqual(stored.settings.teamsClientID.stringValue, "11111111-2222-3333-4444-555555555555")
    }

    /// 回车（action）入暂存，**保存**才写本机偏好＋重画；两边空白去掉；清空也写得进去。
    /// N69 重锚（coordinator 已批）：触发点从 sendAction 改成「sendAction → 暂存；点保存 → 落盘」，
    /// 规范化、清空、落本机偏好这三条断言一条没放松，另加「编辑时偏好还没写」。
    func testEditingTheClientIDWritesThePreference() throws {
        let f = try fixture()
        let field = f.settings.teamsClientID
        field.stringValue = "  registered-id  "
        field.sendAction(field.action, to: field.target)
        XCTAssertEqual(f.preferences.clientID, "", "编辑只入暂存，偏好还没写")
        XCTAssertEqual(TeamsPreferences(defaults: f.defaults).clientID, "", "本机偏好里也还没有")
        XCTAssertTrue(f.settings.integrationSaveButton.isEnabled, "有未保存改动")
        press(f.settings.integrationSaveButton)
        XCTAssertEqual(f.preferences.clientID, "registered-id")
        XCTAssertEqual(TeamsPreferences(defaults: f.defaults).clientID, "registered-id", "落在本机偏好里")
        XCTAssertEqual(field.stringValue, "registered-id", "重画显示规范化后的值")
        field.stringValue = ""
        field.sendAction(field.action, to: field.target)
        XCTAssertEqual(f.preferences.clientID, "registered-id", "清空也先入暂存")
        press(f.settings.integrationSaveButton)
        XCTAssertEqual(f.preferences.clientID, "", "清空回到没填")
    }

    /// Tab／点到别处（编辑结束通知）也入暂存，保存才写盘——和 Jira 那几栏一样。
    /// N69 重锚：同上，触发点移到保存，另加「编辑结束时偏好还没写」。
    func testEndingEditingAlsoWritesThePreference() throws {
        let f = try fixture()
        f.settings.teamsClientID.stringValue = " typed-id "
        f.settings.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification,
                                                         object: f.settings.teamsClientID))
        XCTAssertEqual(f.preferences.clientID, "", "结束编辑只入暂存")
        press(f.settings.integrationSaveButton)
        XCTAssertEqual(f.preferences.clientID, "typed-id")
    }

    /// client_id 进偏好、不进 Keychain：这一栏保存完，秘密存储里一个字节都没有。
    /// N69 重锚：三条断言（偏好有值、secrets.writes 为空、teams.* 键集不变）原样保留，
    /// 触发点从 sendAction 改成保存；另加「编辑时偏好还没写」。
    func testTheClientIDGoesToPreferencesNotTheKeychain() throws {
        let f = try fixture()
        let secrets = RecordingSecretStore()
        let core = try CoreTaskStore.inMemory(today: d)
        let settings = SettingsWindowController(store: core, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                localizer: localizer, teams: f.service, secrets: secrets)
        settings.select(tab: "settings.tab.teams")
        settings.teamsClientID.stringValue = "registered-id"
        settings.teamsClientID.sendAction(settings.teamsClientID.action, to: settings.teamsClientID.target)
        XCTAssertEqual(f.preferences.clientID, "", "编辑只入暂存")
        press(settings.integrationSaveButton)
        XCTAssertEqual(f.preferences.clientID, "registered-id")
        XCTAssertTrue(secrets.writes.isEmpty, "写 client_id 一次也没往钥匙串里放东西")
        XCTAssertEqual(f.defaults.dictionaryRepresentation().keys.filter { $0.contains("teams") }.sorted(),
                       ["teams.clientID", "teams.enabled"])
    }

    /// 没接 Teams 时这一栏不可用（没地方写），但这一节照旧建得起来。
    func testWithoutAServiceTheClientIDFieldIsDisabled() throws {
        let core = try CoreTaskStore.inMemory(today: d)
        let settings = SettingsWindowController(store: core, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                localizer: localizer, secrets: InMemorySecretStore())
        settings.select(tab: "settings.tab.teams")
        XCTAssertFalse(settings.teamsClientID.isEnabled)
        XCTAssertEqual(settings.teamsClientID.stringValue, "")
    }

    /// 保存完 client_id，状态行不再说「还没填」：保存后重估状态（照 Jira 那几栏的 reload）。
    /// 保存本身不登录（F2）——浏览器仍然只由登录按钮开。
    /// N69 重锚：状态从 needsConfiguration→needsLogin 和 auth.logins==0 原样保留，触发点移到保存；
    /// 另加「没保存时状态行不重估」。
    func testFillingTheClientIDClearsTheConfigurationHint() async throws {
        let f = try fixture(loggedIn: false, enabled: true)
        f.auth.configured = false
        await f.service.login()
        XCTAssertEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.needs_configuration"])
        let field = f.settings.teamsClientID
        field.stringValue = "registered-id"
        field.sendAction(field.action, to: field.target)
        XCTAssertEqual(f.service.status, .needsConfiguration, "没保存就不重估状态")
        press(f.settings.integrationSaveButton)
        await settle { f.service.status != .needsConfiguration }
        XCTAssertEqual(f.service.status, .needsLogin)
        XCTAssertEqual(f.settings.teamsStatus.stringValue, localizer["settings.teams.status.needs_login"])
        XCTAssertEqual(f.auth.logins, 0, "填 client_id 本身不登录（F2）")
    }

}

/// N67：记下每一次写入的秘密存储（包着内存实现）。用来钉住「client_id 不进 Keychain」。
private final class RecordingSecretStore: SecretStore {
    private let inner = InMemorySecretStore()
    private(set) var writes: [(service: String, account: String, value: String)] = []

    func set(_ secret: String, service: String, account: String) throws {
        writes.append((service, account, secret))
        try inner.set(secret, service: service, account: account)
    }

    func get(service: String, account: String) -> String? { inner.get(service: service, account: account) }
    func delete(service: String, account: String) throws { try inner.delete(service: service, account: account) }
}
