// N45 日历事件的应用层：权限只问一次、只显示勾选的日历、变更和跨日会重读、偏好存在本机。
// 全部用假的事件库：测试不碰系统日历，也不弹权限框。

import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp

@MainActor
final class FakeCalendarStore: CalendarEventStore {
    var access: CalendarAccess = .notDetermined
    var granted: CalendarAccess = .granted
    var requests = 0
    var items: [CalendarInfo] = []
    var stored: [CalendarEvent] = []
    private var handler: (() -> Void)?
    /// events(from:to:) 被问了几次（缓存有没有生效）。
    var fetches = 0

    func requestAccess() async -> CalendarAccess {
        requests += 1
        access = granted
        return access
    }

    /// calendars() 被问了几次（N73：关着时一次也不该问）。
    var lists = 0
    func calendars() -> [CalendarInfo] {
        lists += 1
        return access.allowsReading ? items : []
    }

    func events(from: Date, to: Date) -> [CalendarEvent] {
        fetches += 1
        guard access.allowsReading else { return [] }
        return stored.filter { $0.start < to && $0.end > from }
    }

    func onChange(_ handler: @escaping () -> Void) { self.handler = handler }

    /// Calendar.app 里改了东西。
    func changed() { handler?() }
}

@MainActor
final class CalendarServiceTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        // 只在内存里（N40：不建 UserDefaults 套件）。
        defaults = scratchDefaults()
    }

    private func at(_ day: LocalDay, _ hour: Int) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: hour))!
    }

    private func event(_ id: String, _ calendar: String, hour: Int = 9, day: LocalDay? = nil) -> CalendarEvent {
        let day = day ?? d
        return CalendarEvent(id: id, title: id, start: at(day, hour), end: at(day, hour + 1),
                             calendarID: calendar, calendarTitle: calendar)
    }

    private func fixture() -> (FakeCalendarStore, CalendarService) {
        let fake = FakeCalendarStore()
        fake.items = [CalendarInfo(id: "work", title: "工作", color: .fallback, sourceTitle: "iCloud"),
                      CalendarInfo(id: "home", title: "个人", color: .fallback, sourceTitle: "iCloud")]
        fake.access = .granted
        let service = CalendarService(events: fake, preferences: CalendarPreferences(defaults: defaults))
        service.log = { _ in }
        return (fake, service)
    }

    // MARK: 开关与勾选

    func testOffByDefaultSoNothingShowsAndNothingIsRequested() {
        let (fake, service) = fixture()
        XCTAssertFalse(service.isEnabled)
        fake.stored = [event("会", "work")]
        service.dayListOpened()
        XCTAssertTrue(service.events(on: d).isEmpty)
        XCTAssertEqual(fake.requests, 0)
    }

    func testTurningItOnShowsEventsFromEveryCalendarUntilOneIsUnchecked() {
        let (fake, service) = fixture()
        fake.stored = [event("会", "work"), event("生日", "home")]
        service.setEnabled(true)
        XCTAssertEqual(service.events(on: d).map(\.title), ["会", "生日"])
        service.select("home", false)
        XCTAssertEqual(service.events(on: d).map(\.title), ["会"])
    }

    func testNoCalendarsCheckedMeansNoEvents() {
        let (fake, service) = fixture()
        fake.stored = [event("会", "work"), event("生日", "home")]
        service.setEnabled(true)
        service.select("work", false)
        service.select("home", false)
        XCTAssertTrue(service.events(on: d).isEmpty)
    }

    func testSelectionPersistsAndANewCalendarStaysOffOnceTheUserHasChosen() {
        let (fake, service) = fixture()
        service.setEnabled(true)
        service.select("home", false)
        let again = CalendarService(events: fake, preferences: CalendarPreferences(defaults: defaults))
        XCTAssertTrue(again.isEnabled)
        XCTAssertFalse(again.preferences.isSelected("home"))
        XCTAssertTrue(again.preferences.isSelected("work"))
        // 后来新增的日历不在明确的集合里：不显示。
        XCTAssertFalse(again.preferences.isSelected("later"))
    }

    func testNeverTouchedSelectionMeansEverythingIsOn() {
        let (_, service) = fixture()
        XCTAssertTrue(service.preferences.isSelected("anything"))
        XCTAssertNil(service.preferences.selectedIDs)
    }

    // MARK: 权限

    func testTurningItOnAsksTheSystemOnceAndOpeningListsNeverAsksAgain() async {
        let (fake, service) = fixture()
        fake.access = .notDetermined
        service.setEnabled(true)
        service.dayListOpened()
        service.settingsOpened()
        await settle()
        XCTAssertEqual(fake.requests, 1)
        XCTAssertTrue(service.isEnabled)
    }

    func testDeniedAccessTurnsTheSwitchBackOffAndIsNeverAskedAgain() async {
        let (fake, service) = fixture()
        fake.access = .notDetermined
        fake.granted = .denied
        service.setEnabled(true)
        await settle()
        XCTAssertEqual(fake.requests, 1)
        XCTAssertFalse(service.isEnabled)
        service.setEnabled(true)
        service.dayListOpened()
        await settle()
        XCTAssertEqual(fake.requests, 1, "拒绝以后不再弹权限框")
        XCTAssertTrue(service.events(on: d).isEmpty)
    }

    func testSwitchingOnWhileAlreadyDeniedFallsBackOffWithoutAsking() {
        let (fake, service) = fixture()
        fake.access = .denied
        service.setEnabled(true)
        XCTAssertFalse(service.isEnabled)
        XCTAssertEqual(fake.requests, 0)
    }

    func testRestrictedAccessShowsNothing() {
        let (fake, service) = fixture()
        fake.access = .restricted
        service.preferences.enabled = true
        fake.stored = [event("会", "work")]
        XCTAssertTrue(service.events(on: d).isEmpty)
        XCTAssertTrue(service.calendars().isEmpty)
    }

    func testOpeningADayListWhileEnabledButUndecidedAsksOnce() async {
        let (fake, service) = fixture()
        fake.access = .notDetermined
        service.preferences.enabled = true
        service.dayListOpened()
        service.dayListOpened()
        await settle()
        XCTAssertEqual(fake.requests, 1)
    }

    // MARK: 刷新

    func testCalendarChangeNotifiesSubscribersAndDropsTheCache() {
        let (fake, service) = fixture()
        service.setEnabled(true)
        fake.stored = [event("会", "work")]
        XCTAssertEqual(service.events(on: d).count, 1)
        var notified = 0
        let token = service.subscribe { notified += 1 }
        fake.stored = [event("会", "work"), event("新的会", "work", hour: 11)]
        fake.changed()
        XCTAssertEqual(notified, 1)
        XCTAssertEqual(service.events(on: d).count, 2)
        service.unsubscribe(token)
        fake.changed()
        XCTAssertEqual(notified, 1)
    }

    func testRepeatedReadsOfTheSameDayUseTheCache() {
        let (fake, service) = fixture()
        service.setEnabled(true)
        fake.stored = [event("会", "work")]
        _ = service.events(on: d)
        let after = fake.fetches
        _ = service.events(on: d)
        XCTAssertEqual(fake.fetches, after)
        service.dayChanged()
        _ = service.events(on: d)
        XCTAssertEqual(fake.fetches, after + 1)
    }

    func testRolloverAsksForTheNewDay() {
        let (fake, service) = fixture()
        service.setEnabled(true)
        let tomorrow = d.adding(days: 1)
        fake.stored = [event("今天", "work"), event("明天", "work", hour: 10, day: tomorrow)]
        XCTAssertEqual(service.events(on: d).map(\.title), ["今天"])
        service.dayChanged()
        XCTAssertEqual(service.events(on: tomorrow).map(\.title), ["明天"])
    }

    func testMultiDayEventReachesEveryDayItCovers() {
        let (fake, service) = fixture()
        service.setEnabled(true)
        fake.stored = [CalendarEvent(id: "trip", title: "出差", start: at(d, 9), end: at(d.adding(days: 2), 17),
                                     calendarID: "work", calendarTitle: "工作")]
        for offset in 0...2 {
            XCTAssertEqual(service.events(on: d.adding(days: offset)).map(\.title), ["出差"], "第 \(offset) 天")
        }
        XCTAssertTrue(service.events(on: d.adding(days: 3)).isEmpty)
    }

    // MARK: 点击、试用库

    func testClickingBuildsAnICalLinkAndNeverTouchesTheEventStore() {
        let (fake, service) = fixture()
        var opened: [URL] = []
        service.openURL = { opened.append($0); return true }
        let item = event("abc|123", "work")
        service.open(item)
        XCTAssertEqual(opened.map(\.scheme), ["ical"])
        XCTAssertEqual(opened.first?.host, "ekevent")
        XCTAssertEqual(opened.first?.path, "/abc")
        XCTAssertEqual(fake.requests, 0)
    }

    func testTrialLibraryKeepsItsPreferencesAwayFromTheUsersOwn() {
        let shared = scratchDefaults()
        let mine = CalendarPreferences(defaults: shared)
        let trial = CalendarPreferences(defaults: shared, library: URL(fileURLWithPath: "/tmp/errand-n45-a"))
        let other = CalendarPreferences(defaults: shared, library: URL(fileURLWithPath: "/tmp/errand-n45-b"))
        trial.enabled = true
        trial.select("home", false, all: ["home", "work"])
        XCTAssertFalse(mine.enabled, "试用库打开的开关不能留给正式应用")
        XCTAssertFalse(other.enabled)
        XCTAssertTrue(mine.isSelected("home"))
        mine.enabled = true
        XCTAssertTrue(trial.enabled)
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }
}