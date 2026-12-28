// N3 · 窗口之间拖任务（Things 文章 2803582「Drag to-dos between windows」，写的是 iPad；
// 2803580「Using Multiple Things Windows」：多开窗口就是为了「drag & drop to-dos from one list to another」）。
// - 在窗口 A 的列表里拖一项或几项，放进窗口 B 的列表两行之间：任务归 B 的列表，就在放下的位置；
//   结果和用移动菜单、日期命令移过去再摆到那里一样。日志、垃圾箱、标签、重复、所有项目不接（没有插入线）。
// - 一次放下一步撤销；撤销历史在核心里，哪个窗口 ⌘Z 都一样。两个窗口都马上跟着变。
// - B 的侧边栏照旧收 A 拖来的任务。
//
// 两个 MainWindowController 共用一个数据源；拖放经数据源回调模拟（和列表、侧边栏的拖放测试一样）。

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
final class CrossWindowDragTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var mains: [MainWindowController] = []

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        mains.forEach { $0.window?.orderOut(nil) }
        mains = []
        super.tearDown()
    }

    private func window(_ store: CoreTaskStore, _ view: ViewID) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        mains.append(main)
        main.show(view)
        return main
    }

    private func titles(_ main: MainWindowController) -> [String] {
        main.list.modelForTesting.rows.filter { $0.kind == .task }.map(\.title)
    }

    private func row(_ main: MainWindowController, _ id: String) throws -> Int {
        try XCTUnwrap(main.list.modelForTesting.rows.firstIndex { $0.id == id }, "\(id) in \(main.currentView)")
    }

    /// 在 A 里选中这些行，按 AppKit 的做法每一行要一个写入器，放进一块拖放板。
    private func pick(_ a: MainWindowController, _ ids: [String]) throws -> NSPasteboard {
        a.list.selectIDs(Set(ids))
        let rows = try ids.map { try row(a, $0) }
        let pasteboard = NSPasteboard(name: .init("errand.test.\(UUID())"))
        pasteboard.clearContents()
        let table = a.list.tableForTesting
        pasteboard.writeObjects(rows.compactMap { a.list.tableView(table, pasteboardWriterForRow: $0) })
        return pasteboard
    }

    /// 拖到 B 的列表：先问能不能放（插入线），能放就放下。返回 (validate 的操作, 是否放下)。
    @discardableResult
    private func drop(_ pasteboard: NSPasteboard, on b: MainWindowController, row: Int,
                      op: NSTableView.DropOperation = .above) -> (NSDragOperation, Bool) {
        let table = b.list.tableForTesting
        let info = WindowDrag(pasteboard)
        let operation = b.list.tableView(table, validateDrop: info, proposedRow: row, proposedDropOperation: op)
        guard operation == .move else { return (operation, false) }
        return (operation, b.list.tableView(table, acceptDrop: info, row: row, dropOperation: .above))
    }

    // MARK: 收件箱 → 项目

    func testAnInboxToDoDroppedBetweenTwoProjectRowsMovesThereAndLeavesTheInbox() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let car = try store.create(title: "订车", notes: "", in: .project(p), after: nil)
        let deposit = try store.create(title: "退押金", notes: "", in: .project(p), after: car)
        let tape = try store.create(title: "买胶带", notes: "", in: .inbox, after: nil)
        let a = window(store, .inbox)
        let b = window(store, .project(p))

        let (op, dropped) = drop(try pick(a, [tape]), on: b, row: try row(b, deposit))

        XCTAssertEqual(op, .move)
        XCTAssertTrue(dropped)
        XCTAssertEqual(titles(b), ["订车", "买胶带", "退押金"], "in B's list at the drop point")
        XCTAssertEqual(try store.task(tape).container, .project(p))
        XCTAssertEqual(try store.task(tape).when, .anytime, "same as Move: no longer in the inbox")
        XCTAssertEqual(titles(a), [], "A updates live: the row leaves the inbox")
    }

    func testDroppingUnderAHeadingPutsTheToDoUnderThatHeading() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let h = try store.createHeading("打包", in: p)
        let box = try store.create(title: "装箱", notes: "", in: .project(p), after: nil)
        try store.move([box], toHeading: h)
        let tape = try store.create(title: "买胶带", notes: "", in: .inbox, after: nil)
        let a = window(store, .inbox)
        let b = window(store, .project(p))

        // 放在分组标题上 = 这个分组的最前面。
        let header = try XCTUnwrap(b.list.modelForTesting.rows.firstIndex { $0.kind == .header && $0.headingID == h })
        XCTAssertTrue(drop(try pick(a, [tape]), on: b, row: header, op: .on).1)

        XCTAssertEqual(try store.task(tape).headingID, h)
        XCTAssertEqual(try store.query(.heading(h)).rows.map(\.title), ["买胶带", "装箱"])
    }

    // MARK: 今天、今晚

    func testDroppingIntoTodaySetsTodayAndIntoThisEveningSetsThisEvening() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let walk = try store.create(title: "遛狗", notes: "", in: .today, after: nil)
        let night = try store.create(title: "看电影", notes: "", in: .today, after: nil)
        try store.setWhen([night], .on(d, evening: true))
        let x = try store.create(title: "买菜", notes: "", in: .anytime, after: nil)
        let y = try store.create(title: "读书", notes: "", in: .someday, after: nil)
        let a = window(store, .anytime)
        let s = window(store, .someday)
        let b = window(store, .today)

        XCTAssertTrue(drop(try pick(a, [x]), on: b, row: try row(b, walk)).1)
        XCTAssertEqual(try store.task(x).when, .on(d, evening: false))
        XCTAssertEqual(titles(b), ["买菜", "遛狗", "看电影"])
        XCTAssertTrue(titles(a).contains("买菜"), "A shows Anytime and still has it (Today is part of Anytime)")
        XCTAssertTrue(a.list.modelForTesting.rows.first { $0.id == x }?.showsTodayStar ?? false, "now with the star")

        XCTAssertTrue(drop(try pick(s, [y]), on: b, row: try row(b, night) + 1).1)
        XCTAssertEqual(try store.task(y).when, .on(d, evening: true), "This Evening")
        XCTAssertEqual(titles(b), ["买菜", "遛狗", "看电影", "读书"])
        XCTAssertEqual(titles(s), [], "it leaves Someday")
    }

    func testInAGroupedTodayADropOnlyChangesTheDate() throws {
        // Things 的文章没写分组的今天里拖到别的组会不会改归属；Errand 的今天内拖动（K4）只改顺序不改归属，跨窗口一样。
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("家")
        let chores = try store.create(title: "倒垃圾", notes: "", in: .area(area), after: nil)
        try store.setWhen([chores], .on(d, evening: false))
        try store.setGroupToday(true)
        let x = try store.create(title: "买菜", notes: "", in: .inbox, after: nil)
        let a = window(store, .inbox)
        let b = window(store, .today)

        XCTAssertTrue(drop(try pick(a, [x]), on: b, row: try row(b, chores) + 1).1)

        XCTAssertEqual(try store.task(x).when, .on(d, evening: false))
        XCTAssertEqual(try store.task(x).container, .none, "only the date changes")
        XCTAssertTrue(titles(b).contains("买菜"))
    }

    // MARK: 某天、随时

    func testDroppingIntoSomedaySetsSomedayAtThatPlace() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let one = try store.create(title: "学意大利语", notes: "", in: .someday, after: nil)
        let two = try store.create(title: "学吉他", notes: "", in: .someday, after: one)
        let x = try store.create(title: "买菜", notes: "", in: .today, after: nil)
        let a = window(store, .today)
        let b = window(store, .someday)

        XCTAssertTrue(drop(try pick(a, [x]), on: b, row: try row(b, two)).1)

        XCTAssertEqual(try store.task(x).when, .someday)
        XCTAssertEqual(titles(b), ["学意大利语", "买菜", "学吉他"])
        XCTAssertEqual(titles(a), [], "it leaves Today")
    }

    func testDroppingIntoAnAnytimeAreaGroupSetsAnytimeAndMovesItIntoTheArea() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("家")
        let fix = try store.create(title: "修水管", notes: "", in: .area(area), after: nil)
        let x = try store.create(title: "读书", notes: "", in: .someday, after: nil)
        let a = window(store, .someday)
        let b = window(store, .anytime)

        XCTAssertTrue(drop(try pick(a, [x]), on: b, row: try row(b, fix) + 1).1)

        XCTAssertEqual(try store.task(x).when, .anytime)
        XCTAssertEqual(try store.task(x).container, .area(area), "dropped into the area's group")
    }

    // MARK: 计划

    func testDroppingIntoAnUpcomingDayGivesItThatDay() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let later = try store.create(title: "交房租", notes: "", in: .anytime, after: nil)
        try store.setWhen([later], .on(d.adding(days: 3), evening: false))
        let x = try store.create(title: "买菜", notes: "", in: .inbox, after: nil)
        let a = window(store, .inbox)
        let b = window(store, .upcoming)

        XCTAssertTrue(drop(try pick(a, [x]), on: b, row: try row(b, later) + 1).1)

        XCTAssertEqual(try store.task(x).when, .on(d.adding(days: 3), evening: false))
        XCTAssertEqual(titles(a), [])
    }

    // MARK: 领域

    func testDroppingIntoAnAreaMovesItIntoTheAreaWithNoProject() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("家")
        let fix = try store.create(title: "修水管", notes: "", in: .area(area), after: nil)
        let p = try store.createProject("搬家")
        let x = try store.create(title: "订车", notes: "", in: .project(p), after: nil)
        let a = window(store, .project(p))
        let b = window(store, .area(area))

        XCTAssertTrue(drop(try pick(a, [x]), on: b, row: try row(b, fix)).1)

        XCTAssertEqual(try store.task(x).container, .area(area))
        XCTAssertEqual(titles(b), ["订车", "修水管"])
        XCTAssertEqual(titles(a), [])
    }

    // MARK: 多选、撤销

    func testSeveralSelectedRowsGoInOneDropAndOneUndoRestoresThemAll() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let car = try store.create(title: "订车", notes: "", in: .project(p), after: nil)
        let x = try store.create(title: "买胶带", notes: "", in: .inbox, after: nil)
        let y = try store.create(title: "买纸箱", notes: "", in: .inbox, after: x)
        let z = try store.create(title: "留着", notes: "", in: .inbox, after: y)
        let a = window(store, .inbox)
        let b = window(store, .project(p))

        let pasteboard = try pick(a, [x, y])
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 2, "one pasteboard item per dragged row")
        XCTAssertTrue(drop(pasteboard, on: b, row: try row(b, car) + 1).1)

        XCTAssertEqual(titles(b), ["订车", "买胶带", "买纸箱"])
        XCTAssertEqual(titles(a), ["留着"])
        XCTAssertEqual(Set(b.list.modelForTesting.selectedIDs), [x, y], "the dropped rows are selected in B")

        // A 里按 ⌘Z：撤销历史在核心里，一步撤回整次放下。
        a.handler.perform("edit.undo")
        XCTAssertEqual(titles(a), ["买胶带", "买纸箱", "留着"])
        XCTAssertEqual(titles(b), ["订车"])
        XCTAssertEqual(try store.task(x).when, .inbox)
        _ = z
    }

    // MARK: 不接的列表

    func testLogbookTrashAndFilteredViewsRefuseTheDrop() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let tag = try store.createTag("跑腿")
        let done = try store.create(title: "已完成", notes: "", in: .anytime, after: nil)
        try store.setStatus([done], .completed)
        try store.archiveCompleted()
        let gone = try store.create(title: "删掉", notes: "", in: .anytime, after: nil)
        try store.delete([gone])
        let tagged = try store.create(title: "取快递", notes: "", in: .anytime, after: nil)
        try store.editTags([tagged], add: [tag], remove: [])
        let x = try store.create(title: "买菜", notes: "", in: .inbox, after: nil)
        let a = window(store, .inbox)

        for view in [ViewID.logbook, .trash, .tag(tag), .repeating, .deadlines, .allProjects] {
            let b = window(store, view)
            let (op, dropped) = drop(try pick(a, [x]), on: b, row: 0)
            XCTAssertEqual(op, [], "\(view) shows no insertion line")
            XCTAssertFalse(dropped)
        }
        XCTAssertEqual(try store.task(x).when, .inbox, "nothing moved")
    }

    // MARK: 侧边栏、同一列表

    func testBSidebarTakesADropFromA() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let x = try store.create(title: "买胶带", notes: "", in: .inbox, after: nil)
        let a = window(store, .inbox)
        let b = window(store, .today)
        let pasteboard = try pick(a, [x])

        let sidebar = b.sidebar
        let table = sidebar.tableForTesting
        let target = try XCTUnwrap(sidebar.rowsForTesting.firstIndex { $0.shape == .item(.project(p)) })
        let info = WindowDrag(pasteboard)
        XCTAssertEqual(sidebar.tableView(table, validateDrop: info, proposedRow: target, proposedDropOperation: .on), .move)
        XCTAssertTrue(sidebar.tableView(table, acceptDrop: info, row: target, dropOperation: .on))

        XCTAssertEqual(try store.task(x).container, .project(p))
        XCTAssertEqual(titles(a), [])
    }

    func testDraggingWithinOneListStillOnlyReorders() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let one = try store.create(title: "一", notes: "", in: .project(p), after: nil)
        let two = try store.create(title: "二", notes: "", in: .project(p), after: one)
        let a = window(store, .project(p))

        XCTAssertTrue(drop(try pick(a, [two]), on: a, row: try row(a, one)).1)

        XCTAssertEqual(titles(a), ["二", "一"])
        XCTAssertEqual(try store.task(two).container, .project(p))
    }

    func testAProjectRowFromAnotherWindowIsNotDroppedIntoAList() throws {
        // 项目行只能拖到侧边栏的领域上（K4）；列表里不收项目。
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        try store.setWhen([p], .someday)
        let inboxItem = try store.create(title: "买菜", notes: "", in: .inbox, after: nil)
        let a = window(store, .someday)
        let b = window(store, .inbox)

        let (op, _) = drop(try pick(a, [p]), on: b, row: try row(b, inboxItem))
        XCTAssertEqual(op, [])
        XCTAssertEqual(try store.task(p).when, .someday)
    }
}

/// 只提供拖放回调会读的那部分 NSDraggingInfo。
@MainActor
final class WindowDrag: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    init(_ pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }

    /// 指针在窗口里的位置：只有把它交给表格自己的 draggingUpdated 时才用得到。
    var draggingLocation: NSPoint = .zero
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 0 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}
