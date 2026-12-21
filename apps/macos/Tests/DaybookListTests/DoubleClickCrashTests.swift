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
