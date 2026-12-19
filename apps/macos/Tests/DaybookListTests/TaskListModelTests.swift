// 列表交互规则：选择、拖拽排序、原地展开。NSTableView 只负责绘制，这些规则在模型里测。

import DaybookCommands
import XCTest
@testable import DaybookList

final class TaskListModelTests: XCTestCase {
    // 断言里的读屏和标题文案是中文：固定界面语言。
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private func model(_ titles: [String]) -> TaskListModel {
        TaskListModel(rows: titles.enumerated().map { TaskListModel.Row(id: "t\($0.offset)", title: $0.element) })
    }

    func testMovingOneRowDownKeepsOthersInOrder() {
        var m = model(["A", "B", "C", "D"])
        let moved = m.move(ids: ["t0"], toIndex: 3)
        XCTAssertEqual(m.rows.map(\.title), ["B", "C", "A", "D"])
        XCTAssertEqual(moved, MoveResult(ids: ["t0"], before: "t3", after: "t2"))
    }

    func testMovingNonContiguousSelectionKeepsTheirRelativeOrder() {
        var m = model(["A", "B", "C", "D", "E"])
        let moved = m.move(ids: ["t3", "t0"], toIndex: 2)
        XCTAssertEqual(m.rows.map(\.title), ["B", "A", "D", "C", "E"])
        XCTAssertEqual(moved.ids, ["t0", "t3"], "moved ids follow list order, not click order")
        XCTAssertEqual(moved.after, "t1")
        XCTAssertEqual(moved.before, "t2")
    }

    func testMovingToTheEndHasNoBeforeNeighbour() {
        var m = model(["A", "B", "C"])
        let moved = m.move(ids: ["t0"], toIndex: 3)
        XCTAssertEqual(m.rows.map(\.title), ["B", "C", "A"])
        XCTAssertNil(moved.before)
        XCTAssertEqual(moved.after, "t2")
    }

    func testExpandingARowCollapsesThePreviousOne() {
        var m = model(["A", "B"])
        m.expand("t0")
        m.expand("t1")
        XCTAssertEqual(m.expandedID, "t1")
        XCTAssertEqual(m.height(ofRowAt: 0), TaskListModel.rowHeight)
        XCTAssertGreaterThan(m.height(ofRowAt: 1), TaskListModel.rowHeight)
    }

    func testMovingTheExpandedRowKeepsItExpanded() {
        var m = model(["A", "B", "C"])
        m.expand("t0")
        m.move(ids: ["t0"], toIndex: 3)
        XCTAssertEqual(m.expandedID, "t0")
        XCTAssertGreaterThan(m.height(ofRowAt: 2), TaskListModel.rowHeight)
    }
}
