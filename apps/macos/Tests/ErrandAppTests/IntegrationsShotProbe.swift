// 截图探针（不是测试）：设置 ERRAND_INTEGRATIONS_SHOTS=<目录> 才跑。在和 Errand.app 外观一样的宿主里拍
// （AppLookHost，N24）；窗口放在最后面（orderBack），不抢前台。N73，中英 × 浅深各一组：
// calendar／jira／teams／external_add（设置 › 集成的四页）、jira-short（窗口变矮，能往下滚）、external-sheet（＋ › 外部集成… 弹的说明）、
// guide-jira／guide-teams／guide-external_add（各自的使用教程）。
// 数据全是假的：不出网、不读 EventKit、不读用户的钥匙串和偏好。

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
    var isConfigured: Bool { true }
    func fetchIssues() async throws -> [JiraIssue] {
        (1...6).map { JiraIssue(id: "\($0)", key: "ERR-\($0)", summary: "x", statusName: "x", statusCategory: "new") }
    }
}

@MainActor
final class IntegrationsShotProbe: XCTestCase {
    private func capture(_ window: NSWindow, to path: String) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }

    private func settings(_ localizer: Localizer) async throws -> SettingsWindowController {
        let apple = FakeCalendarStore()
        apple.access = .granted
        apple.items = [CalendarInfo(id: "work", title: "Work", color: .fallback, sourceTitle: "iCloud"),
                       CalendarInfo(id: "home", title: "家", color: .fallback, sourceTitle: "iCloud"),
                       CalendarInfo(id: "holidays", title: "节假日", color: .fallback, sourceTitle: "Other")]
        let applePreferences = CalendarPreferences(defaults: scratchDefaults())
        applePreferences.enabled = true
        let calendar = CalendarService(events: apple, preferences: applePreferences)
        calendar.log = { _ in }

        let jiraPreferences = JiraPreferences(defaults: scratchDefaults())
        jiraPreferences.site = "errand.atlassian.net"
        jiraPreferences.email = "me@example.com"
        jiraPreferences.jql = "assignee = currentUser() AND resolution = Unresolved ORDER BY due ASC"
        jiraPreferences.enabled = true
        let jira = JiraService(store: ShotJiraStore(), preferences: jiraPreferences)
        jira.log = { _ in }
        await jira.reloadAndWait()

        let teamsStore = FakeTeamsStore()
        let auth = FakeTeamsAuth()
        auth.loggedIn = true
        auth.store = teamsStore
        let teams = TeamsService(store: teamsStore, auth: auth, preferences: TeamsPreferences(defaults: scratchDefaults()))
        teams.log = { _ in }

        return SettingsWindowController(store: try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 29)),
                                        paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")), localizer: localizer,
                                        calendar: calendar, jira: jira, teams: teams, secrets: InMemorySecretStore(),
                                        integrationDefaults: scratchDefaults())
    }

    func testCapture() async throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_INTEGRATIONS_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_INTEGRATIONS_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.IntegrationsShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: dir), withIntermediateDirectories: true)
        let saved = L10n.current
        defer { NSApp.appearance = nil; L10n.current = saved }
        for language in ["zh-Hans", "en"] {
            for (label, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let localizer = Localizer(languages: [language])
                L10n.current = localizer
                NSApp.appearance = try XCTUnwrap(NSAppearance(named: name))
                let controller = try await settings(localizer)
                let window = try XCTUnwrap(controller.window)
                window.orderBack(nil)
                func path(_ shot: String) -> String { "\(dir)/n73-\(language)-\(label)-\(shot).png" }
                for id in ["calendar", "jira", "teams", "external_add"] {
                    controller.select(tab: "settings.tab.integrations")
                    controller.selectIntegration(id)
                    try capture(window, to: path(id))
                    guard let guide = controller.integrationGuideButtons[id] else { continue }
                    guide.sendAction(guide.action, to: guide.target)
                    let guideWindow = try XCTUnwrap(controller.usageGuideForTesting?.window)
                    guideWindow.orderBack(nil)
                    try capture(guideWindow, to: path("guide-\(id)"))
                    guideWindow.orderOut(nil)
                }
                // 「外部集成…」的真 sheet（不是测试替身）：附在设置窗口上；用取消收掉，不开浏览器。
                controller.openDocument = { _ in XCTFail("截图不开浏览器") }
                controller.presentIntegrationAddMenu = { _, _ in }
                controller.integrationAddButton.sendAction(controller.integrationAddButton.action, to: controller.integrationAddButton.target)
                let external = try XCTUnwrap(controller.integrationAddMenu.items.last)
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(external.action), to: external.target, from: external))
                let sheet = try XCTUnwrap(window.attachedSheet, "附在设置窗口上")
                try capture(sheet, to: path("external-sheet"))
                XCTAssertFalse(NSApp.isActive, "不激活应用")
                window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
                controller.selectIntegration("jira")
                window.setContentSize(NSSize(width: 720, height: 280))
                try capture(window, to: path("jira-short"))
                window.close()
            }
        }
    }
}
