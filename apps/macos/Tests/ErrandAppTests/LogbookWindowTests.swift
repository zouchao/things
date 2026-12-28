// N39：日志的「已完成项移入日志」按钮和分页在窗口里：按钮就是 ⇧⌘Y（一步撤销），别的窗口里完成、移入时跟着变；
// 从链接、搜索结果打开还没显示的那部分里的项；共享、打印的是整个日志。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class LogbookWindowTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private let page = TaskListController.itemsPerPage
    private var store: CoreTaskStore!
    private var mains: [MainWindowController] = []

    override func setUp() async throws {
        L10n.current = Localizer(languages: ["zh-Hans"])
        store = try CoreTaskStore.inMemory(today: d)
    }

    override func tearDown() async throws {
        for main in mains { main.printWindow?.close(); main.window?.close() }
        mains = []
    }

    private func window(_ view: ViewID) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        mains.append(main)
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        main.show(view)
        main.window?.layoutIfNeeded()
        return main
    }

    private func table(_ main: MainWindowController) -> NSTableView { main.list.tableForFocus as! NSTableView }

    private func logNow(_ main: MainWindowController) -> NSButton? {
        guard let row = main.list.modelForApp.rows.firstIndex(where: { $0.kind == .logNow }) else { return nil }
        return (table(main).view(atColumn: 0, row: row, makeIfNecessary: true) as? LogNowView)?.button
    }

    /// 日志里有 `count` 项，新的在前。
    private func fill(_ count: Int) throws -> [TaskID] {
        try store.setLogMode(.immediate)
        let ids = try store.paste((1...count).map { "旧事 \($0)" }.joined(separator: "\n"), in: .anytime, after: nil)
        try store.setStatus(ids, .completed)
        return try store.query(.logbook).rows.map(\.id)
    }

    // MARK: 移入日志

    func testLogNowIsTheCommandWithOneUndoStepAndFollowsOtherWindows() throws {
        let a = try store.create(title: "买牛奶", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "取快递", notes: "", in: .today, after: nil)
        let logbook = window(.logbook), other = window(.anytime), third = window(.logbook)
        XCTAssertNil(logNow(logbook))

        other.list.selectIDs([a])
        other.handler.perform("todo.complete")
        XCTAssertNotNil(logNow(logbook), "completed in another window")
        try store.setStatus([b], .canceled)

        try XCTUnwrap(logNow(logbook)).performClick(nil)
        XCTAssertEqual(store.history.undoCommandID, "todo.log_completed")
        XCTAssertEqual(Set(try store.query(.logbook).rows.map(\.id)), [a, b])
        for main in [logbook, third] {
            XCTAssertEqual(Set(main.list.modelForApp.taskRows.map(\.id)), [a, b])
            XCTAssertNil(logNow(main), "nothing waits any more")
        }
        XCTAssertFalse(other.list.modelForApp.taskRows.contains { $0.id == a })

        try store.undo()
        XCTAssertEqual(try store.query(.logbook).rows.map(\.id), [], "one step")
        for main in [logbook, third] { XCTAssertNotNil(logNow(main)) }

        other.handler.perform("todo.log_completed")
        for main in [logbook, third] { XCTAssertNil(logNow(main), "⇧⌘Y in another window") }
    }

    // MARK: 打开还没显示的项

    func testALinkOpensAnItemInTheHiddenPart() throws {
        let ids = try fill(page * 2 + 50)
        let main = window(.inbox)
        URLHandler(store: store, window: { main }, report: { XCTFail("\($0)") })
            .open(DeepLink.show(taskID: ids[page + 30]).absoluteString)
        XCTAssertEqual(main.currentView, .logbook)
        XCTAssertEqual(main.list.selection, [ids[page + 30]])
        let row = table(main).selectedRow
        XCTAssertTrue(table(main).rows(in: table(main).visibleRect).contains(row), "scrolled to it")
    }

    /// 日志按标签筛着：挡住它的只是分页时筛选不动，是标签时先取消筛选。
    func testRevealingLeavesTheTagFilterAloneUnlessItHidesTheItem() throws {
        let ids = try fill(page * 2 + 50)
        let tag = try store.createTag("旅行", on: Array(ids.prefix(page * 2)))
        let main = window(.logbook)
        main.list.setTagFilter(tag)
        main.reveal(ids[page + 30])
        XCTAssertEqual(main.list.selection, [ids[page + 30]])
        XCTAssertEqual(main.list.header.selectedTags, [tag])
        main.reveal(ids[page * 2 + 20])
        XCTAssertEqual(main.list.selection, [ids[page * 2 + 20]])
        XCTAssertTrue(main.list.header.selectedTags.isEmpty)
    }

    func testASearchResultOpensAnItemInTheHiddenPart() throws {
        let ids = try fill(page * 2 + 50)
        let tag = try store.createTag("旅行", on: [ids[0]])
        let target = ids[page + 30]
        try store.edit(target, title: "找护照", notes: nil)
        let main = window(.logbook)
        main.list.setTagFilter(tag)
        let hit = try XCTUnwrap(try store.fullSearch("护照").first { $0.id == target })
        XCTAssertTrue(hit.isLogged)
        main.openForTesting(hit)
        XCTAssertEqual(main.list.selection, [target])
        XCTAssertEqual(main.list.modelForApp.expandedID, target, "the card is open")
    }

    // MARK: 整个日志

    func testSharingAndPrintingTakeTheWholeLogbook() throws {
        let ids = try fill(page + 5)
        try store.setLogMode(.manual)
        let waiting = try store.create(title: "等着", notes: "", in: .anytime, after: nil)
        try store.setStatus([waiting], .completed)
        let main = window(.logbook)
        XCTAssertEqual(main.list.modelForApp.taskRows.count, page)
        XCTAssertEqual(try main.list.items(in: .logbook), ids)
        main.handler.perform("window.print")
        let document = try XCTUnwrap(main.printWindow).content
        XCTAssertEqual(document.items.map(\.id), ids)
    }

    /// 没显示的项也在列表里：在别处改回未完成，日志跟着变。
    func testReopeningAHiddenItemElsewhereUpdatesTheCount() throws {
        let ids = try fill(page + 5)
        let main = window(.logbook)
        try store.setStatus([try XCTUnwrap(ids.last)], .open)
        XCTAssertEqual(main.list.modelForApp.rows.last?.hiddenCount, 4)
    }
}
