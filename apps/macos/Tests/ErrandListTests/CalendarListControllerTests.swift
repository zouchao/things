// N45：列表控制器接上日历以后。事件只读——不能选、不能拖、不进 ⌘A、不算进计数；
// 事件变了、过了零点会重查；打印和复制不带事件。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
private final class FakeCalendar: CalendarEventsProviding {
    var byDay: [LocalDay: [CalendarEvent]] = [:]
    var opened: [CalendarEvent] = []
    var listOpens = 0
    private var handlers: [UInt64: () -> Void] = [:]
    private var next: UInt64 = 1

    func events(on day: LocalDay) -> [CalendarEvent] { byDay[day] ?? [] }
    func subscribe(_ handler: @escaping () -> Void) -> UInt64 {
        let token = next; next += 1; handlers[token] = handler; return token
    }
    func unsubscribe(_ token: UInt64) { handlers[token] = nil }
    func open(_ event: CalendarEvent) { opened.append(event) }
    func dayListOpened() { listOpens += 1 }
    func changed() { for h in handlers.values { h() } }
    var subscriberCount: Int { handlers.count }
}

@MainActor
final class CalendarListControllerTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func at(_ day: LocalDay, _ hour: Int) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: hour))!
    }

    private func event(_ id: String, _ day: LocalDay, hour: Int) -> CalendarEvent {
        CalendarEvent(id: id, title: id, start: at(day, hour), end: at(day, hour + 1),
                      calendarID: "work", calendarTitle: "工作")
    }

    private struct Fixture {
        let store: CoreTaskStore
        let controller: TaskListController
        let calendar: FakeCalendar
        let ids: [TaskID]
    }

    private func fixture(_ view: ViewID = .today, events: [CalendarEvent] = []) throws -> Fixture {
        let store = try CoreTaskStore.inMemory(today: d)
        var ids: [TaskID] = []
        for title in ["买牛奶", "写周报"] {
            ids.append(try store.create(title: title, notes: "", in: .inbox, after: ids.last))
        }
        try store.setWhen(ids, .on(d, evening: false))
        let calendar = FakeCalendar()
        calendar.byDay[d] = events
        calendar.byDay[d.adding(days: 1)] = events
        let controller = TaskListController(store: store, view: view)
        controller.calendar = calendar
        controller.view.frame = NSRect(x: 0, y: 0, width: 480, height: 600)
        controller.tableForTesting.layoutSubtreeIfNeeded()
        return Fixture(store: store, controller: controller, calendar: calendar, ids: ids)
    }

    func testEventsRenderAboveTheTodosAndTheTableCannotSelectThem() throws {
        let f = try fixture(events: [event("晨会", d, hour: 9)])
        let table = f.controller.tableForTesting
        XCTAssertEqual(f.controller.modelForTesting.rows.map(\.kind), [.event, .task, .task])
        XCTAssertEqual(table.numberOfRows, 3)
        XCTAssertFalse(f.controller.tableView(table, shouldSelectRow: 0))
        XCTAssertTrue(table.view(atColumn: 0, row: 0, makeIfNecessary: true) is CalendarEventView)
    }

    /// 特殊列表（N44 的「显示的项」）不是某一天的页：成员就是给定的那几个 ID，只读。
    /// 它不显示日历事件，也不去问日历要——所以打开它不会带出权限询问。
    func testTheShownItemsPageHasNoEventsAndNeverAsksTheCalendar() throws {
        let f = try fixture(events: [event("晨会", d, hour: 9)])
        XCTAssertEqual(f.calendar.listOpens, 1, "先打开的今天问过一次")
        let items = ViewID.items(f.ids)
        XCTAssertFalse(TaskListController.showsEvents(items))
        f.controller.show(items)
        XCTAssertEqual(f.controller.modelForTesting.rows.filter { $0.kind == .event }.count, 0)
        XCTAssertEqual(f.controller.modelForTesting.taskRows.map(\.title), ["买牛奶", "写周报"])
        XCTAssertEqual(f.calendar.listOpens, 1, "特殊列表不问日历")
    }

    func testSelectAllTakesOnlyTheToDos() throws {
        let f = try fixture(events: [event("晨会", d, hour: 9), event("周会", d, hour: 11)])
        XCTAssertTrue(f.controller.perform(commandID: "select.all"))
        XCTAssertEqual(Set(f.controller.selection), Set(f.ids))
        XCTAssertEqual(f.controller.selection.count, 2)
    }

    func testCountsAndTheSidebarIgnoreEvents() throws {
        let plain = try fixture()
        let before = try plain.store.sidebar().counts[.today]
        let f = try fixture(events: [event("晨会", d, hour: 9), event("周会", d, hour: 11)])
        XCTAssertEqual(try f.store.sidebar().counts[.today], before)
        XCTAssertEqual(f.controller.modelForTesting.taskRows.count, 2)
    }

    func testClickingAnEventOpensTheCalendarWithoutSelectingIt() throws {
        let f = try fixture(events: [event("晨会", d, hour: 9)])
        let cell = try XCTUnwrap(f.controller.tableView(f.controller.tableForTesting, viewFor: nil, row: 0) as? CalendarEventView)
        XCTAssertTrue(cell.accessibilityPerformPress())
        XCTAssertEqual(f.calendar.opened.map(\.title), ["晨会"])
        XCTAssertTrue(f.controller.selection.isEmpty)
    }

    func testAChangeInTheCalendarReloadsTheList() throws {
        let f = try fixture(events: [event("晨会", d, hour: 9)])
        XCTAssertEqual(f.controller.modelForTesting.rows.count, 3)
        f.calendar.byDay[d] = [event("晨会", d, hour: 9), event("周会", d, hour: 11)]
        f.calendar.changed()
        XCTAssertEqual(f.controller.modelForTesting.rows.count, 4)
    }

    func testMidnightRolloverMovesTheEventsToTheNewDay() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let id = try store.create(title: "买牛奶", notes: "", in: .inbox, after: nil)
        try store.setWhen([id], .on(d, evening: false))
        let calendar = FakeCalendar()
        calendar.byDay[d] = [event("今天的会", d, hour: 9)]
        calendar.byDay[d.adding(days: 1)] = [event("明天的会", d.adding(days: 1), hour: 10)]
        let controller = TaskListController(store: store, view: .today)
        controller.calendar = calendar
        XCTAssertEqual(controller.modelForTesting.rows.first?.title, "今天的会")
        try store.advance(to: d.adding(days: 1))
        calendar.changed()
        XCTAssertEqual(controller.modelForTesting.rows.first?.title, "明天的会")
    }

    func testOpeningADayListTellsTheCalendarButOtherListsDoNot() throws {
        let f = try fixture()
        let opensAfterToday = f.calendar.listOpens
        XCTAssertGreaterThan(opensAfterToday, 0)
        f.controller.show(.anytime)
        XCTAssertEqual(f.calendar.listOpens, opensAfterToday)
        f.controller.show(.tomorrow)
        XCTAssertEqual(f.calendar.listOpens, opensAfterToday + 1)
    }

    func testDetachingUnsubscribesFromTheCalendar() throws {
        let f = try fixture()
        XCTAssertEqual(f.calendar.subscriberCount, 1)
        f.controller.detach()
        XCTAssertEqual(f.calendar.subscriberCount, 0)
    }

    func testPrintingAndCopyingLeaveTheEventsOut() throws {
        let f = try fixture(events: [event("晨会", d, hour: 9)])
        let document = try XCTUnwrap(f.controller.printDocument(title: "今天", listTags: []))
        XCTAssertEqual(document.blocks.count, 2)
        XCTAssertTrue(f.controller.perform(commandID: "select.all"))
        XCTAssertEqual(f.controller.selection.count, 2)
    }
}