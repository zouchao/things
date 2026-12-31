// N45 设置 › 日历事件：总开关、勾选的日历、系统权限状态。用假的事件库，不碰系统日历。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class CalendarSettingsTests: XCTestCase {
    private var localizer: Localizer!

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
    }

    private func fixture(access: CalendarAccess = .granted,
                         calendars: [CalendarInfo] = [
                            CalendarInfo(id: "work", title: "工作", color: .fallback, sourceTitle: "iCloud"),
                            CalendarInfo(id: "home", title: "个人", color: .fallback, sourceTitle: "iCloud"),
                         ]) throws -> (SettingsWindowController, CalendarService, FakeCalendarStore) {
        let fake = FakeCalendarStore()
        fake.access = access
        fake.items = calendars
        let service = CalendarService(events: fake, preferences: CalendarPreferences(defaults: scratchDefaults()))
        service.log = { _ in }
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        let settings = SettingsWindowController(store: store, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                localizer: localizer, calendar: service, secrets: InMemorySecretStore())
        settings.select(tab: "settings.tab.calendar")
        return (settings, service, fake)
    }

    private func boxes(_ settings: SettingsWindowController) -> [NSButton] {
        settings.calendarList.arrangedSubviews.compactMap { row in
            (row as? NSStackView)?.arrangedSubviews.compactMap { $0 as? NSButton }.first
        }
    }

    func testTheSwitchIsOffUntilTheUserTurnsItOn() throws {
        let (settings, service, _) = try fixture()
        XCTAssertEqual(try integrationSwitch("calendar", in: settings).state, .off)
        XCTAssertFalse(service.isEnabled)
        try setIntegration("calendar", true, in: settings)
        XCTAssertTrue(service.isEnabled)
    }

    func testEveryCalendarIsListedAndCheckedAtFirst() throws {
        // N73：关着时一次也不读日历，所以打开以后才列。
        let (settings, _, _) = try fixture()
        XCTAssertTrue(boxes(settings).isEmpty, "关着不列日历")
        try setIntegration("calendar", true, in: settings)
        let boxes = boxes(settings)
        XCTAssertEqual(boxes.map(\.title), ["工作", "个人"])
        XCTAssertTrue(boxes.allSatisfy { $0.state == .on })
        XCTAssertEqual(settings.calendarEmpty.stringValue, "")
    }

    /// N69 重锚（coordinator 已批）：取消勾选先入暂存（偏好没写、事件还在），保存才落盘并真的停事件。
    /// 「取消勾选真的停事件」「重画以后还是取消的」原样保留。
    func testUncheckingACalendarPersistsAndStopsItsEvents() throws {
        let (settings, service, fake) = try fixture()
        fake.stored = [CalendarEvent(id: "e", title: "生日", start: Date(), end: Date().addingTimeInterval(3600),
                                     calendarID: "home", calendarTitle: "个人")]
        try setIntegration("calendar", true, in: settings)
        let home = try XCTUnwrap(boxes(settings).first { $0.title == "个人" })
        home.state = .off
        home.sendAction(home.action, to: home.target)
        XCTAssertTrue(service.preferences.isSelected("home"), "编辑只入暂存，偏好还没写")
        XCTAssertFalse(service.events(on: LocalDay.today()).isEmpty, "没保存事件还在")
        XCTAssertTrue(settings.integrationSaveButton.isEnabled, "有未保存改动")
        settings.integrationSaveButton.sendAction(settings.integrationSaveButton.action,
                                                 to: settings.integrationSaveButton.target)
        XCTAssertFalse(service.preferences.isSelected("home"))
        XCTAssertTrue(service.events(on: LocalDay.today()).isEmpty)
        XCTAssertFalse(settings.integrationSaveButton.isEnabled, "保存完没有改动了")
        // 重画以后还是取消的。
        settings.refreshCalendar()
        XCTAssertEqual(try XCTUnwrap(boxes(settings).first { $0.title == "个人" }).state, .off)
    }

    func testUncheckingEverythingSaysSo() throws {
        let (settings, _, _) = try fixture()
        try setIntegration("calendar", true, in: settings)
        XCTAssertFalse(boxes(settings).isEmpty)
        for box in boxes(settings) {
            box.state = .off
            box.sendAction(box.action, to: box.target)
        }
        XCTAssertEqual(settings.calendarEmpty.stringValue, localizer["settings.calendar.none_selected"])
    }

    func testNoCalendarsSaysToAddAnAccount() throws {
        let (settings, _, _) = try fixture(calendars: [])
        try setIntegration("calendar", true, in: settings)
        XCTAssertEqual(settings.calendarEmpty.stringValue, localizer["settings.calendar.no_calendars"])
        XCTAssertTrue(boxes(settings).isEmpty)
    }

    func testDeniedShowsTheExplanationAndTheSystemSettingsButton() throws {
        let (settings, service, _) = try fixture(access: .denied)
        XCTAssertEqual(settings.calendarPermission.stringValue, localizer["settings.calendar.permission.denied"])
        XCTAssertFalse(settings.calendarOpenSystem.isHidden)
        XCTAssertFalse(settings.calendarBlocked.isHidden)
        XCTAssertEqual(settings.calendarBlocked.stringValue, localizer["settings.calendar.denied"])
        XCTAssertTrue(settings.calendarAuthorize.isHidden)
        // 已经拒绝：拨开关也不会再问系统，开关退回关着。
        try setIntegration("calendar", true, in: settings)
        XCTAssertFalse(service.isEnabled)
        XCTAssertEqual(try integrationSwitch("calendar", in: settings).state, .off)
    }

    func testRestrictedExplainsTheManagementSettings() throws {
        let (settings, _, _) = try fixture(access: .restricted)
        XCTAssertEqual(settings.calendarBlocked.stringValue, localizer["settings.calendar.restricted"])
        XCTAssertTrue(settings.calendarOpenSystem.isHidden)
    }

    func testUndecidedOffersGrantAccessAndTurningItOnAsksOnce() async throws {
        let (settings, _, fake) = try fixture(access: .notDetermined)
        XCTAssertFalse(settings.calendarAuthorize.isHidden)
        XCTAssertEqual(settings.calendarPermission.stringValue, localizer["settings.calendar.permission.not_determined"])
        try setIntegration("calendar", true, in: settings)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(fake.requests, 1)
        settings.refreshCalendar()
        XCTAssertEqual(settings.calendarPermission.stringValue, localizer["settings.calendar.permission.granted"])
        XCTAssertTrue(settings.calendarAuthorize.isHidden)
    }

    /// N73：关掉以后一次都不读 EventKit——事件不读，日历列表也不读（设置窗口还开着、跨日、手动重读都算）。
    func testNothingReadsEventKitWhileOff() throws {
        let (settings, service, fake) = try fixture()
        fake.stored = [CalendarEvent(id: "e", title: "生日", start: Date(), end: Date().addingTimeInterval(3600),
                                     calendarID: "home", calendarTitle: "个人")]
        try setIntegration("calendar", true, in: settings)
        XCTAssertFalse(service.events(on: .today()).isEmpty)
        try setIntegration("calendar", false, in: settings)
        let events = fake.fetches, lists = fake.lists
        service.reload()
        service.dayChanged()
        fake.changed()
        settings.refreshCalendar()
        XCTAssertTrue(service.events(on: .today()).isEmpty)
        XCTAssertEqual(fake.fetches, events, "不读事件")
        XCTAssertEqual(fake.lists, lists, "也不读日历列表")
        XCTAssertTrue(boxes(settings).isEmpty)
    }

    /// N73：有没保存的勾选时关掉再打开：暂存还在、关着的那会儿不给保存（列表没露着）。
    func testAPendingSelectionSurvivesTurningTheSwitchOffAndOn() throws {
        let (settings, service, _) = try fixture()
        try setIntegration("calendar", true, in: settings)
        let home = try XCTUnwrap(boxes(settings).first { $0.title == "个人" })
        home.state = .off
        home.sendAction(home.action, to: home.target)
        try setIntegration("calendar", false, in: settings)
        XCTAssertFalse(settings.integrationSaveButton.isEnabled)
        try setIntegration("calendar", true, in: settings)
        XCTAssertEqual(try XCTUnwrap(boxes(settings).first { $0.title == "个人" }).state, .off)
        XCTAssertTrue(settings.integrationSaveButton.isEnabled)
        XCTAssertTrue(service.preferences.isSelected("home"), "一直没写偏好")
    }
}
