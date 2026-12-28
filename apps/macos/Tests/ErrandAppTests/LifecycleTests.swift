// C5 · 应用常驻与单实例（requirements §2.3a）：关掉最后一个窗口不退出，全局快速添加、CLI、DayClock 和
// 提醒对账照常工作；点 Dock 图标重新打开同一个窗口；⌘Q 走正常的关闭顺序（先停提醒再关库）；
// 同一数据目录的第二个实例让第一个显示主窗口后退出，换一个目录可以并排运行。
//
// 真实应用的启动路径（applicationWillFinishLaunching → applicationDidFinishLaunching → launch），
// 只把会碰到系统的部分换成替身：菜单栏图标、登录项、全局快捷键、通知中心、激活与退出。

import AppKit
import Carbon.HIToolbox
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import XCTest
@testable import ErrandApp

@MainActor
final class FakeStatusItem: StatusItemHosting {
    private(set) var menu: NSMenu?
    private(set) var accessibilityLabel: String?
    var isInstalled: Bool { menu != nil }
    func install(menu: NSMenu, accessibilityLabel: String) {
        self.menu = menu
        self.accessibilityLabel = accessibilityLabel
    }
    func remove() { menu = nil }
}

@MainActor
final class FakeLoginItem: LoginItemControlling {
    var status: LoginItemStatus = .notRegistered
    var registerResult: LoginItemStatus = .enabled
    var failure: Error?
    private(set) var calls: [String] = []
    func register() throws {
        calls.append("register")
        if let failure { throw failure }
        status = registerResult
    }
    func unregister() throws {
        calls.append("unregister")
        if let failure { throw failure }
        status = .notRegistered
    }
    func openSystemSettings() { calls.append("open") }
}

@MainActor
final class FakeHotKeys: HotKeyRegistering {
    final class Token {
        let onRelease: () -> Void
        init(_ onRelease: @escaping () -> Void) { self.onRelease = onRelease }
        deinit { onRelease() }
    }
    private(set) var active: [HotKeyCombo: GlobalHotKey.Handler] = [:]
    func register(_ combo: HotKeyCombo, handler: @escaping GlobalHotKey.Handler) throws -> AnyObject {
        if active[combo] != nil { throw NSError(domain: "hotkey", code: Int(eventHotKeyExistsErr)) }
        active[combo] = handler
        return Token { [weak self] in MainActor.assumeIsolated { self?.active[combo] = nil } }
    }
}

/// 一个装好替身的应用实例。
@MainActor
final class TestApp {
    let app: ErrandApplication
    let status = FakeStatusItem()
    let login = FakeLoginItem()
    let hotKeys = FakeHotKeys()
    let center = FakeCenter()
    var activations = 0
    var terminations = 0
    var quickAddShown = 0
    /// Dock 图标上的数字（N36）。
    var badge: String?
    var badgeWrites = 0

    /// `restoresWindows`（N2）：在这个临时库里存取窗口布局；尺寸照旧不进偏好（`--no-window-state`）。
    init(directory: URL, defaults: UserDefaults, installsMenu: Bool = false, restoresWindows: Bool = false) {
        var services = AppServices()
        services.defaults = defaults
        services.hotKeys = hotKeys
        let status = status, login = login, center = center
        services.statusItem = { status }
        services.loginItem = login
        services.reminders = { library in ReminderService(center: center, library: library) }
        services.installsMenu = installsMenu
        app = ErrandApplication(paths: AppPaths(directory: directory), localizer: Localizer(languages: ["zh-Hans"]),
                                 arguments: ["Errand", "--no-window-state"] + (restoresWindows ? ["--restore-windows"] : []),
                                 services: services)
        // N41：启动后摆窗口默认等一小会儿（后台跑动作时不摆）；测试要确定，不等。
        app.launchPresentationDelay = 0
        app.services.setBadge = { [unowned self] in badge = $0; badgeWrites += 1 }
        app.services.activate = { [unowned self] in activations += 1 }
        app.services.terminate = { [unowned self] in terminations += 1 }
    }

    func launch() {
        app.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        app.quickAdd?.presenter = { [unowned self] _ in quickAddShown += 1 }
    }
}

@MainActor
final class LifecycleTests: XCTestCase {
    private var apps: [TestApp] = []
    private var dirs: [URL] = []

    /// Unix socket 路径最长 104 字节：临时目录放在 /tmp 下，名字短一点。
    private func directory() throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/dbk-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        return dir
    }

    private func defaults() -> UserDefaults {
        scratchDefaults()
    }

    private func launched(_ dir: URL? = nil) throws -> TestApp {
        let t = TestApp(directory: try dir ?? directory(), defaults: defaults())
        apps.append(t)
        t.launch()
        return t
    }

    override func tearDown() {
        for t in apps { t.app.shutdown() }
        apps.removeAll()
        for dir in dirs { try? FileManager.default.removeItem(at: dir) }
        super.tearDown()
    }

    private func spin(until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<500 {
            if done() { return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    // MARK: 关闭窗口不退出

    func testClosingTheLastWindowKeepsTheAppAndItsServicesRunning() async throws {
        let t = try launched()
        let app = t.app
        XCTAssertFalse(app.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        let main = try XCTUnwrap(app.main)
        let store = try XCTUnwrap(app.store)

        main.window?.performClose(nil)

        XCTAssertFalse(main.window?.isVisible ?? true, "the window is hidden")
        XCTAssertTrue(app.main === main, "the controller is kept")
        XCTAssertEqual(t.terminations, 0)
        XCTAssertTrue(app.isDayClockRunning, "DayClock keeps rolling the day over")
        XCTAssertTrue(app.isServingCLI, "the CLI socket stays up")
        XCTAssertFalse(t.hotKeys.active.isEmpty, "the global quick-add hotkey stays registered")

        // 全局快捷键仍然打开快速添加面板。
        t.hotKeys.active.values.first?(0)
        XCTAssertEqual(t.quickAddShown, 1)

        // 没有窗口时的数据变更照样对账：新设的提醒交给系统。
        let id = try store.create(title: "关窗后", notes: "", in: .today, after: nil)
        // 列表仍然订阅着数据源：重新打开时内容是新的。
        XCTAssertTrue(main.list.modelForApp.rows.contains { $0.id == id }, "the hidden list keeps following the store")
        // 提醒排在明天：今天 23:59 在临近午夜跑测试时已经过去，系统不会再排（12-21 23:59 跑挂过一次）。
        try store.setWhen([id], .on(LocalDay.today().adding(days: 1), evening: false))
        try store.setReminder([id], time: "09:00")
        await settle { t.center.pending.contains { $0.identifier.hasSuffix("item:\(id)") } }
        XCTAssertTrue(t.center.pending.contains { $0.identifier.hasSuffix("item:\(id)") },
                      "reminders are reconciled with no window open")
        let log = try String(contentsOf: t.app.paths.directory.appendingPathComponent(DiagnosticLog.fileName), encoding: .utf8)
        XCTAssertTrue(log.contains("reminders start: build="), log)
        XCTAssertTrue(log.contains("gap=none"), log)
    }

    func testReopenShowsTheSameWindowAndActivates() throws {
        let t = try launched()
        let main = try XCTUnwrap(t.app.main)
        main.window?.performClose(nil)

        XCTAssertTrue(t.app.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false))

        XCTAssertTrue(t.app.main === main)
        XCTAssertTrue(main.window?.isVisible ?? false)
        XCTAssertEqual(t.activations, 1)
    }

    func testTheWindowFrameSurvivesHideAndShow() throws {
        let t = try launched()
        let window = try XCTUnwrap(t.app.main?.window)
        window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 600), display: true)
        window.performClose(nil)
        t.app.showMainWindow()
        XCTAssertEqual(window.frame.size, NSSize(width: 900, height: 600))
    }

    // MARK: ⌘Q

    func testQuitStopsRemindersBeforeClosingTheStoreAndRemovesTheSocket() throws {
        let t = try launched()
        let socket = t.app.paths.directory.appendingPathComponent("errand.sock")
        XCTAssertTrue(FileManager.default.fileExists(atPath: socket.path))

        t.app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

        let steps = t.app.shutdownSteps
        let reminders = try XCTUnwrap(steps.firstIndex(of: "reminders"))
        let store = try XCTUnwrap(steps.firstIndex(of: "store"))
        XCTAssertLessThan(reminders, store, "reminders stop before the store closes: \(steps)")
        XCTAssertLessThan(try XCTUnwrap(steps.firstIndex(of: "ipc")), store)
        XCTAssertNil(t.app.reminders?.coordinator, "no reconcile can run after quitting")
        XCTAssertFalse(FileManager.default.fileExists(atPath: socket.path), "the CLI socket is removed")
        XCTAssertNotNil(try LibraryLock.acquire(in: t.app.paths.directory), "the library lock is released")
        t.app.shutdown()
        XCTAssertEqual(t.app.shutdownSteps, steps, "shutting down twice does nothing the second time")
    }

    // MARK: 同一数据目录只运行一个实例

    func testASecondInstanceOnTheSameLibraryShowsTheFirstAndExits() throws {
        let dir = try directory()
        let first = try launched(dir)
        first.app.main?.window?.performClose(nil)

        let second = try launched(dir)

        XCTAssertNil(second.app.store, "the second instance never opens the library")
        XCTAssertNil(second.app.reminders, "and never touches the notification center")
        XCTAssertEqual(second.terminations, 1)
        spin { first.app.main?.window?.isVisible == true }
        XCTAssertTrue(first.app.main?.window?.isVisible ?? false, "the running instance shows its window")
        XCTAssertEqual(first.activations, 1, "and activates")
    }

    func testAnotherLibraryRunsSideBySide() throws {
        let first = try launched()
        let second = try launched()
        XCTAssertNotNil(first.app.store)
        XCTAssertNotNil(second.app.store)
        XCTAssertEqual(second.terminations, 0)
    }

    // MARK: 菜单栏图标

    func testTheStatusItemIsInstalledAndTracksTheSetting() throws {
        let t = try launched()
        XCTAssertTrue(t.status.isInstalled, "shown by default")
        XCTAssertEqual(t.status.accessibilityLabel, "Errand")
        t.app.setStatusItemVisible(false)
        XCTAssertFalse(t.status.isInstalled)
        t.app.main?.window?.performClose(nil)
        XCTAssertEqual(t.terminations, 0, "hiding the icon does not change the close behaviour")
        t.app.setStatusItemVisible(true)
        XCTAssertTrue(t.status.isInstalled)
    }

    func testStatusMenuOpensTheWindowAndQuickAddThroughTheSamePaths() throws {
        let t = try launched()
        let menu = try XCTUnwrap(t.status.menu)
        t.app.main?.window?.performClose(nil)

        try perform(menu, "status.open")
        XCTAssertTrue(t.app.main?.window?.isVisible ?? false)
        XCTAssertEqual(t.activations, 1)

        try perform(menu, "status.quick_add")
        XCTAssertEqual(t.quickAddShown, 1, "same path as the hotkey")
    }

    private func perform(_ menu: NSMenu, _ id: String) throws {
        let item = try XCTUnwrap(menu.items.first { $0.identifier?.rawValue == id }, id)
        XCTAssertTrue(item.isEnabled)
        menu.performActionForItem(at: menu.index(of: item))
    }
}
