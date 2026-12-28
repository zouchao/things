// 用户报告（用系统拼音输入法新建条目时）：
// 1. 正在组字的拼音打到一半，框里变成了英文字母；
// 2. 回车有时不提交，Esc 不取消；
// 3. 什么都没输入时，按 ⌫ 或回车不会取消这条空白新建。
// 根源：组字期间的每一次变化也走 controlTextDidChange → 安排停输保存，stringValue 里带着没上屏的拼音（"mai"）；
// 300ms 后入库，变更通知触发重载，正在组字的单元格被重建、草稿写回输入框，组字被打断、字母原样上屏。
// Things 的做法：没上屏的组合文字不算输入——不自动保存、不写回、不重建正在组字的单元格；组字期间的回车 / Esc 属于输入法。
// 这里放进真实窗口，经字段编辑器 setMarkedText / insertText / doCommand(by:)，和真实输入法走同一条路。

import AppKit
import ErrandCoreStore
import ErrandStore
import ErrandCommands
import ErrandTestSupport
import XCTest
@testable import ErrandList

@MainActor
final class ImeTypingTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        super.tearDown()
    }

    private struct Fixture {
        let store: RecordingTaskStore
        let controller: TaskListController
        let table: NSTableView
        let window: NSWindow
        let keys: KeyRouting
    }

    private func fixture() throws -> Fixture {
        let store = try RecordingTaskStore.inMemory(today: d)
        _ = try store.create(title: "读苏轼传", notes: "", in: .today, after: nil)
        let controller = TaskListController(store: store, view: .today)
        controller.draftSaveDelay = .milliseconds(50)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 600, height: 500))
        window.orderFront(nil)
        windows.append(window)
        controller.tableForTesting.layoutSubtreeIfNeeded()
        return Fixture(store: store, controller: controller, table: controller.tableForTesting, window: window,
                       keys: KeyRouting(controller: controller, store: store.base))
    }

    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], chars: String = "") throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, characters: chars,
                                       charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
    }

    private func storedTitles(_ f: Fixture) throws -> [String] {
        try f.store.query(.today).sections.flatMap(\.rows).map(\.title)
    }

    /// ⌘N 新建，焦点在卡片标题的字段编辑器里。
    private func newTask(_ f: Fixture) throws -> NSTextView {
        f.keys.press(try key(45, .command, chars: "n"))
        return try titleEditor(f)
    }

    private func titleEditor(_ f: Fixture) throws -> NSTextView {
        let model = f.controller.modelForTesting
        let row = try XCTUnwrap(model.rows.firstIndex { $0.id == model.expandedID }, "a card is open")
        let cell = try XCTUnwrap(f.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        if cell.titleField.currentEditor() == nil { f.window.makeFirstResponder(cell.titleField) }
        let editor = try XCTUnwrap(cell.titleField.currentEditor() as? NSTextView, "the title is being edited")
        XCTAssertTrue(editor.delegate === cell.titleField, "the field editor still belongs to the title field")
        return editor
    }

    /// 输入法给出组合文字（拼音），光标在组合文字末尾。真实的拼音输入法每敲一个字母都会让文本视图发出文字变化通知
    /// （输入框的 controlTextDidChange / 备注的 textDidChange，stringValue 里带着组合文字）；
    /// 测试里直接调 setMarkedText 不经过按键处理，不会发，所以这里照真实输入法补发一次。
    private func compose(_ text: String, in editor: NSTextView) {
        editor.setMarkedText(text, selectedRange: NSRange(location: (text as NSString).length, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.didChangeText()
    }

    /// 选好字：组合文字换成汉字上屏。
    private func commit(_ text: String, in editor: NSTextView) {
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private func type(_ text: String, in editor: NSTextView) {
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private func rowsMatchTable(_ f: Fixture, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(f.table.numberOfRows, f.controller.modelForTesting.rows.count,
                       "table rows == model rows", file: file, line: line)
    }

    // MARK: 组字

    /// (a) 组字期间停过自动保存的时间：什么都不入库，组合文字还在；选字上屏后才入库。
    func testMarkedTextIsNotSavedAndSurvivesTheAutosaveDelay() throws {
        let f = try fixture()
        let editor = try newTask(f)
        compose("mai", in: editor)
        RunLoopWait.spin(for: 0.25)

        XCTAssertEqual(try storedTitles(f), ["读苏轼传"], "uncommitted pinyin is not stored")
        let now = try titleEditor(f)
        XCTAssertTrue(now === editor, "the same field editor keeps editing")
        XCTAssertTrue(now.hasMarkedText(), "still composing")
        XCTAssertEqual(now.string, "mai")
        XCTAssertEqual(now.markedRange(), NSRange(location: 0, length: 3), "the pinyin is still marked, not committed as letters")

        commit("买", in: now)
        try RunLoopWait.until("the typed title is saved") { try storedTitles(f).contains("买") }
        XCTAssertEqual(try storedTitles(f).sorted(), ["买", "读苏轼传"].sorted(), "the committed text is stored")
        let after = try titleEditor(f)
        XCTAssertEqual(after.string, "买")
        XCTAssertFalse(after.hasMarkedText())
        rowsMatchTable(f)
    }

    /// (a′) 已经上屏的字停输后照常保存；接着组字时，组合文字不进数据源。
    func testCommittedTextBeforeCompositionIsSavedWithoutTheMarkedPart() throws {
        let f = try fixture()
        let editor = try newTask(f)
        commit("买", in: editor)
        try RunLoopWait.until("the typed title is saved") { try storedTitles(f).contains("买") }
        XCTAssertTrue(try storedTitles(f).contains("买"))
        let next = try titleEditor(f)
        compose("niu", in: next)
        RunLoopWait.spin(for: 0.25)
        let stored = try storedTitles(f)
        XCTAssertTrue(stored.contains("买"), "the stored title has no pinyin: \(stored)")
        XCTAssertFalse(stored.contains { $0.contains("niu") })
        let now = try titleEditor(f)
        XCTAssertTrue(now.hasMarkedText(), "still composing")
        XCTAssertEqual(now.string, "买niu")
    }

    /// 上屏一个字后马上接着拼下一个：停输保存在组字期间到时，存的是已上屏的「买」，组字不被打断。
    func testAutosaveFiringWhileComposingTheNextWordKeepsTheComposition() throws {
        let f = try fixture()
        let editor = try newTask(f)
        commit("买", in: editor)
        compose("niu", in: editor)  // 停输保存还没到时
        try RunLoopWait.until("the typed title is saved") { try storedTitles(f).contains("买") }
        RunLoopWait.spin(for: 0.25)
        let stored = try storedTitles(f)
        XCTAssertTrue(stored.contains("买"), "\(stored)")
        XCTAssertFalse(stored.contains { $0.contains("niu") }, "\(stored)")
        let now = try titleEditor(f)
        XCTAssertTrue(now.hasMarkedText(), "still composing")
        XCTAssertEqual(now.string, "买niu")
        XCTAssertEqual(now.markedRange(), NSRange(location: 1, length: 3))
        commit("牛", in: now)
        try RunLoopWait.until("the composed title is saved") { try storedTitles(f).contains("买牛") }
        XCTAssertTrue(try storedTitles(f).contains("买牛"))
        rowsMatchTable(f)
    }

    /// (b) 组字期间别处来了一次数据变更（另一个窗口、同步）：不重建正在组字的单元格，输入框里的文字和组字状态不变。
    func testAStoreChangeWhileComposingDoesNotTouchTheField() throws {
        let f = try fixture()
        let first = try XCTUnwrap(f.controller.modelForTesting.taskRows.first?.id)
        f.controller.expandCard(first)
        let editor = try titleEditor(f)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        compose("ni", in: editor)

        _ = try f.store.create(title: "别处新建", notes: "", in: .today, after: nil)  // 变更通知同步到达

        let now = try titleEditor(f)
        XCTAssertTrue(now === editor, "the editing field was not rebuilt")
        XCTAssertTrue(now.hasMarkedText(), "composition goes on")
        XCTAssertEqual(now.string, "读苏轼传ni")
        XCTAssertEqual(now.markedRange(), NSRange(location: 4, length: 2))
        XCTAssertEqual(try f.store.task(first).title, "读苏轼传", "nothing was saved from the marked text")

        // 组字结束后补上那次重载：别处新建的那一行出现，表格和模型一致。
        commit("你", in: now)
        try RunLoopWait.until("the committed text reaches the title") {
            try f.store.task(first).title == "读苏轼传你"
        }
        XCTAssertTrue(f.controller.modelForTesting.taskRows.contains { $0.title == "别处新建" }, "the deferred reload ran")
        XCTAssertEqual(try f.store.task(first).title, "读苏轼传你")
        XCTAssertEqual(try titleEditor(f).string, "读苏轼传你")
        rowsMatchTable(f)
    }

    /// 用户报告的整条路径：组字 → 停顿 → 选字上屏 → 回车：保存「买」并收起。
    func testReturnAfterAPausedCompositionSavesTheCommittedText() throws {
        let f = try fixture()
        let editor = try newTask(f)
        compose("m", in: editor)
        compose("mai", in: editor)
        RunLoopWait.spin(for: 0.25)
        let now = try titleEditor(f)
        commit("买", in: now)
        try titleEditor(f).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertNil(f.controller.modelForTesting.expandedID, "Return closed the card")
        let stored = try storedTitles(f)
        XCTAssertTrue(stored.contains("买"), "\(stored)")
        XCTAssertFalse(stored.contains { $0.contains("mai") }, "\(stored)")
        rowsMatchTable(f)
    }

    /// 组字期间的回车、Esc 属于输入法：不收起卡片。
    func testReturnAndEscapeWhileComposingBelongToTheInputMethod() throws {
        let f = try fixture()
        let editor = try newTask(f)
        compose("mai", in: editor)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertNotNil(f.controller.modelForTesting.expandedID, "Return while composing does not close the card")
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertNotNil(f.controller.modelForTesting.expandedID, "Esc while composing does not close the card")
    }

    // MARK: 回车、Esc、⌫

    /// (c) 空白新建按回车：这一行消失，不入库，表格行数和模型一致。
    func testReturnOnAnEmptyNewTaskDropsIt() throws {
        let f = try fixture()
        let before = f.controller.modelForTesting.rows.count
        let editor = try newTask(f)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertNil(f.controller.modelForTesting.expandedID, "the card closed")
        XCTAssertEqual(f.controller.modelForTesting.rows.count, before, "the empty new row is gone")
        XCTAssertFalse(f.controller.modelForTesting.rows.contains { TaskListModel.isPendingID($0.id) })
        XCTAssertEqual(try storedTitles(f), ["读苏轼传"], "nothing stored")
        rowsMatchTable(f)
    }

    /// 空白新建先组字、再用输入法的 Esc 撤掉组合文字，然后回车：仍是空白新建，消失。
    func testReturnAfterCancellingACompositionDropsTheEmptyNewTask() throws {
        let f = try fixture()
        let before = f.controller.modelForTesting.rows.count
        let editor = try newTask(f)
        compose("mai", in: editor)
        RunLoopWait.spin(for: 0.25)
        let now = try titleEditor(f)
        now.unmarkText()
        now.insertText("", replacementRange: NSRange(location: 0, length: (now.string as NSString).length))
        RunLoopWait.spin(for: 0.25)
        try titleEditor(f).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertNil(f.controller.modelForTesting.expandedID)
        XCTAssertEqual(f.controller.modelForTesting.rows.count, before, "the empty new row is gone")
        XCTAssertEqual(try storedTitles(f), ["读苏轼传"], "nothing stored")
        rowsMatchTable(f)
    }

    /// 空白新建先组字、再撤掉组合文字，然后按 Esc：仍是空白新建，消失。
    func testEscapeAfterCancellingACompositionDropsTheEmptyNewTask() throws {
        let f = try fixture()
        let before = f.controller.modelForTesting.rows.count
        let editor = try newTask(f)
        compose("mai", in: editor)
        RunLoopWait.spin(for: 0.25)
        let now = try titleEditor(f)
        now.unmarkText()
        now.insertText("", replacementRange: NSRange(location: 0, length: (now.string as NSString).length))
        RunLoopWait.spin(for: 0.25)
        try titleEditor(f).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(f.controller.modelForTesting.expandedID)
        XCTAssertEqual(f.controller.modelForTesting.rows.count, before, "the empty new row is gone")
        XCTAssertEqual(try storedTitles(f), ["读苏轼传"], "nothing stored")
        rowsMatchTable(f)
    }

    /// 有内容的新建按回车：保存并收起。
    func testReturnOnANewTaskSavesAndCloses() throws {
        let f = try fixture()
        let editor = try newTask(f)
        type("买牛奶", in: editor)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertNil(f.controller.modelForTesting.expandedID)
        XCTAssertTrue(try storedTitles(f).contains("买牛奶"))
        rowsMatchTable(f)
    }

    /// (d) 空白新建按 Esc：消失。
    func testEscapeOnAnEmptyNewTaskDropsIt() throws {
        let f = try fixture()
        let before = f.controller.modelForTesting.rows.count
        let editor = try newTask(f)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(f.controller.modelForTesting.expandedID, "the card closed")
        XCTAssertEqual(f.controller.modelForTesting.rows.count, before, "the empty new row is gone")
        XCTAssertEqual(try storedTitles(f), ["读苏轼传"])
        rowsMatchTable(f)
    }

    /// (d′) 有内容的新建按 Esc：收起，打过的字保留（Things 边打边存）。
    func testEscapeOnANonEmptyNewTaskKeepsIt() throws {
        let f = try fixture()
        let editor = try newTask(f)
        type("写周报", in: editor)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(f.controller.modelForTesting.expandedID, "the card closed")
        XCTAssertTrue(try storedTitles(f).contains("写周报"), "what was typed is kept")
        XCTAssertTrue(f.controller.modelForTesting.taskRows.contains { $0.title == "写周报" })
        rowsMatchTable(f)
    }

    /// (e) 空白新建的标题里按 ⌫：这一行消失。
    func testBackspaceInAnEmptyNewTitleDropsIt() throws {
        let f = try fixture()
        let before = f.controller.modelForTesting.rows.count
        let editor = try newTask(f)
        editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertNil(f.controller.modelForTesting.expandedID, "the card closed")
        XCTAssertEqual(f.controller.modelForTesting.rows.count, before, "the empty new row is gone")
        XCTAssertEqual(try storedTitles(f), ["读苏轼传"])
        rowsMatchTable(f)
    }

    /// ⌫ 删掉最后一个字时照常删字，不关卡片；再按一次（标题已空）才丢掉这条新建。
    func testBackspaceDeletingTheLastCharacterKeepsTheCard() throws {
        let f = try fixture()
        let editor = try newTask(f)
        type("a", in: editor)
        editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertNotNil(f.controller.modelForTesting.expandedID, "deleting a character does not close the card")
        XCTAssertEqual(try titleEditor(f).string, "")
    }

    /// 已有条目的空标题里按 ⌫：什么都不做（不删条目、不关卡片）。
    func testBackspaceInAnEmptyTitleOfAnExistingTaskDoesNothing() throws {
        let f = try fixture()
        let first = try XCTUnwrap(f.controller.modelForTesting.taskRows.first?.id)
        f.controller.expandCard(first)
        let editor = try titleEditor(f)
        editor.selectAll(nil)
        type("", in: editor)
        editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(f.controller.modelForTesting.expandedID, first, "the card stays open")
        XCTAssertNoThrow(try f.store.task(first))
    }

    /// 备注里组字同样不自动保存。
    func testMarkedTextInNotesIsNotSaved() throws {
        let f = try fixture()
        let first = try XCTUnwrap(f.controller.modelForTesting.taskRows.first?.id)
        f.controller.expandCard(first)
        let model = f.controller.modelForTesting
        let row = try XCTUnwrap(model.rows.firstIndex { $0.id == first })
        let cell = try XCTUnwrap(f.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        f.window.makeFirstResponder(cell.notesView)
        compose("beizhu", in: cell.notesView)
        RunLoopWait.spin(for: 0.25)
        XCTAssertEqual(try f.store.task(first).notes, "", "uncommitted pinyin in notes is not stored")
        XCTAssertTrue(cell.notesView.hasMarkedText())
        commit("备注", in: cell.notesView)
        try RunLoopWait.until("the notes are saved") { try f.store.task(first).notes == "备注" }
        XCTAssertEqual(try f.store.task(first).notes, "备注")
    }
}
