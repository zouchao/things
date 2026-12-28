// N42：桌面小组件的内容。Things 的小组件是一个可配置的列表（文章 2803567）：选一个内置列表、
// 自己的项目或领域、Quick Find 列表或一个标签，还能再叠一个标签筛选。尺寸决定显示几行、要不要
// 副标题和计数（things-widgets-mac-desktop.jpg：小 4 行无副标题、中 4 行无副标题、大 8 行带副标题
// 和右上角「今天到期数 + 总数」）。这里测的是把核心算好的列表变成小组件内容的那一步。

import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore
import XCTest
@testable import ErrandWidgets

@MainActor
final class WidgetContentTests: XCTestCase {
    private let today = LocalDay(year: 2026, month: 12, day: 18)
    private var saved: Localizer!

    override func setUp() {
        super.setUp()
        saved = L10n.current
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        L10n.current = saved
        super.tearDown()
    }

    private func store() throws -> CoreTaskStore { try CoreTaskStore.inMemory(today: today) }

    private func build(_ selection: WidgetSelection, _ size: WidgetSize, _ store: CoreTaskStore) throws -> WidgetContent {
        try WidgetContentBuilder.build(selection, size: size, store: store)
    }

    // MARK: 行数、副标题、计数

    func testLargeTodayShowsEightRowsWithTheirProjectNames() throws {
        let store = try store()
        let project = try store.createProject("装修", area: nil)
        for n in 1...10 {
            let id = try store.create(title: "任务 \(n)", notes: "", in: .project(project), after: nil)
            try store.setWhen([id], .on(today, evening: false))
        }
        let content = try build(WidgetSelection(view: .today), .large, store)

        XCTAssertEqual(content.state, .ready)
        XCTAssertEqual(content.title, "今天")
        XCTAssertEqual(content.icon, .list(.today))
        XCTAssertEqual(content.rows.count, 8)
        XCTAssertEqual(content.rows.map(\.title), (1...8).map { "任务 \($0)" })
        XCTAssertEqual(content.rows.first?.subtitle, "装修")
        XCTAssertEqual(content.totalCount, 10, "计数是整页的行数，不是画出来的八行")
    }

    func testSmallAndMediumShowFourRowsWithoutSubtitlesOrCounts() throws {
        let store = try store()
        let project = try store.createProject("装修", area: nil)
        for n in 1...6 {
            let id = try store.create(title: "任务 \(n)", notes: "", in: .project(project), after: nil)
            try store.setWhen([id], .on(today, evening: false))
        }
        for size in [WidgetSize.small, .medium] {
            let content = try build(WidgetSelection(view: .today), size, store)
            XCTAssertEqual(content.rows.count, 4, "\(size)")
            XCTAssertTrue(content.rows.allSatisfy { $0.subtitle == nil }, "\(size) 不显示所属")
            XCTAssertFalse(size.showsCounts)
            XCTAssertFalse(size.showsPlusButton)
        }
    }

    func testDueTodayCountIsTheBadgeNextToTheTotal() throws {
        let store = try store()
        let due = try store.create(title: "今天到期", notes: "", in: .anytime, after: nil)
        let late = try store.create(title: "已经过期", notes: "", in: .anytime, after: due)
        let later = try store.create(title: "以后到期", notes: "", in: .anytime, after: late)
        let plain = try store.create(title: "没有截止日", notes: "", in: .anytime, after: later)
        try store.setWhen([due, late, later, plain], .on(today, evening: false))
        try store.setDeadline([due], today)
        try store.setDeadline([late], today.adding(days: -3))
        try store.setDeadline([later], today.adding(days: 4))

        let content = try build(WidgetSelection(view: .today), .large, store)
        XCTAssertEqual(content.totalCount, 4)
        XCTAssertEqual(content.dueTodayCount, 2, "今天到期和已过期都算（和侧边栏的红色数字同一个口径）")
    }

    func testCompletedRowsStayUntilTheyAreLogged() throws {
        let store = try store()
        let a = try store.create(title: "做完了", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "还没做", notes: "", in: .anytime, after: a)
        try store.setWhen([a, b], .on(today, evening: false))
        try store.setStatus([a], .completed)
        let content = try build(WidgetSelection(view: .today), .large, store)
        XCTAssertEqual(content.rows.map(\.title), ["做完了", "还没做"])
        XCTAssertEqual(content.rows.map(\.isCompleted), [true, false])
    }

    // MARK: 分组：计划按天，行首带星期

    func testUpcomingRowsCarryTheirDay() throws {
        let store = try store()
        let a = try store.create(title: "明天的事", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "下周一的事", notes: "", in: .anytime, after: a)
        try store.setWhen([a], .on(today.adding(days: 1), evening: false))
        try store.setWhen([b], .on(today.adding(days: 3), evening: false))

        let content = try build(WidgetSelection(view: .upcoming), .small, store)
        XCTAssertEqual(content.rows.map(\.title), ["明天的事", "下周一的事"])
        XCTAssertEqual(content.rows.map(\.dayPrefix), ["周六", "周一"])
    }

    func testTodayKeepsTheEveningBadgeAndDropsTheGroupTitles() throws {
        let store = try store()
        let day = try store.create(title: "白天", notes: "", in: .anytime, after: nil)
        let night = try store.create(title: "今晚", notes: "", in: .anytime, after: day)
        try store.setWhen([day], .on(today, evening: false))
        try store.setWhen([night], .on(today, evening: true))

        let content = try build(WidgetSelection(view: .today), .large, store)
        XCTAssertEqual(content.rows.map(\.badge), [.none, .evening])
    }

    func testStarBadgeOnlyOutsideToday() throws {
        let store = try store()
        let id = try store.create(title: "今天的事", notes: "", in: .anytime, after: nil)
        try store.setWhen([id], .on(today, evening: false))
        XCTAssertEqual(try build(WidgetSelection(view: .anytime), .large, store).rows.first?.badge, .today)
        XCTAssertEqual(try build(WidgetSelection(view: .today), .large, store).rows.first?.badge, WidgetBadge.none)
    }

    // MARK: 选择：项目、领域、标签、Quick Find 列表

    func testProjectAreaAndTagSelectionsUseTheirOwnTitleAndIcon() throws {
        let store = try store()
        let area = try store.createArea("家里")
        let project = try store.createProject("装修", area: area)
        let id = try store.create(title: "买油漆", notes: "", in: .project(project), after: nil)
        let tag = try store.createTag("采购", on: [id])
        _ = tag

        let p = try build(WidgetSelection(view: .project(project)), .medium, store)
        XCTAssertEqual(p.title, "装修")
        XCTAssertEqual(p.icon, .list(.project))
        XCTAssertEqual(p.rows.map(\.title), ["买油漆"])

        let a = try build(WidgetSelection(view: .area(area)), .medium, store)
        XCTAssertEqual(a.title, "家里")
        XCTAssertEqual(a.icon, .list(.area))

        let t = try build(WidgetSelection(view: .tag(tag)), .medium, store)
        XCTAssertEqual(t.title, "采购")
        XCTAssertEqual(t.icon, .tag)
        XCTAssertEqual(t.rows.map(\.title), ["买油漆"])

        let d = try build(WidgetSelection(view: .deadlines), .medium, store)
        XCTAssertEqual(d.icon, .list(.deadlines))
    }

    func testTagFilterNarrowsTheChosenList() throws {
        let store = try store()
        let a = try store.create(title: "带标签", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "没标签", notes: "", in: .anytime, after: a)
        try store.setWhen([a, b], .on(today, evening: false))
        let tag = try store.createTag("工作", on: [a])

        let all = try build(WidgetSelection(view: .today), .large, store)
        XCTAssertEqual(all.rows.count, 2)
        let filtered = try build(WidgetSelection(view: .today, tag: tag), .large, store)
        XCTAssertEqual(filtered.rows.map(\.title), ["带标签"])
        XCTAssertEqual(filtered.totalCount, 1)
    }

    // MARK: 行上的东西

    func testProjectRowsHaveProgressAndNoCheckbox() throws {
        let store = try store()
        let project = try store.createProject("装修", area: nil, when: .someday)
        for n in 1...4 { _ = try store.create(title: "步骤 \(n)", notes: "", in: .project(project), after: nil) }
        let content = try build(WidgetSelection(view: .someday), .medium, store)
        let row = try XCTUnwrap(content.rows.first)
        XCTAssertTrue(row.isProject)
        XCTAssertEqual(row.openCount, 4)
        XCTAssertEqual(row.progress, 0)
    }

    func testDeadlineIsRedOnlyWhenDueTodayOrOverdue() throws {
        let store = try store()
        let a = try store.create(title: "今天", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "四天以后", notes: "", in: .anytime, after: a)
        try store.setWhen([a, b], .on(today, evening: false))
        try store.setDeadline([a], today)
        try store.setDeadline([b], today.adding(days: 4))

        let rows = try build(WidgetSelection(view: .today), .large, store).rows
        XCTAssertEqual(rows.first?.deadline, WidgetDeadline(text: "今天", urgent: true))
        XCTAssertEqual(rows.last?.deadline, WidgetDeadline(text: "剩 4 天", urgent: false))
    }

    func testChecklistProgressIsOnTheRow() throws {
        let store = try store()
        let id = try store.create(title: "带清单", notes: "", in: .anytime, after: nil)
        try store.setWhen([id], .on(today, evening: false))
        try store.addChecklist(to: id, titles: ["一", "二", "三"], after: nil)
        let row = try XCTUnwrap(try build(WidgetSelection(view: .today), .large, store).rows.first)
        XCTAssertEqual(row.checklist, "0/3")
    }

    // MARK: 空库、英文

    func testEmptyLibraryIsEmptyNotAnError() throws {
        let store = try store()
        let content = try build(WidgetSelection(view: .today), .large, store)
        XCTAssertEqual(content.state, .empty)
        XCTAssertTrue(content.rows.isEmpty)
        XCTAssertEqual(content.totalCount, 0)
        XCTAssertEqual(content.dueTodayCount, 0)
        XCTAssertEqual(content.title, "今天", "空的时候照样有标题和图标")
    }

    func testEnglishTitlesAndDeadlines() throws {
        L10n.current = Localizer(languages: ["en"])
        let store = try store()
        let id = try store.create(title: "Paint", notes: "", in: .anytime, after: nil)
        try store.setWhen([id], .on(today, evening: false))
        try store.setDeadline([id], today.adding(days: 4))
        let content = try build(WidgetSelection(view: .today), .large, store)
        XCTAssertEqual(content.title, "Today")
        XCTAssertEqual(content.rows.first?.deadline, WidgetDeadline(text: "4d left", urgent: false))
    }

    // MARK: 选择本身

    func testSelectionRoundTripsThroughItsKey() throws {
        for selection in [WidgetSelection(view: .today), WidgetSelection(view: .deadlines, tag: "t1"),
                          WidgetSelection(view: .project("p1")), WidgetSelection(view: .tag("t2"), tag: "t3")] {
            XCTAssertEqual(WidgetSelection(key: selection.key), selection)
        }
        XCTAssertNil(WidgetSelection(key: "nonsense"))
    }

    func testRowLimitsMatchTheThingsPicture() {
        XCTAssertEqual(WidgetSize.small.rowLimit, 4)
        XCTAssertEqual(WidgetSize.medium.rowLimit, 4)
        XCTAssertEqual(WidgetSize.large.rowLimit, 8)
        XCTAssertTrue(WidgetSize.large.showsSubtitles)
        XCTAssertFalse(WidgetSize.medium.showsSubtitles)
        // 计划的小尺寸：行首有星期、标题两行，Things 只放三行。
        XCTAssertEqual(WidgetSize.small.rowLimit(dayGrouped: true), 3)
        XCTAssertEqual(WidgetSize.medium.rowLimit(dayGrouped: true), 4)
        XCTAssertEqual(WidgetSize.large.rowLimit(dayGrouped: true), 8)
    }

    func testSmallUpcomingShowsThreeRowsAndTheTotalIsStillTheWholeList() throws {
        let store = try store()
        var previous: String?
        var ids: [String] = []
        for n in 1...6 {
            let id = try store.create(title: "计划 \(n)", notes: "", in: .anytime, after: previous)
            previous = id
            ids.append(id)
        }
        for (n, id) in ids.enumerated() { try store.setWhen([id], .on(today.adding(days: n + 1), evening: false)) }
        let content = try build(WidgetSelection(view: .upcoming), .small, store)
        XCTAssertEqual(content.rows.count, 3)
        XCTAssertEqual(content.totalCount, 6)
        XCTAssertEqual(content.rows.map(\.dayPrefix), ["周六", "周日", "周一"])
    }
}