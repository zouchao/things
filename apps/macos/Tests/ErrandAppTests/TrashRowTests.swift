// N16：垃圾箱空着时侧边栏不显示它（Things：sidebar-project-mac.png 日志下面没有垃圾箱）。
// 在真实主窗口上测：⌘7 打开空的垃圾箱、两个窗口之间同步、正打开着变空时不跳。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandSidebar

@MainActor
final class TrashRowTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private func window(_ store: CoreTaskStore) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        _ = main.sidebar.view
        return main
    }

    private func trashRow(_ main: MainWindowController) -> Int? {
        main.sidebar.rowsForTesting.firstIndex { $0.shape == .item(.trash) }
    }

    private func selectedView(_ main: MainWindowController) -> ViewID? {
        let row = main.sidebar.tableForTesting.selectedRow
        return row >= 0 ? main.sidebar.rowsForTesting[row].item?.view : nil
    }

    func testCommandSevenOpensAnEmptyTrashWithItsRowSelectedUntilLeaving() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        XCTAssertNil(trashRow(main), "empty trash is not in the sidebar")
        main.show(.trash)
        XCTAssertNotNil(trashRow(main), "the open list keeps its row")
        XCTAssertEqual(selectedView(main), .trash)
        XCTAssertEqual(main.currentView, .trash)
        main.show(.inbox)
        XCTAssertNil(trashRow(main))
        XCTAssertEqual(selectedView(main), .inbox)
    }

    func testAnotherWindowEmptyingTheTrashLeavesThisOpenTrashInPlace() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        try store.delete([a])
        let here = window(store)
        let there = window(store)
        here.show(.trash)
        there.show(.today)
        XCTAssertNotNil(trashRow(there), "something is in the trash")

        try store.emptyTrash()
        XCTAssertNil(trashRow(there), "the other window drops it live")
        XCTAssertEqual(selectedView(there), .today)
        XCTAssertNotNil(trashRow(here), "the window showing the trash keeps it")
        XCTAssertEqual(selectedView(here), .trash)
        XCTAssertEqual(here.currentView, .trash, "no jump")

        try store.undo()
        XCTAssertNotNil(trashRow(there), "undo brings it back everywhere")
        try store.redo()
        XCTAssertNil(trashRow(there))
    }
}
