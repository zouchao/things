// N41：系统为了跑快捷指令动作把应用拉起来时，不能把窗口摆到用户面前、也不能抢键盘焦点。
// 启动时窗口照旧建好、按库里的布局还原，但「放到前面」等一小会儿：这段时间里有动作在跑就不摆。
// 用户自己的动作（Dock 图标、链接、通知、CLI）立刻摆出来，不等。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandIntents
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp

@MainActor
final class BackgroundLaunchTests: XCTestCase {
    private var apps: [TestApp] = []
    private var dirs: [URL] = []
    private var runtimes: [ErrandIntentRuntime] = []
    private var stores: [CoreTaskStore] = []

    private func directory() throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/n41-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        return dir
    }

    override func tearDown() {
        ErrandIntentRuntime.shared = nil
        IntentActivity.reset()
        for t in apps { t.app.shutdown() }
        apps.removeAll()
        runtimes.removeAll()
        for store in stores { store.close() }
        stores.removeAll()
        for dir in dirs { try? FileManager.default.removeItem(at: dir) }
        super.tearDown()
    }

    override func setUp() {
        super.setUp()
        IntentActivity.reset()
    }

    private func app(delay: TimeInterval, restoresWindows: Bool = false) throws -> TestApp {
        let t = TestApp(directory: try directory(), defaults: scratchDefaults(), restoresWindows: restoresWindows)
        t.app.launchPresentationDelay = delay
        apps.append(t)
        return t
    }

    /// 一个装好的运行时（动作跑在它上面）。用自己的临时库：启动前应用还没有数据源。
    private func runtime(_ t: TestApp) throws -> ErrandIntentRuntime {
        let store = try CoreTaskStore.open(at: try directory().appendingPathComponent("errand.sqlite"))
        stores.append(store)
        let r = ErrandIntentRuntime(store: store)
        runtimes.append(r)
        ErrandIntentRuntime.shared = r
        return r
    }

    /// 应用装好的界面接线要一直活着：动作在启动之后很久才跑，那时还得能显示清单、读选中项。
    func testTheAppKeepsAPresenterForTheActions() throws {
        let t = try app(delay: 0)
        t.launch()
        let runtime = try XCTUnwrap(ErrandIntentRuntime.shared)
        XCTAssertNotNil(runtime.presenter, "界面接线被释放了，需要窗口的动作会全部报 no_window")
        let id = try XCTUnwrap(t.app.store).create(title: "订车", notes: "", in: .inbox, after: nil)
        t.app.main?.show(.inbox)
        t.app.main?.list.selectIDs([id])
        XCTAssertEqual(runtime.presenter?.selectedItems, [id])
        runtime.presenter?.presentList(.today, tags: [])
        XCTAssertEqual(t.app.main?.currentView, .today)
    }

    func testNormalLaunchStillShowsTheWindow() throws {
        let t = try app(delay: 0)
        t.launch()
        XCTAssertEqual(t.app.main?.window?.isVisible, true)
        XCTAssertFalse(t.app.launchPresentationWasSkipped)
    }

    func testAnIntentRunningAtLaunchKeepsWindowsHidden() throws {
        let t = try app(delay: 0)
        t.app.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
        let r = try runtime(t)
        r.begin()
        t.app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        XCTAssertEqual(t.app.main?.window?.isVisible, false, "后台跑动作时不摆窗口")
        XCTAssertTrue(t.app.launchPresentationWasSkipped)
        XCTAssertEqual(t.activations, 0, "不抢前台")
    }

    func testAnIntentThatStartsDuringTheGraceKeepsWindowsHidden() throws {
        let t = try app(delay: 0.3)
        t.launch()
        XCTAssertEqual(t.app.main?.window?.isVisible, false, "还没到摆窗口的时候")
        let r = try runtime(t)
        r.begin()
        try RunLoopWait.until("the grace ends and the background launch is recognised") {
            t.app.launchPresentationWasSkipped
        }
        XCTAssertEqual(t.app.main?.window?.isVisible, false)
        XCTAssertTrue(t.app.launchPresentationWasSkipped)
    }

    func testTheGraceEndsAndTheWindowAppearsWhenNoIntentRan() throws {
        let t = try app(delay: 0.2)
        t.launch()
        XCTAssertEqual(t.app.main?.window?.isVisible, false)
        try RunLoopWait.until("the grace ends and the window appears") {
            t.app.main?.window?.isVisible == true
        }
        XCTAssertEqual(t.app.main?.window?.isVisible, true)
        XCTAssertFalse(t.app.launchPresentationWasSkipped)
    }

    func testDockReopenDuringTheGraceShowsTheWindowAtOnce() throws {
        let t = try app(delay: 5)
        t.launch()
        XCTAssertEqual(t.app.main?.window?.isVisible, false)
        _ = t.app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        XCTAssertEqual(t.app.main?.window?.isVisible, true)
        XCTAssertEqual(t.activations, 1)
    }

    func testALinkDuringTheGraceShowsTheWindowAtOnce() throws {
        let t = try app(delay: 5)
        t.launch()
        t.app.openURL("errand://show?view=inbox")
        XCTAssertEqual(t.app.main?.window?.isVisible, true)
        XCTAssertEqual(t.app.main?.currentView, .inbox)
    }

    func testABackgroundRunDoesNotWipeTheSavedWindowLayout() throws {
        let dir = try directory()
        let first = TestApp(directory: dir, defaults: scratchDefaults(), restoresWindows: true)
        apps.append(first)
        first.app.launchPresentationDelay = 0
        first.launch()
        first.app.saveWindowLayoutNow()
        first.app.shutdown()

        // 系统为了跑动作把应用拉起来：窗口一直没摆出来，退出时不能把布局存成空。
        let second = TestApp(directory: dir, defaults: scratchDefaults(), restoresWindows: true)
        apps.append(second)
        second.app.launchPresentationDelay = 0
        let runner = ErrandIntentRuntime(store: try CoreTaskStore.open(at: try directory().appendingPathComponent("errand.sqlite")))
        runtimes.append(runner)
        runner.begin()
        second.launch()
        XCTAssertEqual(second.app.main?.window?.isVisible, false)
        XCTAssertTrue(second.app.launchPresentationWasSkipped)
        second.app.shutdown()
        runner.end()
        IntentActivity.reset()

        let check = try CoreTaskStore.open(at: dir.appendingPathComponent("errand.sqlite"))
        defer { check.close() }
        XCTAssertEqual(try check.windowLayout().count, 1, "后台跑一次动作不该把用户的窗口布局清掉")
    }

    func testQuittingDuringTheGraceStillSavesTheWindowLayout() throws {
        let dir = try directory()
        let first = TestApp(directory: dir, defaults: scratchDefaults(), restoresWindows: true)
        apps.append(first)
        first.app.launchPresentationDelay = 0
        first.launch()
        first.app.saveWindowLayoutNow()
        first.app.shutdown()

        let second = TestApp(directory: dir, defaults: scratchDefaults(), restoresWindows: true)
        apps.append(second)
        second.app.launchPresentationDelay = 5
        second.launch()
        XCTAssertEqual(second.app.main?.window?.isVisible, false)
        second.app.shutdown()

        let check = try CoreTaskStore.open(at: dir.appendingPathComponent("errand.sqlite"))
        defer { check.close() }
        XCTAssertEqual(try check.windowLayout().count, 1, "还没摆出来就退出，也不该把布局存成空")
    }
}
