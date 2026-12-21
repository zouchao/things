// E2：弹窗像 Things 3 一样挂在发起它的地方。用户在选中的行上按 ⌘S，Jump Start 却出现在屏幕底部、离那一行很远：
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
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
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
        for (command, kind) in [("deadline.set", PopoverKind.deadline), ("reminder.set", .reminder), ("repeat.set", .repeatPicker),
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

    func testTheCardCalendarIconHangsTheJumpStartBelowThatIcon() throws {
        let (main, _, ids, table) = try open(in: .inbox)
        main.list.expandCard(ids[1])
        main.window?.layoutIfNeeded()
        settleExpansion()  // 等展开动画走完：动画中途读到的按钮位置和弹窗记下的锚点不是同一时刻
        let card = try cell(ids[1], main, table)
        XCTAssertFalse(card.addWhenButton.isHidden)
        card.addWhenButton.performClick(nil)
        XCTAssertEqual(main.isPopoverOpenForTesting, .jumpStart)
        let anchor = try XCTUnwrap(main.lastPopoverAnchorForTesting)
        XCTAssertTrue(anchor.view === table)
        assertRect(anchor.rect, card.addWhenButton.convert(card.addWhenButton.bounds, to: table), "the calendar icon")
        XCTAssertEqual(anchor.edge, .maxY)
    }

    /// 标签图标（H3）不再弹窗，原地变成输入框（CardTagFieldTests）；截止日图标和移动按钮的弹窗挂在它们下面。
    func testTheCardDeadlineAndMoveIconsHangBelowThemselves() throws {
        let (main, _, ids, table) = try open(in: .inbox)
        main.list.expandCard(ids[0])
        main.window?.layoutIfNeeded()
        settleExpansion()  // 等展开动画走完：动画中途读到的按钮位置和弹窗记下的锚点不是同一时刻
        let card = try cell(ids[0], main, table)
        card.addTagsButton.performClick(nil)
        XCTAssertNil(main.isPopoverOpenForTesting, "the tag icon turns into the inline field")
        XCTAssertTrue(card.isEditingTags)
        let button = card.addDeadlineButton
        button.performClick(nil)
        XCTAssertEqual(main.isPopoverOpenForTesting, .deadline)
        assertRect(main.lastPopoverAnchorForTesting?.rect, button.convert(button.bounds, to: table), "deadline")
        card.moveButton.performClick(nil)
        XCTAssertEqual(main.isPopoverOpenForTesting, .move)
        assertRect(main.lastPopoverAnchorForTesting?.rect, card.moveButton.convert(card.moveButton.bounds, to: table), "move")
    }

    func testCommandSWithACardOpenHangsBelowTheCardsDateNotTheWholeCard() throws {
        let (main, store, ids, table) = try open(in: .anytime)
        try store.setWhen([ids[1]], .on(LocalDay(year: 2026, month: 12, day: 18), evening: false))
        main.list.expandCard(ids[1])
        main.window?.layoutIfNeeded()
        settleExpansion()  // 等展开动画走完：动画中途读到的按钮位置和弹窗记下的锚点不是同一时刻
        let card = try cell(ids[1], main, table)
        XCTAssertFalse(card.whenRow.isHidden, "precondition: the card shows its date row")
        main.handler.perform("when.jump_start")
        assertRect(main.lastPopoverAnchorForTesting?.rect, card.whenRow.convert(card.whenRow.bounds, to: table), "the date row")
        // 没有日期的卡片：日历图标。
        main.list.expandCard(ids[0])
        main.window?.layoutIfNeeded()
        settleExpansion()  // 等展开动画走完：动画中途读到的按钮位置和弹窗记下的锚点不是同一时刻
        let plain = try cell(ids[0], main, table)
        main.handler.perform("when.jump_start")
        assertRect(main.lastPopoverAnchorForTesting?.rect, plain.addWhenButton.convert(plain.addWhenButton.bounds, to: table),
                   "the calendar icon")
    }

    /// E1：卡片里有日期时日期单独一行（list-inbox.jpg）。点 When 那一行打开 Jump Start，挂在那一行下面；
    /// 点截止日那一行打开截止日选择，挂在截止日那一行下面。
    func testClickingTheCardsDateRowsHangsTheirPickersBelowThoseRows() throws {
        let (main, store, ids, table) = try open(in: .anytime)
        try store.setWhen([ids[1]], .on(LocalDay(year: 2026, month: 12, day: 18), evening: false))
        try store.setDeadline([ids[1]], LocalDay(year: 2026, month: 12, day: 24))
        main.list.expandCard(ids[1])
        main.window?.layoutIfNeeded()
        settleExpansion()  // 等展开动画走完：动画中途读到的按钮位置和弹窗记下的锚点不是同一时刻
        let card = try cell(ids[1], main, table)
        card.whenRow.button.performClick(nil)
        XCTAssertEqual(main.isPopoverOpenForTesting, .jumpStart)
        assertRect(main.lastPopoverAnchorForTesting?.rect, card.whenRow.convert(card.whenRow.bounds, to: table), "the When row")
        XCTAssertEqual(main.lastPopoverAnchorForTesting?.edge, .maxY)
        card.deadlineRow.button.performClick(nil)
        XCTAssertEqual(main.isPopoverOpenForTesting, .deadline)
        assertRect(main.lastPopoverAnchorForTesting?.rect, card.deadlineRow.convert(card.deadlineRow.bounds, to: table), "the deadline row")
        // 从键盘来的截止日命令也挂在截止日那一行。
        main.handler.perform("deadline.set")
        assertRect(main.lastPopoverAnchorForTesting?.rect, card.deadlineRow.convert(card.deadlineRow.bounds, to: table), "⇧⌘D")
    }

    func testAButtonSourceIsForgottenAfterItsCommand() throws {
        let (main, _, ids, table) = try open(in: .inbox)
        main.list.expandCard(ids[1])
        main.window?.layoutIfNeeded()
        settleExpansion()  // 等展开动画走完：动画中途读到的按钮位置和弹窗记下的锚点不是同一时刻
        let card = try cell(ids[1], main, table)
        card.addTagsButton.performClick(nil)
        main.handler.perform("deadline.set")
        // 截止日是从键盘来的：挂在截止日图标上，而不是刚才点过的标签图标。
        assertRect(main.lastPopoverAnchorForTesting?.rect, card.addDeadlineButton.convert(card.addDeadlineButton.bounds, to: table),
                   "deadline icon")
    }

    // MARK: 屏幕上

    /// 真的显示出来时，弹窗贴着那一行（上下都算贴着：AppKit 在下面放不下时会翻到上面）。
    func testOnScreenThePopoverTouchesTheSelectedRow() throws {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        try XCTSkipIf((session["CGSSessionScreenIsLocked"] as? Bool) ?? false || CGDisplayIsAsleep(CGMainDisplayID()) != 0,
                      "needs an awake, unlocked display")
        let (main, _, ids, table) = try open()
        main.list.selectIDs([ids[0]])
        main.handler.perform("when.jump_start")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let rowRect = table.rect(ofRow: try row(of: ids[0], in: main))
        let rowOnScreen = try XCTUnwrap(main.window).convertToScreen(table.convert(rowRect, to: nil))
        let pop = try XCTUnwrap(NSApp.windows.first { $0.className.contains("Popover") && $0.isVisible })
        XCTAssertEqual(pop.frame.maxY, rowOnScreen.minY, accuracy: 24, "the popover hangs right under the row (\(pop.frame) vs \(rowOnScreen))")
        XCTAssertGreaterThan(pop.frame.maxX, rowOnScreen.minX)
        XCTAssertLessThan(pop.frame.minX, rowOnScreen.maxX)
    }
}
