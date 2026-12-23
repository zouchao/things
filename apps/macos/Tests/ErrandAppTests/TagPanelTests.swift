// M1：卡片以外打开的标签编辑（行的右键 → 标签…、⇧⌘T、多选、项目和分组的标签、侧边栏领域菜单「标签…」）
// 和卡片里的标签输入是同一种样子（用户：「右键 → 标签还是弹出以前那个白色的弹窗呢？统一视觉语言吧」）：
// - Things 的深色、没有箭头的面板（和移动菜单一样，AnchoredPanel 的 .dark），浅色、深色外观下都是深色；
// - 顶上一个「标签」输入框，打字过滤；下面是卡片下拉列表的同一个视图（SuggestionListView）：同样的行、字体、高亮，
//   没有同名标签时一行蓝色的「新建标签“…”」；
// - 多选时由核心算三态：大家都有的打勾，部分有的一条横线，没有的空着；
// - 点一行立即生效（一个撤销一次点击），没有「应用」按钮（Things 的快捷键页：Toggle tag on/off within popover）；
//   回车切换高亮的一行，名字不存在时新建并打上；↑↓ 移动高亮；Esc 关闭。
// - 以前白色的 TagEditorController（搜索框 + 勾选框表格 + 应用按钮）不在了。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class TagPanelTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 23)
    private var main: MainWindowController?

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        main?.window?.close()
        main = nil
        super.tearDown()
    }

    private struct Fixture {
        let main: MainWindowController
        let store: CoreTaskStore
        /// 「买菜」：家、跑腿；「打印讲义」：家、办公室。库里还有「重要」。
        let a: TaskID
        let b: TaskID
        let tags: [String: String]
    }

    private func fixture(appearance: NSAppearance.Name? = nil) throws -> Fixture {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "买菜", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "打印讲义", notes: "", in: .anytime, after: a)
        var tags: [String: String] = [:]
        for name in ["家", "办公室", "跑腿", "重要"] { tags[name] = try store.createTag(name) }
        try store.editTags([a], add: [tags["家"]!, tags["跑腿"]!], remove: [])
        try store.editTags([b], add: [tags["家"]!, tags["办公室"]!], remove: [])
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: UserDefaults(suiteName: "tagpanel.\(UUID())")!, frameAutosaveName: nil)
        self.main = main
        main.window?.appearance = appearance.flatMap(NSAppearance.init(named:))
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 600), display: true)
        main.window?.orderFront(nil)
        main.show(.anytime)
        main.window?.layoutIfNeeded()
        return Fixture(main: main, store: store, a: a, b: b, tags: tags)
    }

    private func rowIndex(_ id: TaskID, _ main: MainWindowController) throws -> Int {
        try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
    }

    /// 两行都选上，在第二行上右键 → 标签…。
    private func openFromContextMenu(_ f: Fixture) throws -> (AnchoredPanel, TagPickerController) {
        f.main.list.selectIDs([f.a, f.b])
        let menu = try XCTUnwrap(f.main.list.contextMenuForTesting(row: try rowIndex(f.b, f.main)))
        let tags = try XCTUnwrap(menu.items.first { $0.title == "标签…" })
        _ = tags.target?.perform(tags.action, with: tags)
        XCTAssertEqual(f.main.isPopoverOpenForTesting, .tags)
        let panel = try XCTUnwrap(f.main.panelForTesting)
        let picker = try XCTUnwrap(panel.controller as? TagPickerController)
        return (panel, picker)
    }

    private func marks(_ picker: TagPickerController) -> [String: TagPickerModel.Mark] {
        var out: [String: TagPickerModel.Mark] = [:]
        for (title, mark) in zip(picker.titles, picker.marks) { if let mark { out[title] = mark } }
        return out
    }

    private func type(_ text: String, _ picker: TagPickerController) {
        picker.field.stringValue = text
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: picker.field))
    }

    @discardableResult
    private func key(_ selector: Selector, _ picker: TagPickerController) -> Bool {
        picker.control(picker.field, textView: NSTextView(), doCommandBy: selector)
    }

    func testRightClickTagsOnTwoRowsOpensTheDarkPanelWithOnMixedAndOffRows() throws {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let f = try fixture(appearance: appearance)
            let (panel, picker) = try openFromContextMenu(f)
            XCTAssertEqual(panel.style, .dark, "dark like the Move menu (\(appearance.rawValue))")
            XCTAssertEqual(panel.contentView?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .darkAqua,
                           "dark in the \(appearance.rawValue) appearance too")
            XCTAssertEqual(picker.field.placeholderString, "标签", "the card's Tags field")
            XCTAssertTrue(picker.listView.isDescendant(of: picker.view), "the card's dropdown view")
            XCTAssertEqual(picker.titles, ["家", "办公室", "跑腿", "重要"], "every tag, in the Tags window's order")
            XCTAssertEqual(marks(picker), ["家": .on, "办公室": .mixed, "跑腿": .mixed, "重要": .off])
            XCTAssertEqual(picker.listView.marks, picker.marks, "the list draws the marks")
            XCTAssertNil(picker.view.firstDescendant(NSButton.self), "no Apply button, no checkboxes")
            XCTAssertNil(picker.view.firstDescendant(NSSearchField.self), "no white search field")
            XCTAssertEqual(panel.frame.size, picker.preferredContentSize)
            main?.window?.close()
        }
    }

    func testAClickAppliesAtOnceOneUndoPerClick() throws {
        let f = try fixture()
        let (_, picker) = try openFromContextMenu(f)
        picker.clickRow(titled: "办公室")
        XCTAssertEqual(Set(try f.store.task(f.a).tagIDs), [f.tags["家"]!, f.tags["跑腿"]!, f.tags["办公室"]!],
                       "mixed → everyone has it, written right away")
        XCTAssertEqual(Set(try f.store.task(f.b).tagIDs), [f.tags["家"]!, f.tags["办公室"]!])
        XCTAssertEqual(f.main.isPopoverOpenForTesting, .tags, "the panel stays open for the next tag")
        let live = try XCTUnwrap(f.main.panelForTesting?.controller as? TagPickerController)
        XCTAssertEqual(marks(live)["办公室"], .on, "the row shows the new state")

        live.clickRow(titled: "家")
        XCTAssertFalse(try f.store.task(f.a).tagIDs.contains(f.tags["家"]!), "on → off for everyone")
        XCTAssertFalse(try f.store.task(f.b).tagIDs.contains(f.tags["家"]!))
        XCTAssertEqual(marks(live)["家"], .off)

        try f.store.undo()
        XCTAssertTrue(try f.store.task(f.a).tagIDs.contains(f.tags["家"]!), "one undo takes back one click")
        XCTAssertTrue(try f.store.task(f.a).tagIDs.contains(f.tags["办公室"]!), "the earlier click stays")
    }

    func testTypingFiltersReturnTogglesAndANewNameIsCreatedAndApplied() throws {
        let f = try fixture()
        let (_, picker) = try openFromContextMenu(f)
        type("办", picker)
        XCTAssertEqual(picker.titles, ["办公室"], "typing filters")
        XCTAssertEqual(picker.highlighted, 0)
        key(#selector(NSResponder.insertNewline(_:)), picker)
        XCTAssertTrue(try f.store.task(f.a).tagIDs.contains(f.tags["办公室"]!), "Return toggles the highlighted tag")
        XCTAssertEqual(picker.field.stringValue, "", "the field clears for the next tag")

        type("出行", picker)
        XCTAssertEqual(picker.titles, ["新建标签“出行”"], "the blue New Tag row")
        XCTAssertEqual(picker.highlighted, 0)
        key(#selector(NSResponder.insertNewline(_:)), picker)
        let created = try XCTUnwrap(try f.store.tags().first { $0.title == "出行" })
        XCTAssertTrue(try f.store.task(f.a).tagIDs.contains(created.id), "created and applied to both rows")
        XCTAssertTrue(try f.store.task(f.b).tagIDs.contains(created.id))
        XCTAssertEqual(f.store.history.undoCommandID, "tag.create")
        XCTAssertEqual(marks(picker)["出行"], .on)
        try f.store.undo()
        XCTAssertNil(try f.store.tags().first { $0.title == "出行" }, "one undo removes the new tag and its uses")
    }

    func testArrowsMoveTheHighlightAndEscClosesWithoutWriting() throws {
        let f = try fixture()
        let (_, picker) = try openFromContextMenu(f)
        XCTAssertNil(picker.highlighted, "nothing highlighted until you type or press ↓")
        key(#selector(NSResponder.moveDown(_:)), picker)
        XCTAssertEqual(picker.highlighted, 0)
        key(#selector(NSResponder.moveDown(_:)), picker)
        key(#selector(NSResponder.moveDown(_:)), picker)
        XCTAssertEqual(picker.highlighted, 2)
        XCTAssertEqual(picker.listView.highlighted, 2, "the list draws the highlight")
        key(#selector(NSResponder.moveUp(_:)), picker)
        XCTAssertEqual(picker.highlighted, 1)
        let before = try f.store.task(f.a).tagIDs
        key(#selector(NSResponder.cancelOperation(_:)), picker)
        XCTAssertNil(f.main.isPopoverOpenForTesting, "Esc closes")
        XCTAssertNil(f.main.panelForTesting)
        XCTAssertEqual(try f.store.task(f.a).tagIDs, before)
    }

    func testCommandShiftTProjectsAreasAndAnEmptyLibraryUseTheSamePanel() throws {
        let f = try fixture()
        f.main.list.selectIDs([f.a])
        f.main.handler.perform("tags.edit")
        XCTAssertTrue(f.main.panelForTesting?.controller is TagPickerController, "⇧⌘T")

        let area = try f.store.createArea("家庭")
        f.main.sidebar.onEditAreaTags?(area)
        let areaPicker = try XCTUnwrap(f.main.panelForTesting?.controller as? TagPickerController, "the sidebar's area menu")
        XCTAssertEqual(f.main.panelForTesting?.style, .dark)
        areaPicker.clickRow(titled: "重要")
        XCTAssertEqual(try f.store.sidebar().areas.first { $0.id == area }?.tagIDs, [f.tags["重要"]!])

        let project = try f.store.createProject("搬家")
        f.main.show(.project(project))
        let menu = try XCTUnwrap(f.main.projectMenu(from: f.main.titleView.more))
        let item = try XCTUnwrap(menu.items.first { $0.title == "标签…" })
        _ = item.target?.perform(item.action, with: item)
        let projectPicker = try XCTUnwrap(f.main.panelForTesting?.controller as? TagPickerController, "the project's ··· menu")
        projectPicker.clickRow(titled: "家")
        XCTAssertEqual(try f.store.task(project).tagIDs, [f.tags["家"]!])

        let empty = try CoreTaskStore.inMemory(today: d)
        let t = try empty.create(title: "t", notes: "", in: .anytime, after: nil)
        main?.window?.close()
        let other = MainWindowController(store: empty, localizer: Localizer(languages: ["zh-Hans"]),
                                         dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                         defaults: UserDefaults(suiteName: "tagpanel.\(UUID())")!, frameAutosaveName: nil)
        main = other
        other.window?.orderFront(nil)
        other.show(.anytime)
        other.editTags(for: [t])
        let picker = try XCTUnwrap(other.panelForTesting?.controller as? TagPickerController)
        XCTAssertEqual(picker.titles, [])
        XCTAssertFalse(picker.hint.isHidden, "an empty library says how to create a tag")
        XCTAssertEqual(picker.hint.stringValue, "输入名字回车即可新建标签")
    }

    func testTheOldWhiteTagEditorIsGone() {
        XCTAssertNil(NSClassFromString("DaybookApp.TagEditorController"), "the white editor with the Apply button")
    }
}

extension NSView {
    /// 子视图里第一个 `T`（包括自己）。
    func firstDescendant<T: NSView>(_ type: T.Type) -> T? {
        if let me = self as? T { return me }
        for sub in subviews { if let found = sub.firstDescendant(type) { return found } }
        return nil
    }
}
