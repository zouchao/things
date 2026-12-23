// 用户昨天遇到的崩溃（Daybook-2026-12-20-165448.ips）：
//   Swift runtime failure: Index out of range ← TaskListController.toggleExpanded()（TaskListView.swift:309）
//   ← -[NSTableView _sendDoubleActionForRow:column:] ← 双击手势。
// 双击的第一下改了列表（比如勾选复选框把这一项完成、移出列表），列表少了一行；第二下的双击动作
// 还带着第一下记下的 clickedRow，指向已经不存在的那一行。toggleExpanded 只检查了 row >= 0。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookList

@MainActor
final class DoubleClickCrashTests: XCTestCase {
    func testADoubleClickOnARowThatJustLeftTheListDoesNotCrash() throws {
        L10n.current = Localizer(languages: ["zh-Hans"])
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "B", notes: "", in: .inbox, after: a)
        let c = TaskListController(store: store, view: .inbox)
        c.view.frame = NSRect(x: 0, y: 0, width: 480, height: 600)
        let table = try XCTUnwrap(c.tableForTesting as? TaskTableView)
        table.layoutSubtreeIfNeeded()
        let last = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == b })
        // 第一下：这一项离开了列表（删除、移动、完成后入日志都会这样）
        try store.delete([b])
        XCTAssertLessThanOrEqual(c.modelForTesting.rows.count, last, "precondition: the row is gone")
        // 第二下：双击动作还带着原来的 clickedRow
        table.clickedRowForTesting = last
        c.toggleExpanded()
        XCTAssertNil(c.modelForTesting.expandedID, "nothing to expand, and no crash")
    }
}

/// 今天的崩溃（Daybook-2026-12-21-132123.ips）：Index out of range ← tableView(_:shouldSelectRow:)（TaskListView.swift:253）
/// ← 单击。新建一项、什么都没输就收起（回车、Esc、点别处、点别的行）：模型丢掉了这一行空的新任务，
/// 表格却没被告知，还以为有这一行；下一次点击问「这一行能不能选」时越界。表格的行数必须始终等于模型的行数。
@MainActor
final class EmptyNewTaskRowCountTests: XCTestCase {
    private func controller() throws -> (TaskListController, NSTableView) {
        L10n.current = Localizer(languages: ["zh-Hans"])
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        _ = try store.create(title: "B", notes: "", in: .inbox, after: a)
        let c = TaskListController(store: store, view: .inbox)
        c.view.frame = NSRect(x: 0, y: 0, width: 480, height: 600)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return (c, c.tableForTesting)
    }

    private func assertInSync(_ c: TaskListController, _ table: NSTableView, _ note: String, line: UInt = #line) {
        XCTAssertEqual(table.numberOfRows, c.modelForTesting.rows.count, "table and model rows agree \(note)", line: line)
        // 表格问每一行「能不能选」时都不能越界
        for r in 0..<table.numberOfRows { _ = c.tableView(table, shouldSelectRow: r) }
    }

    func testCollapsingAnEmptyNewTaskTellsTheTable() throws {
        let (c, table) = try controller()
        c.createTask()
        assertInSync(c, table, "after creating")
        c.collapseCard()  // 回车 / Esc / 点到别处，什么都没输
        assertInSync(c, table, "after collapsing an empty new task")
    }

    func testSelectingAnotherRowWhileTheNewTaskIsEmptyTellsTheTable() throws {
        let (c, table) = try controller()
        c.createTask()
        let other = try XCTUnwrap(c.modelForTesting.taskRows.first { !TaskListModel.isPendingID($0.id) }).id
        c.selectIDs([other])  // 点了别的行
        assertInSync(c, table, "after selecting another row")
    }

    func testClickingAnotherRowInTheTableWhileTheNewTaskIsEmpty() throws {
        let (c, table) = try controller()
        c.createTask()
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { !TaskListModel.isPendingID($0.id) })
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)  // 真的在表格里点
        assertInSync(c, table, "after clicking another row in the table")
    }
}
