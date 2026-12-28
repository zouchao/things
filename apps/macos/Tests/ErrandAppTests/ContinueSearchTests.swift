// N9：继续搜索真的能找到清单项、备注和日志里的任务（Things 文章 2803584：「To include your notes, checklists,
// and completed items from the Logbook in the search scope, hit Continue Search at the bottom of the Quick Find
// popover」）。走用户的路：在快速查找里打字，↓ 选「继续搜索」，回车，看结果页；双击结果打开它。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandQuickFind
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ContinueSearchTests: XCTestCase {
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

    private func open(_ store: CoreTaskStore, _ view: ViewID = .today) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        self.main = main
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 600), display: true)
        main.window?.orderFront(nil)
        main.show(view)
        main.window?.layoutIfNeeded()
        return main
    }

    /// 快速查找面板：打字，等核心结果到了（继续搜索是最后一行），用 ↓ 走到「继续搜索」，回车。
    private func continueSearch(_ main: MainWindowController, _ query: String,
                                file: StaticString = #filePath, line: UInt = #line) throws -> SearchResultsController {
        main.openQuickFind(typing: nil)
        let panel = try XCTUnwrap(main.popoverControllerForTesting as? QuickFindPanelController, file: file, line: line)
        let find = panel.controller
        let editor = try XCTUnwrap(panel.fieldForTesting.currentEditor() as? NSTextView, "field is focused", file: file, line: line)
        editor.insertText(query, replacementRange: editor.selectedRange())
        try RunLoopWait.until("quick find got its results", file: file, line: line) {
            find.model.pendingSearch == nil && find.model.query == query
        }
        // 键盘能走到最后一行「继续搜索」。
        for _ in 0..<find.model.items.count { editor.doCommand(by: #selector(NSResponder.moveDown(_:))) }
        guard case .continueSearch(let q)? = find.model.selected?.destination else {
            XCTFail("↓ reaches Continue Search, at \(String(describing: find.model.selected))", file: file, line: line)
            throw XCTSkip()
        }
        XCTAssertEqual(q, query, file: file, line: line)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let page = try XCTUnwrap(main.popoverControllerForTesting as? SearchResultsController,
                                 "Return on Continue Search shows the results page", file: file, line: line)
        XCTAssertTrue(main.panelForTesting?.isVisible ?? false, "the results page stays open", file: file, line: line)
        return page
    }

    private func row(_ page: SearchResultsController, _ id: TaskID, file: StaticString = #filePath, line: UInt = #line)
        throws -> SearchPageModel.Row {
        try XCTUnwrap(page.model.rows.first { $0.result.id == id }, "\(id) is listed", file: file, line: line)
    }

    // MARK: 清单

    func testAChecklistOnlyHitIsListedWithItsLineHighlightedAndOpensRevealed() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let todo = try store.create(title: "对接支付", notes: "", in: .anytime, after: nil)
        try store.addChecklist(to: todo, titles: ["申请账号", "获取秘钥，从菲总那里"], after: nil)
        let main = open(store)

        let page = try continueSearch(main, "菲总")
        let r = try row(page, todo)
        XCTAssertEqual(r.detail?.text, "获取秘钥，从菲总那里", "the matching checklist line under the title")
        XCTAssertEqual(r.detail?.ranges, [NSRange(location: 6, length: 2)], "the query is highlighted in that line")

        page.openForTesting(row: page.model.rows.firstIndex { $0.result.id == todo }!)
        XCTAssertNil(main.popoverControllerForTesting, "the page closes")
        XCTAssertEqual(main.currentView, .anytime)
        XCTAssertEqual(main.list.selection, [todo], "the hit is selected in its list")
        // Things（continuesearch-mac-open-hit.png）：打开的是卡片，清单那一行就在眼前。
        XCTAssertEqual(main.list.expandedIDForTesting, todo, "a body hit opens its card so the checklist line shows")
    }

    // MARK: 「继续搜索」这一行

    func testWithNoTitleHitContinueSearchIsTheVisibleSelectedRowAndReturnRunsIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let todo = try store.create(title: "对接支付", notes: "", in: .anytime, after: nil)
        try store.addChecklist(to: todo, titles: ["获取秘钥，从菲总那里"], after: nil)
        let main = open(store)
        main.openQuickFind(typing: nil)
        let panel = try XCTUnwrap(main.popoverControllerForTesting as? QuickFindPanelController)
        let editor = try XCTUnwrap(panel.fieldForTesting.currentEditor() as? NSTextView)
        editor.insertText("菲总", replacementRange: editor.selectedRange())
        try RunLoopWait.until("quick find finishes its pending search") { panel.controller.model.pendingSearch == nil }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let table = panel.tableForTesting
        XCTAssertEqual(table.numberOfRows, 1, "only Continue Search: no title matches the checklist text")
        XCTAssertEqual(table.selectedRow, 0, "it is selected")
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? QuickFindRowView)
        XCTAssertEqual(cell.title.stringValue, "继续搜索")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let page = try XCTUnwrap(main.popoverControllerForTesting as? SearchResultsController)
        XCTAssertEqual(page.model.rows.map(\.result.id), [todo])
    }

    // MARK: 结果页的查找框和键盘（Things：结果页顶上是可以改的查找框）

    func testEditingTheQueryOnTheResultsPageSearchesAgain() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "对接支付", notes: "", in: .anytime, after: nil)
        try store.addChecklist(to: a, titles: ["获取秘钥"], after: nil)
        let b = try store.create(title: "报销", notes: "记得打印发票", in: .anytime, after: nil)
        let main = open(store)
        let page = try continueSearch(main, "秘钥")
        XCTAssertEqual(page.model.rows.map(\.result.id), [a])

        XCTAssertEqual(page.fieldForTesting.stringValue, "秘钥", "the page has the query in an editable field")
        XCTAssertTrue(main.window?.childWindows?.first?.firstResponder === page.fieldForTesting.currentEditor(),
                      "the field has the focus")
        page.fieldForTesting.stringValue = "发票"
        page.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: page.fieldForTesting))
        XCTAssertEqual(page.model.query, "发票")
        XCTAssertEqual(page.model.rows.map(\.result.id), [b])
        XCTAssertEqual(page.model.rows.first?.detail?.text, "记得打印发票")
    }

    func testDownAndReturnOnTheResultsPageOpenTheHit() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A 甲", notes: "备注 alpha", in: .anytime, after: nil)
        let b = try store.create(title: "B 乙", notes: "", in: .someday, after: nil)
        try store.addChecklist(to: b, titles: ["清单 alpha"], after: nil)
        let main = open(store)
        let page = try continueSearch(main, "alpha")
        XCTAssertEqual(Set(page.model.rows.map(\.result.id)), [a, b])
        let editor = try XCTUnwrap(page.fieldForTesting.currentEditor() as? NSTextView)
        XCTAssertEqual(page.selectedRowForTesting, 0, "the first hit is selected")
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        let target = page.model.rows[1].result.id
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertNil(main.popoverControllerForTesting)
        XCTAssertEqual(main.list.selection, [target])
        XCTAssertEqual(main.currentView, target == b ? .someday : .anytime)
    }

    func testThreeLetterChecklistQueryAndFullWidthPunctuationMatch() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let todo = try store.create(title: "对接支付", notes: "", in: .anytime, after: nil)
        try store.addChecklist(to: todo, titles: ["获取秘钥，从菲总那里"], after: nil)
        let main = open(store)

        let page = try continueSearch(main, "秘钥,从")
        XCTAssertEqual(try row(page, todo).detail?.text, "获取秘钥，从菲总那里", "half-width comma finds a full-width one")
    }

    // MARK: 备注

    func testANotesOnlyHitIsListedWithItsLine() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let todo = try store.create(title: "准备简历", notes: "第一行\nUpdate Resume before Friday", in: .anytime, after: nil)
        let main = open(store)

        let page = try continueSearch(main, "resume")
        let r = try row(page, todo)
        XCTAssertEqual(r.detail?.text, "Update Resume before Friday")
        XCTAssertEqual(r.detail?.ranges, [NSRange(location: 7, length: 6)], "case-insensitive highlight")
    }

    // MARK: 日志

    func testALoggedToDoFoundByItsChecklistSaysLogbookAndOpensInTheLogbook() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let todo = try store.create(title: "Prep for the team", notes: "", in: .anytime, after: nil)
        try store.addChecklist(to: todo, titles: ["write the handover doc"], after: nil)
        try store.setStatus([todo], .completed)
        try store.archiveCompleted()
        let main = open(store)

        let page = try continueSearch(main, "handover")
        let r = try row(page, todo)
        XCTAssertTrue(r.result.isLogged)
        XCTAssertEqual(r.detail?.text, "日志 · write the handover doc")
        XCTAssertEqual(r.detail?.ranges, [NSRange(location: 15, length: 8)])

        page.openForTesting(row: page.model.rows.firstIndex { $0.result.id == todo }!)
        XCTAssertEqual(main.currentView, .logbook)
        XCTAssertEqual(main.list.selection, [todo])
    }
}
