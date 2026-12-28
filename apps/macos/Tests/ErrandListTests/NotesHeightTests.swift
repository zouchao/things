// 用户报告（对照 Things）：一行网址的备注也占满了标题和清单之间的空间（84pt），清单前面一大片空白。
// Things 的备注跟着文字长：空的时候一行（灰色的「备注」），N 行字就 N 行高，最多大约 8 行，再多就滚动。
// 卡片的高度也跟着内容走：标题 + 备注的行 + 清单各行 + 底部一行，输入更多行时变高。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class NotesHeightTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private let line = TaskListModel.notesLineHeight

    private func open(notes: String, items: [String] = ["衣服", "鞋"], width: CGFloat = 600)
        throws -> (TaskListController, TaskID, () throws -> (TaskCellView, NSRect)) {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "Stephen Wolfram自述", notes: notes, in: .anytime, after: nil)
        if !items.isEmpty { try store.addChecklist(to: a, titles: items, after: nil) }
        let c = TaskListController(store: store, view: .anytime)
        c.view.frame = NSRect(x: 0, y: 0, width: width, height: 700)
        c.tableForTesting.layoutSubtreeIfNeeded()
        c.expandCard(a)
        let cell = {
            let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == a })
            let rect = c.tableForTesting.rect(ofRow: row)
            let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
            cell.frame.size = rect.size
            cell.layoutSubtreeIfNeeded()
            // 排版平时在画之前做；不上屏的测试里先排好，文本视图按排出来的高度撑开
            let notes = cell.notesView
            notes.layoutManager?.ensureLayout(for: notes.textContainer!)
            notes.sizeToFit()
            return (cell, rect)
        }
        return (c, a, cell)
    }

    private func frame(_ view: NSView, in cell: TaskCellView) -> NSRect { view.convert(view.bounds, to: cell) }

    func testOneLineOfNotesIsOneLineTallAndTheChecklistStartsRightUnderIt() throws {
        let (_, _, cell) = try open(notes: "https://www.ruanyifeng.com/blog/2011/07/stephen_wolfram.html")
        let (c, rect) = try cell()
        let notes = frame(try XCTUnwrap(c.notesView.enclosingScrollView), in: c)
        XCTAssertEqual(notes.height, line, accuracy: 1, "one line of notes, not the whole gap")
        let stack = frame(c.checklistStack, in: c)
        // 单元格不翻转：y 向上。清单的顶边在备注下面一点（N38：备注的字到第一项上面的线 26）。
        XCTAssertEqual(notes.minY - stack.maxY, 16, accuracy: 1, "the checklist starts right under the notes")
        XCTAssertEqual(stack.height, 2 * TaskListModel.checklistRowHeight, accuracy: 0.5, "two items, no extra new-item row")
        XCTAssertLessThan(rect.height, TaskListModel.expandedHeight + 2 * TaskListModel.checklistRowHeight + 1)
        assertFits(c)
    }

    func testEmptyNotesAreOnePlaceholderLine() throws {
        let (_, _, cell) = try open(notes: "", items: [])
        let (c, rect) = try cell()
        XCTAssertEqual(frame(try XCTUnwrap(c.notesView.enclosingScrollView), in: c).height, line, accuracy: 1)
        XCTAssertEqual(c.notesView.placeholderText, "备注")
        XCTAssertEqual(rect.height, TaskListModel.expandedHeight, accuracy: 0.5, "no checklist: title + one line + the chip row")
        assertFits(c)
    }

    func testTypingThreeMoreLinesGrowsTheRow() throws {
        let (ctrl, _, cell) = try open(notes: "带护照")
        let (c, before) = try cell()
        c.notesView.string = "带护照\n带充电器\n带雨伞\n带钥匙"
        c.textDidChange(Notification(name: NSText.didChangeNotification, object: c.notesView))
        let (after, rect) = try cell()
        XCTAssertEqual(rect.height - before.height, 3 * line, accuracy: 1, "three more lines, three lines taller")
        XCTAssertEqual(frame(try XCTUnwrap(after.notesView.enclosingScrollView), in: after).height, 4 * line, accuracy: 1)
        XCTAssertEqual(ctrl.modelForTesting.draft?.notes, "带护照\n带充电器\n带雨伞\n带钥匙")
        assertFits(after)
    }

    func testLongNotesStopGrowingAtEightLinesAndScroll() throws {
        let text = (1...20).map { "第\($0)行" }.joined(separator: "\n")
        let (_, _, cell) = try open(notes: text)
        let (c, _) = try cell()
        let box = try XCTUnwrap(c.notesView.enclosingScrollView)
        XCTAssertEqual(box.frame.height, CGFloat(TaskListModel.maxNotesLines) * line, accuracy: 1)
        XCTAssertGreaterThan(c.notesView.frame.height, box.frame.height + 10 * line, "the rest scrolls")
        assertFits(c)
    }

    func testANarrowWindowWrapsLongNotesIntoMoreLines() throws {
        let long = String(repeating: "很长的备注文字", count: 12)
        let (wide, _, wideCell) = try open(notes: long, width: 900)
        let (narrow, _, narrowCell) = try open(notes: long, width: 300)
        _ = (wide, narrow)
        XCTAssertGreaterThan(try narrowCell().1.height, try wideCell().1.height, "wrapped lines count")
        let (c, _) = try narrowCell()
        let box = try XCTUnwrap(c.notesView.enclosingScrollView)
        let used = c.notesView.layoutManager!.usedRect(for: c.notesView.textContainer!).height + MarkdownStyle.lineSpacing
        XCTAssertEqual(box.frame.height, used, accuracy: 1, "the box is as tall as the laid-out text")
    }

    func testResizingTheWindowReflowsTheCard() throws {
        let long = String(repeating: "很长的备注文字", count: 12)
        let (ctrl, _, cell) = try open(notes: long, width: 900)
        let wide = try cell().1.height
        ctrl.view.frame.size.width = 300
        ctrl.tableForTesting.layoutSubtreeIfNeeded()
        ctrl.tableForTesting.sizeLastColumnToFit()
        let narrow = try cell().1.height
        XCTAssertGreaterThan(narrow, wide, "narrower table, more lines, taller card")
    }

    /// 卡片正好装下内容（N38 按 Things 的卡片）：标题离卡片顶 21，备注离标题 11，底部一行离卡片底边 17.5。
    private func assertFits(_ c: TaskCellView, file: StaticString = #filePath, line: UInt = #line) {
        let card = frame(c.card, in: c)
        let chip = frame(c.addTagsButton, in: c)
        XCTAssertEqual(chip.minY - card.minY, 17.5, accuracy: 1, "chip row sits at the bottom of the card", file: file, line: line)
        let title = frame(c.titleField, in: c)
        let notes = frame(c.notesView.enclosingScrollView!, in: c)
        XCTAssertEqual(title.minY - notes.maxY, 11, accuracy: 1, "notes right under the title", file: file, line: line)
        XCTAssertEqual(card.maxY - title.maxY, 21, accuracy: 1, "title at the top", file: file, line: line)
    }
}
