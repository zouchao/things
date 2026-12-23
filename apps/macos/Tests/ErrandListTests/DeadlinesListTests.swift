// N17：「有截止日期」（Things 的 Deadlines，docs/things-reference/deadlines-list-mac-user.png）。标题前红色旗标；
// 顶上照常是标签筛选条；按截止日分组，标题是普通的粗体小标题（「Today」「Tomorrow」「April」，不是计划页的大日期）；
// 行是任务（复选框）和项目（进度饼），标题下灰色的所属项目或领域，右边是截止日：到期红旗红字「今天」，
// 其余灰旗灰字「还剩 N 天」。真实核心 + 真实 NSTableView，不需要屏幕。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class DeadlinesListTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    /// 2026-12-18，周五。
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private struct World {
        let store: CoreTaskStore
        let late: TaskID
        let due: TaskID
        let tomorrow: TaskID
        let monday: TaskID
        let april: TaskID
        let launch: String
        let step: TaskID
    }

    /// 已过期「交税」、今天「回信」、明天「订票」（在项目「发布」里）、周一「复盘」、4 月的项目「发布」。
    private func world() throws -> World {
        let store = try CoreTaskStore.inMemory(today: d)
        let launch = try store.createProject("发布")
        let step = try store.create(title: "订票", notes: "", in: .project(launch), after: nil)
        let late = try store.create(title: "交税", notes: "", in: .anytime, after: nil)
        let due = try store.create(title: "回信", notes: "", in: .anytime, after: late)
        let monday = try store.create(title: "复盘", notes: "", in: .anytime, after: due)
        let april = try store.create(title: "续签", notes: "", in: .anytime, after: monday)
        try store.setDeadline([late], d.adding(days: -2))
        try store.setDeadline([due], d)
        try store.setDeadline([step], d.adding(days: 1))
        try store.setDeadline([monday], d.adding(days: 3))
        try store.setDeadline([april], LocalDay(year: 2027, month: 4, day: 2))
        try store.setDeadline([launch], LocalDay(year: 2027, month: 4, day: 20))
        return World(store: store, late: late, due: due, tomorrow: step, monday: monday, april: april,
                     launch: launch, step: step)
    }

    private func controller(_ store: TaskStore) -> TaskListController {
        let c = TaskListController(store: store, view: .deadlines)
        c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 900)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    private func outline(_ c: TaskListController) -> [String] {
        c.modelForTesting.rows.map { $0.kind == .header ? "#\($0.title)" : $0.title }
    }

    private func cell(_ c: TaskListController, _ id: String) throws -> TaskCellView {
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == id }, "row \(id)")
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        cell.frame.size = NSSize(width: 700, height: c.tableForTesting.rect(ofRow: row).height)
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    // MARK: 数据

    func testTheStoreMapsOverdueDayMonthAndYearSections() throws {
        let w = try world()
        let far = try w.store.create(title: "护照", notes: "", in: .anytime, after: nil)
        try w.store.setDeadline([far], LocalDay(year: 2028, month: 6, day: 1))
        let result = try w.store.query(.deadlines)
        XCTAssertEqual(result.sections.map(\.kind), [
            .overdue, .day(d), .day(d.adding(days: 1)), .day(d.adding(days: 3)),
            .month(LocalDay(year: 2027, month: 4, day: 1)), .year(LocalDay(year: 2028, month: 1, day: 1)),
        ])
        XCTAssertEqual(result.sections[4].rows.map(\.id), [w.april, w.launch])
        XCTAssertTrue(try XCTUnwrap(result.rows.first { $0.id == w.launch }).isProject)
    }

    func testTheKeyRoundTripsAndTheListIsReadOnly() {
        XCTAssertEqual(ViewID.deadlines.description, "deadlines")
        XCTAssertEqual(ViewID(key: "deadlines"), .deadlines)
        XCTAssertFalse(ViewID.deadlines.allowsCreate)
        XCTAssertFalse(ViewID.deadlines.allowsManualOrder)
        XCTAssertNil(MoveDestination(.deadlines), "not a drop target in the sidebar")
        XCTAssertEqual(ListIcon(.deadlines), .deadlines)
        XCTAssertEqual(ListIcon.deadlines.color(in: .content), Theme.deadlineIcon, "the red flag (Things' title)")
    }

    func testThePageHasATagFilter() throws {
        let w = try world()
        let video = try w.store.createTag("Video", on: [w.due])
        let page = try w.store.page(.deadlines, filter: ListFilter())
        XCTAssertEqual(page.tags, [video])
        let filtered = try w.store.page(.deadlines, filter: ListFilter(tag: video))
        XCTAssertEqual(filtered.result.rows.map(\.id), [w.due])
        let c = controller(w.store)
        XCTAssertEqual(c.header.tags.map(\.id), [video], "the bar above the list lists the tags in use")
        c.setTagFilter(video)
        XCTAssertEqual(outline(c), ["#今天", "回信"])
    }

    // MARK: 行和标题

    func testHeadersArePlainTitlesInDeadlineOrder() throws {
        let w = try world()
        let c = controller(w.store)
        XCTAssertEqual(outline(c), [
            "#已过期", "交税", "#今天", "回信", "#明天", "订票", "#周一", "复盘", "#2027年4月", "续签", "发布",
        ])
        for (n, row) in c.modelForTesting.rows.enumerated() where row.kind == .header {
            let header = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: n, makeIfNecessary: true) as? SectionHeaderView)
            guard case .plain = header.style else { return XCTFail("\(row.title) is \(header.style)") }
        }
    }

    func testEnglishTitlesSpellOutWeekdaysAndMonths() {
        L10n.current = Localizer(languages: ["en"])
        let title = { RowFormat.deadlinesTitle(of: $0, today: self.d) }
        XCTAssertEqual(title(.overdue), "Overdue")
        XCTAssertEqual(title(.day(d)), "Today")
        XCTAssertEqual(title(.day(d.adding(days: 1))), "Tomorrow")
        XCTAssertEqual(title(.day(d.adding(days: 3))), "Monday")
        XCTAssertEqual(title(.month(LocalDay(year: 2026, month: 12, day: 1))), "December")
        XCTAssertEqual(title(.month(LocalDay(year: 2027, month: 4, day: 1))), "April 2027")
        XCTAssertEqual(title(.year(LocalDay(year: 2028, month: 1, day: 1))), "2028")
        XCTAssertEqual(RowFormat.deadlineCountdown(d, today: d), RowFormat.Deadline(text: "today", isDue: true))
        XCTAssertEqual(RowFormat.deadlineCountdown(d.adding(days: 1), today: d).text, "1 day left")
        XCTAssertEqual(RowFormat.deadlineCountdown(d.adding(days: -3), today: d), RowFormat.Deadline(text: "3 days overdue", isDue: true))
    }

    func testRowsShowTheContainerUnderTheTitleAndTheDeadlineOnTheRight() throws {
        let w = try world()
        let c = controller(w.store)
        let rows = c.modelForTesting.rows
        XCTAssertEqual(rows.first { $0.id == w.step }?.containerTitle, "发布", "the project in grey under the title")
        XCTAssertNil(rows.first { $0.id == w.due }?.containerTitle)
        XCTAssertEqual(rows.first { $0.id == w.late }?.deadline, RowFormat.Deadline(text: "已过期 2 天", isDue: true))
        XCTAssertEqual(rows.first { $0.id == w.due }?.deadline, RowFormat.Deadline(text: "今天", isDue: true))
        XCTAssertEqual(rows.first { $0.id == w.step }?.deadline, RowFormat.Deadline(text: "还剩 1 天", isDue: false))
        XCTAssertEqual(rows.first { $0.id == w.april }?.deadline, RowFormat.Deadline(text: "还剩 105 天", isDue: false))
        XCTAssertTrue(rows.first { $0.id == w.due }?.showsTodayStar == true, "due today is in Today: the star")

        let due = try cell(c, w.due)
        XCTAssertEqual(due.deadlineLabel.stringValue, "今天")
        XCTAssertEqual(due.deadlineLabel.textColor, Theme.deadlineText)
        XCTAssertEqual(due.deadlineFlag.contentTintColor, Theme.deadlineIcon)
        let later = try cell(c, w.step)
        XCTAssertEqual(later.deadlineLabel.textColor, Theme.fg2)
        XCTAssertEqual(later.deadlineFlag.contentTintColor, Theme.fg2, "a deadline still ahead has a grey flag")
        XCTAssertFalse(later.containerLabel.isHidden)
        let project = try cell(c, w.launch)
        XCTAssertFalse(project.projectPie.isHiddenOrHasHiddenAncestor, "projects are rows with their pie")
    }

    func testOtherListsKeepTheirDeadlineText() throws {
        let w = try world()
        let c = TaskListController(store: w.store, view: .anytime)
        c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 900)
        XCTAssertEqual(c.modelForTesting.rows.first { $0.id == w.due }?.deadline, RowFormat.deadline(d, today: d))
    }

    func testTheListFollowsStoreChanges() throws {
        let w = try world()
        let c = controller(w.store)
        let fresh = try w.store.create(title: "新的", notes: "", in: .anytime, after: nil)
        XCTAssertFalse(outline(c).contains("新的"))
        try w.store.setDeadline([fresh], d.adding(days: 1))
        XCTAssertEqual(outline(c).prefix(7), ["#已过期", "交税", "#今天", "回信", "#明天", "订票", "新的"])
        try w.store.setDeadline([fresh], nil)
        XCTAssertFalse(outline(c).contains("新的"))
    }
}
