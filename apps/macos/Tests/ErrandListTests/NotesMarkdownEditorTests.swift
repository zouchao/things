// J2（T30）：卡片里的备注编辑器（Things 的「Writing Notes」）：边写边渲染、Return 续列表、Space / ⌘] / ⌘[ 缩进、
// Markdown 快捷键在备注里优先于列表命令（⌘K 是完成任务、⌘B 等），存的是纯文本；组字时不渲染、不交给控制器；
// 卡片高度按渲染后的文字量（标题更大），单元格高度 == 行高。

import AppKit
import ErrandApp
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class NotesMarkdownEditorTests: XCTestCase {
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
        let window: NSWindow
        let keys: KeyRouting
        let id: TaskID
    }

    private func fixture(notes: String = "") throws -> Fixture {
        let store = try RecordingTaskStore.inMemory(today: d)
        let id = try store.create(title: "旅行准备", notes: notes, in: .anytime, after: nil)
        let controller = TaskListController(store: store, view: .anytime)
        controller.draftSaveDelay = .milliseconds(30)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 600, height: 600))
        windows.append(window)
        controller.tableForTesting.layoutSubtreeIfNeeded()
        controller.expandCard(id)
        let keys = KeyRouting(controller: controller, store: store.base)
        keys.router.responder = { window.firstResponder }
        let f = Fixture(store: store, controller: controller, window: window, keys: keys, id: id)
        window.makeFirstResponder(try cell(f).notesView)
        return f
    }

    private func cell(_ f: Fixture) throws -> TaskCellView {
        let row = try XCTUnwrap(f.controller.modelForTesting.rows.firstIndex { $0.id == f.id })
        return try XCTUnwrap(f.controller.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
    }

    private func spin(until done: () throws -> Bool) rethrows {
        let deadline = Date().addingTimeInterval(3)
        while try !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    }

    private func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, characters: chars,
                                       charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
    }

    private func type(_ text: String, in view: NSTextView) {
        view.insertText(text, replacementRange: view.selectedRange())
        step()
    }

    /// 一次按键一个事件：撤销按事件分组，测试里每步之后转一下运行循环，和真实按键一样各是一步。
    private func step() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

    func testTypingStylesLiveAndKeepsThePlainText() throws {
        let f = try fixture()
        let notes = try cell(f).notesView
        type("# 行程", in: notes)
        let storage = try XCTUnwrap(notes.textStorage)
        let font = try XCTUnwrap(storage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)
        XCTAssertGreaterThan(font.pointSize, Theme.Font.meta.pointSize, "a heading grows as soon as it is typed")
        try spin { try f.store.task(f.id).notes == "# 行程" }
        XCTAssertEqual(try f.store.task(f.id).notes, "# 行程", "stored as plain Markdown")
    }

    func testExistingNotesOpenStyled() throws {
        let f = try fixture(notes: "**粗** 和 https://example.com")
        let storage = try XCTUnwrap(try cell(f).notesView.textStorage)
        let font = try XCTUnwrap(storage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold))
        let at = (storage.string as NSString).range(of: "example").location
        XCTAssertNotNil(storage.attribute(.link, at: at, effectiveRange: nil), "bare links are still detected")
    }

    func testMarkedTextIsNotRestyledOrSaved() throws {
        let f = try fixture(notes: "")
        let notes = try cell(f).notesView
        notes.setMarkedText("**beizhu", selectedRange: NSRange(location: 8, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        notes.didChangeText()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertTrue(notes.hasMarkedText(), "composition survives: styling does not touch the marked range")
        XCTAssertEqual(try f.store.task(f.id).notes, "")
        notes.insertText("**备注**", replacementRange: NSRange(location: NSNotFound, length: 0))
        try spin { try f.store.task(f.id).notes == "**备注**" }
        XCTAssertEqual(try f.store.task(f.id).notes, "**备注**")
    }

    func testReturnContinuesTheListAndAnEmptyItemEndsIt() throws {
        let f = try fixture()
        let notes = try cell(f).notesView
        type("- 牛奶", in: notes)
        notes.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        step()
        XCTAssertEqual(notes.string, "- 牛奶\n- ")
        type("鸡蛋", in: notes)
        notes.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        step()
        notes.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        step()
        XCTAssertEqual(notes.string, "- 牛奶\n- 鸡蛋\n")
        notes.undoManager?.undo()
        XCTAssertEqual(notes.string, "- 牛奶\n- 鸡蛋\n- ", "each Return is one undo step")
    }

    func testSpaceBeforeTheBulletIndentsAndCommandBracketsMoveTheLine() throws {
        let f = try fixture(notes: "- 一")
        let notes = try cell(f).notesView
        notes.setSelectedRange(NSRange(location: 0, length: 0))
        type(" ", in: notes)
        XCTAssertEqual(notes.string, "  - 一", "Space in front of the bullet indents by two")
        XCTAssertTrue(f.keys.press(try key(30, "]", .command)))
        XCTAssertEqual(notes.string, "    - 一")
        XCTAssertTrue(f.keys.press(try key(33, "[", .command)))
        XCTAssertTrue(f.keys.press(try key(33, "[", .command)))
        XCTAssertEqual(notes.string, "- 一")
    }

    func testMarkdownShortcutsWinOverListCommandsWhileTheNotesHaveFocus() throws {
        let f = try fixture(notes: "订票")
        let notes = try cell(f).notesView
        notes.setSelectedRange(NSRange(location: 0, length: 2))
        XCTAssertTrue(f.keys.press(try key(11, "b", .command)))
        step()
        XCTAssertEqual(notes.string, "**订票**")
        notes.setSelectedRange(NSRange(location: 3, length: 0))
        XCTAssertTrue(f.keys.press(try key(40, "k", .command)), "⌘K in notes completes the Markdown task, not the to-do")
        step()
        XCTAssertEqual(notes.string, "- [x] **订票**")
        XCTAssertEqual(try f.store.task(f.id).status, .open, "the to-do itself stays open")
        XCTAssertTrue(f.keys.press(try key(18, "1", [.command, .control])))
        step()
        XCTAssertEqual(notes.string, "# - [x] **订票**")
        notes.undoManager?.undo()
        XCTAssertEqual(notes.string, "- [x] **订票**", "a shortcut is one undo step inside the note")
    }

    func testInTheTitleTheSameKeysStillMeanTheListCommands() throws {
        let f = try fixture()
        let title = try cell(f).titleField
        f.window.makeFirstResponder(title)
        XCTAssertEqual(MarkdownAction(chord: KeyChord(.character("b"), .command)), .bold)
        XCTAssertFalse(MarkdownNotesView.isMarkdownTarget(f.window.firstResponder), "the title's field editor is not a note")
        XCTAssertTrue(MarkdownNotesView.isMarkdownTarget(try cell(f).notesView))
    }

    func testFencesTurnOffSmartQuotesAndDashesInside() throws {
        let f = try fixture(notes: "```\nx\n```\n正文")
        let notes = try cell(f).notesView
        notes.setSelectedRange(NSRange(location: 5, length: 0))
        notes.isAutomaticQuoteSubstitutionEnabled = true
        notes.isAutomaticDashSubstitutionEnabled = true
        notes.setSelectedRange(NSRange(location: 4, length: 0))
        notes.didChangeSelection()
        XCTAssertFalse(notes.isAutomaticQuoteSubstitutionEnabled, "dumb quotes in code")
        XCTAssertFalse(notes.isAutomaticDashSubstitutionEnabled)
        notes.setSelectedRange(NSRange(location: (notes.string as NSString).length, length: 0))
        notes.didChangeSelection()
        XCTAssertTrue(notes.isAutomaticQuoteSubstitutionEnabled, "back to the user's choice outside code")
        XCTAssertTrue(notes.isAutomaticDashSubstitutionEnabled)
    }

    func testAHeadingMakesTheCardTallerAndTheCellMatchesTheRow() throws {
        let plain = TaskCellView.notesHeight(for: "行程", cellWidth: 600)
        let heading = TaskCellView.notesHeight(for: "# 行程", cellWidth: 600)
        XCTAssertGreaterThan(heading, plain, "the height is measured with the styled text")
        let f = try fixture(notes: "# 行程\n- 一\n- 二")
        let row = try XCTUnwrap(f.controller.modelForTesting.rows.firstIndex { $0.id == f.id })
        let c = try cell(f)
        c.frame.size.height = f.controller.tableForTesting.rect(ofRow: row).height
        c.layoutSubtreeIfNeeded()
        let notes = c.notesView
        notes.layoutManager?.ensureLayout(for: notes.textContainer!)
        let used = ceil(notes.layoutManager!.usedRect(for: notes.textContainer!).height + MarkdownStyle.lineSpacing)
        XCTAssertEqual(notes.enclosingScrollView!.frame.height, used, accuracy: 1, "box as tall as the styled text")
    }

    func testFindInTextIsScopedToTheNote() throws {
        let f = try fixture(notes: "护照 和 签证")
        let notes = try cell(f).notesView
        XCTAssertTrue(notes.usesFindBar, "Find in Text uses the note's own find bar")
        XCTAssertTrue(notes.isIncrementalSearchingEnabled)
    }

    func testContextMenuHasTheMarkdownSubmenu() throws {
        let f = try fixture(notes: "x")
        let notes = try cell(f).notesView
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                     windowNumber: f.window.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: 1))
        let menu = try XCTUnwrap(notes.menu(for: event))
        let markdown = try XCTUnwrap(menu.items.first { $0.title == "Markdown" }?.submenu)
        XCTAssertEqual(markdown.items.filter { !$0.isSeparatorItem }.count, MarkdownAction.allCases.count)
        let bold = try XCTUnwrap(markdown.items.first { $0.identifier?.rawValue == "markdown.bold" })
        XCTAssertEqual(bold.title, "粗体")
        XCTAssertEqual(bold.keyEquivalent, "b")
        notes.setSelectedRange(NSRange(location: 0, length: 1))
        _ = NSApp.sendAction(try XCTUnwrap(bold.action), to: bold.target, from: bold)
        XCTAssertEqual(notes.string, "**x**")
    }
}
