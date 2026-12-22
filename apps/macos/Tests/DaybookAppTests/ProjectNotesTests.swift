// J2（T30）：项目的备注显示在标题下面（Things：project-notes-poster-mac.jpg），空的时候是灰色的「备注」；
// 点进去原地编辑，用同一个 Markdown 编辑器，经 todo.save_close（store.edit）保存成纯文本。新建项目马上就有空的备注区。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class ProjectNotesTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var mains: [MainWindowController] = []

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        mains.forEach { $0.window?.orderOut(nil) }
        mains = []
        super.tearDown()
    }

    private func window(_ store: CoreTaskStore) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: UserDefaults(suiteName: "daybook.test.\(UUID())")!, frameAutosaveName: nil)
        main.projectNotes.saveDelay = .milliseconds(30)
        mains.append(main)
        return main
    }

    private func spin(until done: () throws -> Bool) rethrows {
        let deadline = Date().addingTimeInterval(3)
        while try !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    }

    private func frame(_ view: NSView, in root: NSView) -> NSRect { view.convert(view.bounds, to: root) }

    func testAProjectShowsItsNotesStyledUnderTheTitle() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        try store.edit(p, title: nil, notes: "我们 6 月 14 日出发，**别忘了**护照。")
        let main = window(store)
        main.show(.project(p))
        let root = try XCTUnwrap(main.window?.contentView)
        root.layoutSubtreeIfNeeded()
        let notes = main.projectNotes
        XCTAssertFalse(notes.isHidden)
        XCTAssertEqual(notes.editor.string, "我们 6 月 14 日出发，**别忘了**护照。")
        let font = try XCTUnwrap(notes.editor.textStorage?.attribute(.font, at: 15, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold), "the same Markdown styling as the card")
        let title = frame(main.titleView, in: root), box = frame(notes, in: root), header = frame(main.headerBar, in: root)
        XCTAssertLessThanOrEqual(box.maxY, title.minY + 1, "under the title")
        XCTAssertGreaterThanOrEqual(box.minY, header.maxY - 1, "above the tag bar and the list")
        XCTAssertEqual(notes.editor.markdownStyle.color, Theme.fg2, "grey-ish body text like Things")
        XCTAssertEqual(notes.editor.textContainer?.lineFragmentPadding, 0)
        XCTAssertEqual(frame(notes.editor, in: root).minX, frame(main.titleView.pie, in: root).minX, accuracy: 2,
                       "notes start where the title's pie starts (Things' poster)")
    }

    func testANewProjectGetsAnEmptyNotesAreaRightAway() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let p = try store.createProject("新项目")
        main.show(.project(p))
        let notes = main.projectNotes
        XCTAssertFalse(notes.isHidden, "an empty notes area, not hidden")
        XCTAssertEqual(notes.editor.string, "")
        XCTAssertEqual(notes.editor.placeholderText, "备注")
        XCTAssertGreaterThan(notes.fittingHeight, 10, "one placeholder line tall")
    }

    func testOtherListsHaveNoNotesArea() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("家")
        let main = window(store)
        for view: ViewID in [.today, .inbox, .anytime, .area(area), .logbook] {
            main.show(view)
            XCTAssertTrue(main.projectNotes.isHidden, "\(view)")
            XCTAssertEqual(main.projectNotes.fittingHeight, 0, "\(view) takes no space")
        }
    }

    func testTypingSavesThePlainTextThroughEditAndUndoRestoresIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let main = window(store)
        main.show(.project(p))
        let window = try XCTUnwrap(main.window)
        let editor = main.projectNotes.editor
        XCTAssertTrue(window.makeFirstResponder(editor), "click to edit in place")
        editor.insertText("- 订机票", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        editor.insertText("订酒店", replacementRange: editor.selectedRange())
        try spin { try store.task(p).notes == "- 订机票\n- 订酒店" }
        XCTAssertEqual(try store.task(p).notes, "- 订机票\n- 订酒店", "Return continued the list; stored as plain text")
        XCTAssertEqual(try store.task(p).title, "罗马度假")
        XCTAssertTrue(InputMethodState.isTextEditing(window.firstResponder), "⌘K etc. go to the note, not the list")
        try store.undo()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(try store.task(p).notes, "")
    }

    func testComposingIsNotSavedUntilCommitted() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let main = window(store)
        main.show(.project(p))
        let editor = main.projectNotes.editor
        _ = main.window?.makeFirstResponder(editor)
        editor.setMarkedText("hu", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.didChangeText()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertEqual(try store.task(p).notes, "")
        editor.insertText("护照", replacementRange: NSRange(location: NSNotFound, length: 0))
        try spin { try store.task(p).notes == "护照" }
        XCTAssertEqual(try store.task(p).notes, "护照")
    }

    func testLeavingTheNotesSavesAtOnceAndExternalChangesShowWhenNotEditing() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let main = window(store)
        main.projectNotes.saveDelay = .seconds(60)
        main.show(.project(p))
        let window = try XCTUnwrap(main.window)
        let editor = main.projectNotes.editor
        _ = window.makeFirstResponder(editor)
        editor.insertText("带伞", replacementRange: editor.selectedRange())
        _ = window.makeFirstResponder(main.list.tableForFocus)
        XCTAssertEqual(try store.task(p).notes, "带伞", "leaving the notes commits without waiting")
        try store.edit(p, title: nil, notes: "带伞和**墨镜**")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(editor.string, "带伞和**墨镜**", "a change from elsewhere (undo, CLI) shows up")
    }

    func testTheNotesGrowWithTheirLines() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let main = window(store)
        main.show(.project(p))
        let one = main.projectNotes.fittingHeight
        try store.edit(p, title: nil, notes: "一\n二\n三")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertGreaterThan(main.projectNotes.fittingHeight, 2.5 * one, "three lines, three times as tall")
    }

    func testQuickFindStillFindsTheProjectByItsNotes() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        try store.edit(p, title: nil, notes: "## 证件\n- [ ] **护照**")
        XCTAssertEqual(try store.fullSearch("护照").map(\.id), [p], "plain-text search ignores the Markdown")
    }
}
