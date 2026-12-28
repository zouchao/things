// N29：项目页顶部剩下的几件事（N15 没做的），照 Things 的 Mac 版：
// - 标签在标题下面那一行里直接打字（tags-tagginglists-mac.mp4：··· → Add Tags，标题下面出现光标和占位「Tags」，
//   输入「Tra」，下拉列表是匹配的标签和「New Tag “Tra”」，选了变成胶囊，光标停在后面）；点胶囊再按 ⌫ 去掉（文章 2803581）；
//   光标在标题里时 ⇧⌘T 跳到这一行（文章 2785159）；
// - 截止日那一行：鼠标移上去出现 ×，点了去掉截止日（macos-usingdates.mp4 里日期的做法）；
// - 有提醒时 When 那一行后面是铃铛和时刻（和卡片一样，list-inbox.jpg）；
// - 分组标题蓝字、下面一条灰线（标签视频的封面取色）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ProjectHeaderEditingTests: XCTestCase {
    /// 2026-12-18 周五。
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var mains: [MainWindowController] = []

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        PopupStack.shared.closeAll()
        mains.forEach { $0.window?.close() }
        mains = []
        super.tearDown()
    }

    private func window(_ store: CoreTaskStore, _ view: ViewID) throws -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        mains.append(main)
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 600), display: true)
        main.window?.orderBack(nil)
        main.show(view)
        main.window?.layoutIfNeeded()
        return main
    }

    private struct Fixture {
        let store: CoreTaskStore
        let project: String
        let tags: [String: String]
        let main: MainWindowController
        @MainActor var fields: ProjectHeaderFields { main.headerFields }
    }

    /// 「拍视频」打了「视频」；库里还有「旅行」「旅行社」「摄影」。
    private func fixture(tagged: Bool = true) throws -> Fixture {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("拍视频")
        try store.setWhen([p], .anytime)
        var tags: [String: String] = [:]
        for name in ["视频", "旅行", "旅行社", "摄影"] { tags[name] = try store.createTag(name) }
        if tagged { try store.editTags([p], add: [tags["视频"]!], remove: []) }
        return Fixture(store: store, project: p, tags: tags, main: try window(store, .project(p)))
    }

    private func editor(_ f: Fixture) throws -> NSTextView {
        f.main.window?.layoutIfNeeded()
        let editor = try XCTUnwrap(f.fields.tagField.input.field.currentEditor() as? NSTextView, "the tag field is being edited")
        XCTAssertTrue(f.main.window?.firstResponder === editor)
        return editor
    }

    private func type(_ text: String, in editor: NSTextView) {
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private func titles(_ f: Fixture) throws -> [String] {
        let names = Dictionary(try f.store.tags().map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        return try f.store.task(f.project).tagIDs.map { names[$0] ?? $0 }
    }

    private func press(_ command: Selector, _ f: Fixture) throws { try editor(f).doCommand(by: command) }

    private func fire(_ menu: NSMenu?, _ title: String) throws {
        let item = try XCTUnwrap(menu?.items.first { $0.title == title })
        _ = item.target?.perform(item.action, with: item)
    }

    private func mouse(_ type: NSEvent.EventType, _ view: NSView, _ point: NSPoint? = nil) throws -> NSEvent {
        let p = view.convert(point ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0,
                                                windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                                                clickCount: 1, pressure: 1))
    }

    // MARK: 标签行里打字

    func testClickingTheTagsRowTypesInPlaceInsteadOfOpeningThePanel() throws {
        let f = try fixture()
        f.fields.tagRow.performClick(nil)
        XCTAssertNil(f.main.isPopoverOpenForTesting, "no tag panel")
        _ = try editor(f)
        let input = f.fields.tagField.input
        XCTAssertEqual(input.field.placeholderString, "标签", "Things: a grey 'Tags' after the last pill")
        let pill = try XCTUnwrap(f.fields.tagRow.pills.last)
        XCTAssertTrue(input.superview === f.fields.tagRow)
        XCTAssertGreaterThanOrEqual(input.frame.minX, pill.frame.maxX)
        XCTAssertEqual(input.frame.midY, pill.frame.midY, accuracy: 1)
        XCTAssertEqual(f.fields.tagPanel.titles, ["旅行", "旅行社", "摄影"], "applied tags are not offered")
        XCTAssertTrue(f.fields.tagPanel.isVisible)
    }

    func testTypingOffersMatchesAndANewTagAndReturnAppliesTheFirst() throws {
        let f = try fixture()
        f.fields.tagRow.performClick(nil)
        type("旅", in: try editor(f))
        XCTAssertEqual(f.fields.tagPanel.titles, ["旅行", "旅行社", "新建标签“旅”"], "Things: Travel … New Tag “Tra”")
        XCTAssertEqual(f.fields.tagPanel.highlighted, 0)
        try press(#selector(NSResponder.insertNewline(_:)), f)
        XCTAssertEqual(try titles(f), ["视频", "旅行"])
        XCTAssertEqual(f.fields.tagRow.titles, ["视频", "旅行"])
        XCTAssertEqual(try editor(f).string, "", "ready for the next tag")
        try f.store.undo()
        XCTAssertEqual(try titles(f), ["视频"], "one undo step")
        try RunLoopWait.until("the tag pill shows") { f.fields.tagRow.titles == ["视频"] }
        XCTAssertEqual(f.fields.tagRow.titles, ["视频"])
    }

    func testTheExactNameIsNotOfferedAsNew() throws {
        let f = try fixture()
        f.fields.tagRow.performClick(nil)
        type("旅行", in: try editor(f))
        XCTAssertEqual(f.fields.tagPanel.titles, ["旅行", "旅行社"])
        try editor(f).selectAll(nil)
        type("视频", in: try editor(f))
        XCTAssertEqual(f.fields.tagPanel.titles, [], "already on the project, and it exists")
    }

    func testPickingNewTagCreatesAndAppliesItInOneUndoStep() throws {
        let f = try fixture()
        f.fields.tagRow.performClick(nil)
        type("旅", in: try editor(f))
        f.fields.tagPanel.onPick?(2)
        XCTAssertEqual(try titles(f), ["视频", "旅"])
        try f.store.undo()
        XCTAssertEqual(try titles(f), ["视频"])
        XCTAssertFalse(try f.store.tags().contains { $0.title == "旅" })
    }

    func testTheMoreMenuOpensTheRowOnAnUntaggedProjectAndEscTakesItAway() throws {
        let f = try fixture(tagged: false)
        XCTAssertTrue(f.fields.tagRow.isHidden)
        XCTAssertEqual(f.fields.fittingHeight, 0)
        try fire(f.main.projectMenu(from: f.main.titleView.more), "标签…")
        XCTAssertNil(f.main.isPopoverOpenForTesting)
        _ = try editor(f)
        XCTAssertFalse(f.fields.tagRow.isHidden, "the row appears under the title (Things' video)")
        XCTAssertEqual(f.fields.ruleCount, 2, "a line above it and one above the notes")
        XCTAssertGreaterThan(f.fields.frame.height, 20, "and pushes the notes down")
        try press(#selector(NSResponder.cancelOperation(_:)), f)
        XCTAssertTrue(f.fields.tagRow.isHidden)
        XCTAssertEqual(f.fields.fittingHeight, 0)
        XCTAssertFalse(f.fields.tagPanel.isVisible)
        XCTAssertTrue(f.main.window?.firstResponder === f.main.list.tableForFocus, "focus goes back to the list")
    }

    func testClickingAPillThenDeleteRemovesThatTag() throws {
        let f = try fixture()
        try f.store.editTags([f.project], add: [f.tags["旅行"]!], remove: [])
        f.main.refreshHeader()
        f.main.window?.layoutIfNeeded()
        f.fields.tagRow.mouseDown(with: try mouse(.leftMouseDown, f.fields.tagRow.pills[0]))
        XCTAssertEqual(f.fields.tagRow.selectedIndex, 0)
        try press(#selector(NSResponder.deleteBackward(_:)), f)
        XCTAssertEqual(try titles(f), ["旅行"])
        XCTAssertEqual(f.fields.tagRow.titles, ["旅行"])
        try f.store.undo()
        XCTAssertEqual(try titles(f), ["视频", "旅行"])
    }

    func testDeleteInTheEmptyFieldSelectsThenRemovesTheLastTag() throws {
        let f = try fixture()
        f.fields.tagRow.performClick(nil)
        try press(#selector(NSResponder.deleteBackward(_:)), f)
        XCTAssertEqual(f.fields.tagRow.selectedIndex, 0)
        XCTAssertEqual(try titles(f), ["视频"])
        try press(#selector(NSResponder.deleteBackward(_:)), f)
        XCTAssertEqual(try titles(f), [])
        _ = try editor(f)
        XCTAssertFalse(f.fields.tagRow.isHidden, "still typing: the row stays")
    }

    func testClickingElsewhereEndsTheEditing() throws {
        let f = try fixture()
        f.fields.tagRow.performClick(nil)
        type("旅", in: try editor(f))
        let inside = f.fields.tagField.input
        XCTAssertFalse(PopupStack.shared.mouseDown(in: f.main.window, at: inside.convert(NSPoint(x: 4, y: 4), to: nil)))
        XCTAssertTrue(f.fields.tagField.isEditing)
        XCTAssertTrue(PopupStack.shared.mouseDown(in: f.main.window, at: NSPoint(x: 600, y: 80)), "swallowed, like the card's field")
        XCTAssertFalse(f.fields.tagField.isEditing)
        XCTAssertFalse(f.fields.tagPanel.isVisible)
        XCTAssertEqual(try titles(f), ["视频"], "text that was not confirmed is dropped")
    }

    func testAnotherWindowsTagShowsUpWithoutLosingWhatIsTyped() throws {
        let f = try fixture()
        let other = try window(f.store, .project(f.project))
        f.fields.tagRow.performClick(nil)
        type("旅", in: try editor(f))
        try f.store.editTags([f.project], add: [f.tags["旅行"]!], remove: [])
        try RunLoopWait.until("both pills show") { f.fields.tagRow.titles.count == 2 }
        XCTAssertEqual(f.fields.tagRow.titles, ["视频", "旅行"])
        XCTAssertEqual(try editor(f).string, "旅")
        XCTAssertEqual(f.fields.tagPanel.titles, ["旅行社", "新建标签“旅”"], "the dropdown follows")
        try RunLoopWait.until("the other window shows both pills") {
            other.headerFields.tagRow.titles.count == 2
        }
        XCTAssertEqual(other.headerFields.tagRow.titles, ["视频", "旅行"])
        XCTAssertFalse(other.headerFields.tagField.isEditing)
    }

    func testSwitchingListsEndsTheEditing() throws {
        let f = try fixture(tagged: false)
        f.fields.beginTagEditing()
        type("旅", in: try editor(f))
        f.main.show(.today)
        XCTAssertFalse(f.fields.tagField.isEditing)
        XCTAssertEqual(f.fields.fittingHeight, 0)
        f.main.show(.project(f.project))
        XCTAssertTrue(f.fields.tagRow.isHidden)
    }

    /// 侧边栏自己换列表（项目在别处被删掉）不经过 `show`，焦点留在原处：不能接着给另一个列表打标签。
    func testTheSidebarSwitchingListsEndsTheEditingToo() throws {
        let f = try fixture()
        let other = try f.store.createProject("搬家")
        f.fields.beginTagEditing()
        type("旅", in: try editor(f))
        f.main.sidebar.onSelect?(.project(other))
        XCTAssertFalse(f.fields.tagField.isEditing)
        XCTAssertFalse(f.fields.tagPanel.isVisible)
        XCTAssertTrue(f.fields.tagRow.isHidden, "the other project has no tags")
    }

    func testAnAreaTypesItsTagsInPlaceToo() throws {
        let f = try fixture()
        let a = try f.store.createArea("家")
        f.main.show(.area(a))
        try fire(f.main.areaMenu(from: f.main.titleView.more), "标签…")
        type("摄", in: try editor(f))
        try press(#selector(NSResponder.insertNewline(_:)), f)
        XCTAssertEqual(try f.store.sidebar().areas.first { $0.id == a }?.tagIDs, [f.tags["摄影"]!])
        XCTAssertEqual(f.fields.tagRow.titles, ["摄影"])
    }

    func testShiftCommandTInTheTitleJumpsToTheTagsRow() throws {
        let f = try fixture()
        f.main.titleView.beginRenaming()
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                                                   windowNumber: f.main.window?.windowNumber ?? 0, context: nil, characters: "T",
                                                   charactersIgnoringModifiers: "T", isARepeat: false, keyCode: 17))
        XCTAssertEqual(f.main.dispatcher.dispatch(try XCTUnwrap(KeyPress(event)), in: f.main.focusContext), .unhandled,
                       "no list command claims it while the title is edited")
        XCTAssertTrue(f.main.window?.performKeyEquivalent(with: event) ?? false)
        _ = try editor(f)
        XCTAssertNil(f.main.isPopoverOpenForTesting)
        try press(#selector(NSResponder.cancelOperation(_:)), f)
        XCTAssertFalse(f.main.titleView.performKeyEquivalent(with: event), "only while the title is being edited")
    }

    // MARK: 截止日的 ×

    func testHoveringTheDeadlineShowsAnXThatClearsIt() throws {
        let f = try fixture()
        try f.store.setDeadline([f.project], d.adding(days: 3))
        try f.store.setWhen([f.project], .on(d, evening: false))
        f.main.refreshHeader()
        f.main.window?.layoutIfNeeded()
        let other = try window(f.store, .project(f.project))
        let row = f.fields.deadlineRow
        XCTAssertTrue(row.removeButton.isHidden, "Things: the × is there only under the pointer")
        row.mouseEntered(with: try mouse(.mouseMoved, row))
        XCTAssertFalse(row.removeButton.isHidden)
        XCTAssertGreaterThan(row.removeButton.frame.minX, row.attributedTitle.size().width, "after the text")
        XCTAssertLessThanOrEqual(row.removeButton.frame.maxX, row.bounds.maxX)
        let x = row.removeButton.convert(NSPoint(x: 8, y: 8), to: row.superview)
        XCTAssertTrue(row.hitTest(x) === row.removeButton, "a real click lands on the ×")
        XCTAssertEqual(row.removeButton.toolTip, "移除截止日期 周一 12月21日")
        row.mouseExited(with: try mouse(.mouseMoved, row))
        XCTAssertTrue(row.removeButton.isHidden)

        row.mouseEntered(with: try mouse(.mouseMoved, row))
        row.removeButton.performClick(nil)
        XCTAssertNil(f.main.isPopoverOpenForTesting, "the × does not open the picker")
        XCTAssertNil(try f.store.task(f.project).deadline)
        try RunLoopWait.until("both windows hide the deadline row") {
            row.isHidden && other.headerFields.deadlineRow.isHidden
        }
        XCTAssertTrue(row.isHidden)
        XCTAssertTrue(other.headerFields.deadlineRow.isHidden, "the other window follows")
        try f.store.undo()
        XCTAssertEqual(try f.store.task(f.project).deadline, d.adding(days: 3), "one undo step")
        try RunLoopWait.until("the deadline row comes back") { !row.isHidden }
        XCTAssertFalse(row.isHidden)
        XCTAssertTrue(row.removeButton.isHidden, "a row that comes back is not hovered")
    }

    func testVoiceOverCanRemoveTheDeadline() throws {
        let f = try fixture()
        try f.store.setDeadline([f.project], d)
        f.main.refreshHeader()
        let action = try XCTUnwrap(f.fields.deadlineRow.accessibilityCustomActions()?.first)
        XCTAssertEqual(action.name, "移除截止日期 周五 12月18日")
        XCTAssertEqual(action.handler?(), true)
        XCTAssertNil(try f.store.task(f.project).deadline)
    }

    // MARK: 提醒

    func testTheWhenRowShowsTheReminder() throws {
        let f = try fixture()
        try f.store.setWhen([f.project], .on(d, evening: false))
        f.main.refreshHeader()
        let row = f.fields.whenRow
        XCTAssertNil(row.reminder)
        XCTAssertFalse(row.attributedTitle.containsAttachments)
        let other = try window(f.store, .project(f.project))
        try f.store.setReminder([f.project], time: "09:00")
        try RunLoopWait.until("both windows show the reminder") {
            row.reminder != nil && other.headerFields.whenRow.reminder != nil
        }
        XCTAssertEqual(row.text, "今天")
        XCTAssertEqual(row.reminder, "09:00")
        XCTAssertEqual(other.headerFields.whenRow.reminder, "09:00")
        XCTAssertTrue(row.attributedTitle.containsAttachments, "a bell, then the time (Things' card)")
        XCTAssertTrue(row.attributedTitle.string.hasSuffix(" 09:00"))
        XCTAssertEqual(row.accessibilityLabel(), "更改计划日期 今天，提醒 09:00")
        try f.store.undo()
        try RunLoopWait.until("the reminder is cleared") { row.reminder == nil }
        XCTAssertNil(row.reminder)
        XCTAssertFalse(row.attributedTitle.containsAttachments)
    }

    /// 已完成的项目不会再提醒（和卡片一样）。
    func testACompletedProjectShowsNoReminder() throws {
        let f = try fixture()
        try f.store.setWhen([f.project], .on(d, evening: false))
        try f.store.setReminder([f.project], time: "09:00")
        f.main.refreshHeader()
        XCTAssertEqual(f.fields.whenRow.reminder, "09:00")
        try f.store.setStatus([f.project], .completed)
        f.main.refreshHeader()
        XCTAssertNil(f.fields.whenRow.reminder)
    }

    // MARK: 颜色

    func testProjectHeadingsAreBlueOverAGreyLine() throws {
        let f = try fixture()
        _ = try f.store.createHeading("准备", in: f.project)
        try RunLoopWait.until("the row moves under the heading") {
            f.main.list.modelForApp.rows.contains { $0.headingID != nil }
        }
        let table = try XCTUnwrap(f.main.list.tableForFocus as? NSTableView)
        let index = try XCTUnwrap(f.main.list.modelForApp.rows.firstIndex { $0.headingID != nil })
        let heading = try XCTUnwrap(table.view(atColumn: 0, row: index, makeIfNecessary: true) as? HeadingHeaderView)
        XCTAssertEqual(heading.label.textColor, Theme.projectContent, "Things: the blue of the project's pie")
        XCTAssertEqual(heading.rule.fillColor, Theme.line, "over the same grey line as every other section")
        // 拖到这一组上：字本来就是蓝的，看线（ui-design：目标分组标题下方显示强调色线）。
        heading.configure(title: "准备", isDropTarget: true, showsArchive: false, actions: [])
        XCTAssertEqual(heading.rule.fillColor, Theme.accent)
        heading.configure(title: "准备", isDropTarget: false, showsArchive: false, actions: [])
        XCTAssertEqual(heading.rule.fillColor, Theme.line)
    }
}
