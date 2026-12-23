// M2 · 多窗口（Things 的 New Window 按钮，快捷键文章 2785159「Control windows」、文章 2803580「Using Multiple Things Windows」）：
// - ⌃⌘N、窗口右上角的按钮打开新窗口，显示今天；⌥ 点按钮打开当前这个列表；
// - ⌘ 点侧边栏的项目、领域，列表里的项目行、分组标题，项目行上 ⌘Return，快速查找里 ⌘Return：在新窗口打开；
// - 每个窗口有自己的侧边栏、列表、选中和 Slim Mode，共用一个数据源，改一处其他窗口跟着变；
// - 按键和菜单命令交给 key 窗口（没有时是最近的主窗口）；关掉多开的窗口就释放它。
//
// 真实应用的启动路径（TestApp，和 LifecycleTests 一样只换掉会碰系统的部分）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandQuickFind
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandSidebar

@MainActor
final class MultiWindowTests: XCTestCase {
    private var test: TestApp?
    private var dir: URL?
    private var savedMenu: NSMenu?

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        savedMenu = NSApp.mainMenu
    }

    override func tearDown() {
        test?.app.windows.forEach { $0.window?.orderOut(nil) }
        test?.app.shutdown()
        test = nil
        NSApp.mainMenu = savedMenu
        if let dir { try? FileManager.default.removeItem(at: dir) }
        super.tearDown()
    }

    private func launch(installsMenu: Bool = false) throws -> TestApp {
        let dir = URL(fileURLWithPath: "/tmp/dbk-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.dir = dir
        let name = "errand.windows.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let t = TestApp(directory: dir, defaults: defaults, installsMenu: installsMenu)
        t.launch()
        test = t
        return t
    }

    /// 测试进程不是前台应用，makeKey 不一定真的生效：直接发 AppKit 会发的通知。
    private func becomeKey(_ main: MainWindowController) {
        main.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: main.window))
    }

    // MARK: ⌃⌘N

    func testNewWindowCommandOpensASecondFullWindowShowingToday() throws {
        let t = try launch()
        let a = try XCTUnwrap(t.app.main)
        a.show(.inbox)

        a.handler.perform("window.new")

        XCTAssertEqual(t.app.windows.count, 2)
        let b = try XCTUnwrap(t.app.windows.last)
        XCTAssertFalse(a === b, "another controller, not the same window")
        XCTAssertEqual(b.currentView, .today, "a plain new window shows Today (Things: “Open Today in a new window”)")
        XCTAssertEqual(b.sidebar.selectedView, .today)
        XCTAssertEqual(a.currentView, .inbox, "the first window keeps its list")
        XCTAssertTrue(b.window?.isVisible ?? false)
        XCTAssertFalse(b.sidebar === a.sidebar || b.list === a.list, "its own sidebar and list")
    }

    func testEachWindowHasItsOwnSelectionNavigationAndSlimMode() throws {
        let t = try launch()
        let store = try XCTUnwrap(t.app.store)
        let x = try store.create(title: "X", notes: "", in: .today, after: nil)
        let y = try store.create(title: "Y", notes: "", in: .today, after: x)
        let p = try store.createProject("P")
        let a = try XCTUnwrap(t.app.main)
        let b = try XCTUnwrap(t.app.newWindow(showing: .today))

        a.list.selectIDs([x])
        b.list.selectIDs([y])
        XCTAssertEqual(a.list.selection, [x])
        XCTAssertEqual(b.list.selection, [y])

        b.show(.project(p))
        XCTAssertEqual(a.currentView, .today)
        b.handler.perform("nav.back")
        XCTAssertEqual(b.currentView, .anytime, "⌘← goes back in window B only")
        XCTAssertEqual(a.currentView, .today)

        b.toggleSidebar(nil)
        XCTAssertTrue(b.isSidebarCollapsed)
        XCTAssertFalse(a.isSidebarCollapsed, "Slim Mode is per window")
    }

    // MARK: 共用一个数据源

    func testAChangeInOneWindowShowsUpInTheOthersListAndSidebar() throws {
        let t = try launch()
        let store = try XCTUnwrap(t.app.store)
        let a = try XCTUnwrap(t.app.main)
        let b = try XCTUnwrap(t.app.newWindow(showing: .today))
        a.show(.inbox)

        // A 里新建、改期（和 A 的按键走同一个数据源）。
        let id = try store.create(title: "在 A 里写的", notes: "", in: .inbox, after: nil)
        a.list.selectIDs([id])
        a.handler.perform("when.today")
        let created = try store.task(id)
        XCTAssertTrue(b.list.modelForApp.rows.contains { $0.id == created.id }, "B's Today list follows the store")
        let todayCount = b.sidebar.items.first { $0.view == .today }?.count
        XCTAssertEqual(todayCount, 1, "B's sidebar count follows too")

        _ = try store.createProject("新项目")
        XCTAssertTrue(b.sidebar.items.contains { $0.title == "新项目" }, "a new project appears in B's sidebar")
    }

    // MARK: key 窗口

    func testKeysAndMenuCommandsGoToTheKeyWindow() throws {
        let t = try launch(installsMenu: true)
        let a = try XCTUnwrap(t.app.main)
        let b = try XCTUnwrap(t.app.newWindow(showing: .today))
        let router = try XCTUnwrap(t.app.router)

        becomeKey(b)
        XCTAssertTrue(t.app.activeWindow === b)
        XCTAssertEqual(router.routesWindow?(b.window), true, "the router takes B's keys")
        XCTAssertEqual(router.routesWindow?(a.window), true, "and A's (every Errand window)")
        XCTAssertEqual(router.routesWindow?(t.app.quickAdd?.panel.windowForTesting), false, "not the quick-add panel's")

        router.route(KeyPress(key: .character("4"), modifiers: .command))  // ⌘4 随时
        XCTAssertEqual(b.currentView, .anytime, "⌘4 navigates the key window")
        XCTAssertEqual(a.currentView, .today)

        let item = try XCTUnwrap(menuItem("nav.someday", in: NSApp.mainMenu))
        router.performMenuCommand(item)
        XCTAssertEqual(b.currentView, .someday, "menu commands go to the key window")

        becomeKey(a)
        router.route(KeyPress(key: .character("1"), modifiers: .command))
        XCTAssertEqual(a.currentView, .inbox)
        XCTAssertEqual(b.currentView, .someday)
    }

    func testWithoutAKeyWindowCommandsGoToTheMostRecentMainWindow() throws {
        let t = try launch()
        let a = try XCTUnwrap(t.app.main)
        let b = try XCTUnwrap(t.app.newWindow(showing: .today))
        becomeKey(b)
        XCTAssertTrue(t.app.activeWindow === b, "falls back to the last Errand window that was key")
        b.window?.performClose(nil)
        XCTAssertTrue(t.app.activeWindow === a, "a closed window is never the target")
    }

    func testURLsRemindersAndTheDockGoToTheActiveWindow() throws {
        let t = try launch()
        let store = try XCTUnwrap(t.app.store)
        let p = try store.createProject("P")
        let x = try store.create(title: "X", notes: "", in: .project(p), after: nil)
        let a = try XCTUnwrap(t.app.main)
        let b = try XCTUnwrap(t.app.newWindow(showing: .today))
        becomeKey(b)

        t.app.openURL("errand://show?id=\(x)")
        XCTAssertEqual(b.currentView, .project(p), "errand:// shows in the active window")
        XCTAssertEqual(a.currentView, .today)

        t.app.reminders?.reveal?(x)
        XCTAssertEqual(b.list.selection, [x])

        b.window?.performClose(nil)
        a.window?.performClose(nil)
        XCTAssertTrue(t.app.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false))
        XCTAssertTrue(a.window?.isVisible ?? false, "the Dock reopens the first window, as today")
    }

    // MARK: 按钮

    func testTheNewWindowButtonOpensTodayAndOptionClickOpensTheSameList() throws {
        let t = try launch()
        let store = try XCTUnwrap(t.app.store)
        let p = try store.createProject("P")
        let a = try XCTUnwrap(t.app.main)
        a.show(.project(p))

        a.newWindowButtonPressed(modifiers: [])
        XCTAssertEqual(t.app.windows.last?.currentView, .today, "a plain click is ⌃⌘N")

        a.newWindowButtonPressed(modifiers: .option)
        XCTAssertEqual(t.app.windows.count, 3)
        XCTAssertEqual(t.app.windows.last?.currentView, .project(p), "⌥-click opens the list you're in")
    }

    func testTheButtonSitsTopRightInTheSidebarAndSlimLayouts() throws {
        let t = try launch()
        let a = try XCTUnwrap(t.app.main)
        let window = try XCTUnwrap(a.window)
        window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        let button = a.newWindowButton
        XCTAssertEqual(button.toolTip, "新窗口（⌥ 点按：当前列表）")
        XCTAssertEqual(button.accessibilityLabel(), "新窗口")
        XCTAssertFalse(button.isBordered)

        for slim in [false, true] {
            if slim { a.toggleSidebar(nil) }
            window.layoutIfNeeded()
            XCTAssertEqual(a.isSidebarCollapsed, slim)
            XCTAssertFalse(button.isHidden)
            let frame = button.convert(button.bounds, to: nil)
            XCTAssertGreaterThanOrEqual(frame.minY, window.contentLayoutRect.maxY - 1, "in the titlebar (slim: \(slim))")
            XCTAssertEqual(window.frame.width - frame.maxX, 12, accuracy: 3, "at the right edge (slim: \(slim))")
            let themeFrame = try XCTUnwrap(window.contentView?.superview)
            let hit = themeFrame.hitTest(themeFrame.convert(NSPoint(x: frame.midX, y: frame.midY), from: nil))
            XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true, "clicks reach the button (slim: \(slim))")
        }
    }

    func testTheButtonStringsAreLocalized() {
        let en = Localizer(languages: ["en"])
        XCTAssertEqual(en["window.new_button.tooltip"], "New Window (⌥-click: this list)")
        XCTAssertEqual(en["window.new_button.accessibility"], "New Window")
    }

    // MARK: 在新窗口打开

    func testCommandClickOnASidebarProjectOrAreaOpensItInANewWindow() throws {
        let t = try launch()
        let store = try XCTUnwrap(t.app.store)
        let area = try store.createArea("工作")
        let p = try store.createProject("P")
        let a = try XCTUnwrap(t.app.main)

        a.sidebar.open(.project(p), modifiers: .command)
        XCTAssertEqual(t.app.windows.count, 2)
        XCTAssertEqual(t.app.windows.last?.currentView, .project(p))
        XCTAssertEqual(a.currentView, .today, "the window you clicked in stays where it was")
        XCTAssertEqual(a.sidebar.selectedView, .today)

        a.sidebar.open(.area(area), modifiers: .command)
        XCTAssertEqual(t.app.windows.last?.currentView, .area(area))

        a.sidebar.open(.anytime, modifiers: [])
        XCTAssertEqual(t.app.windows.count, 3, "a plain click switches lists in place")
        XCTAssertEqual(a.currentView, .anytime)
    }

    func testCommandReturnAndCommandClickOnProjectRowsAndHeadingsOpenThemInANewWindow() throws {
        let t = try launch()
        let store = try XCTUnwrap(t.app.store)
        let area = try store.createArea("工作")
        let p = try store.createProject("P", area: area)
        _ = try store.create(title: "T", notes: "", in: .project(p), after: nil)
        let a = try XCTUnwrap(t.app.main)

        // 所有项目：项目行上 ⌘Return
        a.show(.allProjects)
        a.list.selectIDs([p])
        a.handler.perform("nav.open_in_new_window")
        XCTAssertEqual(t.app.windows.count, 2)
        XCTAssertEqual(t.app.windows.last?.currentView, .project(p))
        XCTAssertEqual(a.currentView, .allProjects)

        // 随时里的项目分组标题：⌘ 点
        a.show(.anytime)
        let header = try XCTUnwrap(a.list.modelForApp.rows.firstIndex {
            if $0.kind == .header, case .container(.project, p, _) = $0.section { true } else { false }
        })
        a.list.openHeader(at: header, modifiers: .command)
        XCTAssertEqual(t.app.windows.last?.currentView, .project(p))
        XCTAssertEqual(t.app.windows.count, 3)
        XCTAssertEqual(a.currentView, .anytime)
    }

    func testCommandReturnInQuickFindOpensTheResultInANewWindow() async throws {
        let t = try launch()
        let store = try XCTUnwrap(t.app.store)
        let p = try store.createProject("罗马度假")
        let a = try XCTUnwrap(t.app.main)
        a.openQuickFind(typing: nil)
        let find = try XCTUnwrap(a.quickFind)
        find.textDidChange("罗马", composing: false)
        for _ in 0..<200 where !find.model.sections.contains(where: { !$0.items.isEmpty && $0.kind != .continueSearch }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(find.returnPressed(composing: false, inNewWindow: true))

        XCTAssertEqual(t.app.windows.count, 2)
        XCTAssertEqual(t.app.windows.last?.currentView, .project(p))
        XCTAssertEqual(a.currentView, .today, "the window you searched in stays")
    }

    func testCommandClickOnAnErrandLinkInNotesOpensItInANewWindow() throws {
        let t = try launch()
        let store = try XCTUnwrap(t.app.store)
        let p = try store.createProject("P")
        let a = try XCTUnwrap(t.app.main)

        XCTAssertTrue(a.openLink(URL(string: "errand://show?id=\(p)")!, modifiers: .command))
        XCTAssertEqual(t.app.windows.count, 2)
        XCTAssertEqual(t.app.windows.last?.currentView, .project(p))
        XCTAssertEqual(a.currentView, .today)

        XCTAssertTrue(a.openLink(URL(string: "errand://show?view=someday")!, modifiers: []))
        XCTAssertEqual(t.app.windows.count, 2, "a plain click opens it in the same window")
        XCTAssertEqual(a.currentView, .someday)
        XCTAssertFalse(a.openLink(URL(string: "https://example.com")!, modifiers: .command), "web links go to the browser")
    }

    /// N1：改名前拷进备注的 `daybook://` 链接照样在 Errand 里打开。
    func testOldDaybookLinksInNotesStillOpen() throws {
        let t = try launch()
        let store = try XCTUnwrap(t.app.store)
        let p = try store.createProject("P")
        let a = try XCTUnwrap(t.app.main)

        XCTAssertTrue(a.openLink(URL(string: "daybook://show?id=\(p)")!, modifiers: []))
        XCTAssertEqual(a.currentView, .project(p))
        XCTAssertTrue(a.openLink(URL(string: "Daybook://show?view=someday")!, modifiers: .command))
        XCTAssertEqual(t.app.windows.last?.currentView, .someday)
    }

    // MARK: 关闭

    func testClosingAnExtraWindowReleasesItAndItsSubscriptions() throws {
        let t = try launch()
        let store = try XCTUnwrap(t.app.store)
        let before = store.listenerCount
        weak var released: MainWindowController?
        autoreleasepool {
            guard let b = t.app.newWindow(showing: .today) else { return XCTFail("no window") }
            released = b
            XCTAssertGreaterThan(store.listenerCount, before)
            b.window?.performClose(nil)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(t.app.windows.count, 1)
        XCTAssertNil(released, "the extra window's controller is released")
        XCTAssertEqual(store.listenerCount, before, "and it no longer listens to the store")
        XCTAssertNotNil(t.app.main, "the first window stays")
    }

    func testClosingTheLastWindowStillOnlyHidesIt() throws {
        let t = try launch()
        let a = try XCTUnwrap(t.app.main)
        let b = try XCTUnwrap(t.app.newWindow(showing: .today))
        a.window?.performClose(nil)
        XCTAssertEqual(t.app.windows.count, 2, "the first window is only hidden")
        b.window?.performClose(nil)
        XCTAssertEqual(t.app.windows.count, 1)
        XCTAssertTrue(t.app.main === a)
        XCTAssertEqual(t.terminations, 0)
    }

    // MARK: 窗口位置

    func testANewWindowCascadesAndOnlyTheFirstRemembersItsFrame() throws {
        let t = try launch()
        let a = try XCTUnwrap(t.app.main)
        let first = try XCTUnwrap(a.window)
        first.setFrame(NSRect(x: 200, y: 300, width: 900, height: 560), display: false)
        becomeKey(a)
        let b = try XCTUnwrap(t.app.newWindow(showing: .today))
        let second = try XCTUnwrap(b.window)
        XCTAssertNotEqual(second.frame.origin, first.frame.origin, "cascaded")
        XCTAssertEqual(second.frame.minX, first.frame.minX + 22, accuracy: 10, "to the right of the current window")
        XCTAssertLessThan(second.frame.maxY, first.frame.maxY, "and a little lower")
        XCTAssertEqual(second.frame.size, first.frame.size)
        XCTAssertEqual(second.frameAutosaveName, "", "extra windows don't overwrite the remembered frame")
    }

    // MARK: -

    private func menuItem(_ id: String, in menu: NSMenu?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.identifier?.rawValue == id { return item }
            if let found = menuItem(id, in: item.submenu) { return found }
        }
        return nil
    }
}
