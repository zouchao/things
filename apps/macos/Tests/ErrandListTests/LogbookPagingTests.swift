// N39：日志很长时先显示最近的一页，最下面一行灰色的「显示更多」（Things 的 More items）再显示一页；
// 有关闭的项还等在列表里时，第一组上面有「已完成项移入日志」按钮（Things 的 Log Now）。
// 真实核心 + 真实 NSTableView，不需要屏幕。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class LogbookPagingTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private let page = TaskListController.itemsPerPage
    private var store: CoreTaskStore!
    private var window: NSWindow?

    override func setUp() async throws {
        L10n.current = Localizer(languages: ["zh-Hans"])
        store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.immediate)
    }

    override func tearDown() async throws {
        window = nil
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    /// 在 `day` 那天完成 `count` 项。
    @discardableResult
    private func log(_ count: Int, _ day: LocalDay, _ name: String = "事") throws -> [TaskID] {
        try store.setToday(day)
        let ids = try store.paste((1...count).map { "\(name) \($0)" }.joined(separator: "\n"), in: .anytime, after: nil)
        try store.setStatus(ids, .completed)
        try store.setToday(d)
        return ids
    }

    private func controller(_ view: ViewID = .logbook) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 800), styleMask: [.titled], backing: .buffered, defer: true)
        window?.isReleasedWhenClosed = false
        window?.contentView = c.view
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 800)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    private func shown(_ c: TaskListController) -> [TaskID] { c.modelForTesting.taskRows.map(\.id) }
    private func all() throws -> [TaskID] { try store.query(.logbook).rows.map(\.id) }
    private func more(_ c: TaskListController) -> TaskListModel.Row? { c.modelForTesting.rows.first { $0.isMoreItems } }
    private func moreRow(_ c: TaskListController) throws -> Int { try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.isMoreItems }) }

    private func moreCell(_ c: TaskListController) throws -> ShowMoreView {
        try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: try moreRow(c), makeIfNecessary: true) as? ShowMoreView)
    }

    // MARK: 分页

    func testAPageOfTheLogbookThenMoreItems() throws {
        try log(page - 10, LocalDay(year: 2026, month: 11, day: 5))
        try log(page + 20, d.adding(days: -1))
        let expected = try all()
        let c = controller()
        XCTAssertEqual(shown(c), Array(expected.prefix(page)), "the most recent ones")
        XCTAssertEqual(c.modelForTesting.rows.filter { $0.kind == .header }.map(\.title), ["昨天"],
                       "a section that is wholly hidden has no title")
        XCTAssertEqual(c.modelForTesting.rows.last?.title, "显示更多")
        XCTAssertEqual(more(c)?.hiddenCount, page + 10)
        XCTAssertEqual(c.modelForTesting.rows.first?.sectionCount, page + 20, "VoiceOver counts the whole section")

        try moreCell(c).button.performClick(nil)
        XCTAssertEqual(shown(c), Array(expected.prefix(2 * page)))
        XCTAssertEqual(c.modelForTesting.rows.filter { $0.kind == .header }.map(\.title), ["昨天", "11月"])
        XCTAssertEqual(more(c)?.hiddenCount, 10)

        try moreCell(c).button.performClick(nil)
        XCTAssertEqual(shown(c), expected)
        XCTAssertNil(more(c), "nothing left")
    }

    func testExactlyOnePageHasNoMoreItemsAndOtherListsAreWhole() throws {
        try log(page, d)
        XCTAssertNil(more(controller()))
        _ = try store.paste((1...(page + 5)).map { "开 \($0)" }.joined(separator: "\n"), in: .inbox, after: nil)
        let c = controller(.inbox)
        XCTAssertEqual(shown(c).count, page + 5)
        XCTAssertNil(more(c))
    }

    func testTheButtonIsReadOut() throws {
        try log(page + 7, d)
        let c = controller()
        XCTAssertEqual(try moreCell(c).button.accessibilityLabel(), "显示更多，还有 7 项")
        L10n.current = Localizer(languages: ["en"])
        c.reloadPage()
        XCTAssertEqual(try moreCell(c).button.title, "More items")
        XCTAssertEqual(try moreCell(c).button.accessibilityLabel(), "More items, 7 not shown")
    }

    func testMoreItemsStayShownUntilTheListIsLeft() throws {
        try log(page * 2 + 5, d)
        let c = controller()
        try moreCell(c).button.performClick(nil)
        try log(1, d, "刚完成")
        XCTAssertEqual(shown(c).count, page * 2, "a change elsewhere does not fold it")
        XCTAssertEqual(c.modelForTesting.taskRows.first?.title, "刚完成 1")
        c.show(.inbox)
        c.show(.logbook)
        XCTAssertEqual(shown(c).count, page)
    }

    /// 标签先筛，再分页；换标签从头开始。
    func testTheTagFilterAppliesBeforePaging() throws {
        let old = try log(3, LocalDay(year: 2026, month: 10, day: 5), "旧")
        let tag = try store.createTag("旅行", on: old)
        try log(page * 2, d)
        let c = controller()
        XCTAssertTrue(c.header.tags.contains { $0.id == tag }, "the bar has the tags of the hidden part too")
        try moreCell(c).button.performClick(nil)
        c.setTagFilter(tag)
        XCTAssertEqual(Set(shown(c)), Set(old), "matches from the hidden part")
        XCTAssertNil(more(c))
        c.setTagFilter(nil)
        XCTAssertEqual(shown(c).count, page)
    }

    func testMidnightRegroupsAndKeepsWhatIsShown() throws {
        try log(page * 2 + 5, d)
        let c = controller()
        try moreCell(c).button.performClick(nil)
        XCTAssertEqual(c.modelForTesting.rows.first?.title, "今天")
        try store.advance(to: d.adding(days: 1))
        XCTAssertEqual(c.modelForTesting.rows.first?.title, "昨天")
        XCTAssertEqual(shown(c).count, page * 2)
        try store.advance(to: d.adding(days: 2))
        XCTAssertEqual(c.modelForTesting.rows.first?.title, "12月")
        XCTAssertEqual(shown(c).count, page * 2)
        XCTAssertEqual(more(c)?.hiddenCount, 5)
    }

    // MARK: 选中

    func testSelectAllTakesWhatIsShown() throws {
        try log(page + 5, d)
        let c = controller()
        c.perform(commandID: "select.all")
        XCTAssertEqual(c.selection, Array(try all().prefix(page)))
    }

    func testSelectingAHiddenItemShowsIt() throws {
        try log(page * 3, d)
        let expected = try all()
        let c = controller()
        c.selectIDs([expected[page + 20]])
        XCTAssertEqual(c.selection, [expected[page + 20]])
        XCTAssertEqual(shown(c), Array(expected.prefix(page * 2)), "whole pages")
    }

    /// 选中（或打开）的是最后一行，又有一项进了日志：它被挤到下一页，但还选中着、开着。
    func testANewlyLoggedItemDoesNotPushTheSelectionOut() throws {
        try log(page + 5, d)
        let last = try all()[page - 1]
        let c = controller()
        c.expandCard(last)
        try log(1, d, "刚完成")
        XCTAssertEqual(c.selection, [last])
        XCTAssertEqual(c.modelForTesting.expandedID, last)
    }

    // MARK: 键盘

    private func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                         characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    }

    func testDownReachesMoreItemsAndReturnOrSpaceShowsTheNextPage() throws {
        try log(page * 3, d)
        let expected = try all()
        let c = controller()
        let keys = KeyRouting(controller: c, store: store)
        keys.router.responder = { c.tableForFocus }
        for (i, event) in [key(36, "\r"), key(49, " ")].enumerated() {
            c.selectIDs([expected[page * (i + 1) - 1]])
            keys.press(key(125, "\u{F701}", [.function, .numericPad]))
            XCTAssertEqual(c.tableForTesting.selectedRow, try moreRow(c), "↓ from the last item")
            XCTAssertEqual(c.selection, [], "commands have nothing to act on")
            XCTAssertTrue(keys.press(event))
            XCTAssertEqual(shown(c).count, page * (i + 2))
            XCTAssertEqual(c.selection, [expected[page * (i + 1)]], "goes on with the first new one")
        }
        keys.press(key(36, "\r"))
        XCTAssertEqual(c.modelForTesting.expandedID, expected[page * 2], "Return on an item still opens it")
    }

    func testShiftSelectingOverMoreItemsSelectsOnlyItems() throws {
        try log(page + 5, d)
        let c = controller()
        let row = try moreRow(c)
        c.tableForTesting.selectRowIndexes(IndexSet([row - 2, row - 1, row]), byExtendingSelection: false)
        XCTAssertEqual(c.selection.count, 2)
        XCTAssertEqual(c.tableForTesting.selectedRowIndexes, IndexSet([row - 2, row - 1]))
    }

    // MARK: 已完成项移入日志

    private func logNowCell(_ c: TaskListController) throws -> LogNowView {
        XCTAssertEqual(c.modelForTesting.rows.first?.kind, .logNow, "above the first section")
        return try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: 0, makeIfNecessary: true) as? LogNowView)
    }

    private func offersLogNow(_ c: TaskListController) -> Bool { c.modelForTesting.rows.contains { $0.kind == .logNow } }

    func testLogNowIsThereWhileSomethingWaits() throws {
        for mode in [LogMode.manual, .nextDay] {
            store = try CoreTaskStore.inMemory(today: d)
            try store.setLogMode(.immediate)
            try log(2, d)
            let id = try store.create(title: "等着", notes: "", in: .anytime, after: nil)
            try store.setLogMode(mode)
            let c = controller()
            XCTAssertFalse(offersLogNow(c), "\(mode): nothing waits")
            try store.setStatus([id], .canceled)
            XCTAssertTrue(offersLogNow(c), "\(mode): appears in the open Logbook")
            XCTAssertEqual(shown(c).count, 2, "\(mode)")
            try store.setStatus([id], .open)
            XCTAssertFalse(offersLogNow(c), "\(mode): reopened")
            try store.setStatus([id], .completed)
            try store.advance(to: d.adding(days: 1))
            XCTAssertEqual(offersLogNow(c), mode == .manual, "\(mode): at midnight")
        }
    }

    func testLogNowIsOnlyInTheLogbook() throws {
        try store.setLogMode(.manual)
        try log(1, d)
        XCTAssertEqual(controller().modelForTesting.rows.map(\.kind), [.logNow], "an empty Logbook has it too")
        XCTAssertFalse(offersLogNow(controller(.anytime)))
        XCTAssertFalse(offersLogNow(controller(.trash)))
    }

    /// 样子照 Things（logbook-mac-lognow.png）：实心蓝底白字，左边和分组标题对齐；点按区至少 24 高，字够清楚。
    func testLogNowLooksLikeThings() throws {
        try log(2, d)
        try store.setLogMode(.manual)
        try log(1, d, "等着")
        let c = controller()
        let button = try logNowCell(c).button
        XCTAssertEqual(button.title, Localizer(languages: ["zh-Hans"])["command.todo.log_completed"], "the words of the menu item")
        XCTAssertEqual(button.accessibilityLabel(), button.title)
        XCTAssertEqual(button.accessibilityHelp(), "把已完成和取消的项从原来的列表移到日志")
        c.view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(button.frame.height, 24)
        let header = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: 1, makeIfNecessary: true) as? SectionHeaderView)
        header.layoutSubtreeIfNeeded()
        let label = try XCTUnwrap(header.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "今天" })
        XCTAssertEqual(button.convert(button.bounds, to: c.tableForTesting).minX,
                       label.convert(label.bounds, to: c.tableForTesting).minX + label.alignmentRectInsets.left, accuracy: 2.5)

        // 按钮下沿到第一组标题下面的线：Things 82pt。
        XCTAssertEqual(c.tableForTesting.rect(ofRow: 1).maxY - button.convert(button.bounds, to: c.tableForTesting).maxY, 84, accuracy: 3)

        L10n.current = Localizer(languages: ["en"])
        c.reloadPage()
        XCTAssertEqual(try logNowCell(c).button.title, "Log Now")
    }
}
