// H3：打开的卡片里打标签，和 Things 3 的 Mac 版一样（docs/things-reference/tags-create-mac-*.jpg、tags-remove-mac-frames.jpg）：
// - 点右下角的标签图标（或 ⇧⌘T），图标原地变成一个输入框（占位「标签」），不弹带勾选框的窗口；
// - 输入框下面一个深色下拉列表：还没打上的标签，按输入过滤（不分大小写，前缀优先），↑↓ 移动，回车加上高亮的那个；
//   输入的名字和已有标签都不一样时只有一行「新建标签“电话”」，回车新建并加上（一个撤销）；
// - 加上的标签是卡片标签行里的实心胶囊，光标停在最后一个胶囊后面，接着输入加下一个；
// - 点胶囊选中（变蓝），⌫ 去掉它；空框里 ⌫ 先选中最后一个，再按一次去掉；Esc 或点别处结束（卡片不收起）；
// - 列表里 ⌃⌫ 去掉选中行的全部标签；
// - 输入法组字时的拼音不是输入（不过滤、不新建）；
// - 卡片高度跟着标签行（单元格高度 == 行高），胶囊换到第二行也一样。
// 测试经过真实窗口和字段编辑器（insertText、doCommand(by:)、setMarkedText），和真实键盘、输入法走同一条路。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandList

@MainActor
final class CardTagFieldTests: XCTestCase {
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
        let store: CoreTaskStore
        let controller: TaskListController
        let table: NSTableView
        let window: NSWindow
        let keys: KeyRouting
        let plain: TaskID
        let tagged: TaskID
        let tags: [String: String]
    }

    /// 「学习英语」没有标签；「买菜」打了「家」「跑腿」。库里还有「重要」「Errand」「Phone call」。
    private func fixture(width: CGFloat = 600) throws -> Fixture {
        let store = try CoreTaskStore.inMemory(today: d)
        let plain = try store.create(title: "学习英语", notes: "", in: .anytime, after: nil)
        let tagged = try store.create(title: "买菜", notes: "", in: .anytime, after: plain)
        var tags: [String: String] = [:]
        for name in ["家", "跑腿", "重要", "Errand", "Phone call"] { tags[name] = try store.createTag(name) }
        try store.editTags([tagged], add: [tags["家"]!, tags["跑腿"]!], remove: [])
        let controller = TaskListController(store: store, view: .anytime)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 560),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: width, height: 560))
        window.orderFront(nil)
        windows.append(window)
        controller.tableForTesting.layoutSubtreeIfNeeded()
        return Fixture(store: store, controller: controller, table: controller.tableForTesting, window: window,
                       keys: KeyRouting(controller: controller, store: store), plain: plain, tagged: tagged, tags: tags)
    }

    private func card(_ f: Fixture, _ id: TaskID) throws -> TaskCellView {
        let row = try XCTUnwrap(f.controller.modelForTesting.rows.firstIndex { $0.id == id })
        let cell = try XCTUnwrap(f.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        f.window.layoutIfNeeded()
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    private func rowHeight(_ f: Fixture, _ id: TaskID) -> CGFloat {
        f.table.rect(ofRow: f.controller.modelForTesting.rows.firstIndex { $0.id == id }!).height
    }

    /// 标签输入框现在的字段编辑器（焦点在它上面）。
    private func tagEditor(_ f: Fixture, _ id: TaskID) throws -> NSTextView {
        let cell = try card(f, id)
        let editor = try XCTUnwrap(cell.tagInput.field.currentEditor() as? NSTextView, "the tag field is being edited")
        XCTAssertTrue(f.window.firstResponder === editor)
        return editor
    }

    private func type(_ text: String, in editor: NSTextView) {
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private func titles(_ f: Fixture, _ id: TaskID) throws -> [String] {
        let names = Dictionary(try f.store.tags().map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        return try f.store.task(id).tagIDs.map { names[$0] ?? $0 }
    }

    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], chars: String = "") throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, characters: chars,
                                       charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
    }

    /// 在胶囊中间按下鼠标（真实点击走的是 mouseDown）。
    private func click(_ view: NSView, in f: Fixture) throws {
        // 展开的行高动画（0.18 秒）跑完，行视图才有卡片那么高；之前点下去会被行视图裁掉。
        // 锁屏时动画不跑，行视图停在折叠的高度：重载一次，表格直接按模型取行高（H1 的截图探针一样）。
        try? RunLoopWait.rowsSettled(f.table, timeout: 0.4)
        if let cell = view.enclosingTableCell, let rowView = cell.superview, rowView.frame.height < cell.frame.height - 0.5 {
            f.table.reloadData()
            f.window.layoutIfNeeded()
            let row = f.controller.modelForTesting.rows.firstIndex { $0.id == f.controller.modelForTesting.expandedID }!
            let fresh = try XCTUnwrap(f.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
            fresh.layoutSubtreeIfNeeded()
            let index = (view as? CardTagPill).flatMap { pill in (view.superview as? CardTagRow)?.pills.firstIndex { $0 === pill } }
            return try click(index.map { fresh.cardTagRow.pills[$0] } ?? view, in: f, settled: true)
        }
        try click(view, in: f, settled: true)
    }

    private func click(_ view: NSView, in f: Fixture, settled: Bool) throws {
        let p = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: 0,
                                                     windowNumber: f.window.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: 1))
        let root = try XCTUnwrap(f.window.contentView?.superview)
        let target = try XCTUnwrap(root.hitTest(root.convert(p, from: nil)))
        // 按下后 NSButton 会一直跟踪到松开：只在落到标签行上时发，免得测试卡住。
        XCTAssertTrue(target is CardTagRow, "the click lands on the pill row, not \(Swift.type(of: target))")
        guard target is CardTagRow else { return }
        target.mouseDown(with: event)
    }

    // MARK: 图标变成输入框

    func testTheTagIconTurnsIntoAnInlineFieldWithADropdownInsteadOfAPopover() throws {
        try requireAwakeDisplay()   // 下面直接等展开动画，没有 click() 那条重载退路（N47）
        let f = try fixture()
        var requested: [String] = []
        f.controller.onRequestCommand = { requested.append($0) }
        f.controller.expandCard(f.plain)
        let cell = try card(f, f.plain)
        // 展开的行高动画（0.18 秒）走完再点：动画中途点，下拉列表摆好之后输入框还在往下走，下面量的位置就对不上。
        try RunLoopWait.rowsSettled(f.table)
        XCTAssertTrue(cell.tagInput.isHidden, "not editing: no field")
        cell.addTagsButton.performClick(nil)

        XCTAssertEqual(requested, [], "no separate tag editor window")
        let now = try card(f, f.plain)
        XCTAssertTrue(now.isEditingTags)
        XCTAssertFalse(now.tagInput.isHiddenOrHasHiddenAncestor, "the field is shown")
        XCTAssertTrue(now.addTagsButton.isHidden, "in place of the icon")
        XCTAssertTrue(now.tagInput.superview === now.addTagsButton.superview, "in the icon bar, where the icon was")
        XCTAssertEqual(now.tagInput.field.placeholderString, "标签")
        _ = try tagEditor(f, f.plain)

        let panel = f.controller.tagPanelForTesting
        XCTAssertTrue(panel.isVisible, "a dropdown under the field")
        XCTAssertEqual(panel.titles, ["家", "跑腿", "重要", "Errand", "Phone call"], "every tag not yet applied")
        XCTAssertNil(panel.highlighted, "nothing highlighted before typing")
        let box = now.tagInput.convert(now.tagInput.bounds, to: nil)
        let screen = f.window.convertToScreen(box)
        XCTAssertLessThanOrEqual(panel.frame.maxY, screen.minY + 0.5, "below the field")
        XCTAssertEqual(f.controller.modelForTesting.expandedID, f.plain, "the card stays open")
    }

    func testCommandShiftTOnTheOpenCardOpensTheInlineFieldAndOnSeveralRowsTheBatchEditor() throws {
        let f = try fixture()
        f.controller.expandCard(f.plain)
        f.keys.press(try key(17, [.command, .shift], chars: "t"))
        XCTAssertTrue(try card(f, f.plain).isEditingTags, "⇧⌘T on the open card: the inline field")
        XCTAssertEqual(f.keys.tagEditorRequests, [])

        f.controller.collapseCard()
        f.controller.selectIDs([f.plain, f.tagged])
        f.keys.press(try key(17, [.command, .shift], chars: "t"))
        XCTAssertEqual(f.keys.tagEditorRequests.map(Set.init), [[f.plain, f.tagged]], "several rows: the batch tag editor")
    }

    // MARK: 下拉列表

    func testTypingFiltersTheDropdownIgnoringCaseWithPrefixMatchesFirst() throws {
        let f = try fixture()
        f.controller.expandCard(f.tagged)
        try card(f, f.tagged).cardTagRow.performClick(nil)
        let editor = try tagEditor(f, f.tagged)
        let panel = f.controller.tagPanelForTesting
        XCTAssertEqual(panel.titles, ["重要", "Errand", "Phone call"], "applied tags are not offered")

        type("E", in: editor)
        XCTAssertEqual(panel.titles, ["Errand", "Phone call", "新建标签“E”"],
                       "prefix first, then contains, then a new tag; case does not matter")
        XCTAssertEqual(panel.highlighted, 0, "typing highlights the first row")
        for row in [1, 2, 2] {
            editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
            XCTAssertEqual(panel.highlighted, row, "stops at the last row")
        }
        editor.doCommand(by: #selector(NSResponder.moveUp(_:)))
        XCTAssertEqual(panel.highlighted, 1)
        XCTAssertEqual(editor.string, "E", "the arrows do not move the caret out of the text")
    }

    func testReturnAppliesTheHighlightedTagAndTheCaretWaitsAfterThePill() throws {
        let f = try fixture()
        f.controller.expandCard(f.plain)
        try card(f, f.plain).addTagsButton.performClick(nil)
        type("跑", in: try tagEditor(f, f.plain))
        XCTAssertEqual(f.controller.tagPanelForTesting.titles, ["跑腿", "新建标签“跑”"])
        try tagEditor(f, f.plain).doCommand(by: #selector(NSResponder.insertNewline(_:)))

        XCTAssertEqual(try titles(f, f.plain), ["跑腿"])
        XCTAssertEqual(try f.store.tags().count, 5, "no new tag")
        XCTAssertEqual(f.controller.modelForTesting.expandedID, f.plain, "the card stays open")
        let cell = try card(f, f.plain)
        XCTAssertTrue(cell.isEditingTags, "still editing: type the next tag")
        let editor = try tagEditor(f, f.plain)
        XCTAssertEqual(editor.string, "", "the field clears")
        XCTAssertEqual(cell.cardTagRow.titles, ["跑腿"])
        XCTAssertTrue(cell.tagInput.superview === cell.cardTagRow, "the caret moves into the pill row")
        let pill = try XCTUnwrap(cell.cardTagRow.pills.last)
        XCTAssertGreaterThanOrEqual(cell.tagInput.frame.minX, pill.frame.maxX, "right after the last pill")
        XCTAssertEqual(cell.tagInput.frame.midY, pill.frame.midY, accuracy: 1, "on the same line")
        XCTAssertFalse(f.controller.tagPanelForTesting.titles.contains("跑腿"), "the applied tag leaves the dropdown")
    }

    func testANewNameShowsOneNewTagRowAndReturnCreatesAndAppliesItInOneUndoStep() throws {
        let f = try fixture()
        f.controller.expandCard(f.plain)
        try card(f, f.plain).addTagsButton.performClick(nil)
        type("电话", in: try tagEditor(f, f.plain))
        let panel = f.controller.tagPanelForTesting
        XCTAssertEqual(panel.titles, ["新建标签“电话”"], "a single New Tag row")
        XCTAssertEqual(panel.highlighted, 0, "highlighted")
        try tagEditor(f, f.plain).doCommand(by: #selector(NSResponder.insertNewline(_:)))

        let created = try XCTUnwrap(try f.store.tags().first { $0.title == "电话" })
        XCTAssertEqual(try f.store.task(f.plain).tagIDs, [created.id])
        XCTAssertEqual(f.store.history.undoCommandID, "tag.create")
        XCTAssertEqual(try card(f, f.plain).cardTagRow.titles, ["电话"])
        XCTAssertTrue(try card(f, f.plain).isEditingTags)

        try f.store.undo()
        XCTAssertNil(try f.store.tags().first { $0.title == "电话" }, "one undo removes the new tag and its use")
        XCTAssertEqual(try f.store.task(f.plain).tagIDs, [])
    }

    func testAnExactNameDoesNotOfferToCreateItAgain() throws {
        let f = try fixture()
        f.controller.expandCard(f.plain)
        try card(f, f.plain).addTagsButton.performClick(nil)
        type("errand", in: try tagEditor(f, f.plain))
        XCTAssertEqual(f.controller.tagPanelForTesting.titles, ["Errand"], "an existing name, whatever the case: no New Tag row")
        type("x", in: try tagEditor(f, f.plain))
        XCTAssertEqual(f.controller.tagPanelForTesting.titles, ["新建标签“errandx”"])
    }

    // MARK: 去掉标签

    func testClickingAPillSelectsItAndDeleteRemovesThatTag() throws {
        let f = try fixture()
        f.controller.expandCard(f.tagged)
        let cell = try card(f, f.tagged)
        let pills = cell.cardTagRow.pills
        XCTAssertEqual(pills.count, 2)
        try click(pills[0], in: f)

        let now = try card(f, f.tagged)
        XCTAssertTrue(now.isEditingTags, "clicking a pill enters tag editing")
        XCTAssertEqual(now.cardTagRow.selectedIndex, 0)
        XCTAssertTrue(now.cardTagRow.pills[0].isSelected, "the pill turns blue")
        XCTAssertFalse(now.cardTagRow.pills[1].isSelected)
        try tagEditor(f, f.tagged).doCommand(by: #selector(NSResponder.deleteBackward(_:)))

        XCTAssertEqual(try titles(f, f.tagged), ["跑腿"], "Delete removes the selected tag")
        XCTAssertEqual(try card(f, f.tagged).cardTagRow.titles, ["跑腿"])
        XCTAssertNil(try card(f, f.tagged).cardTagRow.selectedIndex)
        XCTAssertTrue(try card(f, f.tagged).isEditingTags)
    }

    func testBackspaceInTheEmptyFieldSelectsTheLastPillThenRemovesIt() throws {
        let f = try fixture()
        f.controller.expandCard(f.tagged)
        try card(f, f.tagged).cardTagRow.performClick(nil)
        let editor = try tagEditor(f, f.tagged)
        editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(try card(f, f.tagged).cardTagRow.selectedIndex, 1, "the first Backspace selects the last pill")
        XCTAssertEqual(try titles(f, f.tagged), ["家", "跑腿"], "nothing removed yet")
        try tagEditor(f, f.tagged).doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(try titles(f, f.tagged), ["家"], "the second removes it")

        // 有文字时 ⌫ 只删字。
        type("ab", in: try tagEditor(f, f.tagged))
        try tagEditor(f, f.tagged).doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(try tagEditor(f, f.tagged).string, "a")
        XCTAssertNil(try card(f, f.tagged).cardTagRow.selectedIndex)
        XCTAssertEqual(try titles(f, f.tagged), ["家"])
    }

    func testTypingAfterSelectingAPillDeselectsIt() throws {
        let f = try fixture()
        f.controller.expandCard(f.tagged)
        try card(f, f.tagged).cardTagRow.performClick(nil)
        try tagEditor(f, f.tagged).doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(try card(f, f.tagged).cardTagRow.selectedIndex, 1)
        type("重", in: try tagEditor(f, f.tagged))
        XCTAssertNil(try card(f, f.tagged).cardTagRow.selectedIndex)
        XCTAssertEqual(f.controller.tagPanelForTesting.titles, ["重要", "新建标签“重”"])
    }

    // MARK: 结束

    func testEscEndsTagEditingAndTheCardStaysOpen() throws {
        let f = try fixture()
        f.controller.expandCard(f.plain)
        try card(f, f.plain).addTagsButton.performClick(nil)
        type("跑", in: try tagEditor(f, f.plain))
        try tagEditor(f, f.plain).doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        XCTAssertEqual(f.controller.modelForTesting.expandedID, f.plain, "the card stays open")
        let cell = try card(f, f.plain)
        XCTAssertFalse(cell.isEditingTags)
        XCTAssertTrue(cell.tagInput.isHidden, "the field goes away")
        XCTAssertFalse(cell.addTagsButton.isHidden, "no tags: the icon is back")
        XCTAssertFalse(f.controller.tagPanelForTesting.isVisible, "the dropdown closes")
        XCTAssertEqual(try titles(f, f.plain), [], "Esc applies nothing")
    }

    func testClickingElsewhereEndsTagEditing() throws {
        let f = try fixture()
        f.controller.expandCard(f.tagged)
        try card(f, f.tagged).cardTagRow.performClick(nil)
        _ = try tagEditor(f, f.tagged)
        f.window.makeFirstResponder(try card(f, f.tagged).notesView)
        let cell = try card(f, f.tagged)
        XCTAssertFalse(cell.isEditingTags)
        XCTAssertFalse(f.controller.tagPanelForTesting.isVisible)
        XCTAssertFalse(cell.cardTagRow.isHidden, "has tags: the pill row stays")
        XCTAssertTrue(cell.addTagsButton.isHidden, "and no icon")
        XCTAssertEqual(f.controller.modelForTesting.expandedID, f.tagged)
    }

    func testCollapsingTheCardEndsTagEditing() throws {
        let f = try fixture()
        f.controller.expandCard(f.plain)
        try card(f, f.plain).addTagsButton.performClick(nil)
        f.controller.collapseCard()
        XCTAssertFalse(f.controller.tagPanelForTesting.isVisible)
        f.controller.expandCard(f.plain)
        XCTAssertFalse(try card(f, f.plain).isEditingTags, "reopening the card does not reopen the field")
    }

    /// 别处的修改（撤销、另一个窗口）让列表重查：输入框还开着、焦点还在里面，下拉列表跟着新的标签。
    func testAReloadWhileEditingKeepsTheFieldFocused() throws {
        let f = try fixture()
        f.controller.expandCard(f.tagged)
        try card(f, f.tagged).cardTagRow.performClick(nil)
        _ = try tagEditor(f, f.tagged)
        try f.store.editTags([f.tagged], add: [f.tags["重要"]!], remove: [])
        XCTAssertTrue(try card(f, f.tagged).isEditingTags)
        _ = try tagEditor(f, f.tagged)
        XCTAssertEqual(f.controller.tagPanelForTesting.titles, ["Errand", "Phone call"])
        try f.store.undo()
        _ = try tagEditor(f, f.tagged)
        XCTAssertEqual(f.controller.tagPanelForTesting.titles, ["重要", "Errand", "Phone call"])
    }

    // MARK: 输入法

    func testMarkedTextIsNotInput() throws {
        let f = try fixture()
        f.controller.expandCard(f.plain)
        try card(f, f.plain).addTagsButton.performClick(nil)
        let editor = try tagEditor(f, f.plain)
        editor.setMarkedText("dian", selectedRange: NSRange(location: 4, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.didChangeText()
        let panel = f.controller.tagPanelForTesting
        XCTAssertEqual(panel.titles, ["家", "跑腿", "重要", "Errand", "Phone call"], "the pinyin does not filter")
        XCTAssertNil(panel.highlighted)
        // 组字期间的回车属于输入法：不新建「dian」。
        let cell = try card(f, f.plain)
        XCTAssertFalse(cell.tagInput.field.control(cell.tagInput.field, textView: editor,
                                                   doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(try f.store.tags().count, 5)
        XCTAssertTrue(editor.hasMarkedText(), "still composing")

        editor.insertText("电话", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(panel.titles, ["新建标签“电话”"], "the committed text filters")
    }

    // MARK: 列表里 ⌃⌫

    func testControlDeleteRemovesAllTagsFromTheSelectedRowsInOneUndoStep() throws {
        let f = try fixture()
        try f.store.editTags([f.plain], add: [f.tags["重要"]!], remove: [])
        f.controller.selectIDs([f.plain, f.tagged])
        f.window.makeFirstResponder(f.table)
        f.keys.press(try key(51, .control))
        XCTAssertEqual(try f.store.task(f.plain).tagIDs, [])
        XCTAssertEqual(try f.store.task(f.tagged).tagIDs, [])
        XCTAssertEqual(f.store.history.undoCommandID, "tags.edit")
        try f.store.undo()
        XCTAssertEqual(try titles(f, f.tagged), ["家", "跑腿"], "one undo puts them all back")
        XCTAssertEqual(try titles(f, f.plain), ["重要"])
        XCTAssertNotNil(CommandCatalog.shared["tags.clear"], "a catalog command")
        XCTAssertEqual(L10n["command.tags.clear"], "移除全部标签")
    }

    // MARK: 高度

    func testTheCardFollowsTheTagRowWhileEditingAndWhenPillsWrap() throws {
        let f = try fixture()
        f.controller.expandCard(f.plain)
        let closed = rowHeight(f, f.plain)
        try card(f, f.plain).addTagsButton.performClick(nil)
        XCTAssertEqual(rowHeight(f, f.plain), closed, accuracy: 0.5, "no tags yet: the field sits in the icon bar, no extra row")

        type("家", in: try tagEditor(f, f.plain))
        try tagEditor(f, f.plain).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let one = TaskListModel.tagRowHeight + TaskListModel.dateRowSpacing
        XCTAssertEqual(rowHeight(f, f.plain) - closed, one, accuracy: 0.5, "one pill row")
        var cell = try card(f, f.plain)
        XCTAssertEqual(cell.frame.height, rowHeight(f, f.plain), accuracy: 0.5, "cell height == row height")
        XCTAssertEqual(cell.cardTagRow.lineCount, 1)

        // 很多长名字：换到第二行，卡片高一行。
        for name in ["一个很长很长的标签名字甲", "一个很长很长的标签名字乙", "一个很长很长的标签名字丙", "一个很长很长的标签名字丁"] {
            type(name, in: try tagEditor(f, f.plain))
            try tagEditor(f, f.plain).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
        cell = try card(f, f.plain)
        XCTAssertGreaterThanOrEqual(cell.cardTagRow.lineCount, 2, "the pills wrap")
        let lines = CGFloat(cell.cardTagRow.lineCount)
        let expected = lines * TaskListModel.tagRowHeight + (lines - 1) * TaskListModel.tagLineSpacing + TaskListModel.dateRowSpacing
        XCTAssertEqual(rowHeight(f, f.plain) - closed, expected, accuracy: 0.5, "one more line, one line taller")
        XCTAssertEqual(cell.frame.height, rowHeight(f, f.plain), accuracy: 0.5, "cell height == row height")
        XCTAssertEqual(cell.cardTagRow.frame.height, lines * TaskListModel.tagRowHeight + (lines - 1) * TaskListModel.tagLineSpacing,
                       accuracy: 0.5, "the row is as tall as its lines")
        for pill in cell.cardTagRow.pills {
            XCTAssertTrue(cell.cardTagRow.bounds.contains(pill.frame), "every pill inside the row")
        }
        XCTAssertTrue(cell.cardTagRow.bounds.contains(cell.tagInput.frame), "the caret too")

        // 光标那一格放不下、换到新的一行时，卡片也高一行（编辑时按带光标的行数）。
        var n = 0
        while CardTagRow.lines(titles: cell.cardTagRow.titles, caret: true, width: cell.cardTagRow.bounds.width)
            == CardTagRow.lines(titles: cell.cardTagRow.titles, caret: false, width: cell.cardTagRow.bounds.width), n < 40 {
            n += 1
            type("标签\(n)", in: try tagEditor(f, f.plain))
            try tagEditor(f, f.plain).doCommand(by: #selector(NSResponder.insertNewline(_:)))
            cell = try card(f, f.plain)
        }
        let withCaret = CGFloat(CardTagRow.lines(titles: cell.cardTagRow.titles, caret: true, width: cell.cardTagRow.bounds.width))
        XCTAssertEqual(CGFloat(cell.cardTagRow.lineCount), withCaret, "the caret took a line of its own")
        XCTAssertEqual(rowHeight(f, f.plain) - closed,
                       withCaret * TaskListModel.tagRowHeight + (withCaret - 1) * TaskListModel.tagLineSpacing + TaskListModel.dateRowSpacing,
                       accuracy: 0.5, "the caret's line counts")
        XCTAssertEqual(cell.frame.height, rowHeight(f, f.plain), accuracy: 0.5)

        // 结束编辑：胶囊还在，光标那一格没了，高度按剩下的行数。
        try tagEditor(f, f.plain).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        cell = try card(f, f.plain)
        let rest = CGFloat(cell.cardTagRow.lineCount)
        XCTAssertGreaterThanOrEqual(rest, 1)
        XCTAssertEqual(rowHeight(f, f.plain) - closed,
                       rest * TaskListModel.tagRowHeight + (rest - 1) * TaskListModel.tagLineSpacing + TaskListModel.dateRowSpacing,
                       accuracy: 0.5)
        XCTAssertEqual(cell.frame.height, rowHeight(f, f.plain), accuracy: 0.5)
    }
}

private extension NSView {
    var enclosingTableCell: NSTableCellView? {
        var v: NSView? = self
        while let x = v, !(x is NSTableCellView) { v = x.superview }
        return v as? NSTableCellView
    }
}
