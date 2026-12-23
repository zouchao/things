// 复现用户报告的崩溃：在收件箱连续录入后，NSTableView 询问行高或能否选中时数组越界
// （崩溃报告：TaskListModel.height(ofRowAt:) 与 tableView(_:shouldSelectRow:) 的 Index out of range）。

import AppKit
import DaybookCoreStore
import DaybookStore
import DaybookCommands
import XCTest
@testable import DaybookList

@MainActor
final class EntryCrashReproTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], chars: String = "") throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, characters: chars,
                                       charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
    }

    /// 表格每次排版都会按它记住的行数逐行询问行高；行数和模型对不上就越界。
    private func assertTableMatchesModel(_ controller: TaskListController, _ table: NSTableView,
                                         _ step: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(table.numberOfRows, controller.modelForTesting.rows.count,
                       "\(step): table rows vs model rows", file: file, line: line)
        table.noteNumberOfRowsChanged()
        table.layoutSubtreeIfNeeded()
        for row in 0..<table.numberOfRows {
            _ = table.rect(ofRow: row)
            _ = controller.tableView(table, shouldSelectRow: row)
        }
    }

    func testTypingSeveralNewTasksIntoTheInboxKeepsTableAndModelInStep() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let controller = TaskListController(store: store, view: .inbox)
        controller.view.frame = NSRect(x: 0, y: 0, width: 480, height: 600)
        let table = controller.tableForTesting
        table.layoutSubtreeIfNeeded()
        let keys = KeyRouting(controller: controller, store: store.base)

        for title in ["第一条", "第二条", "第三条", "第四条"] {
            keys.press(try key(45, .command, chars: "n"))
            assertTableMatchesModel(controller, table, "after ⌘N for \(title)")
            let row = try XCTUnwrap(controller.modelForTesting.rows.firstIndex { $0.id == controller.modelForTesting.expandedID })
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
            cell.titleField.stringValue = title
            cell.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            controller.collapseCard()
            assertTableMatchesModel(controller, table, "after storing \(title)")
        }
        XCTAssertEqual(try store.query(.inbox).rows.map(\.title), ["第一条", "第二条", "第三条", "第四条"])
    }
}
