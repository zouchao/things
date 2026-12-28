// G2：标签面板（⇧⌘T，M1 起是深色的 TagPickerController）能直接新建标签（Things 的 Create a tag：点 Tags，输入名字，回车）。
// 用户报告「点标签永远是空的」：库里一个标签都没有，编辑器只列已有标签，没有新建的入口。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class TagEditorTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var main: MainWindowController?

    override func tearDown() {
        main?.window?.close()
        main = nil
        super.tearDown()
    }

    private func tag(_ id: String, _ title: String) -> TagInfo { TagInfo(id: id, title: title, parentID: nil, shortcut: nil) }

    func testTypingFiltersAndEachRowSaysWhatAClickDoes() {
        var m = TagPickerModel(tags: [tag("1", "家"), tag("2", "办公室"), tag("3", "Errand")],
                               states: [TagState(tagID: "1", isMixed: false), TagState(tagID: "3", isMixed: true)])
        XCTAssertEqual(m.titles, ["家", "办公室", "Errand"])
        XCTAssertEqual(m.rowMarks, [.on, .off, .mixed])
        XCTAssertEqual(m.action(at: 0), .set(tag: "1", on: false), "everyone has it: a click removes it")
        XCTAssertEqual(m.action(at: 1), .set(tag: "2", on: true))
        XCTAssertEqual(m.action(at: 2), .set(tag: "3", on: true), "mixed: a click gives it to everyone")
        m.setQuery("办")
        XCTAssertEqual(m.titles, ["办公室", "新建标签“办”"], "typing filters; a new tag is the last row")
        XCTAssertEqual(m.highlighted, 0, "the first match is highlighted for Return")
        m.setQuery("errand ")
        XCTAssertEqual(m.titles, ["Errand"], "case and surrounding spaces do not matter")
        m.setQuery("重要")
        XCTAssertEqual(m.titles, ["新建标签“重要”"])
        XCTAssertEqual(m.rowMarks, [nil])
        XCTAssertEqual(m.action(at: 0), .create("重要"), "Return on a new name creates it")
        m.setQuery("  ")
        XCTAssertNil(m.highlighted, "an empty field highlights nothing")
    }

    private func open() throws -> (MainWindowController, CoreTaskStore, [TaskID]) {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        let b = try store.create(title: "B", notes: "", in: .today, after: a)
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        self.main = main
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        main.window?.orderFront(nil)
        main.show(.today)
        return (main, store, [a, b])
    }

    private func picker(_ main: MainWindowController) throws -> TagPickerController {
        let picker = try XCTUnwrap(main.panelForTesting?.controller as? TagPickerController)
        _ = picker.view
        return picker
    }

    private func type(_ text: String, _ picker: TagPickerController) {
        picker.field.stringValue = text
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: picker.field))
    }

    private func pressReturn(_ picker: TagPickerController) {
        _ = picker.control(picker.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
    }

    func testAnEmptyLibraryExplainsHowToCreateATag() throws {
        let (main, _, ids) = try open()
        main.editTags(for: ids)
        let editor = try picker(main)
        XCTAssertEqual(editor.hint.stringValue, "输入名字回车即可新建标签")
        XCTAssertFalse(editor.hint.isHidden)
        XCTAssertEqual(editor.field.placeholderString, "标签")
        type("出", editor)
        XCTAssertTrue(editor.hint.isHidden, "the New Tag row replaces the hint")
    }

    func testReturnOnANewNameCreatesTheTagAndAppliesItToTheSelectionInOneUndoStep() throws {
        let (main, store, ids) = try open()
        main.editTags(for: ids)
        let editor = try picker(main)
        type("出行", editor)
        XCTAssertEqual(editor.titles, ["新建标签“出行”"])
        pressReturn(editor)
        let created = try XCTUnwrap(try store.tags().first { $0.title == "出行" })
        XCTAssertEqual(try store.task(ids[0]).tagIDs, [created.id])
        XCTAssertEqual(try store.task(ids[1]).tagIDs, [created.id])
        XCTAssertEqual(main.isPopoverOpenForTesting, .tags, "the panel stays for the next tag")
        XCTAssertEqual(editor.marks, [.on], "the new tag shows ticked")
        XCTAssertEqual(store.history.undoCommandID, "tag.create")
        try store.undo()
        XCTAssertTrue(try store.tags().isEmpty, "one undo removes the tag and its uses")
        XCTAssertEqual(try store.task(ids[0]).tagIDs, [])
    }

    func testReturnOnAnExistingNameTogglesItWithoutCreatingAnother() throws {
        let (main, store, ids) = try open()
        let home = try store.createTag("家")
        main.editTags(for: ids)
        let editor = try picker(main)
        type("家", editor)
        XCTAssertEqual(editor.titles, ["家"])
        pressReturn(editor)
        XCTAssertEqual(try store.tags().count, 1)
        XCTAssertEqual(try store.task(ids[0]).tagIDs, [home], "applied right away")
        XCTAssertEqual(editor.marks, [.on])
        XCTAssertEqual(editor.field.stringValue, "", "the field clears for the next tag")
        pressReturn(editor)
        XCTAssertNil(main.isPopoverOpenForTesting, "Return in the empty field closes")
    }

    func testANewLibraryGetsTheFiveDefaultTagsInTheUILanguageOnce() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let zh = Localizer(languages: ["zh-Hans"])["tags.default_names"].split(separator: ",").map(String.init)
        XCTAssertEqual(zh, ["家", "办公室", "跑腿", "重要", "待定"])
        XCTAssertEqual(Localizer(languages: ["en"])["tags.default_names"], "Home,Office,Errand,Important,Pending")
        XCTAssertEqual(try store.seedDefaultTags(zh), 5)
        XCTAssertEqual(try store.tags().map(\.title), zh)
        try store.deleteTag(try XCTUnwrap(store.tags().first).id)
        XCTAssertEqual(try store.seedDefaultTags(zh), 0, "deleted defaults are not recreated")
        XCTAssertEqual(try store.tags().count, 4)
    }

    /// H1：标签面板（H3 起卡片里点标签行是在卡片里编辑，面板留给菜单和多选）打上一个标签：
    /// 卡片不收起，马上多出这个胶囊，弹窗挂在标签行上。
    func testApplyingATagInTheEditorShowsItInTheOpenCardRightAway() throws {
        try requireAwakeDisplay()   // 展开动画不跑，卡片里的标签胶囊量不到（N47）
        let (main, store, ids) = try open()
        let home = try store.createTag("家")
        let errand = try store.createTag("跑腿")
        try store.editTags([ids[0]], add: [home], remove: [])
        main.list.expandCard(ids[0])
        main.window?.layoutIfNeeded()
        let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
        try RunLoopWait.rowsSettled(table)
        func card() throws -> TaskCellView {
            let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == ids[0] })
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
            cell.layoutSubtreeIfNeeded()
            return cell
        }
        let before = try card()
        XCTAssertEqual(before.cardTagRow.titles, ["家"])
        main.editTags(for: [ids[0]])
        XCTAssertEqual(main.isPopoverOpenForTesting, .tags)
        let anchor = try XCTUnwrap(main.lastPopoverAnchorForTesting)
        XCTAssertTrue(anchor.view === table)
        XCTAssertEqual(anchor.rect, before.cardTagRow.convert(before.cardTagRow.bounds, to: table), "hangs below the pill row")

        let editor = try picker(main)
        type("跑腿", editor)
        pressReturn(editor)
        XCTAssertEqual(Set(try store.task(ids[0]).tagIDs), [home, errand])
        XCTAssertEqual(main.list.modelForApp.expandedID, ids[0], "the card stays open")
        let after = try card()
        XCTAssertEqual(after.cardTagRow.titles, ["家", "跑腿"], "the new pill shows without reopening the card")
        XCTAssertTrue(after.addTagsButton.isHidden)
    }

    /// H3：⇧⌘T 对打开的那张卡片在卡片里编辑标签（不弹窗）；选中几行时仍是批量的标签编辑器。
    func testCommandShiftTEditsInTheOpenCardAndTheEditorStaysForSeveralRows() throws {
        let (main, _, ids) = try open()
        main.list.expandCard(ids[0])
        main.handler.perform("tags.edit")
        XCTAssertNil(main.isPopoverOpenForTesting, "no popover for the open card")
        let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == ids[0] })
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        XCTAssertTrue(cell.isEditingTags, "the inline tag field")
        XCTAssertNotNil(cell.tagInput.field.currentEditor())

        main.list.collapseCard()
        main.list.selectIDs(Set(ids))
        main.handler.perform("tags.edit")
        XCTAssertEqual(main.isPopoverOpenForTesting, .tags, "several rows: the batch editor")
    }
}
