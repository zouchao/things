// I3：打开的卡片里改日期，照 Things 3 的 Mac 版（docs/things-reference/natural-language-mac-sheet.jpg、
// move-and-dates-mac-detail.jpg、scheduling-mac-sheet.jpg）：
// - 点日历图标，图标原地变成「计划」输入框，下面一个深色下拉列表（Jump Start 的各行），不弹系统弹窗；
//   点旗子变成「截止日期」输入框；点已有的日期行也一样，输入框在那一行的位置上；⌘S / ⇧⌘D 对打开的卡片也一样；
// - 打字换成建议行，↑↓ 选，回车写进库（一次撤销），输入框消失、日期行出现、卡片还开着；
// - Esc、✕、点别处结束编辑，卡片不收起，什么都不写；截止日不带时间；
// - 收起的（选中的）行：⌘S / ⇧⌘D 仍在那一行下面弹出，同样的建议行，多选也一样；
// - 日期行的 ✕ 清除 When → 随时；下拉列表里有日期时有「清除」；
// - 输入法组字时的拼音不是输入。
// 测试经过真实的 MainWindowController、AppCommandHandler 和字段编辑器（insertText、doCommand(by:)、setMarkedText）。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class CardDateFieldTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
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

    private func open(_ view: ViewID = .anytime, count: Int = 2) throws -> (MainWindowController, CoreTaskStore, [TaskID], NSTableView) {
        let store = try CoreTaskStore.inMemory(today: d)
        var ids: [TaskID] = []
        for i in 0..<count { ids.append(try store.create(title: "任务 \(i)", notes: "", in: view, after: ids.last)) }
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: UserDefaults(suiteName: "datefield.\(UUID())")!, frameAutosaveName: nil)
        self.main = main
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        main.window?.orderFront(nil)
        main.show(view)
        main.window?.layoutIfNeeded()
        return (main, store, ids, try XCTUnwrap(main.list.tableForFocus as? NSTableView))
    }

    private func cell(_ id: TaskID, _ main: MainWindowController, _ table: NSTableView) throws -> TaskCellView {
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        main.window?.layoutIfNeeded()
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    private func editor(_ cell: TaskCellView, _ main: MainWindowController) throws -> NSTextView {
        let editor = try XCTUnwrap(cell.dateInput.field.currentEditor() as? NSTextView, "the date field is being edited")
        XCTAssertTrue(main.window?.firstResponder === editor, "focus is in the date field")
        return editor
    }

    private func type(_ text: String, _ editor: NSTextView) {
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private var dropdown: DatePickerController? { main?.list.dateDropdownForTesting as? DatePickerController }

    // MARK: 图标原地变成输入框

    func testTheCalendarIconTurnsIntoAWhenFieldWithTheJumpStartBelow() throws {
        let (main, store, ids, table) = try open()
        main.list.expandCard(ids[0])
        let card = try cell(ids[0], main, table)
        XCTAssertTrue(card.dateInput.isHidden, "no field before clicking")
        let iconFrame = card.addWhenButton.convert(card.addWhenButton.bounds, to: card)
        card.addWhenButton.performClick(nil)
        XCTAssertNil(main.isPopoverOpenForTesting, "no popover: the icon turns into the field in place")
        let live = try cell(ids[0], main, table)
        XCTAssertFalse(live.dateInput.isHidden)
        XCTAssertTrue(live.addWhenButton.isHidden, "the field takes the icon's place")
        XCTAssertEqual(live.dateInput.field.placeholderString, "计划")
        XCTAssertEqual(live.dateInput.convert(live.dateInput.bounds, to: live).midY, iconFrame.midY, accuracy: 2,
                       "on the icon bar, where the icon was")
        _ = try editor(live, main)
        let panel = try XCTUnwrap(main.list.datePanelForTesting)
        XCTAssertTrue(panel.isVisible, "the Jump Start hangs below the field")
        let fieldOnScreen = try XCTUnwrap(main.window).convertToScreen(live.dateInput.convert(live.dateInput.bounds, to: nil))
        XCTAssertEqual(panel.frame.maxY, fieldOnScreen.minY - 4, accuracy: 1)
        XCTAssertEqual(panel.frame.minX, fieldOnScreen.minX, accuracy: 1)
        XCTAssertFalse(try XCTUnwrap(dropdown).isShowingSuggestions, "no text yet: today, evening, calendar …")
        XCTAssertEqual(main.list.modelForApp.expandedID, ids[0], "the card stays open")
        XCTAssertEqual(try store.task(ids[0]).when, .anytime, "nothing written yet")
    }

    func testTypingShowsSuggestionsAndReturnApplies() throws {
        // 在「计划」里：写进库以后这一项还在这个列表里，卡片还开着。
        let (main, store, ids, table) = try open(.upcoming)
        try store.setWhen(ids, .on(d.adding(days: 2), evening: false))
        main.show(.upcoming)
        main.list.expandCard(ids[0])
        try cell(ids[0], main, table).whenRow.button.performClick(nil)
        let card = try cell(ids[0], main, table)
        type("er mar 10", try editor(card, main))
        XCTAssertEqual(dropdown?.suggestionTexts.map(\.title), ["没有识别出日期"], "“er mar 10” is not a date")
        let field = try editor(try cell(ids[0], main, table), main)
        field.selectAll(nil)
        type("1 week after mar 10", field)
        XCTAssertEqual(dropdown?.suggestionTexts.first?.title, "周三 3月17日 2027")
        XCTAssertEqual(dropdown?.suggestionTexts.first?.detail, "89 天后")
        let panel = try XCTUnwrap(main.list.datePanelForTesting)
        XCTAssertLessThan(panel.frame.height, 80, "the dropdown shrinks to the one suggestion row (\(panel.frame))")
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(try store.task(ids[0]).when, .on(LocalDay(year: 2027, month: 3, day: 17), evening: false))
        let after = try cell(ids[0], main, table)
        XCTAssertTrue(after.dateInput.isHidden, "the field goes away")
        XCTAssertFalse(after.whenRow.isHidden, "the date row shows the new date")
        XCTAssertFalse(main.list.datePanelForTesting?.isVisible ?? false)
        XCTAssertEqual(main.list.modelForApp.expandedID, ids[0], "the card stays open")
        try store.undo()
        XCTAssertEqual(try store.task(ids[0]).when, .on(d.adding(days: 2), evening: false), "one undo step")
    }

    func testATimeSetsTheReminder() throws {
        let (main, store, ids, table) = try open()
        main.list.expandCard(ids[0])
        try cell(ids[0], main, table).addWhenButton.performClick(nil)
        let field = try editor(try cell(ids[0], main, table), main)
        type("tom 10", field)
        XCTAssertEqual(dropdown?.suggestionTexts.map(\.title), ["明天 10:00", "明天 22:00"])
        field.doCommand(by: #selector(NSResponder.moveDown(_:)))
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(try store.task(ids[0]).when, .on(d.adding(days: 1), evening: false))
        XCTAssertEqual(try store.reminderTime(of: ids[0]), "22:00")
    }

    func testEscapeEndsWithoutCollapsingTheCardOrWriting() throws {
        let (main, store, ids, table) = try open()
        main.list.expandCard(ids[0])
        try cell(ids[0], main, table).addWhenButton.performClick(nil)
        let field = try editor(try cell(ids[0], main, table), main)
        type("tom", field)
        field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        let card = try cell(ids[0], main, table)
        XCTAssertTrue(card.dateInput.isHidden)
        XCTAssertFalse(card.addWhenButton.isHidden, "the icon comes back")
        XCTAssertFalse(main.list.datePanelForTesting?.isVisible ?? false)
        XCTAssertEqual(main.list.modelForApp.expandedID, ids[0], "Esc keeps the card open")
        XCTAssertEqual(try store.task(ids[0]).when, .anytime)
        // ✕ 也一样。
        card.addWhenButton.performClick(nil)
        try cell(ids[0], main, table).dateInput.clearButton.performClick(nil)
        XCTAssertTrue(try cell(ids[0], main, table).dateInput.isHidden)
        XCTAssertEqual(main.list.modelForApp.expandedID, ids[0])
    }

    func testClickingElsewhereEndsEditing() throws {
        let (main, _, ids, table) = try open()
        main.list.expandCard(ids[0])
        try cell(ids[0], main, table).addWhenButton.performClick(nil)
        let card = try cell(ids[0], main, table)
        main.window?.makeFirstResponder(card.titleField)
        let after = try cell(ids[0], main, table)
        XCTAssertTrue(after.dateInput.isHidden)
        XCTAssertFalse(main.list.datePanelForTesting?.isVisible ?? false)
        XCTAssertEqual(main.list.modelForApp.expandedID, ids[0])
    }

    func testTheFlagTurnsIntoADeadlineFieldThatIgnoresTimes() throws {
        let (main, store, ids, table) = try open()
        main.list.expandCard(ids[0])
        try cell(ids[0], main, table).addDeadlineButton.performClick(nil)
        XCTAssertNil(main.isPopoverOpenForTesting)
        let card = try cell(ids[0], main, table)
        XCTAssertEqual(card.dateInput.field.placeholderString, "截止日期")
        XCTAssertTrue(card.addDeadlineButton.isHidden)
        let field = try editor(card, main)
        type("10w", field)
        XCTAssertEqual(dropdown?.suggestionTexts.first?.title, "10 周后")
        XCTAssertEqual(dropdown?.suggestionTexts.first?.detail, "2027年2月26日 周五")
        field.selectAll(nil)
        type("tues 8am", field)
        XCTAssertEqual(dropdown?.suggestionTexts.first?.detail, "4 天后 · 截止日期不带时间")
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(try store.task(ids[0]).deadline, LocalDay(year: 2026, month: 12, day: 22))
        XCTAssertNil(try store.reminderTime(of: ids[0]))
        let after = try cell(ids[0], main, table)
        XCTAssertEqual(after.deadlineRow.button.title.trimmingCharacters(in: .whitespaces), "截止：2026年12月22日")
        XCTAssertEqual(after.deadlineRow.detailLabel.stringValue, "还剩 4 天")
    }

    func testClickingAnExistingDateRowEditsItInPlace() throws {
        let (main, store, ids, table) = try open(.upcoming)
        try store.setWhen(ids, .on(d.adding(days: 3), evening: false))
        main.show(.upcoming)
        main.list.expandCard(ids[0])
        let card = try cell(ids[0], main, table)
        let rowFrame = card.whenRow.convert(card.whenRow.bounds, to: card)
        card.whenRow.button.performClick(nil)
        XCTAssertNil(main.isPopoverOpenForTesting)
        let live = try cell(ids[0], main, table)
        XCTAssertTrue(live.whenRow.isHidden, "the field takes the row's place")
        XCTAssertEqual(live.dateInput.convert(live.dateInput.bounds, to: live).minX, rowFrame.minX, accuracy: 2)
        XCTAssertEqual(live.dateInput.convert(live.dateInput.bounds, to: live).midY, rowFrame.midY, accuracy: 3)
        XCTAssertTrue(try XCTUnwrap(dropdown).hasClearRow, "a date exists: Clear")
        _ = try editor(live, main)
    }

    func testCommandSAndShiftCommandDOnTheOpenCardUseTheField() throws {
        let (main, _, ids, table) = try open()
        main.list.expandCard(ids[0])
        main.handler.perform("when.jump_start")
        XCTAssertNil(main.isPopoverOpenForTesting)
        XCTAssertEqual(try cell(ids[0], main, table).dateInput.mode, .when)
        _ = try editor(try cell(ids[0], main, table), main)
        main.handler.perform("deadline.set")
        XCTAssertNil(main.isPopoverOpenForTesting)
        XCTAssertEqual(try cell(ids[0], main, table).dateInput.mode, .deadline)
    }

    func testThePinyinBeingComposedIsNotInput() throws {
        let (main, _, ids, table) = try open()
        main.list.expandCard(ids[0])
        try cell(ids[0], main, table).addWhenButton.performClick(nil)
        let field = try editor(try cell(ids[0], main, table), main)
        field.setMarkedText("mingtian", selectedRange: NSRange(location: 8, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        try cell(ids[0], main, table).dateInput.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertFalse(try XCTUnwrap(dropdown).isShowingSuggestions)
        XCTAssertFalse(try cell(ids[0], main, table).dateInput.control(try cell(ids[0], main, table).dateInput.field, textView: field,
                                                                        doCommandBy: #selector(NSResponder.insertNewline(_:))),
                       "Return belongs to the input method")
        field.insertText("明天", replacementRange: field.markedRange())
        XCTAssertEqual(dropdown?.suggestionTexts.first?.title, "明天")
    }

    // MARK: 清除

    func testTheDateRowCrossClearsToAnytimeAndTheDropdownHasClear() throws {
        let (main, store, ids, table) = try open(.today)
        main.list.expandCard(ids[0])
        let card = try cell(ids[0], main, table)
        XCTAssertFalse(card.whenRow.isHidden)
        card.whenRow.removeButton.performClick(nil)
        XCTAssertEqual(try store.task(ids[0]).when, .anytime, "✕ on the date row → Anytime (Things)")
        try store.setWhen([ids[0]], .someday)
        main.show(.someday)
        main.list.expandCard(ids[0])
        let again = try cell(ids[0], main, table)
        again.whenRow.button.performClick(nil)
        let picker = try XCTUnwrap(dropdown)
        XCTAssertTrue(picker.hasClearRow)
        let field = try editor(try cell(ids[0], main, table), main)
        for _ in 0..<6 { field.doCommand(by: #selector(NSResponder.moveDown(_:))) }
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(try store.task(ids[0]).when, .anytime)
    }

    // MARK: 收起的行

    func testOnASelectedClosedRowCommandSStillHangsBelowItWithSuggestions() throws {
        let (main, store, ids, table) = try open()
        main.list.selectIDs([ids[0], ids[1]])
        main.handler.perform("when.jump_start")
        XCTAssertEqual(main.isPopoverOpenForTesting, .jumpStart, "closed rows: compact picker under the row (E2)")
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == ids[0] })
        XCTAssertEqual(main.lastPopoverAnchorForTesting?.rect.minY ?? -1, table.rect(ofRow: row).minY, accuracy: 0.5)
        let picker = try XCTUnwrap(main.popoverControllerForTesting as? DatePickerController)
        picker.typeForTesting("tom")
        XCTAssertEqual(picker.suggestionTexts.first?.title, "明天")
        picker.focusInitialResponder()
        _ = picker.perform(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(try store.task(ids[0]).when, .on(d.adding(days: 1), evening: false))
        XCTAssertEqual(try store.task(ids[1]).when, .on(d.adding(days: 1), evening: false), "both selected rows")
        main.show(.upcoming)
        main.list.selectIDs([ids[1]])
        main.handler.perform("deadline.set")
        let deadline = try XCTUnwrap(main.popoverControllerForTesting as? DatePickerController)
        deadline.typeForTesting("17d")
        _ = deadline.perform(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(try store.task(ids[1]).deadline, LocalDay(year: 2027, month: 1, day: 4))
    }
}
