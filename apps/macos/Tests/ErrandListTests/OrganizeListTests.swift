// C3 的列表：顶部标签筛选、隐藏以后的项、清单进度「2/5」、清单的粘贴、分组标题的整组拖动与操作、
// 已归档的分组一栏、只读的标签视图。在真实 NSTableView 上测，不需要屏幕。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class OrganizeListTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func controller(_ store: CoreTaskStore, _ view: ViewID) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        c.view.frame = NSRect(x: 0, y: 0, width: 480, height: 600)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    private func titles(_ c: TaskListController) -> [String] {
        c.modelForTesting.rows.map { $0.kind == .header ? "#\($0.title)" : $0.title }
    }

    func testRowShowsChecklistProgressAndTagNames() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "打包", notes: "", in: .anytime, after: nil)
        let tag = try store.createTag("出行")
        try store.editTags([t], add: [tag], remove: [])
        try store.addChecklist(to: t, titles: ["a", "b", "c", "d", "e"], after: nil)
        let items = try store.checklist(of: t)
        try store.toggleChecklist(items[0].id)
        try store.toggleChecklist(items[1].id)
        let c = controller(store, .anytime)
        let row = try XCTUnwrap(c.modelForTesting.taskRows.first)
        XCTAssertEqual(row.checklistText, "2/5")
        XCTAssertEqual(row.tagTitles, ["出行"])
    }

    func testTagFilterBarFiltersTheListAndClearsWithEsc() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let work = try store.createTag("工作")
        let p = try store.createProject("p")
        let a = try store.create(title: "A", notes: "", in: .project(p), after: nil)
        _ = try store.create(title: "B", notes: "", in: .project(p), after: nil)
        try store.editTags([a], add: [work], remove: [])
        let c = controller(store, .project(p))
        XCTAssertEqual(c.header.tags.map(\.title), ["工作"], "the bar lists tags on this page")
        c.setTagFilter(work)
        XCTAssertEqual(titles(c), ["A"])
        XCTAssertEqual(c.header.selectedTags, [work])
        c.setTagFilter(nil)
        XCTAssertEqual(titles(c), ["A", "B"])
    }

    func testHeadingDragMovesTheWholeGroupAndKeepsItsOrder() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("p")
        let h1 = try store.createHeading("一", in: p)
        let h2 = try store.createHeading("二", in: p)
        let a = try store.create(title: "a", notes: "", in: .heading(h1), after: nil)
        _ = try store.create(title: "b", notes: "", in: .heading(h1), after: a)
        _ = try store.create(title: "c", notes: "", in: .heading(h2), after: nil)
        let c = controller(store, .project(p))
        XCTAssertEqual(titles(c), ["#一", "a", "b", "#二", "c"])
        // 把「一」整组拖到末尾（放在最后一行之后）。
        XCTAssertTrue(c.dropHeading(h1, atRow: c.modelForTesting.rows.count))
        XCTAssertEqual(titles(c), ["#二", "c", "#一", "a", "b"], "group moves with its tasks, order inside kept")
        // 键盘等价：上移一组（ui-design §9 第 3 条）。
        c.nudgeHeading(h1, by: -1)
        XCTAssertEqual(titles(c), ["#一", "a", "b", "#二", "c"])
        try store.undo()
        XCTAssertEqual(try store.headings(in: p).map(\.title), ["二", "一"], "each move is one undo step")
    }

    /// N76：撤销、重做分组标题的改动，打开着的项目页靠变更通知自己更新（不调 `reloadPage`）。
    /// 分组标题不是任务，通知里没有这一页的任务 ID，只能靠核心带上所在的项目。
    func testUndoingHeadingChangesUpdatesTheOpenProjectPage() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("p")
        let h1 = try store.createHeading("一", in: p)
        let h2 = try store.createHeading("二", in: p)
        _ = try store.create(title: "a", notes: "", in: .heading(h1), after: nil)
        let b = try store.create(title: "b", notes: "", in: .heading(h2), after: nil)
        try store.setStatus([b], .completed)
        let c = controller(store, .project(p))
        let original = ["#一", "a", "#二", "b"]
        XCTAssertEqual(titles(c), original)

        func check(_ what: String, _ changed: [String], _ edit: () throws -> Void) throws {
            try edit()
            XCTAssertEqual(titles(c), changed, what)
            try store.undo()
            XCTAssertEqual(titles(c), original, "undo \(what)")
            try store.redo()
            XCTAssertEqual(titles(c), changed, "redo \(what)")
            try store.undo()
            XCTAssertEqual(titles(c), original, "undo \(what) again")
        }
        try check("move", ["#二", "b", "#一", "a"]) {
            XCTAssertTrue(c.dropHeading(h1, atRow: c.modelForTesting.rows.count))
        }
        try check("rename", ["#壹", "a", "#二", "b"]) { try store.renameHeading(h1, to: "壹") }
        try check("archive", ["#一", "a"]) { try store.archiveHeading(h2, remaining: nil) }
    }

    func testArchivedHeadingsSectionShowsCountsAndRestores() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("p")
        let h = try store.createHeading("完成的阶段", in: p)
        let a = try store.create(title: "a", notes: "", in: .heading(h), after: nil)
        try store.setStatus([a], .completed)
        let c = controller(store, .project(p))
        XCTAssertEqual(c.headingActions(h).map(\.id), ["todo.create", "heading.rename", "heading.move", "heading.archive",
                                                     "heading.convert"])
        XCTAssertTrue(c.headingShowsArchiveButton(h), "all closed: archive button stays visible")
        try store.archiveHeading(h, remaining: nil)
        c.reloadPage()
        XCTAssertEqual(titles(c), [])
        XCTAssertEqual(c.header.archivedHeadings.map(\.title), ["完成的阶段 · 1 项"])
        c.restoreArchivedHeading(h)
        XCTAssertEqual(titles(c), ["#完成的阶段", "a"])
    }

    func testTagViewIsReadOnly() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let tag = try store.createTag("急")
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        try store.editTags([a], add: [tag], remove: [])
        let c = controller(store, .tag(tag))
        XCTAssertEqual(titles(c), ["A"])
        XCTAssertFalse(ViewID.tag(tag).allowsCreate)
        XCTAssertFalse(ViewID.tag(tag).allowsManualOrder)
    }

    func testPastingAListIntoTheNotesMakesChecklistItemsAsOneUndoStep() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "买菜", notes: "", in: .anytime, after: nil)
        let c = controller(store, .anytime)
        c.expandCard(t)
        XCTAssertTrue(c.paste("- 牛奶\n- 鸡蛋", into: .notes), "list markers become checklist items")
        XCTAssertFalse(c.paste("第一段\n第二段", into: .notes), "plain lines are pasted as text")
        XCTAssertEqual(try store.checklist(of: t).map(\.title), ["牛奶", "鸡蛋"])
        XCTAssertEqual(try store.task(t).notes, "")
        XCTAssertEqual(store.history.undoCommandID, "checklist.add")
        XCTAssertEqual(c.cardChecklist.map(\.title), ["牛奶", "鸡蛋"], "the open card shows them")
        try store.undo()
        XCTAssertTrue(try store.checklist(of: t).isEmpty)
    }

    /// 审查发现的数据错误：收起 T 的卡片再新建，新卡片里不能还是 T 的清单（高度、单元格都指向 T 的清单项，
    /// 在新卡片里勾选会勾到 T）。展开哪一行，清单就跟着哪一行；收起后清空。
    func testANewCardDoesNotCarryThePreviousCardsChecklist() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "打包", notes: "", in: .anytime, after: nil)
        let other = try store.create(title: "空的", notes: "", in: .anytime, after: t)
        try store.addChecklist(to: t, titles: ["a", "b", "c"], after: nil)
        let c = controller(store, .anytime)

        c.expandCard(t)
        XCTAssertEqual(c.cardChecklist.map(\.title), ["a", "b", "c"])
        XCTAssertEqual(c.modelForTesting.expandedChecklistRows, 3)

        c.collapseCard()
        XCTAssertEqual(c.cardChecklist, [], "collapsing clears the card's checklist")
        XCTAssertNotEqual(c.modelForTesting.expandedChecklistRows, 3)

        c.createTask()
        let pending = try XCTUnwrap(c.modelForTesting.expandedID)
        XCTAssertTrue(TaskListModel.isPendingID(pending))
        XCTAssertEqual(c.cardChecklist, [], "the new card starts without a checklist")
        // 新卡片没有清单项：不显示清单、不留它的高度（右下角是清单图标，Things 一样）。
        XCTAssertNil(c.modelForTesting.expandedChecklistRows, "no checklist until it has items or is asked for")
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == pending })
        XCTAssertEqual(c.modelForTesting.height(ofRowAt: row), TaskListModel.expandedHeight)
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        XCTAssertEqual(cell.checklistRows.map(\.id), [], "no cells pointing at T's items")
        // 在新卡片里点一下清单（假如还有残留的单元格）也不能改到 T。
        for r in cell.checklistRows { cell.onChecklistToggle?(r.id) }
        XCTAssertEqual(try store.checklist(of: t).map(\.isDone), [false, false, false], "T's checklist untouched")

        // 别的任务的卡片显示它自己的（空）清单；选中别的行收起卡片也清空。
        c.collapseCard()
        c.expandCard(other)
        XCTAssertEqual(c.cardChecklist, [])
        XCTAssertNil(c.modelForTesting.expandedChecklistRows)
        c.expandCard(t)
        XCTAssertEqual(c.cardChecklist.count, 3)
        c.selectIDs([other])
        XCTAssertNil(c.modelForTesting.expandedID)
        XCTAssertEqual(c.cardChecklist, [], "selecting another row collapses and clears")
    }

    // MARK: 分组标题下新建、拖进分组（G2）

    private func headerRow(_ c: TaskListController, _ heading: String) throws -> Int {
        try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.kind == .header && $0.id == "header:heading:\(heading)" })
    }

    private func headingRows(_ store: CoreTaskStore, _ p: String) throws -> [[String]] {
        try store.query(.project(p)).sections.map { $0.rows.map(\.title) }
    }

    /// Things：选中分组标题按 ⌘N，新任务放在这个分组的最前面；分组还没有任务也一样。
    func testNewToDoWithAHeadingSelectedGoesFirstInThatHeading() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("p")
        let h1 = try store.createHeading("一", in: p)
        let h2 = try store.createHeading("二", in: p)
        _ = try store.create(title: "a", notes: "", in: .heading(h1), after: nil)
        let c = controller(store, .project(p))

        let empty = try headerRow(c, h2)
        XCTAssertTrue(c.tableView(c.tableForTesting, shouldSelectRow: empty), "a heading row can be selected")
        c.tableForTesting.selectRowIndexes([empty], byExtendingSelection: false)
        XCTAssertEqual(c.selectedHeading, h2)
        c.createTask()
        let pending = try XCTUnwrap(c.modelForTesting.expandedID)
        XCTAssertEqual(c.modelForTesting.rows.firstIndex { $0.id == pending }, empty + 1, "right under the heading")
        XCTAssertEqual(c.modelForTesting.rows[empty + 1].section, c.modelForTesting.rows[empty].section)
        c.updateDraftForApp(title: "擦窗")
        c.collapseCard()
        XCTAssertEqual(try headingRows(store, p), [[], ["a"], ["擦窗"]])

        let top = try headerRow(c, h1)
        c.tableForTesting.selectRowIndexes([top], byExtendingSelection: false)
        c.createTask()
        c.updateDraftForApp(title: "买胶带")
        c.collapseCard()
        XCTAssertEqual(try headingRows(store, p), [[], ["买胶带", "a"], ["擦窗"]], "first in the heading, above its to-dos")
        XCTAssertEqual(titles(c), ["#一", "买胶带", "a", "#二", "擦窗"])
        try store.undo()
        XCTAssertEqual(try headingRows(store, p), [[], ["a"], ["擦窗"]], "one undo step")
    }

    /// 分组标题的 ··· 菜单第一项是「新建任务」（Things 一样）。
    func testHeadingMenuNewToDoAddsAtTheTopOfTheHeading() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("p")
        let h = try store.createHeading("打包", in: p)
        _ = try store.create(title: "装箱", notes: "", in: .heading(h), after: nil)
        let c = controller(store, .project(p))
        let header = try headerRow(c, h)
        let view = c.tableView(c.tableForTesting, viewFor: nil, row: header)
        XCTAssertTrue(view is HeadingHeaderView, "project headings use the heading header with its ··· menu")
        XCTAssertEqual(c.headingActions(h).first, HeadingAction(id: "todo.create", title: "新建任务"))
        c.performHeadingAction("todo.create", on: h)
        let pending = try XCTUnwrap(c.modelForTesting.expandedID)
        XCTAssertEqual(c.modelForTesting.rows.firstIndex { $0.id == pending }, header + 1)
        c.updateDraftForApp(title: "买胶带")
        c.collapseCard()
        XCTAssertEqual(try headingRows(store, p), [[], ["买胶带", "装箱"]])
    }

    /// 拖到还没有任务的分组标题上：任务进这个分组；拖回顶部离开分组。
    func testDroppingOntoAnEmptyHeadingMovesTheToDoIntoIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("p")
        let a = try store.create(title: "a", notes: "", in: .project(p), after: nil)
        _ = try store.create(title: "b", notes: "", in: .project(p), after: a)
        let h = try store.createHeading("空的", in: p)
        let c = controller(store, .project(p))
        let header = try headerRow(c, h)
        let pasteboard = NSPasteboard(name: .init("errand.test.\(UUID())"))
        pasteboard.clearContents()
        let from = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == a })
        pasteboard.writeObjects([try XCTUnwrap(c.tableView(c.tableForTesting, pasteboardWriterForRow: from))])
        XCTAssertEqual(c.tableView(c.tableForTesting, validateDrop: FakeDrag(pasteboard), proposedRow: header,
                                   proposedDropOperation: .on), .move)
        XCTAssertTrue(c.tableView(c.tableForTesting, acceptDrop: FakeDrag(pasteboard), row: header + 1, dropOperation: .above))
        XCTAssertEqual(try store.task(a).headingID, h)
        XCTAssertEqual(try headingRows(store, p), [["b"], ["a"]])
        XCTAssertEqual(titles(c), ["b", "#空的", "a"])
        XCTAssertTrue(c.tableView(c.tableForTesting, acceptDrop: FakeDrag(pasteboard), row: 0, dropOperation: .above))
        XCTAssertNil(try store.task(a).headingID, "dropped back among the loose to-dos: out of the heading")
        XCTAssertEqual(try headingRows(store, p), [["a", "b"], []])
    }
}
