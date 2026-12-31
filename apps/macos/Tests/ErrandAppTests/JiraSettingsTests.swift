// N51 Task 9：设置 › Jira。总开关、站点／邮箱／JQL（本机偏好）、API token（**Keychain**，不进 defaults）、
// 「验证／刷新」按钮、状态行。用假的数据源＋内存秘密存储，不出网、不碰用户的钥匙串。
// 状态行按 JiraStatus/JiraError 分支接 en/zh-Hans；Jira 的 400（JQL 写错）原样透传服务器的话。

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
private final class SettingsJiraStore: JiraIssueStore {
    var configured = true
    var stored: [JiraIssue] = []
    var failure: Error?
    private(set) var fetches = 0

    var isConfigured: Bool { configured }

    func fetchIssues() async throws -> [JiraIssue] {
        fetches += 1
        if let failure { throw failure }
        return stored
    }
}

@MainActor
final class JiraSettingsTests: XCTestCase {
    private var localizer: Localizer!

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
    }

    private struct Fixture {
        let settings: SettingsWindowController
        let service: JiraService
        let store: SettingsJiraStore
        let secrets: InMemorySecretStore
        let preferences: JiraPreferences
        let defaults: UserDefaults
    }

    /// jiraStore：换成真实数据源（N63 的状态行用例）；默认还是假的。
    private func fixture(configured: Bool = true, languages: [String] = ["zh-Hans"],
                         jiraStore: ((JiraPreferences, InMemorySecretStore) -> JiraIssueStore)? = nil) throws -> Fixture {
        let defaults = scratchDefaults()
        let fake = SettingsJiraStore()
        fake.configured = configured
        let secrets = InMemorySecretStore()
        if configured {
            try secrets.set("saved-token", service: JiraRestStore.secretService, account: JiraRestStore.secretAccount)
        }
        let preferences = JiraPreferences(defaults: defaults)
        preferences.site = "errand.atlassian.net"
        preferences.email = "me@example.com"
        preferences.jql = "assignee = currentUser()"
        let service = JiraService(store: jiraStore?(preferences, secrets) ?? fake, preferences: preferences)
        service.log = { _ in }
        service.openURL = { _ in true }
        let localizer = Localizer(languages: languages)
        L10n.current = localizer
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 29))
        let settings = SettingsWindowController(store: store, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                localizer: localizer, jira: service, secrets: secrets)
        settings.select(tab: "settings.tab.jira")
        return Fixture(settings: settings, service: service, store: fake, secrets: secrets,
                       preferences: preferences, defaults: defaults)
    }

    private func edit(_ field: NSTextField, _ text: String) {
        field.stringValue = text
        field.sendAction(field.action, to: field.target)
    }

    /// N69：配置字段的暂存由右下「保存」提交。
    private func save(_ settings: SettingsWindowController) {
        settings.integrationSaveButton.sendAction(settings.integrationSaveButton.action,
                                                 to: settings.integrationSaveButton.target)
    }

    /// N68：集成页改成 master-detail，Jira 是左列表里的一行。N64 那版断言（分组节标题在滚动页里）
    /// 按新形状重锚，一条不放松：tab 集合精确、集成 item 的 label/image、旧 key 落到集成 item
    /// **并选中 Jira 那一行**、行名仍是 "Jira"、行上有徽章和启用 switch、站点框在右详情里且看得见。
    func testJiraTabExists() throws {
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
        XCTAssertEqual(f.settings.selectedIntegrationID, "jira", "旧 key 选中 Jira 那一行")
        let row = try XCTUnwrap(f.settings.integrationRows.first { $0.pluginID == "jira" })
        XCTAssertEqual(row.name.stringValue, "Jira", "行名复用旧 tab 的文案")
        XCTAssertEqual(row.badge.stringValue, localizer[IntegrationBadge.builtIn.nameKey])
        XCTAssertTrue(row.toggle is NSSwitch, "行上是滑动 switch 不是勾选框")
        XCTAssertNotNil(row.icon.image)
        let detail = try integrationDetail(of: f.settings)
        XCTAssertTrue(viewDescendants(detail).contains(f.settings.jiraSite), "站点输入框在右详情里")
        try assertVisibleInDetail(row.name, "Jira 行名")
        try assertVisibleInDetail(f.settings.jiraSite, "Jira 站点输入框")
    }

    func testTheSwitchIsOffUntilTheUserTurnsItOn() throws {
        let f = try fixture()
        XCTAssertEqual(f.settings.jiraEnabled.state, .off)
        XCTAssertFalse(f.service.isEnabled)
        f.settings.jiraEnabled.state = .on
        f.settings.jiraEnabled.sendAction(f.settings.jiraEnabled.action, to: f.settings.jiraEnabled.target)
        XCTAssertTrue(f.service.isEnabled)
        XCTAssertTrue(f.preferences.enabled, "开关落在本机偏好里")
        // 关掉也落盘。
        f.settings.jiraEnabled.state = .off
        f.settings.jiraEnabled.sendAction(f.settings.jiraEnabled.action, to: f.settings.jiraEnabled.target)
        XCTAssertFalse(f.preferences.enabled)
    }

    /// N69 重锚（coordinator 已批）：编辑站点／邮箱／JQL 先入暂存、偏好还没写；点保存才写成规范化值。
    /// 规范化（siteHost）、落本机偏好、重画读回这三条断言一条没放松。
    func testFieldsPersistToPreferences() throws {
        let f = try fixture()
        XCTAssertEqual(f.settings.jiraSite.stringValue, "errand.atlassian.net")
        XCTAssertEqual(f.settings.jiraEmail.stringValue, "me@example.com")
        XCTAssertEqual(f.settings.jiraQuery.string, "assignee = currentUser()")
        // 真的排出来了（文本容器宽度为 0 时一个字也画不出）。
        let container = try XCTUnwrap(f.settings.jiraQuery.textContainer)
        f.settings.jiraQuery.layoutManager?.ensureLayout(for: container)
        XCTAssertGreaterThan(f.settings.jiraQuery.layoutManager?.numberOfGlyphs ?? 0, 0)
        edit(f.settings.jiraSite, "https://other.atlassian.net/")
        edit(f.settings.jiraEmail, "someone@example.com")
        f.settings.jiraQuery.string = "project = OPS"
        f.settings.commitJiraQuery()
        XCTAssertEqual(f.preferences.site, "errand.atlassian.net", "编辑只入暂存，偏好还没写")
        XCTAssertEqual(f.preferences.email, "me@example.com")
        XCTAssertEqual(f.preferences.jql, "assignee = currentUser()")
        XCTAssertTrue(f.settings.integrationSaveButton.isEnabled, "有未保存改动")
        save(f.settings)
        XCTAssertEqual(f.preferences.site, "https://other.atlassian.net/")
        XCTAssertEqual(f.preferences.siteHost, "other.atlassian.net", "读的时候规范化")
        XCTAssertEqual(f.preferences.email, "someone@example.com")
        XCTAssertEqual(f.preferences.jql, "project = OPS")
        XCTAssertEqual(JiraPreferences(defaults: f.defaults).site, "https://other.atlassian.net/", "落在本机偏好里")
        XCTAssertFalse(f.settings.integrationSaveButton.isEnabled, "保存完没有改动了")
        // 重画以后读回来的还是写进去的。
        f.settings.refreshJira()
        XCTAssertEqual(f.settings.jiraSite.stringValue, "https://other.atlassian.net/")
        XCTAssertEqual(f.settings.jiraQuery.string, "project = OPS")
    }

    /// 秘密只进 Keychain：defaults 里没有 token 明文，核心设置表里也没有。
    /// N69 重锚（coordinator 已批）：编辑 token 先入暂存、Keychain 还没写；保存才写，清空＋保存＝删掉。
    /// 「只进 Keychain 不进 defaults」「输入时不回显」原样保留。
    func testTokenGoesToKeychainNotDefaults() throws {
        let f = try fixture()
        edit(f.settings.jiraToken, "brand-new-token")
        XCTAssertEqual(f.secrets.get(service: JiraRestStore.secretService, account: JiraRestStore.secretAccount),
                       "saved-token", "编辑只入暂存，Keychain 还没写")
        XCTAssertTrue(f.settings.integrationSaveButton.isEnabled)
        save(f.settings)
        XCTAssertEqual(f.secrets.get(service: JiraRestStore.secretService, account: JiraRestStore.secretAccount),
                       "brand-new-token")
        let keys = f.defaults.dictionaryRepresentation()
        XCTAssertFalse(keys.keys.contains { $0.lowercased().contains("token") }, "defaults 里没有 token 键")
        XCTAssertFalse(keys.values.contains { ($0 as? String)?.contains("brand-new-token") == true },
                       "defaults 里没有 token 明文")
        XCTAssertFalse(keys.values.contains { ($0 as? String)?.contains("saved-token") == true })
        XCTAssertTrue(f.settings.jiraToken is NSSecureTextField, "输入时不回显")
        // 清空＋保存就是删掉它。
        edit(f.settings.jiraToken, "")
        XCTAssertEqual(f.secrets.get(service: JiraRestStore.secretService, account: JiraRestStore.secretAccount),
                       "brand-new-token", "清空也先入暂存")
        save(f.settings)
        XCTAssertNil(f.secrets.get(service: JiraRestStore.secretService, account: JiraRestStore.secretAccount))
    }

    /// 已经存过 token 时输入框是空的（不把秘密读回界面），占位文字说明它存着。
    func testTheTokenFieldNeverShowsTheStoredSecret() throws {
        let f = try fixture()
        XCTAssertEqual(f.settings.jiraToken.stringValue, "")
        XCTAssertEqual(f.settings.jiraToken.placeholderString, localizer["settings.jira.token.saved"])
        let empty = try fixture(configured: false)
        XCTAssertEqual(empty.settings.jiraToken.placeholderString, localizer["settings.jira.token.placeholder"])
    }

    func testStatusRowReflectsServiceStatus() async throws {
        let f = try fixture()
        // 直接写偏好再取数：setEnabled 会自己排一次取数，和这里 await 的那次撞上就不好断言。
        f.preferences.enabled = true
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.jiraStatus.stringValue, L10n.format("settings.jira.status.ready", 0))
        f.store.stored = [JiraIssue(id: "1", key: "P-1", summary: "s", statusName: "进行中", statusCategory: "indeterminate")]
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.jiraStatus.stringValue, L10n.format("settings.jira.status.ready", 1))
        // 401：凭证失效那一档，两种语言各有文案。
        f.store.failure = JiraError.http(status: 401, message: "Unauthorized")
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.jiraStatus.stringValue, localizer["settings.jira.status.credentials"])
        XCTAssertEqual(f.settings.jiraStatus.textColor, .systemRed)
    }

    /// JQL 写错（400）：状态行原样显示 Jira 自己的 errorMessages，不换成我们的话（Review Focus 2）。
    func testTheBadRequestMessageIsShownVerbatim() async throws {
        let f = try fixture()
        f.preferences.enabled = true
        let server = "Field 'assignee' does not exist or you do not have permission to view it."
        f.store.failure = JiraError.http(status: 400, message: server)
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.jiraStatus.stringValue, server)
    }

    func testStatusRowCoversConfigurationLoadingAndRateLimit() async throws {
        let f = try fixture(configured: false)
        f.preferences.enabled = true
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.jiraStatus.stringValue, localizer["settings.jira.status.not_configured"])
        let g = try fixture()
        XCTAssertEqual(g.settings.jiraStatus.stringValue, localizer["settings.jira.status.disabled"])
        g.preferences.enabled = true
        g.store.failure = JiraError.http(status: 429, message: "slow down")
        await g.service.reloadAndWait()
        XCTAssertEqual(g.settings.jiraStatus.stringValue, localizer["settings.jira.status.rate_limited"])
        g.store.failure = JiraError.network("offline")
        await g.service.reloadAndWait()
        XCTAssertEqual(g.settings.jiraStatus.stringValue, L10n.format("settings.jira.status.network", "offline"))
    }

    /// 英文那一遍：状态行不是中文兜底文案。
    func testTheStatusRowIsLocalizedInEnglishToo() async throws {
        let f = try fixture(languages: ["en"])
        f.preferences.enabled = true
        f.store.failure = JiraError.http(status: 401, message: "Unauthorized")
        await f.service.reloadAndWait()
        let english = Localizer(languages: ["en"])
        XCTAssertEqual(f.settings.jiraStatus.stringValue, english["settings.jira.status.credentials"])
        XCTAssertNotEqual(f.settings.jiraStatus.stringValue, JiraError.http(status: 401, message: "").userMessage)
    }

    func testVerifyTriggersReload() async throws {
        let f = try fixture()
        f.preferences.enabled = true
        await f.service.reloadAndWait()
        let before = f.store.fetches
        f.settings.jiraVerify.sendAction(f.settings.jiraVerify.action, to: f.settings.jiraVerify.target)
        for _ in 0..<200 where f.store.fetches == before { await Task.yield() }
        XCTAssertEqual(f.store.fetches, before + 1)
    }

    /// 改字段＋保存也算「设置改动」：保存后刷一次（不是每敲一个字都发请求）。
    /// N69 重锚（coordinator 已批）：「恰好一次」移到保存触发，另加「编辑时一次也不取」。
    func testEditingAFieldRefreshesOnce() async throws {
        let f = try fixture()
        f.preferences.enabled = true
        await f.service.reloadAndWait()
        let before = f.store.fetches
        edit(f.settings.jiraSite, "other.atlassian.net")
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(f.store.fetches, before, "编辑只入暂存，不取数")
        save(f.settings)
        for _ in 0..<200 where f.store.fetches == before { await Task.yield() }
        XCTAssertEqual(f.store.fetches, before + 1)
    }

    /// 没接 Jira（列表演示、旧测试）时这一页只说明功能，不崩。
    func testWithoutAServiceThePaneStillBuilds() throws {
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 29))
        let settings = SettingsWindowController(store: store, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                localizer: localizer, secrets: InMemorySecretStore())
        settings.select(tab: "settings.tab.jira")
        XCTAssertEqual(settings.jiraEnabled.state, .off)
        XCTAssertFalse(settings.jiraStatus.stringValue.isEmpty)
    }

    /// N63：serverInfo 说凭据不行（401），退回自定义域名后搜索又是「200 但空」——
    /// 状态行必须是「凭证失效」，不能显示成「0 条」的假成功。
    func testServerInfoCredentialsErrorShowsInStatusLine() async throws {
        let http = JiraRoutingHTTP(routes: [
            "https://cloud.jira.example.com/rest/api/2/serverInfo":
                HTTPResponse(status: 401, headers: [:], body: Data(#"{"errorMessages":["token rejected"]}"#.utf8)),
            "https://cloud.jira.example.com/rest/api/3/search/jql":
                JiraRoutingHTTP.ok(#"{"issues":[],"isLast":true}"#),
        ])
        let f = try fixture { preferences, secrets in
            preferences.site = "cloud.jira.example.com"
            preferences.enabled = true
            return JiraRestStore(http: http, secrets: secrets, preferences: preferences)
        }
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.jiraStatus.stringValue, localizer["settings.jira.status.credentials"])
        XCTAssertEqual(f.settings.jiraStatus.textColor, .systemRed)
        XCTAssertNotEqual(f.settings.jiraStatus.stringValue, L10n.format("settings.jira.status.ready", 0))
        XCTAssertEqual(http.searches.count, 1, "退回 siteHost 试了一次")
    }

    /// 修复之后：自定义域名配置直接可用，状态行是「N 条」，REST 发去规范主机。
    func testCustomDomainConfigFetchesThroughCanonicalHost() async throws {
        let http = JiraRoutingHTTP(routes: [
            "https://cloud.jira.example.com/rest/api/2/serverInfo":
                JiraRoutingHTTP.ok(#"{"baseUrl":"https://acme.atlassian.net","displayUrl":"https://cloud.jira.example.com"}"#),
            "https://cloud.jira.example.com/rest/api/3/search/jql":
                JiraRoutingHTTP.ok(#"{"issues":[],"isLast":true}"#),
            "https://acme.atlassian.net/rest/api/3/search/jql":
                JiraRoutingHTTP.ok(#"{"issues":[{"id":"1","key":"PROJ-1","fields":{"summary":"修登录超时","status":{"name":"进行中","statusCategory":{"key":"indeterminate"}}}}],"isLast":true}"#),
        ])
        let f = try fixture { preferences, secrets in
            preferences.site = "https://cloud.jira.example.com/"
            preferences.enabled = true
            return JiraRestStore(http: http, secrets: secrets, preferences: preferences)
        }
        await f.service.reloadAndWait()
        XCTAssertEqual(f.settings.jiraStatus.stringValue, L10n.format("settings.jira.status.ready", 1))
        XCTAssertEqual(f.settings.jiraSite.stringValue, "https://cloud.jira.example.com/", "不改用户填的站点")
        XCTAssertEqual(http.searches.map { $0.url?.host }, ["acme.atlassian.net"])
    }
}
