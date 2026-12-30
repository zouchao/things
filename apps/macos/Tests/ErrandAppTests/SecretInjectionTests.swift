// N66：接线守卫——设置页读的秘密存储必须是**注入的那一份**，不是用户真的钥匙串。
// 单元测试去读真钥匙串会弹 SecurityAgent 授权框（AppLookHost 把 xctest ad-hoc 重签，ACL 认不出新身份），
// 锁屏时没人能点，SecItemCopyMatching 一直阻塞到看门狗把嵌套宿主 SIGTERM 掉。
// 这里证明注入真的被用上、没被静默忽略：预置 token 的那一份让界面说「已保存」＋Jira 认作已配置，
// 空的那一份说「粘进来」＋未配置。两态都断言，所以「内部改用 KeychainSecretStore()」不可能同时满足。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp

/// 不出网的假 http：这条守卫只关心「有没有 token」，一次请求都不该发出去。
private final class NoNetworkHTTP: HTTPPerforming, @unchecked Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse {
        XCTFail("秘密注入守卫不该出网")
        return HTTPResponse(status: 200, headers: [:], body: Data(#"{"issues":[],"isLast":true}"#.utf8))
    }
}

@MainActor
final class SecretInjectionTests: XCTestCase {
    private var localizer: Localizer!
    private var apps: [TestApp] = []
    private var dirs: [URL] = []

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
    }

    override func tearDown() {
        for t in apps { t.app.shutdown() }
        apps.removeAll()
        for dir in dirs { try? FileManager.default.removeItem(at: dir) }
        super.tearDown()
    }

    private func secrets(token: String?) throws -> InMemorySecretStore {
        let store = InMemorySecretStore()
        if let token {
            try store.set(token, service: JiraRestStore.secretService, account: JiraRestStore.secretAccount)
        }
        return store
    }

    /// 真的 `JiraRestStore`（假 http）＋注入的秘密存储：让「有没有 token」一路走到状态行，
    /// 而不是只停在占位文字上。`token` 为 nil 就是空存储。
    private func settings(token: String?) throws -> SettingsWindowController {
        let preferences = JiraPreferences(defaults: scratchDefaults())
        preferences.enabled = true
        preferences.site = "errand.atlassian.net"
        preferences.email = "me@example.com"
        preferences.jql = "assignee = currentUser()"
        let secrets = try secrets(token: token)
        let service = JiraService(store: JiraRestStore(http: NoNetworkHTTP(), secrets: secrets, preferences: preferences),
                                  preferences: preferences)
        service.log = { _ in }
        service.openURL = { _ in true }
        let controller = SettingsWindowController(store: try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 30)),
                                                  paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                  localizer: localizer, jira: service, secrets: secrets)
        controller.select(tab: "settings.tab.jira")
        return controller
    }

    /// 设置窗口读的就是传进去的那份秘密存储。
    func testTheSettingsWindowReadsTheInjectedSecretStore() throws {
        XCTAssertNotEqual(localizer["settings.jira.token.saved"], localizer["settings.jira.token.placeholder"],
                          "两态的文案本来就不一样，守卫才分辨得出注入有没有被用上")
        let saved = try settings(token: "injected-token")
        XCTAssertEqual(saved.jiraToken.placeholderString, localizer["settings.jira.token.saved"], "有 token：说它存着")
        XCTAssertEqual(saved.jiraToken.stringValue, "", "秘密不回显到界面")
        XCTAssertEqual(saved.jiraStatus.stringValue, localizer["settings.jira.status.loading"],
                       "有 token：Jira 认作已配置（不是未配置）")

        let empty = try settings(token: nil)
        XCTAssertEqual(empty.jiraToken.placeholderString, localizer["settings.jira.token.placeholder"], "空存储：让用户粘")
        XCTAssertEqual(empty.jiraStatus.stringValue, localizer["settings.jira.status.not_configured"], "空存储：未配置")
    }

    private func launched(secrets: SecretStore) throws -> SettingsWindowController {
        let dir = URL(fileURLWithPath: "/tmp/n66-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        let t = TestApp(directory: dir, defaults: scratchDefaults())
        apps.append(t)
        t.launch()
        t.app.services.secrets = secrets
        t.app.main?.onSettings?()
        let controller = try XCTUnwrap(t.app.settings)
        controller.select(tab: "settings.tab.jira")
        return controller
    }

    /// 应用打开设置页时把 `services.secrets` 交下去（`showSettings` 不许落回默认参的钥匙串）。
    func testTheApplicationHandsItsSecretStoreToTheSettingsWindow() throws {
        let saved = try launched(secrets: try secrets(token: "app-injected-token"))
        XCTAssertEqual(saved.jiraToken.placeholderString, localizer["settings.jira.token.saved"])
        let empty = try launched(secrets: try secrets(token: nil))
        XCTAssertEqual(empty.jiraToken.placeholderString, localizer["settings.jira.token.placeholder"])
    }
}
