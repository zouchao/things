// N33：打开着的列表不存在了（撤销新建、重做删除、在别处删掉），窗口离开它，不报「找不到」、不留下旧的行。
// - 项目变回任务（撤销「转换为项目」，N12）：去任务所在的列表并选中它；
// - 整个没了的项目、领域、标签、分组：去随时；
// - 每个窗口各管各的（M2）：开着它的都离开，开着别的不动。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
final class MissingListTests: XCTestCase {
    private var windows: [MainWindowController] = []
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        windows.forEach { $0.window?.close() }
        windows = []
        super.tearDown()
    }

    private func open(_ store: CoreTaskStore, _ view: ViewID) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        windows.append(main)
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        main.window?.orderFront(nil)
        main.show(view)
        return main
    }

    /// 两个窗口开着 `view`，第三个开着收件箱；`change` 让它消失。开着它的两个去 `home`，第三个不动，都没有报错。
    private func assertLeaves(_ store: CoreTaskStore, _ view: ViewID, to home: ViewID, selecting: [TaskID] = [],
                              line: UInt = #line, by change: (MainWindowController) -> Void) {
        let (a, b, other) = (open(store, view), open(store, view), open(store, .inbox))
        XCTAssertEqual(a.currentView, view, line: line)
        change(a)
        for (name, main) in [("this window", a), ("the other window", b)] {
            XCTAssertEqual(main.currentView, home, name, line: line)
            XCTAssertEqual(main.sidebar.selectedView, home, name, line: line)
            XCTAssertEqual(main.list.selection, selecting, name, line: line)
            XCTAssertEqual(main.list.modelForApp.taskRows.map(\.id), (try? store.query(home).rows.map(\.id)) ?? [],
                           "\(name): no stale rows", line: line)
            XCTAssertNil(main.lastReportedErrorForTesting, name, line: line)
        }
        XCTAssertEqual(other.currentView, .inbox, line: line)
        XCTAssertNil(other.lastReportedErrorForTesting, line: line)
    }

    func testUndoingANewArea() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try store.create(title: "别的", notes: "", in: .anytime, after: nil)
        let area = try store.createArea("新领域")
        assertLeaves(store, .area(area), to: .anytime) { $0.handler.perform("edit.undo") }
        // 重做：领域回来，窗口留在原地；还能再打开。
        windows[0].handler.perform("edit.redo")
        XCTAssertEqual(windows[0].currentView, .anytime)
        windows[0].show(.area(area))
        XCTAssertNil(windows[0].lastReportedErrorForTesting)
    }

    func testRedoingTheDeletionOfAnArea() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("家")
        _ = try store.create(title: "里面", notes: "", in: .area(area), after: nil)
        try store.deleteArea(area)
        try store.undo()
        assertLeaves(store, .area(area), to: .anytime) { $0.handler.perform("edit.redo") }
    }

    func testDeletingTheOpenArea() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("家")
        _ = try store.create(title: "里面", notes: "", in: .area(area), after: nil)
        assertLeaves(store, .area(area), to: .anytime) {
            $0.confirmDeleteOverride = { _, _ in true }
            $0.deleteArea(area)
        }
    }

    func testUndoingANewProject() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let project = try store.createProject("新项目")
        assertLeaves(store, .project(project), to: .anytime) { $0.handler.perform("edit.undo") }
    }

    func testUndoingAConversionGoesToTheToDo() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let home = try store.createArea("家")
        let t = try store.create(title: "换护照", notes: "", in: .area(home), after: nil)
        try store.convertToProjects([t])
        assertLeaves(store, .project(t), to: .area(home), selecting: [t]) { $0.handler.perform("edit.undo") }
    }

    func testUndoingSeveralConversionsSendsEachWindowToItsOwnToDo() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let home = try store.createArea("家")
        let a = try store.create(title: "换护照", notes: "", in: .area(home), after: nil)
        let b = try store.create(title: "装修", notes: "", in: .inbox, after: nil)
        try store.convertToProjects([a, b])
        let (first, second) = (open(store, .project(a)), open(store, .project(b)))
        first.handler.perform("edit.undo")
        XCTAssertEqual(first.currentView, .area(home))
        XCTAssertEqual(first.list.selection, [a])
        XCTAssertEqual(second.currentView, .inbox)
        XCTAssertEqual(second.list.selection, [b])
        XCTAssertNil(first.lastReportedErrorForTesting)
        XCTAssertNil(second.lastReportedErrorForTesting)
    }

    func testUndoingANewTag() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let tag = try store.createTag("电话")
        assertLeaves(store, .tag(tag), to: .anytime) { $0.handler.perform("edit.undo") }
    }

    func testDeletingTheOpenTag() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let tag = try store.createTag("电话")
        assertLeaves(store, .tag(tag), to: .anytime) { _ in try? store.deleteTag(tag) }
    }

    /// 分组页现在没有入口能打开，窗口布局的键认得它（`heading:<id>`）：和别的列表一样离开。
    func testUndoingANewHeading() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let project = try store.createProject("项目")
        let heading = try store.createHeading("阶段", in: project)
        assertLeaves(store, .heading(heading), to: .anytime) { $0.handler.perform("edit.undo") }
    }

    /// 打开一个不存在的列表仍然报错：那不是「它刚刚没了」。
    func testOpeningAMissingListStillReportsIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = open(store, .inbox)
        main.show(.area("nope"))
        XCTAssertEqual(main.lastReportedErrorForTesting, "not_found")
    }
}
