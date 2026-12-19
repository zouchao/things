// 用户报告（新建条目时）：
// 1. 停顿后接着打字，会把整段覆盖掉——停输 300ms 自动保存后，正在编辑的字段被重建、文字被全选；
// 2. 编辑完失去焦点、或点别的条目后，这条看不见了；
// 3. 只有新增的条目和 checkbox 之间间隙偏大。
// 三个都发生在"新建 → 第一次自动保存入库"这一步。

import AppKit
import DaybookCoreStore
import DaybookStore
import DaybookCommands
import XCTest
@testable import DaybookList

@MainActor
final class NewTaskEditingTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private struct Fixture {
        let store: RecordingTaskStore
        let controller: TaskListController
        let table: NSTableView
        let window: NSWindow
        let keys: KeyRouting
    }

    /// 放进真实窗口：字段编辑器、第一响应者只有在窗口里才是真的。
    private func fixture() throws -> Fixture {
        let store = try RecordingTaskStore.inMemory(today: d)
        _ = try store.create(title: "读苏轼传", notes: "", in: .today, after: nil)
        let controller = TaskListController(store: store, view: .today)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.orderFront(nil)
        controller.tableForTesting.layoutSubtreeIfNeeded()
        return Fixture(store: store, controller: controller, table: controller.tableForTesting, window: window,
                       keys: KeyRouting(controller: controller, store: store.base))
    }

    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], chars: String = "") throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, characters: chars,
                                       charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
    }

    private func expandedCell(_ f: Fixture) throws -> TaskCellView {
        let row = try XCTUnwrap(f.controller.modelForTesting.rows.firstIndex { $0.id == f.controller.modelForTesting.expandedID })
        return try XCTUnwrap(f.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
    }

    /// 打一段字：改字段内容并发出变化通知，和真实输入一样会安排一次停输保存。
    /// 字段正在编辑时，像真实键入一样经字段编辑器插入，光标停在末尾；直接给 stringValue 赋值
    /// 会把选区设成全选，测不出"停顿后接着打字会覆盖整段"。
    private func type(_ text: String, into cell: TaskCellView) {
        if let editor = cell.titleField.currentEditor() as? NSTextView {
            editor.insertText(text, replacementRange: editor.selectedRange())
        } else {
            cell.titleField.stringValue = text
        }
        cell.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }

    private func runAutosave(_ f: Fixture) {
        f.controller.commitDraft()  // 等价于停输 300ms 后的自动保存
    }

    func testPausingAfterTypingKeepsTheSameFieldAndDoesNotSelectTheText() throws {
        let f = try fixture()
        f.keys.press(try key(45, .command, chars: "n"))
        let cell = try expandedCell(f)
        f.window.makeFirstResponder(cell.titleField)
        type("买牛", into: cell)
        let editorBefore = cell.titleField.currentEditor()

        runAutosave(f)  // 第一次自动保存：新建的任务入库

        let after = try expandedCell(f)
        XCTAssertTrue(after === cell, "the cell being edited is not rebuilt by the first save")
        let editor = try XCTUnwrap(after.titleField.currentEditor() as? NSTextView, "still editing after the save")
        XCTAssertTrue(editor === editorBefore, "same field editor, so typing continues where it was")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0), "caret stays at the end, nothing selected")
        type("奶", into: after)
        XCTAssertEqual(after.titleField.stringValue, "买牛奶", "typing after the pause continues the text instead of replacing it")
    }

    func testANewTaskStaysVisibleAfterEditingEnds() throws {
        let f = try fixture()
        f.keys.press(try key(45, .command, chars: "n"))
        let cell = try expandedCell(f)
        type("买牛奶", into: cell)
        f.controller.collapseCard()

        let titles = f.controller.modelForTesting.taskRows.map(\.title)
        XCTAssertTrue(titles.contains("买牛奶"), "the new task is still in the list: \(titles)")
        let row = try XCTUnwrap(f.controller.modelForTesting.rows.firstIndex { $0.title == "买牛奶" })
        let shown = try XCTUnwrap(f.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        XCTAssertEqual(shown.textField?.stringValue, "买牛奶", "its row shows the title")
        XCTAssertFalse(shown.textField?.isHidden ?? true, "and the title is visible")
    }

    func testANewTaskLinesUpWithTheOthersAfterItIsStored() throws {
        let f = try fixture()
        f.keys.press(try key(45, .command, chars: "n"))
        type("买牛奶", into: try expandedCell(f))
        f.controller.collapseCard()
        f.table.layoutSubtreeIfNeeded()

        func titleX(_ title: String) throws -> CGFloat {
            let row = try XCTUnwrap(f.controller.modelForTesting.rows.firstIndex { $0.title == title })
            let cell = try XCTUnwrap(f.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
            cell.layoutSubtreeIfNeeded()
            return try XCTUnwrap(cell.textField).frame.minX
        }
        XCTAssertEqual(try titleX("买牛奶"), try titleX("读苏轼传"), accuracy: 0.5, "new and existing titles start at the same x")
    }
}
