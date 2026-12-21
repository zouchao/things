// G2：卡片的标签按钮（⇧⌘T）打开的编辑器能直接新建标签（Things 的 Create a tag：点 Tags，输入名字，回车）。
// 用户报告「点标签永远是空的」：库里一个标签都没有，编辑器只列已有标签，没有新建的入口。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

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

    func testTypingFiltersAndReturnTogglesAnExistingTagOrCreatesANewOne() {
        var m = TagEditorModel(tags: [tag("1", "家"), tag("2", "办公室"), tag("3", "Errand")], states: [])
        XCTAssertEqual(m.visibleRows.map(\.tag.title), ["家", "办公室", "Errand"])
        m.query = "办"
        XCTAssertEqual(m.visibleRows.map(\.tag.title), ["办公室"], "typing filters")
        XCTAssertEqual(m.returnAction, .toggle("2"), "Return on an existing match toggles it")
        m.query = "errand "
        XCTAssertEqual(m.returnAction, .toggle("3"), "case and surrounding spaces do not matter")
        m.query = "公"
        XCTAssertEqual(m.returnAction, .toggle("2"), "a single partial match is toggled")
        m.query = "重要"
        XCTAssertEqual(m.visibleRows, [])
        XCTAssertEqual(m.returnAction, .create("重要"), "Return on a new name creates it")
        m.query = "  "
        XCTAssertEqual(m.returnAction, .apply, "an empty field applies the checkboxes")
    }

    private func open() throws -> (MainWindowController, CoreTaskStore, [TaskID]) {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        let b = try store.create(title: "B", notes: "", in: .today, after: a)
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: UserDefaults(suiteName: "tags.\(UUID())")!, frameAutosaveName: nil)
        self.main = main
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        main.window?.orderFront(nil)
        main.show(.today)
        return (main, store, [a, b])
    }

    func testAnEmptyLibraryExplainsHowToCreateATag() throws {
        let (main, _, ids) = try open()
        main.editTags(for: ids)
        let editor = try XCTUnwrap(main.tagEditorForTesting)
        _ = editor.view
        XCTAssertEqual(editor.emptyLabel.stringValue, "输入名字回车即可新建标签")
        XCTAssertFalse(editor.emptyLabel.isHidden)
        XCTAssertEqual(editor.field.placeholderString, "搜索或新建标签")
    }

    func testReturnOnANewNameCreatesTheTagAndAppliesItToTheSelectionInOneUndoStep() throws {
        let (main, store, ids) = try open()
        main.editTags(for: ids)
        let editor = try XCTUnwrap(main.tagEditorForTesting)
        _ = editor.view
        editor.field.stringValue = "出行"
        editor.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: editor.field))
        XCTAssertEqual(editor.model.returnAction, .create("出行"))
        editor.commitField()
        let created = try XCTUnwrap(try store.tags().first { $0.title == "出行" })
        XCTAssertEqual(try store.task(ids[0]).tagIDs, [created.id])
        XCTAssertEqual(try store.task(ids[1]).tagIDs, [created.id])
        XCTAssertNil(main.isPopoverOpenForTesting, "the editor closes")
        XCTAssertEqual(store.history.undoCommandID, "tag.create")
        try store.undo()
        XCTAssertTrue(try store.tags().isEmpty, "one undo removes the tag and its uses")
        XCTAssertEqual(try store.task(ids[0]).tagIDs, [])
    }

    func testReturnOnAnExistingNameTogglesItWithoutCreatingAnother() throws {
        let (main, store, ids) = try open()
        let home = try store.createTag("家")
        main.editTags(for: ids)
        let editor = try XCTUnwrap(main.tagEditorForTesting)
        _ = editor.view
        editor.field.stringValue = "家"
        editor.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: editor.field))
        XCTAssertEqual(editor.model.visibleRows.map(\.tag.id), [home])
        editor.commitField()
        XCTAssertEqual(try store.tags().count, 1)
        XCTAssertEqual(editor.model.rows.first?.mark, .on, "toggled on, not yet applied")
        XCTAssertEqual(editor.field.stringValue, "", "the field clears for the next tag")
        editor.commitField()
        XCTAssertEqual(try store.task(ids[0]).tagIDs, [home], "Return in the empty field applies")
        XCTAssertNil(main.isPopoverOpenForTesting)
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

    /// H1：批量的标签编辑器（H3 起卡片里点标签行是在卡片里编辑，编辑器留给菜单和多选）勾上一个标签回车：
    /// 卡片不收起，马上多出这个胶囊，弹窗挂在标签行上。
    func testApplyingATagInTheEditorShowsItInTheOpenCardRightAway() throws {
        let (main, store, ids) = try open()
        let home = try store.createTag("家")
        let errand = try store.createTag("跑腿")
        try store.editTags([ids[0]], add: [home], remove: [])
        main.list.expandCard(ids[0])
        main.window?.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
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

        let editor = try XCTUnwrap(main.tagEditorForTesting)
        _ = editor.view
        editor.field.stringValue = "跑腿"
        editor.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: editor.field))
        editor.commitField()
        editor.commitField()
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
