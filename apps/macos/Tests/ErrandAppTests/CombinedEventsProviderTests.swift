// N53 Task 6：CombinedEventsProvider——Apple 日历＋Teams 会议合并成一个 CalendarEventsProviding。
// 列表只接一个 provider（TaskListView.calendar），所以合并在这一层做：
//   合并排序/过滤照 CalendarDay.events（全天与跨天续日在前，其余按开始时间；已拒绝/已取消不显示）；
//   点一行按 calendarID 路由（Teams 会议跳 Teams，Apple 事件跳日历，Review Focus 5）；
//   订阅 fan-in：一个父 token 对应两个子订阅，取消父 token 就把两个都取消。
// 两个 provider 都是假的：不碰系统日历、不出网。

import ErrandPlatform
import ErrandStore
import XCTest
@testable import ErrandApp

/// 假的事件来源（Apple 或 Teams 都用它）：记下点开了哪些事件、订阅了几个、打开列表几次。
@MainActor
private final class FakeEventsProvider: CalendarEventsProviding {
    var stored: [CalendarEvent] = []
    private(set) var opened: [CalendarEvent] = []
    private(set) var openedCount = 0
    private var subscribers: [UInt64: () -> Void] = [:]
    private var nextToken: UInt64 = 1

    /// 有的来源把原始行直接交出来（不排序、不过滤）：合并这一层仍要自己排、自己过滤。
    var raw = false

    var subscriberCount: Int { subscribers.count }

    func events(on day: LocalDay) -> [CalendarEvent] {
        guard raw else { return CalendarDay.events(stored, on: day) }
        let (start, end) = CalendarDay.bounds(day)
        return stored.filter { $0.start < end && $0.end > start }
    }

    func subscribe(_ handler: @escaping () -> Void) -> UInt64 {
        let token = nextToken
        nextToken += 1
        subscribers[token] = handler
        return token
    }

    func unsubscribe(_ token: UInt64) { subscribers[token] = nil }

    func open(_ event: CalendarEvent) { opened.append(event) }

    func dayListOpened() { openedCount += 1 }

    /// 这一侧的数据变了。
    func changed() {
        for handler in subscribers.values { handler() }
    }
}

@MainActor
final class CombinedEventsProviderTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 29)

    private func at(_ day: LocalDay, _ hour: Int) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: hour))!
    }

    private func apple(_ id: String, hour: Int, day: LocalDay? = nil, allDay: Bool = false,
                       declined: Bool = false, cancelled: Bool = false) -> CalendarEvent {
        let day = day ?? d
        return CalendarEvent(id: id, title: id, start: at(day, hour), end: at(day, hour + 1), isAllDay: allDay,
                             calendarID: "work", calendarTitle: "工作", isDeclined: declined, isCancelled: cancelled)
    }

    private func teams(_ id: String, hour: Int, day: LocalDay? = nil, allDay: Bool = false,
                       declined: Bool = false, cancelled: Bool = false) -> CalendarEvent {
        let day = day ?? d
        return CalendarEvent(id: id, title: id, start: at(day, hour), end: at(day, hour + 1), isAllDay: allDay,
                             calendarID: GraphCalendar.id, calendarTitle: GraphCalendar.title,
                             color: GraphCalendar.color, isDeclined: declined, isCancelled: cancelled)
    }

    // MARK: 合并排序（Review Focus 5）

    func testMergesAndSorts() {
        let a = FakeEventsProvider(), t = FakeEventsProvider()
        a.stored = [apple("苹果十点", hour: 10), apple("苹果八点", hour: 8)]
        t.stored = [teams("Teams九点", hour: 9), teams("Teams十一点", hour: 11)]
        let combined = CombinedEventsProvider(apple: a, teams: t)
        XCTAssertEqual(combined.events(on: d).map(\.title),
                       ["苹果八点", "Teams九点", "苹果十点", "Teams十一点"], "两边交错，合起来按开始时间排")
    }

    /// 全天在最前、已拒绝/已取消不显示：合并以后仍走 CalendarDay.events 那一条规则。
    func testAllDayFirstAndDeclinedCancelledHidden() {
        let a = FakeEventsProvider(), t = FakeEventsProvider()
        a.stored = [apple("苹果全天", hour: 0, allDay: true), apple("苹果已拒绝", hour: 8, declined: true)]
        t.stored = [teams("Teams八点", hour: 8), teams("Teams已取消", hour: 7, cancelled: true),
                    teams("Teams已拒绝", hour: 6, declined: true)]
        let combined = CombinedEventsProvider(apple: a, teams: t)
        XCTAssertEqual(combined.events(on: d).map(\.title), ["苹果全天", "Teams八点"])
    }

    /// 来源自己没排没过滤时，合并这一层也要排、也要把已拒绝/已取消挡掉。
    func testTheCompositeSortsAndFiltersEvenWhenASourceDoesNot() {
        let a = FakeEventsProvider(), t = FakeEventsProvider()
        a.raw = true
        t.raw = true
        a.stored = [apple("苹果十点", hour: 10), apple("苹果已拒绝", hour: 8, declined: true)]
        t.stored = [teams("Teams九点", hour: 9), teams("Teams已取消", hour: 7, cancelled: true),
                    teams("Teams全天", hour: 0, allDay: true)]
        let combined = CombinedEventsProvider(apple: a, teams: t)
        XCTAssertEqual(combined.events(on: d).map(\.title), ["Teams全天", "Teams九点", "苹果十点"])
    }

    /// 跨天的 Teams 会议在覆盖到的每一天都出现（和 Apple 事件同一条规则）。
    func testMultiDayTeamsMeetingReachesEveryDayItCovers() {
        let a = FakeEventsProvider(), t = FakeEventsProvider()
        t.stored = [CalendarEvent(id: "offsite", title: "外出", start: at(d, 9), end: at(d.adding(days: 2), 17),
                                  calendarID: GraphCalendar.id, calendarTitle: GraphCalendar.title,
                                  color: GraphCalendar.color)]
        let combined = CombinedEventsProvider(apple: a, teams: t)
        for offset in 0...2 {
            XCTAssertEqual(combined.events(on: d.adding(days: offset)).map(\.title), ["外出"], "第 \(offset) 天")
        }
        XCTAssertTrue(combined.events(on: d.adding(days: 3)).isEmpty)
    }

    func testTeamsNilBehavesLikeApple() {
        let a = FakeEventsProvider()
        a.stored = [apple("苹果十点", hour: 10)]
        let combined = CombinedEventsProvider(apple: a, teams: nil)
        XCTAssertEqual(combined.events(on: d).map(\.title), ["苹果十点"])
        combined.dayListOpened()
        XCTAssertEqual(a.openedCount, 1)
    }

    func testEmptyOnBothSidesIsEmpty() {
        let combined = CombinedEventsProvider(apple: FakeEventsProvider(), teams: FakeEventsProvider())
        XCTAssertTrue(combined.events(on: d).isEmpty)
    }

    // MARK: 点击路由（Review Focus 5）

    func testOpenRoutesByCalendarID() {
        let a = FakeEventsProvider(), t = FakeEventsProvider()
        let combined = CombinedEventsProvider(apple: a, teams: t)
        let meeting = teams("周会", hour: 9)
        let birthday = apple("生日", hour: 0, allDay: true)
        combined.open(meeting)
        XCTAssertEqual(t.opened.map(\.id), ["周会"], "Teams 会议交给 Teams")
        XCTAssertTrue(a.opened.isEmpty, "不该跳 Apple 日历")
        combined.open(birthday)
        XCTAssertEqual(a.opened.map(\.id), ["生日"], "Apple 事件交给日历")
        XCTAssertEqual(t.opened.count, 1)
    }

    /// 没接 Teams 时不把 Teams 会议塞给 Apple 日历（那边根本没有这个事件）。
    func testATeamsEventIsNotHandedToAppleWhenTeamsIsAbsent() {
        let a = FakeEventsProvider()
        let combined = CombinedEventsProvider(apple: a, teams: nil)
        combined.open(teams("周会", hour: 9))
        XCTAssertTrue(a.opened.isEmpty)
    }

    // MARK: 订阅 fan-in

    func testSubscribeFanIn() {
        let a = FakeEventsProvider(), t = FakeEventsProvider()
        let combined = CombinedEventsProvider(apple: a, teams: t)
        var notified = 0
        let token = combined.subscribe { notified += 1 }
        XCTAssertEqual(a.subscriberCount, 1)
        XCTAssertEqual(t.subscriberCount, 1)
        a.changed()
        XCTAssertEqual(notified, 1, "Apple 那边变了也要通知")
        t.changed()
        XCTAssertEqual(notified, 2, "Teams 那边变了也要通知")
        combined.unsubscribe(token)
        XCTAssertEqual(a.subscriberCount, 0, "父 token 取消，两个子订阅都取消")
        XCTAssertEqual(t.subscriberCount, 0)
        a.changed()
        t.changed()
        XCTAssertEqual(notified, 2)
    }

    func testTwoSubscribersAreIndependent() {
        let a = FakeEventsProvider(), t = FakeEventsProvider()
        let combined = CombinedEventsProvider(apple: a, teams: t)
        var first = 0, second = 0
        let one = combined.subscribe { first += 1 }
        _ = combined.subscribe { second += 1 }
        XCTAssertEqual(a.subscriberCount, 2)
        t.changed()
        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 1)
        combined.unsubscribe(one)
        XCTAssertEqual(a.subscriberCount, 1, "只取消这一个父 token 的子订阅")
        XCTAssertEqual(t.subscriberCount, 1)
        a.changed()
        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 2)
    }

    func testSubscribeFanInWithNilTeams() {
        let a = FakeEventsProvider()
        let combined = CombinedEventsProvider(apple: a, teams: nil)
        var notified = 0
        let token = combined.subscribe { notified += 1 }
        a.changed()
        XCTAssertEqual(notified, 1)
        combined.unsubscribe(token)
        XCTAssertEqual(a.subscriberCount, 0)
        a.changed()
        XCTAssertEqual(notified, 1)
    }

    func testDayListOpenedPropagates() {
        let a = FakeEventsProvider(), t = FakeEventsProvider()
        let combined = CombinedEventsProvider(apple: a, teams: t)
        combined.dayListOpened()
        XCTAssertEqual(a.openedCount, 1)
        XCTAssertEqual(t.openedCount, 1)
    }
}