// N34：明天和某一天的页是一张平的列表（Things 3.11 的发布图：项目名在标题下面，没有分组），能手动排序；
// 重复的下一期没有对应的任务，不能拖。「笔记」页像随时那样按领域、项目分组。真实核心 + 真实 NSTableView。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class DayPageListTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 30)
    private var saved: Localizer?

    override func setUp() {
        super.setUp()
        saved = L10n.current
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        if let saved { L10n.current = saved }
        super.tearDown()
    }

    private func controller(_ store: TaskStore, _ view: ViewID) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        c.view.frame = NSRect(x: 0, y: 0, width: 700, height: 900)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    // MARK: 标题

    func testTheTitleOfADayPageIsItsWeekdayAndDate() {
        let zh = Localizer(languages: ["zh-Hans"]), en = Localizer(languages: ["en"])
        let day = LocalDay(year: 2027, month: 1, day: 1)
        XCTAssertEqual(RowFormat.listTitle(.day(day), today: d, in: en), "Friday, Jan 1")
        XCTAssertEqual(RowFormat.listTitle(.day(day), today: d, in: zh), "1月1日 周五")
        // 一年以后的同一天要写年份才分得清。
        let far = LocalDay(year: 2027, month: 12, day: 30)
        XCTAssertEqual(RowFormat.listTitle(.day(far.adding(days: -1)), today: d, in: en), "Wednesday, Dec 29")
        XCTAssertEqual(RowFormat.listTitle(.day(far), today: d, in: en), "Thursday, Dec 30, 2027")
        XCTAssertEqual(RowFormat.listTitle(.day(far), today: d, in: zh), "2027年12月30日 周四")
        XCTAssertEqual(RowFormat.listTitle(.tomorrow, today: d, in: zh), "明天")
        XCTAssertEqual(RowFormat.listTitle(.notes, today: d, in: zh), "笔记")
        XCTAssertEqual(RowFormat.listTitle(.notes, today: d, in: en), "Notes")
    }

    /// 读屏念的列表名和大标题一样（以前「有截止日期」等念的是资源键）。
    func testTheTableIsLabelledWithTheListTitle() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let c = controller(store, .today)
        for (view, title) in [(ViewID.tomorrow, "明天"), (.day(d.adding(days: 2)), "1月1日 周五"), (.notes, "笔记"),
                              (.deadlines, "有截止日期"), (.allProjects, "所有项目"), (.upcoming, "计划")] {
            c.show(view)
            XCTAssertEqual(c.tableForTesting.accessibilityLabel(), title)
        }
    }

    // MARK: 行

    func testRowsNameTheirProjectAndHaveNoHeaders() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("旅行")
        let pack = try store.create(title: "收拾行李", notes: "", in: .project(p), after: nil)
        try store.setWhen([pack], .on(d.adding(days: 1), evening: false))
        let c = controller(store, .tomorrow)
        XCTAssertEqual(c.modelForTesting.rows.map(\.kind), [.task])
        XCTAssertEqual(c.modelForTesting.rows.first?.containerTitle, "旅行")
        XCTAssertNil(c.modelForTesting.rows.first?.dateChip, "the page is the date")
    }

    func testTheNextOccurrenceCannotBeDraggedButToDosCan() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let water = try store.create(title: "浇花", notes: "", in: .anytime, after: nil)
        try store.setRepeat(water, RepeatSetting(mode: .schedule, rule: "FREQ=DAILY"))
        let a = try store.create(title: "a", notes: "", in: .tomorrow, after: nil)
        _ = try store.create(title: "b", notes: "", in: .tomorrow, after: nil)
        let c = controller(store, .tomorrow)
        let forecast = try XCTUnwrap(c.modelForTesting.rows.last?.id)
        XCTAssertFalse(c.acceptsReorder([forecast], toIndex: 0))
        XCTAssertTrue(c.acceptsReorder([a], toIndex: 2))
        c.selectIDs([a])
        c.nudgeSelection(by: 1)
        XCTAssertEqual(c.modelForTesting.rows.map(\.title), ["b", "a", "浇花"], "⌘↓")
        XCTAssertEqual(try store.query(.upcoming).rows.prefix(2).map(\.title), ["b", "a"])
    }

    func testNotesAreGroupedLikeAnytimeAndTheirRowsDoNotRepeatTheProject() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("发布")
        _ = try store.createNote(title: "想法", notes: "", in: .anytime, after: nil)
        let n = try store.createNote(title: "清单", notes: "", in: .project(p), after: nil)
        try store.setWhen([n], .on(d.adding(days: 2), evening: false))
        let c = controller(store, .notes)
        XCTAssertEqual(c.modelForTesting.rows.map(\.title), ["想法", "发布", "清单"])
        let row = try XCTUnwrap(c.modelForTesting.rows.last)
        XCTAssertNil(row.containerTitle, "the header names it")
        XCTAssertEqual(row.dateChip, "周五", "a note for a later day says which")
    }

    // MARK: 重查

    /// 笔记和某一天的页没有自己的通知键：别处的提交也要让开着的页重查。
    func testOpenPagesFollowChangesMadeElsewhere() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let friday = d.adding(days: 2)
        let day = controller(store, .day(friday)), tomorrow = controller(store, .tomorrow), notes = controller(store, .notes)
        let a = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        try store.setWhen([a], .on(friday, evening: false))
        XCTAssertEqual(day.rowIDsForTesting, [a])
        try store.setWhen([a], .on(d.adding(days: 1), evening: false))
        XCTAssertEqual(day.rowIDsForTesting, [])
        XCTAssertEqual(tomorrow.rowIDsForTesting, [a])
        let n = try store.createNote(title: "n", notes: "", in: .someday, after: nil)
        XCTAssertEqual(notes.rowIDsForTesting, [n])
    }

    /// 那一天到了：页告诉窗口（窗口换到今天），不留在一张空的旧日期上。
    func testADayPageSaysWhenItsDayHasCome() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.notify(.launch)
        let c = controller(store, .day(d.adding(days: 2)))
        var came = 0
        c.onDayCame = { came += 1 }
        try store.setToday(d.adding(days: 1))
        try store.notify(.tick)
        XCTAssertEqual(came, 0, "tomorrow now; the page stays")
        try store.setToday(d.adding(days: 2))
        try store.notify(.tick)
        XCTAssertEqual(came, 1)
    }
}
