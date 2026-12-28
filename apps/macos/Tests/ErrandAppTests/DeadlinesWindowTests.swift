// N17 · 「有截止日期」在窗口里（用户：「有截止日期任务需要一个单独的页面……且搜索的时候 ddl 也能搜出来」）：
// Quick Find 的跳转打开它（不再是计划），标题是红旗 + 「有截止日期」，顶上照常是标签筛选条，只读（不能新建、
// 不能拖进来）；重启后窗口还是这一页。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp

@MainActor
final class DeadlinesWindowTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var mains: [MainWindowController] = []
    private var apps: [TestApp] = []
    private var dir: URL?

    override func tearDown() async throws {
        for main in mains { main.window?.close() }
        mains = []
        for t in apps {
            t.app.windows.forEach { $0.window?.orderOut(nil) }
            t.app.shutdown()
        }
        apps = []
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func window(_ store: CoreTaskStore) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        mains.append(main)
        return main
    }

    private func enabled(_ main: MainWindowController, _ id: String) -> Bool {
        main.dispatcher.disabledReason(for: id, in: main.focusContext) == nil
    }

    func testQuickFindDeadlinesOpensTheDeadlinesList() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let t = try store.create(title: "交税", notes: "", in: .anytime, after: nil)
        try store.setDeadline([t], d.adding(days: 1))
        _ = try store.create(title: "没有截止日", notes: "", in: .anytime, after: nil)
        main.jumpForTesting(.quickJump(.deadlines))
        XCTAssertEqual(main.currentView, .deadlines, "its own list, not Upcoming")
        XCTAssertEqual(main.list.currentView, .deadlines)
        XCTAssertEqual(main.list.rowIDsForTesting, ["header:day:2026-12-19", t])
        XCTAssertEqual(main.titleView.label.stringValue, "有截止日期")
        XCTAssertEqual(main.titleView.icon.icon, .deadlines, "the red flag in front of the title")
        XCTAssertFalse(main.titleView.icon.isHidden)
        XCTAssertFalse(ViewID.deadlines.allowsCreate, "read-only like All Projects: ⌘N adds nothing here")
        XCTAssertFalse(enabled(main, "todo.move_copied_here"), "⌥⌘V cannot drop items here")
    }

    func testTheTagBarFiltersTheList() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try store.create(title: "剪视频", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "回信", notes: "", in: .anytime, after: a)
        try store.setDeadline([a, b], d)
        let video = try store.createTag("Video", on: [a])
        main.show(.deadlines)
        XCTAssertEqual(main.headerBar.tagBar.pills.map(\.title).contains("Video"), true, "All · Video · ···")
        main.headerBar.onFilter?(.tag(video, additive: false))
        XCTAssertEqual(main.list.rowIDsForTesting, ["header:day:2026-12-18", a])
    }

    func testAWindowOnTheDeadlinesListComesBackAfterARelaunch() throws {
        let dir = URL(fileURLWithPath: "/tmp/dbk-\(UUID().uuidString.prefix(8))", isDirectory: true)
        self.dir = dir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func launch() -> TestApp {
            let t = TestApp(directory: dir, defaults: scratchDefaults(), restoresWindows: true)
            t.app.windowLayoutSaveDelay = 0
            t.launch()
            apps.append(t)
            return t
        }
        let first = launch()
        try XCTUnwrap(first.app.main).show(.deadlines)
        first.app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        first.app.windows.forEach { $0.window?.orderOut(nil) }

        let second = launch()
        XCTAssertEqual(second.app.windows.map(\.currentView), [.deadlines])
    }
}
