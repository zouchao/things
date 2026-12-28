// N34：明天、任意一天的页和「笔记」在数据源里。成员和顺序由核心给（core/errand-core/tests/day_pages.rs），
// 这里看 Mac 这一侧：视图键、新建和排序送对了列表、通知让开着的明天重查、Quick Find 的日期。

import ErrandCoreStore
import ErrandStore
import XCTest

@MainActor
final class DayPageStoreTests: XCTestCase {
    /// 2026-12-30，周三：明天是年底，后天是元旦。
    private let d = LocalDay(year: 2026, month: 12, day: 30)
    private var newYear: LocalDay { d.adding(days: 2) }

    private func store() throws -> CoreTaskStore { try CoreTaskStore.inMemory(today: d) }

    private func titles(_ store: CoreTaskStore, _ view: ViewID) throws -> [String] { try store.query(view).rows.map(\.title) }

    func testTheKeysRoundTripAndSayWhatEachPageAllows() {
        for (view, key) in [(ViewID.tomorrow, "tomorrow"), (.day(newYear), "day:2027-01-01"), (.notes, "notes")] {
            XCTAssertEqual(view.description, key)
            XCTAssertEqual(ViewID(key: key), view)
            XCTAssertNil(MoveDestination(view), "\(key) is not in the sidebar: nothing is dropped on it there")
        }
        XCTAssertNil(ViewID(key: "day:soon"))
        for view in [ViewID.tomorrow, .day(newYear)] {
            XCTAssertTrue(view.allowsCreate, "\(view): a new to-do gets the date")
            XCTAssertTrue(view.allowsManualOrder, "\(view)")
        }
        XCTAssertFalse(ViewID.notes.allowsCreate)
        XCTAssertFalse(ViewID.notes.allowsManualOrder)
    }

    func testTomorrowAndADayShowWhatUpcomingShowsUnderThatDay() throws {
        let store = try store()
        let trip = try store.createProject("旅行")
        let pack = try store.create(title: "收拾行李", notes: "", in: .project(trip), after: nil)
        let call = try store.create(title: "打电话", notes: "", in: .anytime, after: nil)
        let water = try store.create(title: "浇花", notes: "", in: .anytime, after: nil)
        try store.setWhen([pack], .on(d.adding(days: 1), evening: false))
        try store.setWhen([call], .on(newYear, evening: false))
        try store.setRepeat(water, RepeatSetting(mode: .schedule, rule: "FREQ=DAILY"))
        for (view, day) in [(ViewID.tomorrow, d.adding(days: 1)), (.day(newYear), newYear)] {
            let page = try store.query(view)
            let group = try XCTUnwrap(store.query(.upcoming).sections.first { $0.kind == .day(day) })
            XCTAssertEqual(page.view, view)
            XCTAssertEqual(page.sections.map(\.kind), [.plain], "\(view): one flat list")
            XCTAssertEqual(page.rows.map(\.id), group.rows.map(\.id), "\(view)")
            XCTAssertEqual(page.rows.last?.repeatBadge?.isForecast, true, "\(view): the next 浇花")
        }
        XCTAssertEqual(try store.query(.tomorrow).rows.first?.containerTitle, "旅行")
    }

    func testANewToDoGetsTheDateAndGoesBelowTheSelectedRow() throws {
        let store = try store()
        let a = try store.create(title: "a", notes: "", in: .tomorrow, after: nil)
        _ = try store.create(title: "b", notes: "", in: .tomorrow, after: nil)
        _ = try store.create(title: "c", notes: "", in: .tomorrow, after: a)
        XCTAssertEqual(try titles(store, .tomorrow), ["a", "c", "b"])
        XCTAssertEqual(try store.task(a).when, .on(d.adding(days: 1), evening: false))
        let n = try store.createNote(title: "笔记", notes: "", in: .day(newYear), after: nil)
        XCTAssertEqual(try store.task(n).when, .on(newYear, evening: false))
        XCTAssertThrowsError(try store.create(title: "x", notes: "", in: .notes, after: nil))
    }

    /// 预测行没有对应的任务，不能当邻居：在它下面新建、放在它旁边都落在真实的行最后。
    func testForecastRowsAreNotNeighbours() throws {
        let store = try store()
        let water = try store.create(title: "浇花", notes: "", in: .anytime, after: nil)
        try store.setRepeat(water, RepeatSetting(mode: .schedule, rule: "FREQ=DAILY"))
        let a = try store.create(title: "a", notes: "", in: .tomorrow, after: nil)
        let b = try store.create(title: "b", notes: "", in: .tomorrow, after: nil)
        let forecast = try XCTUnwrap(store.query(.tomorrow).rows.last?.id)
        _ = try store.create(title: "c", notes: "", in: .tomorrow, after: forecast)
        XCTAssertEqual(try titles(store, .tomorrow), ["a", "b", "c", "浇花"])
        try store.move([a], in: .tomorrow, to: .plain, after: forecast, before: nil)
        XCTAssertEqual(try titles(store, .tomorrow), ["b", "c", "a", "浇花"])
        try store.move([b], in: .tomorrow, to: .plain, after: a, before: forecast)
        XCTAssertEqual(try titles(store, .tomorrow), ["c", "a", "b", "浇花"])
    }

    /// ⌘V：每一行新建一项，都在这一天，按粘贴的顺序接在选中的行（或最后）下面。
    func testPastingMakesToDosOnThatDay() throws {
        let store = try store()
        let water = try store.create(title: "浇花", notes: "", in: .anytime, after: nil)
        try store.setRepeat(water, RepeatSetting(mode: .schedule, rule: "FREQ=DAILY"))
        let a = try store.create(title: "a", notes: "", in: .tomorrow, after: nil)
        _ = try store.create(title: "b", notes: "", in: .tomorrow, after: nil)
        XCTAssertEqual(try store.paste("一\n二", in: .tomorrow, after: a).count, 2)
        XCTAssertEqual(try titles(store, .tomorrow), ["a", "一", "二", "b", "浇花"])
        _ = try store.paste("三", in: .tomorrow, after: store.query(.tomorrow).rows.last?.id)
        XCTAssertEqual(try titles(store, .tomorrow), ["a", "一", "二", "b", "三", "浇花"])
        XCTAssertEqual(try store.paste("四", in: .day(newYear), after: nil).count, 1)
        XCTAssertEqual(try titles(store, .day(newYear)), ["四", "浇花"])
    }

    func testReorderingADayAlsoReordersUpcomingAndADropFromElsewhereIsRedated() throws {
        let store = try store()
        let a = try store.create(title: "a", notes: "", in: .day(newYear), after: nil)
        let b = try store.create(title: "b", notes: "", in: .day(newYear), after: nil)
        try store.move([b], in: .day(newYear), to: .plain, after: nil, before: a)
        XCTAssertEqual(try titles(store, .day(newYear)), ["b", "a"])
        XCTAssertEqual(try titles(store, .upcoming), ["b", "a"])
        let other = try store.create(title: "别处的", notes: "", in: .inbox, after: nil)
        try store.move([other], in: .day(newYear), to: .plain, after: b, before: a)
        XCTAssertEqual(try titles(store, .day(newYear)), ["b", "别处的", "a"])
        XCTAssertEqual(try store.task(other).when, .on(newYear, evening: false))
        try store.undo()
        XCTAssertEqual(try titles(store, .inbox), ["别处的"], "one undo step")
    }

    func testTomorrowIsNotifiedWithUpcomingAndMovesOnAtMidnight() throws {
        let store = try store()
        try store.notify(.launch)
        let a = try store.create(title: "年底", notes: "", in: .tomorrow, after: nil)
        let b = try store.create(title: "元旦", notes: "", in: .day(newYear), after: nil)
        XCTAssertEqual(try store.query(.tomorrow).rows.map(\.id), [a])
        var seen: Set<ViewID> = []
        _ = store.subscribe { seen.formUnion($0.views) }
        try store.setToday(d.adding(days: 1))
        try store.notify(.tick)
        XCTAssertTrue(seen.contains(.tomorrow), "an open Tomorrow reloads: \(seen)")
        XCTAssertEqual(try store.query(.tomorrow).rows.map(\.id), [b])
        XCTAssertEqual(try store.query(.today).rows.map(\.id), [a])
    }

    func testNotesListsEveryNoteUnderItsProjectOrArea() throws {
        let store = try store()
        let work = try store.createArea("工作")
        let p = try store.createProject("发布", area: work)
        _ = try store.createNote(title: "想法", notes: "", in: .anytime, after: nil)
        _ = try store.createNote(title: "发布的笔记", notes: "", in: .project(p), after: nil)
        let later = try store.createNote(title: "以后看", notes: "", in: .area(work), after: nil)
        try store.setWhen([later], .someday)
        _ = try store.create(title: "任务", notes: "", in: .anytime, after: nil)
        let page = try store.query(.notes)
        XCTAssertEqual(page.sections.map(\.kind), [.plain, .container(.area, id: work, title: "工作"), .container(.project, id: p, title: "发布")])
        XCTAssertEqual(page.sections.map { $0.rows.map(\.title) }, [["想法"], ["以后看"], ["发布的笔记"]])
    }

    func testThePagesHaveATagFilter() throws {
        let store = try store()
        let a = try store.create(title: "a", notes: "", in: .tomorrow, after: nil)
        _ = try store.create(title: "b", notes: "", in: .tomorrow, after: nil)
        let n = try store.createNote(title: "n", notes: "", in: .anytime, after: nil)
        let tag = try store.createTag("急", on: [a, n])
        for (view, id) in [(ViewID.tomorrow, a), (.notes, n)] {
            XCTAssertEqual(try store.page(view, filter: ListFilter()).tags, [tag], "\(view)")
            XCTAssertEqual(try store.page(view, filter: ListFilter(tags: [tag])).result.rows.map(\.id), [id], "\(view)")
        }
    }

    /// Quick Find 里输入的日期：今天、明天是它们自己的列表，过去的日子和不是日期的字没有。
    func testTypedDatesOpenTheirPage() throws {
        let store = try store()
        let cases: [(String, ViewID?)] = [
            ("今天", .today), ("12/30", .today), ("明天", .tomorrow), ("12/31", .tomorrow), ("tomorrow", .tomorrow),
            ("in 3 days", .day(d.adding(days: 3))), ("周五", .day(newYear)), ("next friday", nil),
            ("2027-01-01", .day(newYear)), ("2026-12-01", nil), ("买菜", nil), ("12", nil), ("", nil),
        ]
        for (text, view) in cases where text != "next friday" {
            XCTAssertEqual(try store.dayPage(text), view, text)
        }
        guard case .day(let friday)? = try store.dayPage("next friday") else { return XCTFail("next friday has a page") }
        XCTAssertEqual(friday.weekday, 6)
        XCTAssertGreaterThanOrEqual(friday, newYear)
    }
}
