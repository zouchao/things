// E2：弹窗像 Things 3 一样挂在发起它的地方（J3：收起的行上的 Jump Start、截止日是没有箭头的 DatePanel，锚点不变）。用户在选中的行上按 ⌘S，Jump Start 却出现在屏幕底部、离那一行很远：
// 以前每个弹窗都挂在列表顶部正中（再被 AppKit 翻到下面）。
// - 卡片右下角的图标：挂在那个按钮下面；
// - 键盘或菜单、有选中项：挂在第一个选中的行下面（打开的卡片挂在它的日期行 / 底部图标上），先把它滚进可见区域；
// - 没有选中项：仍在列表顶部正中。快速查找始终居中。
// 定位矩形都换算到表格坐标（表格是翻转坐标，.maxY 是下边）。

import AppKit
import CoreGraphics
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class PopoverAnchorTests: XCTestCase {
    private var main: MainWindowController?

    override func tearDown() {
        main?.window?.close()
        main = nil
        super.tearDown()
    }

    /// 收件箱里的任务没有日期，卡片右下角有日历图标；今天的卡片显示「★ 今天」芯片。
    /// 展开动画（0.18s）走完、布局稳定后再读位置。
    private func settleExpansion() {
        if let table = main?.list.tableForFocus as? NSTableView { RunLoopWait.rowsSettled(table) }
        NSApp.windows.forEach { $0.layoutIfNeeded() }
    }

    private func open(tasks count: Int = 3, in list: ViewID = .today) throws -> (MainWindowController, CoreTaskStore, [TaskID], NSTableView) {
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        var ids: [TaskID] = []
        for i in 0..<count {
            ids.append(try store.create(title: "任务 \(i)", notes: "", in: list, after: ids.last))
        }
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: UserDefaults(suiteName: "anchor.\(UUID())")!, frameAutosaveName: nil)
        self.main = main
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        main.window?.orderFront(nil)
        main.show(list)
        main.window?.layoutIfNeeded()
        return (main, store, ids, try XCTUnwrap(main.list.tableForFocus as? NSTableView))
    }

    private func row(of id: TaskID, in main: MainWindowController) throws -> Int {
        try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
    }

    private func cell(_ id: TaskID, _ main: MainWindowController, _ table: NSTableView) throws -> TaskCellView {
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: try row(of: id, in: main), makeIfNecessary: true) as? TaskCellView)
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    private func assertRect(_ a: NSRect?, _ b: NSRect, _ note: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let a else { return XCTFail("no anchor: \(note)", file: file, line: line) }
        for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] {
            XCTAssertEqual(x, y, accuracy: 0.5, "\(note): \(a) vs \(b)", file: file, line: line)
        }
    }

    // MARK: 键盘 / 菜单 + 选中的行

    func testCommandSOnASelectedRowHangsTheJumpStartBelowThatRow() throws {
        let (main, _, ids, table) = try open()
        main.list.selectIDs([ids[1]])
        main.handler.perform("when.jump_start")
        XCTAssertEqual(main.isPopoverOpenForTesting, .jumpStart)
        let anchor = try XCTUnwrap(main.lastPopoverAnchorForTesting)
        XCTAssertTrue(anchor.view === table, "anchored in the table, not the scroll view")
        assertRect(anchor.rect, table.rect(ofRow: try row(of: ids[1], in: main)), "the selected row")
        XCTAssertTrue(table.isFlipped)
        XCTAssertEqual(anchor.edge, .maxY, "below the row: .maxY is the bottom edge of a flipped table")
    }

    func testWithSeveralSelectedRowsItHangsBelowTheFirst() throws {
        let (main, _, ids, table) = try open()
        main.list.selectIDs([ids[2], ids[1]])
        main.handler.perform("when.jump_start")
        assertRect(main.lastPopoverAnchorForTesting?.rect, table.rect(ofRow: try row(of: ids[1], in: main)), "first selected")
    }

    func testDeadlineReminderRepeatTagsAndMoveHangBelowTheSelectedRowToo() throws {
        let (main, _, ids, table) = try open()
        main.list.selectIDs([ids[2]])
        let rowRect = table.rect(ofRow: try row(of: ids[2], in: main))
        for (command, kind) in [("deadline.set", PopoverKind.deadline), ("reminder.set", .jumpStart), ("repeat.set", .repeatPicker),
                                ("tags.edit", .tags), ("todo.move", .move)] {
            main.handler.perform(command)
            XCTAssertEqual(main.isPopoverOpenForTesting, kind, command)
            let anchor = try XCTUnwrap(main.lastPopoverAnchorForTesting, command)
            XCTAssertTrue(anchor.view === table, command)
            assertRect(anchor.rect, rowRect, command)
            XCTAssertEqual(anchor.edge, .maxY, command)
        }
    }

    func testTheSelectedRowIsScrolledIntoViewFirst() throws {
        let (main, _, ids, table) = try open(tasks: 60)
        main.list.selectIDs([ids[0]])
        let lastRow = table.rect(ofRow: try row(of: ids[59], in: main))
        // 选中最后一项但不滚动（例如用户滚回了顶部）。
        main.list.selectIDs([ids[59]])
        table.scroll(.zero)
        XCTAssertFalse(table.visibleRect.contains(lastRow), "precondition: the row is off screen")
        main.handler.perform("when.jump_start")
        assertRect(main.lastPopoverAnchorForTesting?.rect, lastRow, "the last row")
        XCTAssertTrue(table.visibleRect.contains(lastRow), "scrolled into view before showing")
    }

    // MARK: 没有选中项、快速查找

    func testWithNoSelectionItFallsBackToTheTopOfTheList() throws {
        let (main, _, ids, _) = try open()
        main.list.selectIDs([])
        main.pickWhen(for: [ids[0]])
        let anchor = try XCTUnwrap(main.lastPopoverAnchorForTesting)
        XCTAssertTrue(anchor.view === main.list.view, "the list itself")
        XCTAssertEqual(anchor.rect.midX, main.list.view.bounds.midX, accuracy: 1)
        XCTAssertEqual(anchor.rect.midY, main.list.view.bounds.maxY - 40, accuracy: 2, "near the top")
    }

    func testQuickFindStaysCentredEvenWithASelection() throws {
        let (main, _, ids, _) = try open()
        main.list.selectIDs([ids[1]])
        main.openQuickFind(typing: nil)
        XCTAssertEqual(main.isPopoverOpenForTesting, .quickFind)
        let anchor = try XCTUnwrap(main.lastPopoverAnchorForTesting)
        XCTAssertTrue(anchor.view === main.list.view)
        XCTAssertEqual(anchor.rect.midX, main.list.view.bounds.midX, accuracy: 1)
    }

    // MARK: 打开的卡片

    /// I3：卡片的日历图标、旗子、日期行、打开的卡片上的 ⌘S / ⇧⌘D 不再弹窗，原地变成输入框（CardDateFieldTests）；
    /// 下拉列表挂在输入框下面。移动按钮的弹窗仍挂在它下面。
    func testTheCardDateIconsTurnIntoFieldsAndTheDropdownHangsBelowThem() throws {
        let (main, _, ids, table) = try open(in: .inbox)
        main.list.expandCard(ids[1])
        main.window?.layoutIfNeeded()
        settleExpansion()
        try cell(ids[1], main, table).addWhenButton.performClick(nil)
        XCTAssertNil(main.isPopoverOpenForTesting)
        let card = try cell(ids[1], main, table)
        let panel = try XCTUnwrap(main.list.datePanelForTesting)
        let field = try XCTUnwrap(main.window).convertToScreen(card.dateInput.convert(card.dateInput.bounds, to: nil))
        XCTAssertEqual(panel.frame.maxY, field.minY - 4, accuracy: 1, "the dropdown hangs below the field")
        card.addDeadlineButton.performClick(nil)
        XCTAssertNil(main.isPopoverOpenForTesting)
        XCTAssertEqual(try cell(ids[1], main, table).dateInput.mode, .deadline)
        let live = try cell(ids[1], main, table)
        live.moveButton.performClick(nil)
        XCTAssertEqual(main.isPopoverOpenForTesting, .move)
        assertRect(main.lastPopoverAnchorForTesting?.rect, live.moveButton.convert(live.moveButton.bounds, to: table), "move")
    }

    /// 打开的卡片上的提醒在卡片里的日期输入框编辑（K2，经 Jump Start）。
    func testReminderOnTheOpenCardEditsTheCardsDateField() throws {
        let (main, store, ids, table) = try open(in: .anytime)
        try store.setWhen([ids[1]], .on(LocalDay(year: 2026, month: 12, day: 18), evening: false))
        main.list.expandCard(ids[1])
        main.window?.layoutIfNeeded()
        settleExpansion()
        let card = try cell(ids[1], main, table)
        XCTAssertFalse(card.whenRow.isHidden, "precondition: the card shows its date row")
        main.handler.perform("reminder.set")
        // K2：打开的卡片里是卡片自己的日期输入框（和 ⌘S 一样），下拉列表停在「添加提醒」那一步。
        XCTAssertNil(main.isPopoverOpenForTesting)
        XCTAssertEqual(try cell(ids[1], main, table).dateInput.mode, .when)
        XCTAssertEqual((main.list.dateDropdownForTesting as? DatePickerController)?.isAddingReminder, true)
    }

    // MARK: 屏幕上

    /// 真的显示出来时，日期面板贴着那一行（J3：没有箭头的面板，不是 NSPopover；下面放不下时贴在上面）。
    func testOnScreenTheDatePanelTouchesTheSelectedRow() throws {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        try XCTSkipIf((session["CGSSessionScreenIsLocked"] as? Bool) ?? false || CGDisplayIsAsleep(CGMainDisplayID()) != 0,
                      "needs an awake, unlocked display")
        let (main, _, ids, table) = try open()
        main.list.selectIDs([ids[0]])
        main.handler.perform("when.jump_start")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let rowRect = table.rect(ofRow: try row(of: ids[0], in: main))
        let rowOnScreen = try XCTUnwrap(main.window).convertToScreen(table.convert(rowRect, to: nil))
        XCTAssertFalse(NSApp.windows.contains { $0.className.contains("Popover") && $0.isVisible }, "no arrow")
        let pop = try XCTUnwrap(main.datePanelForTesting)
        XCTAssertTrue(pop.isVisible)
        XCTAssertEqual(pop.frame.maxY, rowOnScreen.minY, accuracy: 1, "the panel hangs right under the row (\(pop.frame) vs \(rowOnScreen))")
        XCTAssertGreaterThan(pop.frame.maxX, rowOnScreen.minX)
        XCTAssertLessThan(pop.frame.minX, rowOnScreen.maxX)
    }
}
