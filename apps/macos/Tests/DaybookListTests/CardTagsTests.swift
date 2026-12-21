// H1 用户报告：「编辑状态下看不到选了哪些标签」。列表行上有标签胶囊（E1），打开的卡片里没有。Things 的卡片：
// - 已打的标签是一行灰色描边的胶囊，在备注、清单下面，日期行上面（when-picker-flow.jpg 第 6 帧）；
// - 点胶囊（那一行）打开标签编辑；有标签时右下角不再放标签图标（和日期、截止日一样，设置了就不放图标）；
// - 标签改了，打开的卡片马上跟着变，不用收起再展开。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookList

@MainActor
final class CardTagsTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func controller(_ store: CoreTaskStore) -> TaskListController {
        let c = TaskListController(store: store, view: .anytime)
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    private func card(_ c: TaskListController, _ id: TaskID) throws -> TaskCellView {
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == id })
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        cell.frame.size.height = c.tableForTesting.rect(ofRow: row).height
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    private func height(_ c: TaskListController, _ id: TaskID) -> CGFloat {
        c.tableForTesting.rect(ofRow: c.modelForTesting.rows.firstIndex { $0.id == id }!).height
    }

    /// 两个任务：一个打了「家」「跑腿」，一个没有标签。
    private func tagged() throws -> (CoreTaskStore, TaskID, TaskID) {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "买菜", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "学习英语", notes: "", in: .anytime, after: a)
        let home = try store.createTag("家")
        let errand = try store.createTag("跑腿")
        try store.editTags([a], add: [home, errand], remove: [])
        return (store, a, b)
    }

    func testTheCardShowsItsTagsAsPillsAndNoTagIcon() throws {
        let (store, a, b) = try tagged()
        let c = controller(store)
        c.expandCard(a)
        let cell = try card(c, a)
        XCTAssertFalse(cell.cardTagRow.isHiddenOrHasHiddenAncestor, "the tags have their own row in the card")
        XCTAssertEqual(cell.cardTagRow.titles, ["家", "跑腿"])
        XCTAssertEqual(cell.cardTagRow.pills.count, 2, "one pill per tag")
        XCTAssertTrue(cell.addTagsButton.isHidden, "the pill row is the way in: no tag icon at the bottom right")
        XCTAssertEqual(cell.cardTagRow.accessibilityLabel(), "标签：家、跑腿")

        c.expandCard(b)
        let plain = try card(c, b)
        XCTAssertTrue(plain.cardTagRow.isHidden, "no tags: no tag row")
        XCTAssertFalse(plain.addTagsButton.isHidden, "no tags: the tag icon")
    }

    func testTheTagRowSitsBetweenTheNotesAndTheDatesInsideTheCard() throws {
        let (store, a, _) = try tagged()
        try store.setDeadline([a], LocalDay(year: 2026, month: 12, day: 24))
        try store.addChecklist(to: a, titles: ["鸡蛋"], after: nil)
        let c = controller(store)
        c.expandCard(a)
        let cell = try card(c, a)
        let tags = cell.cardTagRow.convert(cell.cardTagRow.bounds, to: cell)
        let checklist = cell.checklistStack.convert(cell.checklistStack.bounds, to: cell)
        let deadline = cell.deadlineRow.convert(cell.deadlineRow.bounds, to: cell)
        XCTAssertTrue(cell.card.frame.contains(tags), "\(tags) inside the card \(cell.card.frame)")
        // 单元格不翻转：y 越大越靠上。
        XCTAssertLessThanOrEqual(tags.maxY, checklist.minY, "below the checklist")
        XCTAssertGreaterThanOrEqual(tags.minY, deadline.maxY, "above the deadline row")
        XCTAssertEqual(abs(tags.minX - deadline.minX), 0, accuracy: 2, "lined up with the date rows")
    }

    func testTheCardGrowsByOneTagRowAndFollowsTagChangesWithoutClosing() throws {
        let (store, a, _) = try tagged()
        let plain = try store.create(title: "空", notes: "", in: .anytime, after: nil)
        let c = controller(store)
        c.expandCard(plain)
        let without = height(c, plain)
        c.expandCard(a)
        XCTAssertEqual(height(c, a) - without, TaskListModel.tagRowHeight + TaskListModel.dateRowSpacing, accuracy: 0.5,
                       "the card is one tag row taller")

        // 在标签编辑里去掉全部标签：卡片还开着，标签行没了，图标回来了，卡片变回原来的高度。
        let ids = try store.task(a).tagIDs
        try store.editTags([a], add: [], remove: ids)
        XCTAssertEqual(c.modelForTesting.expandedID, a, "the card stays open")
        let after = try card(c, a)
        XCTAssertTrue(after.cardTagRow.isHidden)
        XCTAssertFalse(after.addTagsButton.isHidden)
        XCTAssertEqual(height(c, a), without, accuracy: 0.5)

        // 再加一个：马上出现。
        try store.editTags([a], add: [ids[0]], remove: [])
        let again = try card(c, a)
        XCTAssertEqual(again.cardTagRow.titles, ["家"])
        XCTAssertTrue(again.addTagsButton.isHidden)
        XCTAssertEqual(height(c, a) - without, TaskListModel.tagRowHeight + TaskListModel.dateRowSpacing, accuracy: 0.5)
    }

    func testClickingThePillsOpensTheTagEditorAnchoredToThem() throws {
        let (store, a, _) = try tagged()
        let c = controller(store)
        var requested: [String] = []
        var anchor: NSRect?
        var source: NSView?
        c.onRequestCommand = { command in
            requested.append(command)
            source = c.lastCommandSource?.view
            anchor = c.anchorRect(for: command)?.1
        }
        c.expandCard(a)
        let cell = try card(c, a)
        cell.cardTagRow.performClick(nil)
        XCTAssertEqual(requested, ["tags.edit"], "the same command as ⇧⌘T")
        XCTAssertTrue(source === cell.cardTagRow, "the click comes from the pill row")
        XCTAssertEqual(anchor, cell.cardTagRow.convert(cell.cardTagRow.bounds, to: c.tableForTesting), "hangs below the pill row")

        // 从键盘（⇧⌘T）对打开的卡片：也挂在标签行上。
        c.selectIDs([a])
        let keyAnchor = try XCTUnwrap(c.anchorRect(for: "tags.edit"))
        XCTAssertTrue(keyAnchor.0 === c.tableForTesting)
        XCTAssertEqual(keyAnchor.1, cell.cardTagRow.convert(cell.cardTagRow.bounds, to: c.tableForTesting))
    }

    func testTabGoesThroughThePillRowInsteadOfTheTagIcon() throws {
        let (store, a, _) = try tagged()
        try store.setDeadline([a], LocalDay(year: 2026, month: 12, day: 24))
        let c = controller(store)
        c.expandCard(a)
        let cell = try card(c, a)
        let tab = cell.cardTagRow as NSView
        XCTAssertTrue(cell.cardTabOrder.contains { $0 === tab }, "the tag row is in the tab order")
        XCTAssertFalse(cell.cardTabOrder.contains { $0 === cell.addTagsButton }, "the hidden icon is not")
        let i = try XCTUnwrap(cell.cardTabOrder.firstIndex { $0 === tab })
        let notes = try XCTUnwrap(cell.cardTabOrder.firstIndex { $0 === cell.notesView })
        let deadline = try XCTUnwrap(cell.cardTabOrder.firstIndex { $0 === cell.deadlineRow.button })
        XCTAssertTrue(notes < i && i < deadline, "after the notes, before the date rows (the order they are drawn)")
    }
}
