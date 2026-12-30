// 截图探针（不是测试）：设置 ERRAND_JIRA_SHOTS=<目录> 才跑。在和 Errand.app 外观一样的宿主里拍
// （AppLookHost，N24）；窗口放在最后面（orderBack），不抢前台。N51，浅色、深色各一张：
// list（Jira 列表：状态色点＋工单号＋摘要＋到期）、empty（一条都没有时的空态）、
// settings（设置 › Jira：开关、站点／邮箱／token／JQL、验证按钮、状态行）、
// sidebar-off（功能关着：侧边栏没有 Jira 入口，Review Focus 5）。
// 工单全是假的，不出网、不读用户的钥匙串。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
private final class ShotJiraStore: JiraIssueStore {
    var stored: [JiraIssue] = []
    var isConfigured: Bool { true }
    func fetchIssues() async throws -> [JiraIssue] { stored }
}

@MainActor
final class JiraShotProbe: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 29)

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private func issues() -> [JiraIssue] {
        [
            JiraIssue(id: "1", key: "ERR-142", summary: "登录超时后没有回到原来的页面", statusName: "进行中",
                      statusCategory: "indeterminate", assignee: "邹超", dueDate: d, projectKey: "ERR"),
            JiraIssue(id: "2", key: "ERR-143", summary: "侧边栏在窄窗口里挤掉了标题", statusName: "待办",
                      statusCategory: "new", assignee: "邹超", dueDate: d.adding(days: 3), projectKey: "ERR"),
            JiraIssue(id: "3", key: "ERR-144", summary: "导出 CSV 时中文列名乱码", statusName: "待办",
                      statusCategory: "new", assignee: "李雷", dueDate: d.adding(days: -2), projectKey: "ERR"),
            JiraIssue(id: "4", key: "ERR-145", summary: "设置页的快捷键录制在深色下看不清", statusName: "进行中",
                      statusCategory: "indeterminate", assignee: "韩梅梅", projectKey: "ERR"),
            JiraIssue(id: "5", key: "ERR-146", summary: "补齐 Jira 只读列表的读屏文案", statusName: "已完成",
                      statusCategory: "done", assignee: "邹超", projectKey: "ERR"),
            JiraIssue(id: "6", key: "OPS-9", summary: "把试用库的备份脚本挪到 CI", statusName: "待办",
                      statusCategory: "new", assignee: "邹超", dueDate: d.adding(days: 12), projectKey: "OPS"),
        ]
    }

    private func service(empty: Bool) async -> JiraService {
        let fake = ShotJiraStore()
        fake.stored = empty ? [] : issues()
        let preferences = JiraPreferences(defaults: scratchDefaults())
        preferences.site = "errand.atlassian.net"
        preferences.email = "me@example.com"
        preferences.jql = "assignee = currentUser() AND resolution = Unresolved ORDER BY due ASC"
        let service = JiraService(store: fake, preferences: preferences)
        service.log = { _ in }
        service.openURL = { _ in true }
        service.setEnabled(true)
        await service.reloadAndWait()
        return service
    }

    private func capture(_ window: NSWindow, to path: String) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }

    func testCaptureLightAndDark() async throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_JIRA_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_JIRA_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.JiraShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: dir), withIntermediateDirectories: true)
        defer { NSApp.appearance = nil }
        for (label, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            NSApp.appearance = appearance
            for empty in [false, true] {
                let store = try CoreTaskStore.inMemory(today: d)
                _ = try store.create(title: "买牛奶", notes: "", in: .inbox, after: nil)
                let controller = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                                      dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                      defaults: scratchDefaults(), frameAutosaveName: nil)
                let jira = await service(empty: empty)
                controller.list.jira = jira
                controller.sidebar.jira = jira
                let window = try XCTUnwrap(controller.window)
                window.appearance = appearance
                window.setFrame(NSRect(x: 100, y: 100, width: 900, height: 560), display: true)
                window.orderBack(nil)
                controller.show(.jira)
                controller.list.tableForTesting.layoutSubtreeIfNeeded()
                try capture(window, to: "\(dir)/errand-jira-\(empty ? "empty" : "list")-\(label).png")
                if !empty {
                    // 关掉功能：侧边栏的 Jira 入口跟着消失（列表这一页还开着）。
                    jira.setEnabled(false)
                    controller.list.tableForTesting.layoutSubtreeIfNeeded()
                    try capture(window, to: "\(dir)/errand-jira-sidebar-off-\(label).png")
                    jira.setEnabled(true)
                }
                window.close()
                if !empty {
                    let settings = SettingsWindowController(store: store,
                                                            paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                            localizer: Localizer(languages: ["zh-Hans"]),
                                                            jira: await service(empty: false),
                                                            secrets: InMemorySecretStore())
                    // N64：Jira 现在是「集成」页里的一节，旧 key 落到那一页并滚到 Jira 节。
                    settings.select(tab: "settings.tab.jira")
                    let settingsWindow = try XCTUnwrap(settings.window)
                    settingsWindow.appearance = appearance
                    settingsWindow.setFrame(NSRect(x: 120, y: 120, width: 560, height: 520), display: true)
                    settingsWindow.orderBack(nil)
                    try capture(settingsWindow, to: "\(dir)/errand-jira-settings-\(label).png")
                    settingsWindow.close()
                }
            }
        }
    }
}