// N7：今晚下最后一个任务勾上后，「今晚」分隔栏比任务先消失（用户：「今晚这个分隔栏，比我的任务更早消失，这样是不对的」）。
// 原因：勾上后核心重查已经不给这一行，它的分组空了，核心也就不给这个分组的标题；L4 只把任务行放回去。
// 现在：等的时候分组标题（分组的今天里还有上面的「今晚」）留在它上面，到时间和这一行在同一个淡出、收起动画里一起走。
// 还有别的行的分组，标题一直在；等的时候重开，行和标题都留下。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandList

@MainActor
final class LeavingSectionTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 21)

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private func store() throws -> CoreTaskStore {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.immediate)
        return store
    }

    private func controller(_ store: CoreTaskStore, _ view: ViewID, delay: Duration = .milliseconds(150)) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        c.logDelay = delay
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    private func ids(_ c: TaskListController) -> [String] { c.modelForTesting.rows.map(\.id) }

    private func today(_ store: CoreTaskStore, _ title: String, evening: Bool = false) throws -> TaskID {
        let id = try store.create(title: title, notes: "", in: .today, after: nil)
        if evening { try store.setWhen([id], .on(d, evening: true)) }
        return id
    }

    /// 勾上 `id`，等的时候它上面紧挨着 `headers`（自上而下），到时间都走，表格是一次动画删除，不是重载。
    private func assertLeavesWithHeaders(_ c: TaskListController, _ id: TaskID, headers: [String],
                                         file: StaticString = #filePath, line: UInt = #line) throws {
        let before = ids(c)
        var removals: [TaskListController.LeaveRemoval] = []
        c.reduceMotion = { false }
        c.onLeaveRemovalForTesting = { removals.append($0) }
        c.toggleStatus([id], cancel: false)
        let during = ids(c)
        XCTAssertEqual(during, before, "nothing moves while it waits", file: file, line: line)
        let at = during.firstIndex(of: id) ?? 0
        guard at >= headers.count else { return XCTFail("no room for \(headers) above the row: \(during)", file: file, line: line) }
        XCTAssertEqual(Array(during[(at - headers.count)..<at]), headers, "the header stays right above it", file: file, line: line)
        XCTAssertEqual(c.tableForTesting.numberOfRows, during.count, file: file, line: line)
        try RunLoopWait.until("the row leaves", file: file, line: line) { !self.ids(c).contains(id) }
        let after = ids(c)
        for h in headers { XCTAssertFalse(after.contains(h), "\(h) leaves with its last to-do", file: file, line: line) }
        XCTAssertEqual(after, before.filter { $0 != id && !headers.contains($0) }, file: file, line: line)
        XCTAssertEqual(removals.count, 1, "one removal", file: file, line: line)
        XCTAssertEqual(removals.first?.indexes, Array(at - headers.count...at), "row and header in the same removal", file: file, line: line)
        XCTAssertEqual(removals.first?.animated, true, "fade and slide up, not a reload", file: file, line: line)
        XCTAssertEqual(c.tableForTesting.numberOfRows, after.count, file: file, line: line)
    }

    func testTheLastEveningToDoTakesTheEveningHeaderWithIt() throws {
        let store = try store()
        _ = try today(store, "买菜")
        let night = try today(store, "打电话", evening: true)
        let c = controller(store, .today)
        XCTAssertEqual(ids(c).suffix(2), ["header:evening", night])
        try assertLeavesWithHeaders(c, night, headers: ["header:evening"])
    }

    func testTheLastToDoOfAGroupedTodayProjectTakesItsHeader() throws {
        let store = try store()
        let p = try store.createProject("搬家")
        _ = try today(store, "买菜")
        let box = try store.create(title: "打包", notes: "", in: .project(p), after: nil)
        try store.setWhen([box], .on(d, evening: false))
        try store.setGroupToday(true)
        let c = controller(store, .today)
        try assertLeavesWithHeaders(c, box, headers: ["header:project:\(p)"])
    }

    /// 分组的今天：今晚只有一个项目组里的一项。它走时「今晚」和项目组的标题都和它一起走。
    func testTheLastGroupedEveningToDoTakesBothEveningHeaders() throws {
        let store = try store()
        let p = try store.createProject("搬家")
        _ = try today(store, "买菜")
        let box = try store.create(title: "打包", notes: "", in: .project(p), after: nil)
        try store.setWhen([box], .on(d, evening: true))
        try store.setGroupToday(true)
        let c = controller(store, .today)
        try assertLeavesWithHeaders(c, box, headers: ["header:evening", "header:evening:project:\(p)"])
    }

    func testTheLastToDoOfAnUpcomingDayTakesTheDayHeader() throws {
        let store = try store()
        let a = try store.create(title: "交房租", notes: "", in: .anytime, after: nil)
        try store.setWhen([a], .on(d.adding(days: 2), evening: false))
        let b = try store.create(title: "看牙", notes: "", in: .anytime, after: nil)
        try store.setWhen([b], .on(d.adding(days: 4), evening: false))
        let c = controller(store, .upcoming)
        try assertLeavesWithHeaders(c, a, headers: ["header:day:\(d.adding(days: 2))"])
    }

    func testTheLastToDoOfAnAnytimeGroupTakesTheGroupHeader() throws {
        let store = try store()
        let p = try store.createProject("搬家")
        _ = try store.create(title: "买菜", notes: "", in: .anytime, after: nil)
        let box = try store.create(title: "打包", notes: "", in: .project(p), after: nil)
        let c = controller(store, .anytime)
        try assertLeavesWithHeaders(c, box, headers: ["header:project:\(p)"])
    }

    func testTwoOfThreeEveningToDosKeepTheHeaderThroughout() throws {
        let store = try store()
        _ = try today(store, "买菜")
        let n = try ["一", "二", "三"].map { try today(store, $0, evening: true) }
        let c = controller(store, .today, delay: .milliseconds(200))
        c.toggleStatus([n[0]], cancel: false)
        c.toggleStatus([n[1]], cancel: false)
        XCTAssertTrue(ids(c).contains("header:evening"))
        var always = true
        try RunLoopWait.until("the evening header stays above the last row") {
            always = always && self.ids(c).contains("header:evening")
            return self.ids(c).suffix(2) == ["header:evening", n[2]]
        }
        XCTAssertTrue(always, "the header never leaves")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(ids(c).suffix(2), ["header:evening", n[2]])
    }

    /// 勾掉今晚的全部三项（先两项再一项）：计时从最后一项算起，三行和标题一起走。
    func testTickingAllEveningToDosOneAfterAnotherLeavesTogether() throws {
        let store = try store()
        _ = try today(store, "买菜")
        let n = try ["一", "二"].map { try today(store, $0, evening: true) }
        let c = controller(store, .today, delay: .milliseconds(200))
        var removals: [TaskListController.LeaveRemoval] = []
        c.reduceMotion = { false }
        c.onLeaveRemovalForTesting = { removals.append($0) }
        c.toggleStatus([n[0]], cancel: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        c.toggleStatus([n[1]], cancel: false)
        XCTAssertEqual(ids(c).suffix(3), ["header:evening", n[0], n[1]], "both still wait under the header")
        try RunLoopWait.until("the evening header leaves too") { !self.ids(c).contains("header:evening") }
        XCTAssertEqual(removals.map(\.indexes.count), [3], "header and both rows in one removal")
    }

    func testReopeningDuringTheWaitKeepsTheRowAndTheHeader() throws {
        let store = try store()
        _ = try today(store, "买菜")
        let night = try today(store, "打电话", evening: true)
        let c = controller(store, .today, delay: .milliseconds(200))
        c.toggleStatus([night], cancel: false)
        c.toggleStatus([night], cancel: false)
        XCTAssertEqual(try store.task(night).status, .open)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        XCTAssertEqual(ids(c).suffix(2), ["header:evening", night], "the header is back for good")
        XCTAssertEqual(c.tableForTesting.numberOfRows, ids(c).count)
    }

    /// 等的时候别的修改让列表重查：标题和行照旧在原处。
    func testOtherChangesDuringTheWaitKeepTheHeader() throws {
        let store = try store()
        let first = try today(store, "买菜")
        let night = try today(store, "打电话", evening: true)
        let c = controller(store, .today, delay: .milliseconds(300))
        c.toggleStatus([night], cancel: false)
        try store.edit(first, title: "买水果", notes: nil)
        XCTAssertEqual(ids(c), [first, "header:evening", night])
        try RunLoopWait.until("only the first row is left") { self.ids(c) == [first] }
    }

    func testReduceMotionRemovesHeaderAndRowAtOnce() throws {
        let store = try store()
        _ = try today(store, "买菜")
        let night = try today(store, "打电话", evening: true)
        let c = controller(store, .today)
        var removals: [TaskListController.LeaveRemoval] = []
        c.reduceMotion = { true }
        c.onLeaveRemovalForTesting = { removals.append($0) }
        c.toggleStatus([night], cancel: false)
        try RunLoopWait.until("the night row leaves") { !self.ids(c).contains(night) }
        XCTAssertFalse(ids(c).contains("header:evening"))
        XCTAssertEqual(removals.map(\.animated), [false])
        XCTAssertEqual(removals.first?.indexes.count, 2)
    }
}
