// B3 新增的列表模型规则：分组、键盘移动与拖拽等价、编辑草稿只提交一次、多选收起卡片。

import ErrandStore
import ErrandCommands
import XCTest
@testable import ErrandList

final class TaskListModelSectionTests: XCTestCase {
    // 断言里的读屏和标题文案是中文：固定界面语言。
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    /// 今天视图：A、B 在普通组，E 在今晚。
    private func todayModel() -> TaskListModel {
        TaskListModel(result: ViewResult(view: .today, title: "今天", sections: [
            TaskSection(kind: .plain, rows: [TaskRow(id: "A", title: "A"), TaskRow(id: "B", title: "B")]),
            TaskSection(kind: .evening, rows: [TaskRow(id: "E", title: "E")]),
        ]), today: d)
    }

    func testSectionsBecomeHeaderRowsExceptThePlainOne() {
        let m = todayModel()
        XCTAssertEqual(m.rows.map(\.id), ["A", "B", "header:evening", "E"])
        XCTAssertEqual(m.rows[2].kind, .header)
        XCTAssertEqual(m.rows[2].title, "今晚")
        XCTAssertEqual(m.rows[3].section, .evening)
        XCTAssertEqual(m.height(ofRowAt: 2), TaskListModel.headerHeight + TaskListModel.eveningGap)
    }

    func testDroppingBelowTheEveningHeaderMovesIntoEvening() {
        var m = todayModel()
        let result = m.move(ids: ["A"], toIndex: 3)
        XCTAssertEqual(m.rows.map(\.id), ["B", "header:evening", "A", "E"])
        XCTAssertEqual(result, MoveResult(ids: ["A"], before: "E", after: nil, section: .evening))
    }

    func testDroppingAboveTheEveningHeaderMovesToTheEndOfThePlainGroup() {
        var m = todayModel()
        let result = m.move(ids: ["E"], toIndex: 2)
        XCTAssertEqual(m.rows.map(\.id), ["A", "B", "E", "header:evening"])
        XCTAssertEqual(result, MoveResult(ids: ["E"], before: nil, after: "B", section: .plain))
    }

    func testHeadersAreNeverMoved() {
        var m = todayModel()
        let result = m.move(ids: ["header:evening", "B"], toIndex: 0)
        XCTAssertEqual(result.ids, ["B"])
        XCTAssertEqual(m.rows.map(\.id), ["B", "A", "header:evening", "E"])
    }

    func testDropAboveTheFirstHeaderLandsInTheFirstSection() {
        var m = TaskListModel(result: ViewResult(view: .upcoming, title: "计划", sections: [
            TaskSection(kind: .day(d.adding(days: 1)), rows: [TaskRow(id: "A", title: "A")]),
            TaskSection(kind: .day(d.adding(days: 2)), rows: [TaskRow(id: "B", title: "B")]),
        ]), today: d)
        let result = m.move(ids: ["B"], toIndex: 0)
        XCTAssertEqual(result.section, .day(d.adding(days: 1)))
        XCTAssertEqual(m.rows.first?.kind, .header)
    }

    // MARK: 键盘移动 = 拖拽（UI06、UX11）

    func testCommandUpIsTheSameAsDraggingAboveTheRowAbove() {
        var dragged = todayModel()
        let drag = dragged.move(ids: ["B"], toIndex: 0)
        var keyed = todayModel()
        let key = keyed.nudge(["B"], by: -1)
        XCTAssertEqual(key, drag)
        XCTAssertEqual(keyed.rows, dragged.rows)
    }

    func testCommandDownCrossesIntoTheNextSectionLikeADrop() {
        var keyed = todayModel()
        let key = keyed.nudge(["B"], by: 1)
        var dragged = todayModel()
        let drag = dragged.move(ids: ["B"], toIndex: 3)
        XCTAssertEqual(key, drag)
        XCTAssertEqual(key?.section, .evening)
        XCTAssertEqual(keyed.rows.map(\.id), ["A", "header:evening", "B", "E"])
    }

    func testCommandUpCrossesBackAboveTheHeader() {
        var m = todayModel()
        let result = m.nudge(["E"], by: -1)
        XCTAssertEqual(result, MoveResult(ids: ["E"], before: nil, after: "B", section: .plain))
    }

    func testNudgeAtTheEdgesDoesNothing() {
        var m = todayModel()
        XCTAssertNil(m.nudge(["A"], by: -1))
        XCTAssertNil(m.nudge(["E"], by: 1))
        XCTAssertEqual(m.rows.map(\.id), ["A", "B", "header:evening", "E"])
    }

    func testMoveToTopAndBottomStayInTheSection() {
        var m = TaskListModel(rows: ["A", "B", "C"].map { .init(id: $0, title: $0) })
        XCTAssertEqual(m.moveToEdge(["C"], top: true), MoveResult(ids: ["C"], before: "A", after: nil))
        XCTAssertEqual(m.rows.map(\.id), ["C", "A", "B"])
        XCTAssertEqual(m.moveToEdge(["C"], top: false), MoveResult(ids: ["C"], before: nil, after: "B"))
        XCTAssertEqual(m.rows.map(\.id), ["A", "B", "C"])

        var t = todayModel()
        XCTAssertEqual(t.moveToEdge(["A"], top: false)?.section, .plain, "bottom of the plain group, not of the list")
        XCTAssertEqual(t.rows.map(\.id), ["B", "A", "header:evening", "E"])
    }

    func testPositionDescriptionNamesTheGroupAndPlace() {
        var m = todayModel()
        m.nudge(["B"], by: 1)
        XCTAssertEqual(m.positionDescription(of: "B"), "B，今晚第 1 项，共 2 项")
        XCTAssertEqual(m.positionDescription(of: "A"), "A，第 1 项，共 1 项")
    }

    // MARK: 编辑草稿（UX02）

    func testDraftCommitsOnceAndOnlyWhenChanged() {
        var m = todayModel()
        m.expand("A")
        XCTAssertNil(m.saveDraft(), "nothing typed yet")
        m.updateDraft(title: "A2", notes: nil)
        XCTAssertEqual(m.saveDraft(), TaskEdit(id: "A", title: "A2", notes: nil))
        XCTAssertNil(m.saveDraft(), "second save of the same text does nothing")
        XCTAssertNil(m.collapse())
        XCTAssertNil(m.draft)
    }

    func testExpandingAnotherRowFinishesThePreviousDraft() {
        var m = todayModel()
        m.expand("A")
        m.updateDraft(title: nil, notes: "备注")
        XCTAssertEqual(m.expand("B"), TaskEdit(id: "A", title: nil, notes: "备注"))
        XCTAssertEqual(m.draft?.id, "B")
    }

    func testSelectingSeveralRowsCollapsesTheCardAndCommits() {
        var m = todayModel()
        m.select(["A"])
        m.expand("A")
        m.updateDraft(title: "A2", notes: nil)
        XCTAssertNil(m.select(["A"]), "re-selecting the open row keeps editing")
        XCTAssertEqual(m.select(["A", "B"]), TaskEdit(id: "A", title: "A2", notes: nil))
        XCTAssertNil(m.expandedID)
        XCTAssertEqual(m.selectedIDs, ["A", "B"])
    }

    func testRefreshFromStoreKeepsTheDraftAndSelection() {
        var m = todayModel()
        m.select(["B"])
        m.expand("B")
        m.updateDraft(title: "B2", notes: nil)
        m.replace(with: TaskListModel(result: ViewResult(view: .today, title: "今天", sections: [
            TaskSection(kind: .plain, rows: [TaskRow(id: "B", title: "B"), TaskRow(id: "C", title: "C")]),
        ]), today: d))
        XCTAssertEqual(m.rows.map(\.id), ["B", "C"])
        XCTAssertEqual(m.expandedID, "B")
        XCTAssertEqual(m.draft?.title, "B2")
        XCTAssertEqual(m.selectedIDs, ["B"])
        XCTAssertEqual(m.collapse(), TaskEdit(id: "B", title: "B2", notes: nil))
    }

    func testRefreshDropsSelectionOfRowsThatLeftTheList() {
        var m = todayModel()
        m.select(["A", "B"])
        m.replace(with: TaskListModel(result: ViewResult(view: .today, title: "今天", sections: [
            TaskSection(kind: .plain, rows: [TaskRow(id: "B", title: "B")]),
        ]), today: d))
        XCTAssertEqual(m.selectedIDs, ["B"])
    }

    func testHeadersCannotBeExpanded() {
        var m = todayModel()
        m.expand("header:evening")
        XCTAssertNil(m.expandedID)
    }
}

final class RowFormatTests: XCTestCase {
    // 断言里的读屏和标题文案是中文：固定界面语言。
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    /// 同一条规则换成英文资源：文案来自 Localizer，不是写死的中文（B3 §7 第 6 条）。
    func testTextComesFromTheLocalizer() {
        L10n.current = Localizer(languages: ["en"])
        defer { L10n.current = Localizer(languages: ["zh-Hans"]) }
        let d = LocalDay(year: 2026, month: 12, day: 18)
        XCTAssertEqual(RowFormat.deadline(d, today: d).text, "Due today")
        XCTAssertEqual(RowFormat.title(of: .evening, today: d), "This Evening")
        XCTAssertEqual(RowFormat.title(of: .day(d.adding(days: 1)), today: d), "Tomorrow")
    }

    func testEveryListAndSidebarKeyIsInBothLanguages() throws {
        let keys = ["row.untitled", "status.open", "status.completed", "status.canceled", "list.position",
                    "section.evening", "deadline.today", "deadline.overdue", "sidebar.count", "announce.moved",
                    "view.inbox", "view.trash", "move.placeholder", "date.weekday.1", "date.weekday.7"]
        for language in ["en", "zh-Hans"] {
            for key in keys {
                XCTAssertNotNil(Localizer.bundledTables[language]?[key], "\(language) is missing \(key)")
            }
        }
    }


    private let d = LocalDay(year: 2026, month: 12, day: 18) // 周五

    func testDeadlineTextSaysOverdueInWordsNotOnlyColour() {
        XCTAssertEqual(RowFormat.deadline(d.adding(days: -1), today: d), RowFormat.Deadline(text: "已过期 12月17日", isDue: true))
        XCTAssertEqual(RowFormat.deadline(d, today: d), RowFormat.Deadline(text: "今天到期", isDue: true))
        XCTAssertEqual(RowFormat.deadline(d.adding(days: 3), today: d), RowFormat.Deadline(text: "周一", isDue: false))
        XCTAssertEqual(RowFormat.deadline(d.adding(days: 30), today: d), RowFormat.Deadline(text: "1月17日", isDue: false))
    }

    func testSectionTitles() {
        XCTAssertEqual(RowFormat.title(of: .evening, today: d), "今晚")
        XCTAssertEqual(RowFormat.title(of: .day(d.adding(days: 1)), today: d), "明天")
        XCTAssertEqual(RowFormat.title(of: .day(d.adding(days: 2)), today: d), "12月20日 周日")
        XCTAssertEqual(RowFormat.title(of: .month(LocalDay(year: 2027, month: 1, day: 1)), today: d), "2027年1月")
        XCTAssertEqual(RowFormat.title(of: .month(LocalDay(year: 2026, month: 12, day: 1)), today: d), "12月")
    }

    func testStarOnlyOutsideTodayAndProjectNameOnlyInAggregateViews() {
        let row = TaskRow(id: "a", title: "a", container: .project("p"), containerTitle: "搬家", isInToday: true)
        let inAnytime = TaskListModel.Row(row, view: .anytime, today: d)
        XCTAssertTrue(inAnytime.showsTodayStar)
        // 随时、某天按项目分组（F1）：分组标题就是项目名，行里不重复。
        XCTAssertNil(inAnytime.containerTitle)
        XCTAssertEqual(TaskListModel.Row(row, view: .inbox, today: d).containerTitle, "搬家")
        let inToday = TaskListModel.Row(row, view: .today, today: d)
        XCTAssertFalse(inToday.showsTodayStar)
        let inProject = TaskListModel.Row(row, view: .project("p"), today: d)
        XCTAssertNil(inProject.containerTitle)
    }
}

/// 新任务入库时，核心的变更通知可能已经把真实行带进列表，于是同一个任务有占位行和真实行两行。
/// 用户正在编辑的是占位行：要保留它（换成真实 ID），删掉重复的真实行；否则编辑中的单元格被删，
/// 输入被打断，新任务也会排到别处、对不齐。
final class AdoptPendingTests: XCTestCase {
    private func model() -> TaskListModel {
        TaskListModel(rows: [TaskListModel.Row(id: "a", title: "读苏轼传")])
    }

    func testWhenTheRealRowAlreadyArrivedTheEditedRowIsKeptAndTheDuplicateRemoved() {
        var m = model()
        m.insertPending(after: "a")
        let pending = m.expandedID!
        m.updateDraft(title: "买牛奶", notes: nil)
        // 变更通知已经把真实行带进来（排在别处）
        m.replace(with: TaskListModel(rows: [TaskListModel.Row(id: "real", title: "买牛奶"),
                                             TaskListModel.Row(id: "a", title: "读苏轼传")]))
        let pendingIndex = m.rows.firstIndex { $0.id == pending }!
        let duplicateIndex = m.rows.firstIndex { $0.id == "real" }!

        let removed = m.adopt(pending: pending, as: "real")

        XCTAssertEqual(removed, duplicateIndex, "the duplicate real row is the one removed")
        XCTAssertEqual(m.rows.map(\.id), ["a", "real"], "one row for the task, where the user was editing it")
        XCTAssertEqual(m.rows.firstIndex { $0.id == "real" }, pendingIndex > duplicateIndex ? pendingIndex - 1 : pendingIndex)
        XCTAssertEqual(m.expandedID, "real")
        XCTAssertEqual(m.draft?.title, "买牛奶", "the draft carries on")
    }

    func testWhenTheRealRowHasNotArrivedThePendingRowIsRenamedInPlace() {
        var m = model()
        m.insertPending(after: "a")
        let pending = m.expandedID!
        XCTAssertNil(m.adopt(pending: pending, as: "real"), "nothing removed")
        XCTAssertEqual(m.rows.map(\.id), ["a", "real"])
    }
}
