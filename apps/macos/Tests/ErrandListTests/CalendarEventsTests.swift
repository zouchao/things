// N45 日历事件：摆进列表的规则。事件是只读的系统数据，不入库：不能选、不能拖、不算数、不进 ⌘A。
// 对照 Things 的官方配图 list-today.jpg（今天最上面的灰底块）、list-upcoming.jpg（计划里每天最上面，没有灰底）、
// quickfind-lists-311.png（明天，灰底块）。

import ErrandCommands
import ErrandStore
import XCTest
@testable import ErrandList

final class CalendarEventsTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private let zone = TimeZone(identifier: "Asia/Shanghai")!
    /// 24 小时制、不随机器设置变：断言里的「07:00」才稳定。
    private let locale = Locale(identifier: "en_GB")

    private func at(_ day: LocalDay, _ hour: Int, _ minute: Int = 0) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c.date(from: DateComponents(year: day.year, month: day.month, day: day.day,
                                           hour: hour, minute: minute))!
    }

    private func timed(_ id: String, _ title: String, _ day: LocalDay, _ hour: Int, minutes: Int = 0,
                       length: Int = 60, color: CalendarColor = CalendarColor(red: 0.2, green: 0.5, blue: 0.9)) -> CalendarEvent {
        CalendarEvent(id: id, title: title, start: at(day, hour, minutes),
                      end: at(day, hour, minutes).addingTimeInterval(TimeInterval(length * 60)),
                      calendarID: "work", calendarTitle: "工作", color: color)
    }

    private func allDay(_ id: String, _ title: String, _ day: LocalDay, days: Int = 1) -> CalendarEvent {
        CalendarEvent(id: id, title: title, start: at(day, 0), end: at(day.adding(days: days), 0),
                      isAllDay: true, calendarID: "home", calendarTitle: "个人",
                      color: CalendarColor(red: 0.4, green: 0.7, blue: 0.3))
    }

    private func presentation(_ events: [CalendarEvent], on days: [LocalDay]) -> CalendarPresentation {
        var p = CalendarPresentation(zone: zone, locale: locale)
        for day in days { p.events[day] = events }
        return p
    }

    private func todayResult() -> ViewResult {
        ViewResult(view: .today, title: "今天", sections: [
            TaskSection(kind: .plain, rows: [TaskRow(id: "A", title: "买牛奶"), TaskRow(id: "B", title: "写周报")]),
            TaskSection(kind: .evening, rows: [TaskRow(id: "E", title: "订餐")]),
        ])
    }

    private func upcomingResult() -> ViewResult {
        ViewResult(view: .upcoming, title: "计划", sections: [
            TaskSection(kind: .day(d.adding(days: 1)), rows: [TaskRow(id: "T", title: "看餐馆")]),
            TaskSection(kind: .day(d.adding(days: 2)), rows: [TaskRow(id: "U", title: "交提案")]),
        ])
    }

    // MARK: 今天

    func testTodayPutsEventsAboveTheTodosInAGreyBlock() {
        let events = [timed("e1", "健身", d, 7), allDay("b1", "Ben 的生日", d)]
        let m = TaskListModel(result: todayResult(), today: d,
                              calendar: presentation(events, on: [d]))
        XCTAssertEqual(m.rows.map(\.id), ["event:b1:\(d)", "event:e1:\(d)", "A", "B", "header:evening", "E"])
        XCTAssertEqual(m.rows[0].kind, .event)
        XCTAssertEqual(m.rows[0].title, "Ben 的生日")
        XCTAssertEqual(m.rows[1].title, "健身")
        // 灰底块：第一行圆上边、最后一行圆下边，中间是方的。
        XCTAssertEqual(m.rows[0].eventBlock, .first)
        XCTAssertEqual(m.rows[1].eventBlock, .last)
        XCTAssertTrue(m.rows[1].eventEndsGroup)
        // 事件不是任务：⌘A、复制、计数都只看 taskRows。
        XCTAssertEqual(m.taskRows.map(\.id), ["A", "B", "E"])
    }

    func testAllDayEventsComeBeforeTimedOnesAndTimedOnesFollowTheirStart() {
        let events = [timed("e2", "预算回顾", d, 15, minutes: 30), timed("e1", "健身", d, 7),
                      allDay("b1", "Ben 的生日", d), timed("e3", "团队会", d, 11)]
        let m = TaskListModel(result: todayResult(), today: d, calendar: presentation(events, on: [d]))
        XCTAssertEqual(m.rows.prefix(4).map(\.title), ["Ben 的生日", "健身", "团队会", "预算回顾"])
    }

    func testTimedRowShowsItsStartTimeInTheCalendarsColourAndAllDayRowShowsABar() {
        let green = CalendarColor(red: 0.4, green: 0.7, blue: 0.3)
        let events = [timed("e1", "健身", d, 7), allDay("b1", "Ben 的生日", d)]
        let m = TaskListModel(result: todayResult(), today: d, calendar: presentation(events, on: [d]))
        let bar = m.rows[0], timedRow = m.rows[1]
        XCTAssertNil(bar.eventTime)
        XCTAssertEqual(bar.eventColor, green)
        XCTAssertEqual(timedRow.eventTime, "07:00")
        XCTAssertEqual(timedRow.eventColor, CalendarColor(red: 0.2, green: 0.5, blue: 0.9))
        // 读屏念时间、标题和日历名。
        XCTAssertEqual(bar.eventSpoken, "全天 Ben 的生日，日历「个人」")
        XCTAssertEqual(timedRow.eventSpoken, "07:00 健身，日历「工作」")
    }

    func testTwelveHourLocaleShowsTheShortSystemTime() throws {
        var p = presentation([timed("e1", "Interview", d, 10)], on: [d])
        p.locale = Locale(identifier: "en_US")
        let m = TaskListModel(result: todayResult(), today: d, calendar: p)
        let time = try XCTUnwrap(m.rows[0].eventTime)
        XCTAssertTrue(time.hasPrefix("10:00"), time)
        XCTAssertTrue(time.hasSuffix("AM"), time)
    }

    func testOneEventIsASingleRoundedBlock() {
        let m = TaskListModel(result: todayResult(), today: d, calendar: presentation([timed("e1", "健身", d, 7)], on: [d]))
        XCTAssertEqual(m.rows[0].eventBlock, .single)
        XCTAssertEqual(m.height(ofRowAt: 0),
                       TaskListModel.eventRowHeight + 2 * TaskListModel.eventBlockPadding + TaskListModel.eventBlockGap)
        XCTAssertEqual(m.height(ofRowAt: 1), TaskListModel.rowHeight)
    }

    func testBlockHeightIsPaddingPlusOneLinePerEvent() {
        let events = (0..<4).map { timed("e\($0)", "会 \($0)", d, 7 + $0) }
        let m = TaskListModel(result: todayResult(), today: d, calendar: presentation(events, on: [d]))
        let total = (0..<4).reduce(CGFloat(0)) { $0 + m.height(ofRowAt: $1) }
        XCTAssertEqual(total, 4 * TaskListModel.eventRowHeight + 2 * TaskListModel.eventBlockPadding + TaskListModel.eventBlockGap)
        XCTAssertEqual(m.height(ofRowAt: 1), TaskListModel.eventRowHeight)
    }

    func testNoEventsLeavesTheListExactlyAsItWas() {
        let plain = TaskListModel(result: todayResult(), today: d)
        let withEmpty = TaskListModel(result: todayResult(), today: d, calendar: presentation([], on: [d]))
        XCTAssertEqual(plain.rows, withEmpty.rows)
    }

    // MARK: 跨天、全天

    func testMultiDayEventShowsOnEveryDayItCoversAndOnlyTheFirstDayHasTheTime() {
        let span = CalendarEvent(id: "trip", title: "出差", start: at(d, 9), end: at(d.adding(days: 2), 17),
                                 calendarID: "work", calendarTitle: "工作")
        let p = presentation([span], on: [d, d.adding(days: 1), d.adding(days: 2), d.adding(days: 3)])
        let today = TaskListModel(result: todayResult(), today: d, calendar: p)
        XCTAssertEqual(today.rows[0].eventTime, "09:00")
        var tomorrowResult = todayResult()
        tomorrowResult = ViewResult(view: .tomorrow, title: "明天", sections: tomorrowResult.sections)
        let tomorrow = TaskListModel(result: tomorrowResult, today: d, calendar: p)
        XCTAssertEqual(tomorrow.rows[0].title, "出差")
        XCTAssertNil(tomorrow.rows[0].eventTime)
        XCTAssertEqual(tomorrow.rows[0].eventSpoken, "跨天 出差，日历「工作」")
        let last = TaskListModel(result: ViewResult(view: .day(d.adding(days: 2)), title: "", sections: []),
                                 today: d, calendar: p)
        XCTAssertEqual(last.rows.map(\.title), ["出差"])
        let after = TaskListModel(result: ViewResult(view: .day(d.adding(days: 3)), title: "", sections: []),
                                  today: d, calendar: p)
        XCTAssertTrue(after.rows.isEmpty)
    }

    func testAllDayEventEndingAtMidnightDoesNotLeakIntoTheNextDay() {
        let p = presentation([allDay("b1", "生日", d)], on: [d, d.adding(days: 1)])
        let tomorrow = TaskListModel(result: ViewResult(view: .tomorrow, title: "明天", sections: []), today: d, calendar: p)
        XCTAssertTrue(tomorrow.rows.isEmpty)
    }

    func testCancelledAndDeclinedEventsAreHidden() {
        var cancelled = timed("c", "取消的会", d, 9)
        cancelled.isCancelled = true
        var declined = timed("r", "拒绝的会", d, 10)
        declined.isDeclined = true
        let m = TaskListModel(result: todayResult(), today: d,
                              calendar: presentation([cancelled, declined, timed("ok", "照常", d, 11)], on: [d]))
        XCTAssertEqual(m.rows.first?.title, "照常")
        XCTAssertEqual(m.rows.filter { $0.kind == .event }.count, 1)
    }

    // MARK: 计划、明天、某一天

    func testUpcomingPutsEachDaysEventsUnderItsHeaderWithoutABlock() {
        let tomorrow = d.adding(days: 1), after = d.adding(days: 2)
        let events = [timed("e1", "面试", tomorrow, 10), timed("e2", "体检", after, 17)]
        let m = TaskListModel(result: upcomingResult(), today: d, calendar: presentation(events, on: [tomorrow, after]))
        XCTAssertEqual(m.rows.map(\.id), [
            "header:day:\(tomorrow)", "event:e1:\(tomorrow)", "T",
            "header:day:\(after)", "event:e2:\(after)", "U",
        ])
        XCTAssertNil(m.rows[1].eventBlock)
        XCTAssertTrue(m.rows[1].eventEndsGroup)
        XCTAssertEqual(m.height(ofRowAt: 1), TaskListModel.eventRowHeight + TaskListModel.eventGroupGap)
    }

    func testUpcomingAddsADayThatHasOnlyEvents() {
        let tomorrow = d.adding(days: 1), after = d.adding(days: 2)
        // 核心只给有任务的那一天（d+2）；明天只有日历事件，也要出现（Things 的计划按天看一周）。
        let result = ViewResult(view: .upcoming, title: "计划", sections: [
            TaskSection(kind: .day(after), rows: [TaskRow(id: "U", title: "交提案")]),
        ])
        let m = TaskListModel(result: result, today: d,
                              calendar: presentation([timed("e1", "面试", tomorrow, 10)], on: [tomorrow, after]))
        XCTAssertEqual(m.rows.map(\.id), ["header:day:\(tomorrow)", "event:e1:\(tomorrow)",
                                          "header:day:\(after)", "U"])
        XCTAssertEqual(m.rows[0].title, RowFormat.title(of: .day(tomorrow), today: d))
    }

    func testUpcomingKeepsMonthGroupsAfterTheDays() {
        let tomorrow = d.adding(days: 1)
        let month = d.adding(months: 2).firstOfMonth
        let result = ViewResult(view: .upcoming, title: "计划", sections: [
            TaskSection(kind: .month(month), rows: [TaskRow(id: "M", title: "以后的事")]),
        ])
        let m = TaskListModel(result: result, today: d,
                              calendar: presentation([timed("e1", "面试", tomorrow, 10)], on: [tomorrow]))
        XCTAssertEqual(m.rows.map(\.id), ["header:day:\(tomorrow)", "event:e1:\(tomorrow)",
                                          "header:month:\(month)", "M"])
    }

    func testUpcomingDayWithOnlyEventsStillShowsItsHeader() {
        let tomorrow = d.adding(days: 1)
        let result = ViewResult(view: .upcoming, title: "计划", sections: [TaskSection(kind: .day(tomorrow), rows: [])])
        let m = TaskListModel(result: result, today: d, calendar: presentation([timed("e1", "面试", tomorrow, 10)], on: [tomorrow]))
        XCTAssertEqual(m.rows.map(\.kind), [.header, .event])
    }

    func testTomorrowShowsTomorrowsEventsNotTodays() {
        let tomorrow = d.adding(days: 1)
        let result = ViewResult(view: .tomorrow, title: "明天", sections: [TaskSection(kind: .plain, rows: [TaskRow(id: "T", title: "量墙")])])
        let m = TaskListModel(result: result, today: d,
                              calendar: presentation([timed("e0", "今天的会", d, 9), timed("e1", "明天的会", tomorrow, 10)],
                                                     on: [d, tomorrow]))
        XCTAssertEqual(m.rows.map(\.title), ["明天的会", "量墙"])
        XCTAssertEqual(m.rows[0].eventBlock, .single)
    }

    func testDayPageShowsThatDaysEvents() {
        let far = d.adding(days: 10)
        let result = ViewResult(view: .day(far), title: "", sections: [TaskSection(kind: .plain, rows: [TaskRow(id: "T", title: "任务")])])
        let m = TaskListModel(result: result, today: d, calendar: presentation([timed("e1", "那天的会", far, 14)], on: [far]))
        XCTAssertEqual(m.rows.map(\.title), ["那天的会", "任务"])
    }

    func testOtherListsNeverShowEvents() {
        for view in [ViewID.inbox, .anytime, .someday, .logbook, .trash, .notes, .deadlines] {
            let result = ViewResult(view: view, title: "", sections: [TaskSection(kind: .plain, rows: [TaskRow(id: "A", title: "A")])])
            let m = TaskListModel(result: result, today: d, calendar: presentation([timed("e1", "会", d, 9)], on: [d]))
            XCTAssertEqual(m.rows.map(\.id), ["A"], "\(view)")
        }
    }

    func testGroupedTodayKeepsEventsAboveEveryGroup() {
        let result = ViewResult(view: .today, title: "今天", sections: [
            TaskSection(kind: .container(.project, id: "p", title: "项目"), rows: [TaskRow(id: "A", title: "A")]),
            TaskSection(kind: .evening, rows: [TaskRow(id: "E", title: "E")]),
        ])
        let m = TaskListModel(result: result, today: d, calendar: presentation([timed("e1", "会", d, 9)], on: [d]))
        XCTAssertEqual(m.rows.map(\.kind), [.event, .header, .task, .header, .task])
    }

    // MARK: 只读：不能选、不能拖、不算数

    func testEventsCannotBeSelectedAndSelectAllSkipsThem() {
        var m = TaskListModel(result: todayResult(), today: d, calendar: presentation([timed("e1", "会", d, 9)], on: [d]))
        m.select(["event:e1:\(d)", "A"])
        XCTAssertEqual(m.selectedIDs, ["A"])
        XCTAssertEqual(m.orderedSelection, ["A"])
        m.select(["event:e1:\(d)"])
        XCTAssertTrue(m.selectedIDs.isEmpty)
        XCTAssertNil(m.expand("event:e1:\(d)"))
        XCTAssertNil(m.expandedID)
    }

    func testDraggingNeverMovesAnEventAndDroppingBelowTheBlockLandsInTheFirstGroup() {
        var m = TaskListModel(result: todayResult(), today: d, calendar: presentation([timed("e1", "会", d, 9)], on: [d]))
        let moved = m.move(ids: ["event:e1:\(d)", "B"], toIndex: 1)
        XCTAssertEqual(moved.ids, ["B"])
        XCTAssertEqual(m.rows.map(\.id), ["event:e1:\(d)", "B", "A", "header:evening", "E"])
        XCTAssertEqual(moved.section, .plain)
        XCTAssertNil(m.nudge(["event:e1:\(d)"], by: 1))
    }

    func testNewTaskWithNothingSelectedGoesBelowTheEventsNotAboveThem() {
        var m = TaskListModel(result: todayResult(), today: d, calendar: presentation([timed("e1", "会", d, 9)], on: [d]))
        m.insertPending(after: nil)
        XCTAssertEqual(m.rows.map(\.kind), [.event, .task, .task, .task, .header, .task])
    }

    func testReplacingTheResultKeepsTheEventsAndDropsSelectionOnThem() {
        var m = TaskListModel(result: todayResult(), today: d, calendar: presentation([timed("e1", "会", d, 9)], on: [d]))
        m.select(["A"])
        let next = TaskListModel(result: todayResult(), today: d, calendar: presentation([timed("e2", "新的会", d, 10)], on: [d]))
        XCTAssertNil(m.replace(with: next))
        XCTAssertEqual(m.rows.first?.title, "新的会")
        XCTAssertEqual(m.selectedIDs, ["A"])
    }

    func testEventsSurviveTheRolloverIntoANewDay() {
        let tomorrow = d.adding(days: 1)
        let events = [timed("e0", "今天的会", d, 9), timed("e1", "明天的会", tomorrow, 10)]
        let p = presentation(events, on: [d, tomorrow])
        let before = TaskListModel(result: todayResult(), today: d, calendar: p)
        XCTAssertEqual(before.rows.first?.title, "今天的会")
        // 过了零点：同一个数据源，今天变成明天。
        let after = TaskListModel(result: todayResult(), today: tomorrow, calendar: p)
        XCTAssertEqual(after.rows.first?.title, "明天的会")
    }
}