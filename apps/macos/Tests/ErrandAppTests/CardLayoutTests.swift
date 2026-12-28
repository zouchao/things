// 用户报告：双击展开后卡片里的内容看不到，也改不了备注、清单、日期。
// 根源：单元格按自动缩放跟着行视图变高，而重载时它已经是目标高度；展开动画让行视图从 32 长到 206，
// 单元格又多长了同样的 174 点，变成 380 —— 比行高出一截，标题和备注被挤出了可见区域。
// 收起时同样的机制把单元格压成 0（之前的空白新行）。单元格的高度必须始终等于它的行。
// 动画只有在屏幕亮着时才跑，所以锁屏时跳过（和 NewTaskUserPathTests 一样）。

import AppKit
import CoreGraphics
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class CardLayoutTests: XCTestCase {
    private var main: MainWindowController?

    override func tearDown() {
        main?.window?.close()
        main = nil
        super.tearDown()
    }

    private func requireAwakeDisplay() throws {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        let locked = (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
        try XCTSkipIf(locked || CGDisplayIsAsleep(CGMainDisplayID()) != 0,
                      "needs an awake, unlocked display: window animations do not run otherwise")
    }

    private func open() throws -> (MainWindowController, CoreTaskStore, TaskID, NSTableView) {
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        _ = try store.create(title: "读苏轼传", notes: "", in: .today, after: nil)
        let a = try store.create(title: "打包行李", notes: "带充电器\n带护照", in: .today, after: nil)
        try store.addChecklist(to: a, titles: ["衣服", "鞋"], after: nil)
        try store.setDeadline([a], LocalDay(year: 2026, month: 12, day: 24))
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        self.main = main
        main.window?.orderFront(nil)
        main.show(.today)
        main.window?.layoutIfNeeded()
        return (main, store, a, try XCTUnwrap(main.list.tableForFocus as? NSTableView))
    }

    /// 等行高动画走完（不再固定睡 0.6 秒）。
    private func settle(_ table: NSTableView) throws { try RunLoopWait.rowsSettled(table) }

    private func assertCellsFillTheirRows(_ table: NSTableView, _ note: String, file: StaticString = #filePath, line: UInt = #line) {
        for r in 0..<table.numberOfRows {
            guard let cell = table.view(atColumn: 0, row: r, makeIfNecessary: false) else { continue }
            XCTAssertEqual(cell.frame.height, table.rect(ofRow: r).height, accuracy: 0.5, "\(note): row \(r)", file: file, line: line)
        }
    }

    func testAnExpandedCardIsExactlyAsTallAsItsRow() throws {
        try requireAwakeDisplay()
        let (main, _, a, table) = try open()
        main.list.expandCard(a)
        try settle(table)
        assertCellsFillTheirRows(table, "after expanding")
    }

    func testTheCardsTitleNotesAndChecklistAreInsideTheVisibleRow() throws {
        try requireAwakeDisplay()
        let (main, _, a, table) = try open()
        main.list.expandCard(a)
        try settle(table)
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == a })
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TaskCellView)
        cell.layoutSubtreeIfNeeded()
        let visible = table.rect(ofRow: row)
        for (name, view) in [("title", cell.titleField as NSView), ("notes", cell.notesView.enclosingScrollView!),
                             ("checklist", cell.checklistStack), ("deadline", cell.deadlineRow)] {
            let inTable = view.convert(view.bounds, to: table)
            XCTAssertTrue(visible.contains(inTable), "\(name) \(inTable) is inside the visible row \(visible)")
        }
        XCTAssertGreaterThanOrEqual(cell.notesView.enclosingScrollView!.frame.height, 17, "notes show at least one line")
    }

    func testExpandCollapseAndExpandAgainKeepCellsTheSizeOfTheirRows() throws {
        try requireAwakeDisplay()
        let (main, _, a, table) = try open()
        main.list.expandCard(a)
        try settle(table)
        main.list.collapseCard()
        try settle(table)
        assertCellsFillTheirRows(table, "after collapsing")
        main.list.expandCard(a)
        try settle(table)
        assertCellsFillTheirRows(table, "after expanding again")
    }

    /// H1：有标签的卡片多一行胶囊，单元格仍和行一样高，标签行在可见的行里。
    func testACardWithTagsIsAsTallAsItsRowAndShowsThePills() throws {
        try requireAwakeDisplay()
        let (main, store, a, table) = try open()
        let home = try store.createTag("家")
        try store.editTags([a], add: [home], remove: [])
        main.list.expandCard(a)
        try settle(table)
        assertCellsFillTheirRows(table, "a card with tags")
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == a })
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TaskCellView)
        cell.layoutSubtreeIfNeeded()
        let tags = cell.cardTagRow.convert(cell.cardTagRow.bounds, to: table)
        XCTAssertTrue(table.rect(ofRow: row).contains(tags), "the tag row \(tags) is inside the visible row")
    }

    /// H3：在卡片里打标签（输入框、加上第一个、胶囊换到第二行）的每一步，单元格都和行一样高，标签行在可见的行里。
    func testWhileEditingTagsInTheCardTheCellStaysAsTallAsItsRow() throws {
        try requireAwakeDisplay()
        let (main, _, a, table) = try open()
        main.list.expandCard(a)
        try settle(table)
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == a })
        func cell() throws -> TaskCellView {
            try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TaskCellView)
        }
        try cell().addTagsButton.performClick(nil)
        try settle(table)
        assertCellsFillTheirRows(table, "the field is open")
        for name in ["家", "一个很长很长的标签名字甲", "一个很长很长的标签名字乙", "一个很长很长的标签名字丙", "一个很长很长的标签名字丁"] {
            let editor = try XCTUnwrap(try cell().tagInput.field.currentEditor() as? NSTextView)
            editor.insertText(name, replacementRange: editor.selectedRange())
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try settle(table)
            assertCellsFillTheirRows(table, "after adding \(name)")
        }
        let c = try cell()
        c.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(c.cardTagRow.lineCount, 2, "the pills wrapped")
        let tags = c.cardTagRow.convert(c.cardTagRow.bounds, to: table)
        XCTAssertTrue(table.rect(ofRow: row).contains(tags), "the tag row \(tags) is inside the visible row")
    }
}
