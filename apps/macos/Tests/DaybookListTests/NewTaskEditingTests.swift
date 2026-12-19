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
        // 装内容视图会让窗口按内容（此时是空的）缩小；定回实际尺寸，表格才有可见区域、才会建出屏幕上的单元格
        window.setContentSize(NSSize(width: 600, height: 500))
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

        // 第一次保存会重载、重建这一行的单元格；要紧的是用户感觉不到：仍在编辑、光标在原处、没有全选
        _ = editorBefore
        let after = try expandedCell(f)
        let editor = try XCTUnwrap(after.titleField.currentEditor() as? NSTextView, "still editing after the save")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 0), "caret stays at the end, nothing selected")
        type("奶", into: after)
        XCTAssertEqual(after.titleField.stringValue, "买牛奶", "typing after the pause continues the text instead of replacing it")
    }

    /// 用户报告：新加的条目收起后看不到内容，只有鼠标移上去才知道那里有一行（回车、失去焦点都一样）。
    /// 照用户的顺序：⌘N → 在标题里打字 → 停顿（第一次自动保存入库）→ 收起，再看那一行实际画了什么。
    func testANewTaskStaysVisibleAfterEditingEnds() throws {
        let f = try fixture()
        f.keys.press(try key(45, .command, chars: "n"))
        let cell = try expandedCell(f)
        f.window.makeFirstResponder(cell.titleField)
        type("买牛奶", into: cell)
        runAutosave(f)              // 停顿：新任务入库
        f.controller.collapseCard() // 回车或点到别处
        f.table.layoutSubtreeIfNeeded()

        let titles = f.controller.modelForTesting.taskRows.map(\.title)
        XCTAssertTrue(titles.contains("买牛奶"), "the new task is still in the list: \(titles)")
        let row = try XCTUnwrap(f.controller.modelForTesting.rows.firstIndex { $0.title == "买牛奶" })
        // makeIfNecessary: false 取屏幕上实际在的那个单元格。用 true 会新建一个配置好的单元格，
        // 掩盖屏幕上那个没被重新配置、还停在卡片状态的旧单元格——正是用户看到的空白行。
        let shown = try XCTUnwrap(f.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TaskCellView,
                                  "the row on screen has a cell")
        shown.layoutSubtreeIfNeeded()
        XCTAssertFalse(shown.isShowingCard, "the collapsed row shows the one-line row, not the card")
        let label = try XCTUnwrap(shown.textField)
        XCTAssertEqual(label.stringValue, "买牛奶", "its row shows the title")
        XCTAssertFalse(label.isHiddenOrHasHiddenAncestor, "the title label is not hidden")
        XCTAssertGreaterThan(label.frame.width, 0, "the title label has room to draw")
        XCTAssertFalse(shown.checkbox.isHiddenOrHasHiddenAncestor, "the checkbox is drawn too")
    }

    /// 打完字直接回车或点到别处、中间没有 300ms 停顿：收起和第一次入库是同一步。
    /// 收起前记下的是占位 ID，入库把它换成真实 ID，于是按旧 ID 找不到这一行、不重新配置，
    /// 单元格停在卡片状态：一行既没有标题也没有复选框，只剩选中高亮。
    func testANewTaskCollapsedRightAfterTypingIsDrawnAsARow() throws {
        let f = try fixture()
        f.keys.press(try key(45, .command, chars: "n"))
        let cell = try expandedCell(f)
        f.window.makeFirstResponder(cell.titleField)
        type("学习英语", into: cell)
        f.controller.collapseCard() // 不等自动保存，直接回车
        f.table.layoutSubtreeIfNeeded()

        let row = try XCTUnwrap(f.controller.modelForTesting.rows.firstIndex { $0.title == "学习英语" },
                                "\(f.controller.modelForTesting.rows.map(\.title))")
        let shown = try XCTUnwrap(f.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TaskCellView)
        shown.layoutSubtreeIfNeeded()
        XCTAssertFalse(shown.isShowingCard, "the collapsed row shows the one-line row, not the card")
        XCTAssertEqual(shown.textField?.stringValue, "学习英语")
        XCTAssertFalse(shown.textField?.isHiddenOrHasHiddenAncestor ?? true, "title is drawn")
        XCTAssertFalse(shown.checkbox.isHiddenOrHasHiddenAncestor, "checkbox is drawn")
    }

    /// 真实应用里核心的变更通知不一定在 create 返回前同步到达（CoreTaskStore 不在主线程时异步投递）。
    /// 这时没有重查替这一行重新配置单元格，只能靠收起时按入库后的新 ID 刷新——按收起前的占位 ID 找不到它，
    /// 单元格就停在卡片状态：用户截图里那条只有选中高亮、没有标题和复选框的空行。
    func testANewTaskIsDrawnAsARowWhenTheChangeNoticeArrivesLater() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        _ = try store.create(title: "读苏轼传", notes: "", in: .today, after: nil)
        let late = LateNoticeStore(store)
        let controller = TaskListController(store: late, view: .today)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 600, height: 500))
        window.orderFront(nil)
        let table = controller.tableForTesting
        table.layoutSubtreeIfNeeded()
        let keys = KeyRouting(controller: controller, store: store.base)

        keys.press(try key(45, .command, chars: "n"))
        let row = try XCTUnwrap(controller.modelForTesting.rows.firstIndex { $0.id == controller.modelForTesting.expandedID })
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        window.makeFirstResponder(cell.titleField)
        type("学习英语", into: cell)
        controller.collapseCard()   // 回车：收起和第一次入库是同一步，通知还没到
        table.layoutSubtreeIfNeeded()

        let shown = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TaskCellView)
        shown.layoutSubtreeIfNeeded()
        XCTAssertFalse(shown.isShowingCard, "the collapsed row shows the one-line row, not the card")
        XCTAssertEqual(shown.textField?.stringValue, "学习英语")
        XCTAssertFalse(shown.textField?.isHiddenOrHasHiddenAncestor ?? true, "title is drawn")
        XCTAssertFalse(shown.checkbox.isHiddenOrHasHiddenAncestor, "checkbox is drawn")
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

/// 把变更通知推迟到下一轮主线程循环再投递，模拟真实应用里通知晚于 create 返回到达。其余调用原样转给核心。
@MainActor
private final class LateNoticeStore: TaskStore {
    private let base: RecordingTaskStore
    init(_ base: RecordingTaskStore) { self.base = base }

    var today: LocalDay { base.today }
    func query(_ view: ViewID) throws -> ViewResult { try base.query(view) }
    func sidebar() throws -> SidebarSnapshot { try base.sidebar() }
    func create(title: String, notes: String, in view: ViewID, after: TaskID?) throws -> TaskID {
        try base.create(title: title, notes: notes, in: view, after: after)
    }
    func edit(_ id: TaskID, title: String?, notes: String?) throws { try base.edit(id, title: title, notes: notes) }
    func setStatus(_ ids: [TaskID], _ status: TaskStatus) throws { try base.setStatus(ids, status) }
    func setWhen(_ ids: [TaskID], _ when: When) throws { try base.setWhen(ids, when) }
    func setDeadline(_ ids: [TaskID], _ deadline: LocalDay?) throws { try base.setDeadline(ids, deadline) }
    func move(_ ids: [TaskID], in view: ViewID, to section: TaskSection.Kind, after: TaskID?, before: TaskID?) throws {
        try base.move(ids, in: view, to: section, after: after, before: before)
    }
    func move(_ ids: [TaskID], to destination: MoveDestination) throws { try base.move(ids, to: destination) }
    func archiveCompleted() throws { try base.archiveCompleted() }
    func subscribe(_ listener: @escaping @MainActor (StoreChange) -> Void) -> UInt64 {
        base.subscribe { change in DispatchQueue.main.async { listener(change) } }
    }
    func unsubscribe(_ token: UInt64) -> Bool { base.unsubscribe(token) }
}
