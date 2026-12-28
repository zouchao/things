// N2 · 重启后恢复窗口（用户：「重启后要恢复窗口」；design.md §4.10）：
// - 退出时开着几个主窗口，下次启动就回来几个：各自的列表、位置大小、Slim Mode 和侧边栏宽度，叠放顺序不变，key 窗口在最上面；
// - 布局存在核心的 window_state 表（库里），开关窗口、移动、缩放、换列表时（合并成一次）都存，崩溃也有最近的布局；
// - 关掉的窗口不恢复；都关了下次就是一个默认窗口；列表不在了就开今天；跑出屏幕的窗口挪回可见的屏幕；
// - 系统的窗口恢复不参与（主窗口 isRestorable = false），只有 Errand 自己建窗口。
//
// 真实应用的启动路径（TestApp），「重启」就是关掉这个应用实例、在同一个数据目录上再启动一个。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp

@MainActor
final class WindowRestoreTests: XCTestCase {
    private var apps: [TestApp] = []
    private var dir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        _ = NSApplication.shared
        dir = URL(fileURLWithPath: "/tmp/dbk-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        for t in apps {
            t.app.windows.forEach { $0.window?.orderOut(nil) }
            t.app.shutdown()
        }
        apps.removeAll()
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func launch(opening url: String? = nil) -> TestApp {
        let defaults = scratchDefaults()
        let t = TestApp(directory: dir, defaults: defaults, restoresWindows: true)
        t.app.windowLayoutSaveDelay = 0
        if let url { t.app.openURL(url) }
        t.launch()
        apps.append(t)
        return t
    }

    /// ⌘Q：退出（存布局、关库、放锁），窗口拿掉。
    private func quit(_ t: TestApp) {
        t.app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        t.app.windows.forEach { $0.window?.orderOut(nil) }
    }

    private func becomeKey(_ main: MainWindowController) {
        main.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: main.window))
    }

    /// 放得进主屏幕可见区域的一个位置（测试机屏幕大小不定）。
    private func frame(_ i: Int) throws -> NSRect {
        let visible = try XCTUnwrap(NSScreen.main?.visibleFrame)
        try XCTSkipIf(visible.width < 800 || visible.height < 520, "screen too small for three windows")
        return NSRect(x: visible.minX + 20 + CGFloat(i) * 40, y: visible.minY + 20 + CGFloat(i) * 30,
                      width: 640 + CGFloat(i) * 20, height: 460)
    }

    // MARK: 三个窗口回来

    func testThreeWindowsComeBackWithTheirListsFramesSlimModeAndKeyWindowLast() throws {
        let first = launch()
        let store = try XCTUnwrap(first.app.store)
        let project = try store.createProject("装修")
        let a = try XCTUnwrap(first.app.main)
        a.show(.inbox)
        a.window?.setFrame(try frame(0), display: false)
        let b = try XCTUnwrap(first.app.newWindow(showing: .project(project)))
        b.window?.setFrame(try frame(1), display: false)
        b.toggleSidebar(nil)
        XCTAssertTrue(b.isSidebarCollapsed)
        let c = try XCTUnwrap(first.app.newWindow(showing: .logbook))
        c.window?.setFrame(try frame(2), display: false)
        // 用户最后点的是 B：它在最上面，是 key 窗口。
        becomeKey(b)
        let frames = [a, b, c].map { $0.window!.frame }
        quit(first)

        let second = launch()
        let windows = second.app.windows
        XCTAssertEqual(windows.count, 3, "all three windows come back")
        XCTAssertEqual(Set(windows.map(\.currentView)), [.inbox, .project(project), .logbook])
        let byView = Dictionary(uniqueKeysWithValues: windows.map { ($0.currentView, $0) })
        for (view, expected) in zip([ViewID.inbox, .project(project), .logbook], frames) {
            let got = try XCTUnwrap(byView[view]?.window?.frame)
            XCTAssertEqual(got.origin.x, expected.origin.x, accuracy: 1, "\(view) x")
            XCTAssertEqual(got.origin.y, expected.origin.y, accuracy: 1, "\(view) y")
            XCTAssertEqual(got.size.width, expected.size.width, accuracy: 1, "\(view) width")
            XCTAssertEqual(got.size.height, expected.size.height, accuracy: 1, "\(view) height")
            XCTAssertEqual(byView[view]?.sidebar.selectedView, view, "the sidebar selects the restored list")
        }
        XCTAssertTrue(byView[.project(project)]?.isSidebarCollapsed ?? false, "the Slim window stays slim")
        XCTAssertFalse(byView[.inbox]?.isSidebarCollapsed ?? true)
        XCTAssertFalse(byView[.logbook]?.isSidebarCollapsed ?? true)
        XCTAssertTrue(second.app.activeWindow === byView[.project(project)], "the key window comes back on top")
        XCTAssertTrue(second.app.main === windows.first, "the first restored window is the one that only hides on close")
        XCTAssertEqual(second.app.windowLayoutStackOrder.last, .project(project), "key window last in the saved order")
    }

    /// N26：应用没开着时点 `errand://` 链接，系统在启动完成前就交来。窗口先按布局恢复，再打开链接，
    /// 不然恢复会把链接指向的列表换回上次的。
    func testALinkThatLaunchesTheAppWinsOverTheRestoredList() throws {
        let first = launch()
        let store = try XCTUnwrap(first.app.store)
        let project = try store.createProject("装修")
        let task = try store.create(title: "量尺寸", notes: "", in: .project(project), after: nil)
        first.app.main?.show(.logbook)
        quit(first)

        let second = launch(opening: "errand://show?id=\(task)")
        XCTAssertEqual(second.app.windows.count, 1)
        XCTAssertEqual(second.app.main?.currentView, .project(project))
        XCTAssertEqual(second.app.main?.list.modelForApp.selectedIDs, [task])
        XCTAssertEqual(second.app.windowLayoutStackOrder, [.project(project)])
        quit(second)

        XCTAssertEqual(launch().app.main?.currentView, .project(project), "the layout saved after the link is the new list")
    }

    func testTheSidebarWidthComesBack() throws {
        let first = launch()
        let a = try XCTUnwrap(first.app.main)
        a.window?.setFrame(try frame(0), display: true)
        a.setSidebarWidth(270)
        XCTAssertEqual(a.sidebarWidth, 270, accuracy: 1)
        quit(first)

        let again = try XCTUnwrap(launch().app.main)
        again.window?.layoutIfNeeded()
        XCTAssertEqual(again.sidebarWidth, 270, accuracy: 1)
    }

    // MARK: 关掉的不回来

    func testAWindowClosedBeforeQuittingIsNotRestored() throws {
        let first = launch()
        let a = try XCTUnwrap(first.app.main)
        a.show(.upcoming)
        let b = try XCTUnwrap(first.app.newWindow(showing: .someday))
        _ = try XCTUnwrap(first.app.newWindow(showing: .anytime))
        b.window?.performClose(nil)
        quit(first)

        let views = launch().app.windows.map(\.currentView)
        XCTAssertEqual(views.count, 2)
        XCTAssertEqual(Set(views), [.upcoming, .anytime], "the closed Someday window stays closed")
    }

    func testWhenEveryWindowWasClosedTheNextLaunchOpensOneDefaultWindow() throws {
        let first = launch()
        let a = try XCTUnwrap(first.app.main)
        a.show(.someday)
        let b = try XCTUnwrap(first.app.newWindow(showing: .anytime))
        b.window?.performClose(nil)
        a.window?.performClose(nil)
        XCTAssertEqual(first.app.windows.count, 1, "the app keeps running with the first window hidden")
        quit(first)

        let second = launch()
        XCTAssertEqual(second.app.windows.count, 1)
        XCTAssertEqual(second.app.main?.currentView, .today, "one default window, as before N2")
    }

    // MARK: 崩溃也有最近的布局

    func testTheLayoutIsSavedAsWindowsChangeNotOnlyOnQuit() throws {
        let first = launch()
        let a = try XCTUnwrap(first.app.main)
        a.show(.inbox)
        _ = try XCTUnwrap(first.app.newWindow(showing: .logbook))
        // 不退出：模拟崩溃，直接看库里存的布局。
        let saved = try XCTUnwrap(first.app.store).windowLayout()
        XCTAssertEqual(saved.map(\.view), [.inbox, .logbook], "open and list changes are saved right away")

        a.window?.setFrame(try frame(1), display: false)
        a.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: a.window))
        let moved = try XCTUnwrap(first.app.store).windowLayout()
        XCTAssertEqual(moved.first?.frame.origin.x ?? 0, try frame(1).origin.x, accuracy: 1, "a move is saved")
    }

    func testSavingIsDebounced() throws {
        let first = launch()
        first.app.windowLayoutSaveDelay = 10
        let a = try XCTUnwrap(first.app.main)
        let before = first.app.windowLayoutSaves
        for view in [ViewID.inbox, .upcoming, .anytime, .someday] { a.show(view) }
        XCTAssertEqual(first.app.windowLayoutSaves, before, "nothing written while changes keep coming")
        first.app.saveWindowLayoutNow()
        XCTAssertEqual(first.app.windowLayoutSaves, before + 1, "one write for the whole burst")
        XCTAssertEqual(try XCTUnwrap(first.app.store).windowLayout().map(\.view), [.someday])
    }

    // MARK: 不在了的列表、跑出屏幕的窗口

    func testAMissingListFallsBackToToday() throws {
        let first = launch()
        let store = try XCTUnwrap(first.app.store)
        let project = try store.createProject("要删掉的")
        let area = try store.createArea("要删掉的领域")
        let a = try XCTUnwrap(first.app.main)
        a.show(.project(project))
        _ = try XCTUnwrap(first.app.newWindow(showing: .area(area)))
        quit(first)

        // 下次启动前项目进了垃圾箱、领域删掉了（例如另一个入口改的）。
        let core = try CoreTaskStore.open(at: AppPaths(directory: dir).library)
        try core.move([project], to: .trash)
        try core.deleteArea(area)
        core.close()

        let second = launch()
        XCTAssertEqual(second.app.windows.map(\.currentView), [.today, .today], "never an empty, broken list")
        XCTAssertEqual(second.app.windows.first?.sidebar.selectedView, .today)
    }

    func testAnOffScreenFrameIsClampedOntoAVisibleScreen() throws {
        let screens = NSScreen.screens.map(\.frame)
        let far = NSRect(x: (screens.map(\.maxX).max() ?? 0) + 5000, y: -9000, width: 700, height: 500)
        let store = try CoreTaskStore.open(at: AppPaths(directory: dir).library)
        try store.saveWindowLayout([SavedWindow(view: .inbox, frame: far, screen: "no-such-screen",
                                                sidebarHidden: false, sidebarWidth: 220)])
        store.close()

        let t = launch()
        let window = try XCTUnwrap(t.app.main?.window)
        XCTAssertEqual(t.app.main?.currentView, .inbox)
        let visible = NSScreen.screens.map(\.visibleFrame)
        XCTAssertTrue(visible.contains { $0.contains(window.frame) }, "\(window.frame) lies inside a visible screen \(visible)")
        XCTAssertEqual(window.frame.width, 700, accuracy: 1, "the size is kept when it fits")
    }

    func testClampKeepsAFrameThatIsAlreadyVisibleAndShrinksOneThatIsTooBig() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let inside = NSRect(x: 100, y: 100, width: 900, height: 600)
        XCTAssertEqual(ErrandApplication.clamp(inside, into: [screen], preferred: nil), inside)
        let huge = ErrandApplication.clamp(NSRect(x: -200, y: -200, width: 3000, height: 2000), into: [screen], preferred: nil)
        XCTAssertEqual(huge, screen, "shrunk to the visible area")
        let second = NSRect(x: 1440, y: 0, width: 1920, height: 1055)
        let onSecond = ErrandApplication.clamp(NSRect(x: 1600, y: 200, width: 800, height: 600), into: [screen, second], preferred: nil)
        XCTAssertEqual(onSecond, NSRect(x: 1600, y: 200, width: 800, height: 600), "a window on an attached second screen stays there")
        let partly = ErrandApplication.clamp(NSRect(x: 1200, y: 500, width: 800, height: 600), into: [screen], preferred: nil)
        XCTAssertEqual(partly, NSRect(x: 640, y: 275, width: 800, height: 600), "pushed back inside")
        let saved = NSRect(x: 5000, y: 5000, width: 800, height: 600)
        XCTAssertEqual(ErrandApplication.clamp(saved, into: [screen, second], preferred: second).minX, second.maxX - 800,
                       "an off-screen frame goes to the screen it was saved on when that one is still attached")
    }

    // MARK: 系统的窗口恢复不参与

    func testMainWindowsAreNotRestorableBySystem() throws {
        let t = launch()
        let b = try XCTUnwrap(t.app.newWindow(showing: .inbox))
        XCTAssertFalse(t.app.main?.window?.isRestorable ?? true, "only Errand creates main windows on relaunch")
        XCTAssertFalse(b.window?.isRestorable ?? true)
    }

    // MARK: 试用库、测试不碰用户的布局

    func testTheLayoutLivesInTheLibraryNotInThePreferences() throws {
        let first = launch()
        _ = try XCTUnwrap(first.app.newWindow(showing: .logbook))
        quit(first)
        let other = URL(fileURLWithPath: "/tmp/dbk-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        let otherLibrary = try CoreTaskStore.open(at: AppPaths(directory: other).library)
        XCTAssertTrue(try otherLibrary.windowLayout().isEmpty, "another library has its own (empty) layout")
        otherLibrary.close()
    }

    func testWithoutRestoringTheAppNeitherReadsNorWritesTheLayout() throws {
        let store = try CoreTaskStore.open(at: AppPaths(directory: dir).library)
        try store.saveWindowLayout([SavedWindow(view: .logbook, frame: NSRect(x: 0, y: 0, width: 700, height: 500),
                                                screen: nil, sidebarHidden: true, sidebarWidth: 220)])
        store.close()
        let t = TestApp(directory: dir, defaults: scratchDefaults())
        t.launch()
        apps.append(t)
        XCTAssertEqual(t.app.windows.map(\.currentView), [.today], "--no-window-state ignores the saved layout")
        _ = t.app.newWindow(showing: .inbox)
        quit(t)
        let after = try CoreTaskStore.open(at: AppPaths(directory: dir).library)
        XCTAssertEqual(try after.windowLayout().map(\.view), [.logbook], "and leaves it untouched")
        after.close()
    }
}
