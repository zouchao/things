// F1：随时、某天按领域和项目分组，计划的日 / 月标题像 Things（docs/things-reference/list-anytime.jpg、
// list-someday.jpg、list-upcoming.jpg）。真实核心 + 真实 NSTableView，不需要屏幕。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class GroupedListTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private struct World {
        let store: RecordingTaskStore
        let family: String
        let rome: String
        let haircut: TaskID
        let plumber: TaskID
        let rome4: [TaskID]
    }

    /// 理发（散项）| 家庭：罗马度假（项目行）、叫水管工 | 罗马度假：四项。
    private func world() throws -> World {
        let store = try RecordingTaskStore.inMemory(today: d)
        let family = try store.createArea("家庭")
        let rome = try store.createProject("罗马度假", area: family)
        let haircut = try store.create(title: "理发", notes: "", in: .anytime, after: nil)
        let plumber = try store.create(title: "叫水管工", notes: "", in: .area(family), after: nil)
        var four: [TaskID] = []
        for title in ["参观斗兽场", "借旅行指南", "订机票", "订酒店"] {
            four.append(try store.create(title: title, notes: "", in: .project(rome), after: four.last))
        }
        return World(store: store, family: family, rome: rome, haircut: haircut, plumber: plumber, rome4: four)
    }

    private func controller(_ store: TaskStore, _ view: ViewID) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 800)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    /// 行的简写：#标题 是分组标题，… 是「显示另外 N 项」。
    private func outline(_ c: TaskListController) -> [String] {
        c.modelForTesting.rows.map {
            switch $0.kind {
            case .header: "#\($0.title)"
            case .more: "…\($0.title)"
            case .notice: "!\($0.title)"
            case .toggle: "~\($0.title)"
            case .logNow: "[\($0.title)]"
            case .task: $0.title
            }
        }
    }

    private func drag(_ c: TaskListController, ids: [TaskID], to row: Int) -> Bool {
        let pasteboard = NSPasteboard(name: .init("errand.test.\(UUID())"))
        pasteboard.clearContents()
        let rows = ids.compactMap { id in c.modelForTesting.rows.firstIndex { $0.id == id } }
        pasteboard.writeObjects(rows.compactMap { c.tableView(c.tableForTesting, pasteboardWriterForRow: $0) })
        return c.tableView(c.tableForTesting, acceptDrop: FakeDrag(pasteboard), row: row, dropOperation: .above)
    }

    // MARK: 分组与「显示另外 N 项」

    func testAnytimeShowsLooseItemsThenEachAreaAndProjectAndFoldsLongProjectGroups() throws {
        let w = try world()
        let c = controller(w.store, .anytime)
        // 项目不在领域组里列一行：它只由自己的分组标题代表（Things 的 list-anytime.jpg）。
        XCTAssertEqual(outline(c), ["理发", "#家庭", "叫水管工",
                                    "#罗马度假", "参观斗兽场", "借旅行指南", "订机票", "…显示另外 1 项"])
        XCTAssertEqual(c.modelForTesting.rows[1].section, .container(.area, id: w.family, title: "家庭"))
        XCTAssertEqual(c.modelForTesting.rows[3].section, .container(.project, id: w.rome, title: "罗马度假"))
        XCTAssertFalse(c.modelForTesting.taskRows.contains { $0.id == w.rome }, "the project is not a row")
    }

    func testRowsInsideAGroupDropTheContainerLineButAggregatedListsKeepIt() throws {
        let w = try world()
        let anytime = controller(w.store, .anytime)
        XCTAssertTrue(anytime.modelForTesting.taskRows.allSatisfy { $0.containerTitle == nil })
        XCTAssertEqual(anytime.modelForTesting.height(ofRowAt: 0), TaskListModel.rowHeight)

        try w.store.setWhen([w.rome4[0]], .on(d, evening: false))
        let today = controller(w.store, .today)
        XCTAssertEqual(today.modelForTesting.taskRows.first?.containerTitle, "罗马度假")
    }

    func testShowMoreExpandsTheGroupForTheRestOfTheSession() throws {
        let w = try world()
        let c = controller(w.store, .anytime)
        let more = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.kind == .more })
        let cell = try XCTUnwrap(c.tableView(c.tableForTesting, viewFor: nil, row: more) as? ShowMoreView)
        XCTAssertEqual(cell.button.accessibilityLabel(), "罗马度假：显示另外 1 项")
        cell.button.performClick(nil)
        XCTAssertEqual(Array(outline(c).suffix(5)), ["#罗马度假", "参观斗兽场", "借旅行指南", "订机票", "订酒店"])

        c.show(.today)
        c.show(.anytime)
        XCTAssertFalse(outline(c).contains { $0.hasPrefix("…") }, "stays expanded within the session")
        // 新开的列表（新会话）又折起来。
        XCTAssertTrue(outline(controller(w.store, .anytime)).contains("…显示另外 1 项"))
    }

    func testShortGroupsAndAreaGroupsDoNotFold() throws {
        let w = try world()
        try w.store.setStatus([w.rome4[3]], .completed)
        try w.store.archiveCompleted()
        XCTAssertFalse(outline(controller(w.store, .anytime)).contains { $0.hasPrefix("…") })
    }

    func testSomedayShowsEveryRow() throws {
        let w = try world()
        try w.store.setWhen(w.rome4, .someday)
        // 罗马度假本身是活动项目：它的某天任务在「隐藏活动项目里的项」下面（L3，Things）。
        XCTAssertEqual(outline(controller(w.store, .someday)),
                       ["~隐藏活动项目里的项", "#罗马度假", "参观斗兽场", "借旅行指南", "订机票", "订酒店"])
    }

    // MARK: 拖动

    func testDraggingInsideAGroupReorders() throws {
        let w = try world()
        let c = controller(w.store, .anytime)
        let header = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.title == "罗马度假" && $0.kind == .header })
        XCTAssertTrue(drag(c, ids: [w.rome4[2]], to: header + 1))
        XCTAssertEqual(try w.store.query(.project(w.rome)).rows.map(\.title), ["订机票", "参观斗兽场", "借旅行指南", "订酒店"])
    }

    func testDraggingIntoAnotherGroupMovesTheItemIntoThatProject() throws {
        let w = try world()
        let c = controller(w.store, .anytime)
        let header = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.title == "罗马度假" && $0.kind == .header })
        XCTAssertTrue(drag(c, ids: [w.haircut], to: header + 2))
        XCTAssertEqual(try w.store.task(w.haircut).container, .project(w.rome))
        XCTAssertEqual(try w.store.query(.project(w.rome)).rows.map(\.title).prefix(3), ["参观斗兽场", "理发", "借旅行指南"])
    }

    func testDraggingIntoTheLooseGroupTakesTheItemOutOfItsArea() throws {
        let w = try world()
        let c = controller(w.store, .anytime)
        XCTAssertTrue(drag(c, ids: [w.plumber], to: 1))
        XCTAssertEqual(try w.store.task(w.plumber).container, Container.none)
        XCTAssertEqual(try w.store.query(.anytime).sections.first?.rows.map(\.title), ["理发", "叫水管工"])
    }

    // MARK: 计划的日、月标题

    func testUpcomingDayHeadersShowTheDayNumberAndAGreyRelativeName() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        for (title, day) in [("A", d.adding(days: 1)), ("B", d.adding(days: 2)), ("C", LocalDay(year: 2027, month: 2, day: 3))] {
            let id = try store.create(title: title, notes: "", in: .anytime, after: nil)
            try store.setWhen([id], .on(day, evening: false))
        }
        let c = controller(store, .upcoming)
        let rows = c.modelForTesting.rows
        XCTAssertEqual(rows.map(\.kind), [.header, .task, .header, .task, .header, .task],
                       "only days and months with tasks have a header (G2)")
        let tomorrow = try XCTUnwrap(c.tableView(c.tableForTesting, viewFor: nil, row: 0) as? SectionHeaderView)
        XCTAssertEqual(tomorrow.style, .day(number: "19", detail: "明天"))
        let sunday = try XCTUnwrap(c.tableView(c.tableForTesting, viewFor: nil, row: 2) as? SectionHeaderView)
        XCTAssertEqual(sunday.style, .day(number: "20", detail: "周日"))
        XCTAssertEqual(sunday.accessibilityLabel(), "12月20日，周日，1 项")
        XCTAssertEqual(tomorrow.accessibilityLabel(), "明天，12月19日，1 项")
        let month = try XCTUnwrap(c.tableView(c.tableForTesting, viewFor: nil, row: 4) as? SectionHeaderView)
        XCTAssertEqual(month.style, .month("2027年2月"))
        XCTAssertTrue(month.number.isHidden, "months have no big number")
        // 细灰线，不是强调色的粗线；第一组的标题上面不留空。
        XCTAssertEqual(sunday.rule.fillColor, Theme.line)
        XCTAssertEqual(c.modelForTesting.height(ofRowAt: 0), TaskListModel.dayHeaderHeight)
        XCTAssertLessThan(TaskListModel.dayHeaderHeight, TaskListModel.headerHeight)
    }

    func testUpcomingWithoutTasksHasNoGroups() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let c = controller(store, .upcoming)
        XCTAssertEqual(c.modelForTesting.rows.count, 0, "no empty days or months as drop targets any more (G2)")
    }

    func testDayHeaderCountsItsTasksForVoiceOver() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        try store.setWhen([a], .on(d.adding(days: 2), evening: false))
        let b = try store.create(title: "B", notes: "", in: .anytime, after: nil)
        try store.setWhen([b], .on(d.adding(days: 4), evening: false))
        let c = controller(store, .upcoming)
        let header = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == "header:day:\(d.adding(days: 2))" })
        let view = try XCTUnwrap(c.tableView(c.tableForTesting, viewFor: nil, row: header) as? SectionHeaderView)
        XCTAssertEqual(view.accessibilityLabel(), "12月20日，周日，1 项")
        // 有任务的那一天后面，下一天的标题上面留一段空。
        XCTAssertEqual(c.modelForTesting.rows[header + 2].id, "header:day:\(d.adding(days: 4))", "the empty day between is not shown")
        XCTAssertEqual(c.modelForTesting.height(ofRowAt: header + 2), TaskListModel.dayHeaderHeight + TaskListModel.dayHeaderGap)
    }

    func testDroppingOntoAnotherDayGroupSetsThatDate() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        try store.setWhen([a], .on(d.adding(days: 1), evening: false))
        let b = try store.create(title: "B", notes: "", in: .anytime, after: nil)
        try store.setWhen([b], .on(d.adding(days: 4), evening: false))
        let c = controller(store, .upcoming)
        let day4 = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == "header:day:\(d.adding(days: 4))" })
        let op = c.tableView(c.tableForTesting, validateDrop: FakeDrag(NSPasteboard(name: .init("errand.test.\(UUID())"))),
                             proposedRow: day4, proposedDropOperation: .on)
        XCTAssertEqual(op, .move)
        XCTAssertTrue(drag(c, ids: [a], to: day4 + 1))
        XCTAssertEqual(try store.task(a).when, .on(d.adding(days: 4), evening: false))
    }

    func testAreaAndProjectHeadersHaveTheirIconAndAThinGreyRule() throws {
        let w = try world()
        let c = controller(w.store, .anytime)
        let area = try XCTUnwrap(c.tableView(c.tableForTesting, viewFor: nil, row: 1) as? SectionHeaderView)
        XCTAssertEqual(area.style, .container(.area, "家庭"))
        XCTAssertFalse(area.icon.isHidden)
        XCTAssertEqual(area.label.font?.fontDescriptor.symbolicTraits.contains(.bold), true)
        XCTAssertEqual(area.rule.fillColor, Theme.line)
        XCTAssertEqual(area.accessibilityLabel(), "家庭，领域，1 项")
        let project = try XCTUnwrap(c.tableView(c.tableForTesting, viewFor: nil, row: 3) as? SectionHeaderView)
        XCTAssertEqual(project.style, .container(.project, "罗马度假"))
        XCTAssertEqual(project.accessibilityLabel(), "罗马度假，项目，4 项")
    }
}
