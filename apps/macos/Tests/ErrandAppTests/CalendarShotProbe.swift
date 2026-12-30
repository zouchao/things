// 截图探针（不是测试）：设置 ERRAND_CALENDAR_SHOTS=<目录> 才跑。在和 Errand.app 外观一样的宿主里拍
// （AppLookHost，N24）；窗口放在最后面（orderBack），不抢前台。N45，浅色、深色各一张：
// today（今天最上面的灰底块）、upcoming（计划里每天最上面）、tomorrow（明天）、tomorrow-tags（明天带标签筛选条）、
// tomorrow-multitag（明天，三个标签都选中的多胶囊条）、
// settings（设置 › 集成 › 日历那一节，N64）、
// denied（系统拒绝了日历权限）。事件全是假的，不读用户的日历。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class CalendarShotProbe: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 28)

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    private func capture(_ window: NSWindow, to path: String) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }

    private func at(_ day: LocalDay, _ hour: Int, _ minute: Int = 0) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: hour, minute: minute))!
    }

    private let blue = CalendarColor(red: 0.13, green: 0.45, blue: 0.85)
    private let green = CalendarColor(red: 0.35, green: 0.68, blue: 0.25)

    private func events() -> [CalendarEvent] {
        let tomorrow = d.adding(days: 1), after = d.adding(days: 2)
        return [
            CalendarEvent(id: "b1", title: "Ben 的生日", start: at(d, 0), end: at(d.adding(days: 1), 0),
                          isAllDay: true, calendarID: "home", calendarTitle: "个人", color: blue),
            CalendarEvent(id: "e1", title: "和 Lucas 去健身", start: at(d, 7), end: at(d, 8),
                          calendarID: "home", calendarTitle: "个人", color: blue),
            CalendarEvent(id: "e2", title: "和 Emma 喝咖啡", start: at(d, 8, 30), end: at(d, 9, 30),
                          calendarID: "home", calendarTitle: "个人", color: blue),
            CalendarEvent(id: "e3", title: "团队会", start: at(d, 11), end: at(d, 12),
                          calendarID: "work", calendarTitle: "工作", color: green),
            CalendarEvent(id: "e4", title: "预算回顾", start: at(d, 15, 30), end: at(d, 16, 30),
                          calendarID: "work", calendarTitle: "工作", color: green),
            CalendarEvent(id: "e5", title: "面试 Michael", start: at(tomorrow, 10), end: at(tomorrow, 11),
                          calendarID: "work", calendarTitle: "工作", color: green),
            CalendarEvent(id: "e6", title: "福利方案宣讲", start: at(tomorrow, 13), end: at(tomorrow, 14),
                          calendarID: "work", calendarTitle: "工作", color: green),
            CalendarEvent(id: "e7", title: "看牙医", start: at(after, 17, 30), end: at(after, 18, 30),
                          calendarID: "home", calendarTitle: "个人", color: blue),
            // 跨天：覆盖到的每一天都出现，后面几天画小竖条。
            CalendarEvent(id: "trip", title: "出差去上海", start: at(after, 9), end: at(d.adding(days: 4), 17),
                          calendarID: "work", calendarTitle: "工作", color: green),
        ]
    }

    private func service(_ access: CalendarAccess = .granted) -> CalendarService {
        let fake = FakeCalendarStore()
        fake.access = access
        fake.items = [CalendarInfo(id: "home", title: "个人", color: blue, sourceTitle: "iCloud"),
                      CalendarInfo(id: "work", title: "工作", color: green, sourceTitle: "iCloud"),
                      CalendarInfo(id: "family", title: "家人", color: CalendarColor(red: 0.85, green: 0.4, blue: 0.2),
                                   sourceTitle: "iCloud"),
                      CalendarInfo(id: "team", title: "团队日程", color: CalendarColor(red: 0.6, green: 0.3, blue: 0.7),
                                   sourceTitle: "工作账户")]
        fake.stored = events()
        let service = CalendarService(events: fake, preferences: CalendarPreferences(defaults: scratchDefaults()))
        service.log = { _ in }
        if access == .granted {
            service.setEnabled(true)
            service.select("family", false)
        } else {
            // 被拒时拨开关：开关退回关着，这一页说明去哪儿打开（真实的样子）。
            service.setEnabled(true)
        }
        return service
    }

    private func store() throws -> CoreTaskStore {
        let store = try CoreTaskStore.inMemory(today: d)
        let work = try store.createProject("工作")
        let home = try store.createProject("罗马假期")
        let today = [
            try store.create(title: "借 Emma 的旅行指南", notes: "", in: .project(home), after: nil),
            try store.create(title: "写完报销单", notes: "", in: .project(work), after: nil),
            try store.create(title: "确认周五的电话会", notes: "", in: .project(work), after: nil),
        ]
        try store.setWhen(today, .on(d, evening: false))
        let evening = [try store.create(title: "订晚饭的位子", notes: "", in: .project(home), after: nil)]
        try store.setWhen(evening, .on(d, evening: true))
        let tomorrow = [
            try store.create(title: "找几家餐馆", notes: "", in: .project(home), after: nil),
            try store.create(title: "重新提交设计提案", notes: "", in: .project(work), after: nil),
        ]
        try store.setWhen(tomorrow, .on(d.adding(days: 1), evening: false))
        let after = [try store.create(title: "订办公用品", notes: "", in: .project(work), after: nil)]
        try store.setWhen(after, .on(d.adding(days: 2), evening: false))
        let later = [try store.create(title: "计划周末徒步", notes: "", in: .project(home), after: nil)]
        try store.setWhen(later, .on(d.adding(days: 4), evening: false))
        return store
    }

    func testCaptureCalendar() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_CALENDAR_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_CALENDAR_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.CalendarShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        let localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
        defer { NSApp.appearance = nil }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            let store = try store()
            let main = MainWindowController(store: store, localizer: localizer,
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            main.list.calendar = service()
            let window = try XCTUnwrap(main.window)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 640), display: true)
            window.orderBack(nil)
            for (view, file) in [(ViewID.today, "today"), (.upcoming, "upcoming"), (.tomorrow, "tomorrow")] {
                main.show(view)
                try capture(window, to: "\(dir)/errand-calendar-\(file)-\(name).png")
            }
            // 明天带上标签筛选条：事件块在筛选条下面（3.15.8 修过「Tomorrow 里筛选条位置不对」，
            // 2026 的计划配图里筛选条就在标题下面，见 docs/things-reference 的 Calendar events 一节）。
            let errand = try store.createTag("跑腿")
            let office = try store.createTag("Office")
            let tagged = try store.query(.tomorrow).rows.map(\.id)
            try store.editTags(tagged, add: [errand, office], remove: [])
            main.show(.tomorrow)
            try capture(window, to: "\(dir)/errand-calendar-tomorrow-tags-\(name).png")
            // N44 的多胶囊筛选条：⌘-点按选中三个标签，事件块还整块在条下面（N45c）。
            let week = try store.createTag("本周")
            try store.editTags(tagged, add: [week], remove: [])
            main.show(.tomorrow)
            let pills = main.headerBar.tagBar.pills
            pills[1].click(additive: false)
            pills[2].click(additive: true)
            pills[3].click(additive: true)
            try capture(window, to: "\(dir)/errand-calendar-tomorrow-multitag-\(name).png")
            window.close()

            for (access, file) in [(CalendarAccess.granted, "settings"), (.denied, "denied")] {
                let settings = SettingsWindowController(store: store,
                                                        paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                        localizer: localizer, calendar: service(access),
                                                        secrets: InMemorySecretStore())
                settings.select(tab: "settings.tab.calendar")
                let pane = try XCTUnwrap(settings.window)
                pane.orderBack(nil)
                try capture(pane, to: "\(dir)/errand-calendar-\(file)-\(name).png")
                pane.close()
            }
        }
    }
}