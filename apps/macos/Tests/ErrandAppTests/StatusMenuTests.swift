// C5 · 菜单栏图标的菜单（requirements §2.3a、design.md §5 NSStatusItem）：快速添加、打开 Errand、
// 今天 N 项未完成（跟着数据源的变更通知刷新，不轮询）、有未交给系统的提醒时多一行、偏好设置、退出。
// 设置里的「开机时启动」走 LoginItemControlling；测试里是替身，从不碰 SMAppService。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp

@MainActor
final class StatusMenuTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var actions: [String] = []

    /// 菜单项的动作经 NSApp 分派：这个类单独跑时进程里还没有 NSApplication。
    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    private func menu(_ store: CoreTaskStore, language: String = "zh-Hans") -> StatusMenuController {
        let c = StatusMenuController(store: store, localizer: Localizer(languages: [language]))
        c.onQuickAdd = { [unowned self] in actions.append("quick_add") }
        c.onOpen = { [unowned self] in actions.append("open") }
        c.onSettings = { [unowned self] tab in actions.append("settings:\(tab ?? "-")") }
        c.onQuit = { [unowned self] in actions.append("quit") }
        return c
    }

    private func item(_ c: StatusMenuController, _ id: String) throws -> NSMenuItem {
        try XCTUnwrap(c.menu.items.first { $0.identifier?.rawValue == id }, id)
    }

    func testTheMenuHasTheDecidedItemsInOrder() throws {
        let c = menu(try CoreTaskStore.inMemory(today: d))
        XCTAssertEqual(c.menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map { $0.identifier?.rawValue ?? "" },
                       ["status.quick_add", "status.open", "status.today", "status.settings", "status.quit"])
        XCTAssertEqual(try item(c, "status.quick_add").title, "快速添加")
        XCTAssertEqual(try item(c, "status.open").title, "打开 Errand")
        XCTAssertEqual(try item(c, "status.settings").title, "偏好设置…")
        XCTAssertEqual(try item(c, "status.quit").title, "退出 Errand")
        XCTAssertFalse(try item(c, "status.today").isEnabled, "the count is information, not a command")
    }

    func testEnglishStrings() throws {
        let c = menu(try CoreTaskStore.inMemory(today: d), language: "en")
        XCTAssertEqual(try item(c, "status.quick_add").title, "Quick Entry")
        XCTAssertEqual(try item(c, "status.open").title, "Open Errand")
        XCTAssertEqual(try item(c, "status.today").title, "Today: 0 items left")
        XCTAssertEqual(try item(c, "status.quit").title, "Quit Errand")
    }

    func testTodayCountFollowsStoreChanges() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let c = menu(store)
        XCTAssertEqual(try item(c, "status.today").title, "今天 0 项未完成")
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        _ = try store.create(title: "B", notes: "", in: .today, after: a)
        _ = try store.create(title: "收件箱的不算", notes: "", in: .inbox, after: nil)
        XCTAssertEqual(try item(c, "status.today").title, "今天 2 项未完成", "refreshed by the change notification")
        try store.setStatus([a], .completed)
        XCTAssertEqual(try item(c, "status.today").title, "今天 1 项未完成")
        try store.undo()
        XCTAssertEqual(try item(c, "status.today").title, "今天 2 项未完成", "undo is a change too")
        c.stop()
        _ = try store.create(title: "C", notes: "", in: .today, after: a)
        XCTAssertEqual(try item(c, "status.today").title, "今天 2 项未完成", "stopped menus no longer follow the store")
    }

    func testReminderLineOnlyWhenSomethingIsUncoveredAndItOpensReminderSettings() throws {
        let c = menu(try CoreTaskStore.inMemory(today: d))
        let line = try item(c, "status.reminders")
        XCTAssertTrue(line.isHidden)
        var status = ReminderStatus()
        status.permission = .denied
        status.desired = 3
        status.uncovered = 3
        status.gap = .overLimit
        c.showReminderStatus(status)
        XCTAssertTrue(line.isHidden, "waiting its turn is not a problem to report")
        status.gap = .permissionOff
        c.showReminderStatus(status)
        XCTAssertFalse(line.isHidden)
        XCTAssertEqual(line.title, "3 个提醒未能交给系统")
        c.menu.performActionForItem(at: c.menu.index(of: line))
        XCTAssertEqual(actions, ["settings:settings.tab.reminders"])
        status.uncovered = 0
        c.showReminderStatus(status)
        XCTAssertTrue(line.isHidden)
    }

    func testEachItemRunsItsAction() throws {
        let c = menu(try CoreTaskStore.inMemory(today: d))
        for id in ["status.quick_add", "status.open", "status.settings", "status.quit"] {
            c.menu.performActionForItem(at: c.menu.index(of: try item(c, id)))
        }
        XCTAssertEqual(actions, ["quick_add", "open", "settings:-", "quit"])
    }

    // MARK: 开机时启动（SMAppService.mainApp，替身）

    func testLoginItemStatusLines() {
        let l = Localizer(languages: ["zh-Hans"])
        XCTAssertEqual(LoginItemText.status(.enabled, localizer: l), "已开启")
        XCTAssertEqual(LoginItemText.status(.notRegistered, localizer: l), "未开启")
        XCTAssertEqual(LoginItemText.status(.requiresApproval, localizer: l),
                       "需要在 系统设置 › 通用 › 登录项 中允许 Errand")
        XCTAssertEqual(LoginItemText.status(.notFound, localizer: l), "此版本的 Errand 不能设为开机启动")
        XCTAssertEqual(LoginItemText.status(.enabled, localizer: Localizer(languages: ["en"])), "On")
    }

    func testLoginToggleRegistersAndReportsApproval() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let login = FakeLoginItem()
        let settings = SettingsWindowController(store: store, paths: AppPaths(directory: FileManager.default.temporaryDirectory),
                                                localizer: Localizer(languages: ["zh-Hans"]), loginItem: login,
                                                statusItemPreference: StatusItemPreference(defaults: defaults()),
                                                secrets: InMemorySecretStore())
        _ = settings.window?.contentViewController?.view
        XCTAssertEqual(settings.launchAtLogin.state, .off, "off by default")
        XCTAssertEqual(login.calls, [], "opening settings never registers")

        login.registerResult = .requiresApproval
        settings.launchAtLogin.state = .on
        settings.launchAtLoginChanged()
        XCTAssertEqual(login.calls, ["register"])
        XCTAssertEqual(settings.loginStatus.stringValue, "需要在 系统设置 › 通用 › 登录项 中允许 Errand")
        XCTAssertFalse(settings.openLoginItems.isHidden, "a button to System Settings while approval is pending")
        XCTAssertEqual(settings.launchAtLogin.state, .on, "registered and waiting for approval counts as on")

        settings.launchAtLogin.state = .off
        settings.launchAtLoginChanged()
        XCTAssertEqual(login.calls, ["register", "unregister"])
        XCTAssertEqual(settings.loginStatus.stringValue, "未开启")
        XCTAssertTrue(settings.openLoginItems.isHidden)

        login.failure = NSError(domain: "SMAppServiceErrorDomain", code: 1)
        settings.launchAtLogin.state = .on
        settings.launchAtLoginChanged()
        XCTAssertEqual(settings.launchAtLogin.state, .off, "a failed registration puts the switch back")
        XCTAssertTrue(settings.loginStatus.stringValue.hasPrefix("没有开启："), settings.loginStatus.stringValue)
    }

    func testMenuBarIconToggleIsOnByDefaultAndRemembered() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let prefs = StatusItemPreference(defaults: defaults())
        XCTAssertTrue(prefs.isVisible)
        var changes: [Bool] = []
        let settings = SettingsWindowController(store: store, paths: AppPaths(directory: FileManager.default.temporaryDirectory),
                                                localizer: Localizer(languages: ["zh-Hans"]), loginItem: FakeLoginItem(),
                                                statusItemPreference: prefs, secrets: InMemorySecretStore())
        settings.onStatusItemVisible = { changes.append($0) }
        _ = settings.window?.contentViewController?.view
        XCTAssertEqual(settings.showStatusItem.state, .on)
        XCTAssertEqual(settings.showStatusItem.title, "在菜单栏显示图标")
        settings.showStatusItem.state = .off
        settings.showStatusItemChanged()
        XCTAssertFalse(prefs.isVisible)
        XCTAssertEqual(changes, [false])
    }

    private func defaults() -> UserDefaults {
        scratchDefaults()
    }
}
