// L4：「移入日志：立即」时勾选完成不再让这一行马上消失（用户：「点击完成后稍微延迟一点再消失，做一个过渡。现在这样太快了」）。
// Things 3：勾上之后行留在原处、显示勾和划线，大约 1 秒后这一行淡出并收起；这期间再点一下复选框（取消勾选）就留下。
// - 延迟由 `logDelay` 注入，测试用几十毫秒，不让整轮变慢；
// - 降低动态效果（Reduce Motion）时不做淡出和收起动画，到时间直接移走；
// - 只在这一行会离开当前列表时等（立即移入日志）；次日移入、手动移入时行本来就留着，照旧。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandList

@MainActor
final class CompletionDelayTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 21)

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private func controller(_ store: CoreTaskStore, _ view: ViewID, delay: Duration = .milliseconds(60)) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        c.logDelay = delay
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 500)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    private func titles(_ c: TaskListController) -> [String] { c.modelForTesting.taskRows.map(\.title) }

    private func immediateStore() throws -> (CoreTaskStore, [TaskID]) {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.immediate)
        let ids = try ["a", "b", "c"].map { try store.create(title: $0, notes: "", in: .anytime, after: nil) }
        return (store, ids)
    }

    func testATickedRowStaysTickedForAMomentThenLeaves() throws {
        let (store, ids) = try immediateStore()
        let c = controller(store, .anytime)
        XCTAssertEqual(titles(c), ["a", "b", "c"])
        c.toggleStatus([ids[1]], cancel: false)
        XCTAssertEqual(try store.task(ids[1]).status, .completed, "the core is written right away (undo works at once)")
        XCTAssertEqual(titles(c), ["a", "b", "c"], "the row is still there, ticked")
        let row = try XCTUnwrap(c.modelForTesting.taskRows.first { $0.id == ids[1] })
        XCTAssertEqual(row.status, .completed, "shows the tick and strike-through while it waits")
        XCTAssertTrue(c.isLeavingForTesting(ids[1]))
        try RunLoopWait.until("then it leaves: \(titles(c))") { self.titles(c) == ["a", "c"] }
        XCTAssertFalse(c.isLeavingForTesting(ids[1]))
        XCTAssertEqual(try store.query(.logbook).rows.map(\.title), ["b"])
    }

    func testUntickingDuringTheWaitKeepsIt() throws {
        let (store, ids) = try immediateStore()
        let c = controller(store, .anytime, delay: .milliseconds(300))
        c.toggleStatus([ids[0]], cancel: false)
        XCTAssertEqual(titles(c), ["a", "b", "c"])
        // 再点一下复选框：重开，留在原处。
        c.toggleStatus([ids[0]], cancel: false)
        XCTAssertEqual(try store.task(ids[0]).status, .open)
        XCTAssertFalse(c.isLeavingForTesting(ids[0]))
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        XCTAssertEqual(titles(c), ["a", "b", "c"], "nothing leaves after the wait")
        XCTAssertEqual(c.modelForTesting.taskRows.first?.status, .open)
    }

    func testOtherChangesDuringTheWaitDoNotDropTheTickedRowEarly() throws {
        let (store, ids) = try immediateStore()
        let c = controller(store, .anytime, delay: .milliseconds(300))
        c.toggleStatus([ids[0]], cancel: false)
        // 另一行改名：列表重查，勾上的那一行还在等，不提前消失。
        try store.edit(ids[2], title: "c2", notes: nil)
        XCTAssertEqual(titles(c), ["a", "b", "c2"])
        try RunLoopWait.until("the retitled row is the only one left") { self.titles(c) == ["b", "c2"] }
    }

    func testSeveralTicksInARowLeaveTogetherAfterTheLastOne() throws {
        let (store, ids) = try immediateStore()
        let c = controller(store, .anytime, delay: .milliseconds(200))
        c.toggleStatus([ids[0]], cancel: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        c.toggleStatus([ids[1]], cancel: false)
        XCTAssertEqual(titles(c), ["a", "b", "c"], "the first one is still waiting")
        try RunLoopWait.until("only c is left") { self.titles(c) == ["c"] }
    }

    func testSwitchingListsDuringTheWaitFinishesAtOnce() throws {
        let (store, ids) = try immediateStore()
        let c = controller(store, .anytime, delay: .seconds(5))
        c.toggleStatus([ids[0]], cancel: false)
        c.show(.logbook)
        XCTAssertEqual(titles(c), ["a"])
        c.show(.anytime)
        XCTAssertEqual(titles(c), ["b", "c"], "no ticked row left behind")
    }

    func testWithoutImmediateLoggingRowsStayAsBefore() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let c = controller(store, .anytime, delay: .milliseconds(30))
        c.toggleStatus([a], cancel: false)
        XCTAssertFalse(c.isLeavingForTesting(a), "next-day logging: the row stays in the list anyway")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(titles(c), ["a"])
    }

    func testReduceMotionRemovesTheRowWithoutAnimation() throws {
        let (store, ids) = try immediateStore()
        let c = controller(store, .anytime)
        var animated: [Bool] = []
        c.reduceMotion = { true }
        c.onRowsLeaveForTesting = { animated.append($0) }
        c.toggleStatus([ids[0]], cancel: false)
        try RunLoopWait.until("the completed row leaves") { self.titles(c) == ["b", "c"] }
        XCTAssertEqual(animated, [false], "Reduce Motion: no fade, no collapse")

        c.reduceMotion = { false }
        c.toggleStatus([ids[1]], cancel: false)
        try RunLoopWait.until("only c is left") { self.titles(c) == ["c"] }
        XCTAssertEqual(animated, [false, true], "otherwise the row fades and collapses")
    }

    func testTheRowCellIsDimmedWhileItLeaves() throws {
        let (store, ids) = try immediateStore()
        let c = controller(store, .anytime, delay: .milliseconds(300))
        c.toggleStatus([ids[0]], cancel: false)
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == ids[0] })
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        XCTAssertEqual(cell.checkbox.contentTintColor, Theme.accent, "a blue tick, like Things")
        XCTAssertTrue(cell.titleLabel.attributedStringValue.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) != nil)
    }

    /// 应用里完成走 onConfirmClose（查剩余子项、必要时询问，再发命令）：同样要等。询问框里取消的不离开。
    func testTheAppsConfirmClosePathWaitsToo() throws {
        let (store, ids) = try immediateStore()
        let c = controller(store, .anytime, delay: .milliseconds(200))
        var answer = true
        c.onConfirmClose = { ids, status in if answer { try? store.setStatus(ids, status) } }
        c.toggleStatus([ids[0]], cancel: false)
        XCTAssertEqual(try store.task(ids[0]).status, .completed)
        XCTAssertEqual(titles(c), ["a", "b", "c"], "still there, ticked")
        try RunLoopWait.until("the completed row leaves") { self.titles(c) == ["b", "c"] }

        answer = false
        c.toggleStatus([ids[1]], cancel: false)
        XCTAssertFalse(c.isLeavingForTesting(ids[1]), "the question was cancelled: nothing written, nothing leaves")
        XCTAssertEqual(c.modelForTesting.taskRows.first?.status, .open)
    }
}
