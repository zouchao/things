// N53 Task 7：Teams 会议在列表里的样子，在 Errand.app 得到的外观里量一遍（N24、N38；AppLookHost）。
// 判据来自 Things 的日历事件行（docs/things-reference/README.md「Calendar events」，
// quickfind-lists-311.png 1px = 1pt）：今天页一整块浅灰底，13pt 字、16pt 行距、块上下各 8、块下到任务 28。
// **Teams 会议和 Apple 事件在同一个块里、同一种行**，来源只靠日历颜色（Teams 紫）区分，不另做一种行。
// 会议和日历都是假的：不出网、不碰系统日历。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

/// 假的 Teams 数据源：抓一次就把会议放进缓存（照 TeamsGraphStore 的可观察行为）。
@MainActor
private final class LookTeamsStore: TeamsEventStoring {
    var stored: [CalendarEvent] = []
    var access: CalendarAccess { .granted }
    private var cache: [CalendarEvent] = []
    private var handler: (() -> Void)?

    func requestAccess() async -> CalendarAccess { .granted }
    func calendars() -> [CalendarInfo] {
        [CalendarInfo(id: GraphCalendar.id, title: GraphCalendar.title,
                      color: GraphCalendar.color, sourceTitle: "Microsoft Teams")]
    }
    func events(from: Date, to: Date) -> [CalendarEvent] { cache.filter { $0.start < to && $0.end > from } }
    func onChange(_ handler: @escaping () -> Void) { self.handler = handler }
    func fetch(from: Date, to: Date) async throws {
        cache = stored
        handler?()
    }
    func joinURL(for eventID: String) -> URL? { URL(string: "https://teams.microsoft.com/l/meetup-join/\(eventID)") }
}

@MainActor
private final class LookTeamsAuth: TeamsAuthenticating {
    var isLoggedIn: Bool { true }
    var isConfigured: Bool { true }
    func login() async throws {}
    func logout() {}   // 布局假实现恒 isLoggedIn=true，退出用不上（N71）
}

/// 假的 Apple 事件库。
@MainActor
private final class LookCalendarStore: CalendarEventStore {
    var stored: [CalendarEvent] = []
    var access: CalendarAccess { .granted }
    func requestAccess() async -> CalendarAccess { .granted }
    func calendars() -> [CalendarInfo] {
        [CalendarInfo(id: "work", title: "工作", color: CalendarColor(red: 0.85, green: 0.25, blue: 0.25),
                      sourceTitle: "iCloud")]
    }
    func events(from: Date, to: Date) -> [CalendarEvent] { stored.filter { $0.start < to && $0.end > from } }
    func onChange(_ handler: @escaping () -> Void) {}
}

@MainActor
final class TeamsLookTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 29)
    /// Teams 紫在 sRGB 里的分量（GraphCalendar.color = 0.38 / 0.40 / 0.78）。
    private let teamsLightHex: UInt32 = 0x6166C7

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private func at(_ day: LocalDay, _ hour: Int) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: hour))!
    }

    private func main() async throws -> MainWindowController {
        let store = try CoreTaskStore.inMemory(today: d)
        let id = try store.create(title: "买牛奶", notes: "", in: .inbox, after: nil)
        try store.setWhen([id], .on(d, evening: false))

        let appleStore = LookCalendarStore()
        appleStore.stored = [
            CalendarEvent(id: "a1", title: "晨会", start: at(d, 11), end: at(d, 12),
                          calendarID: "work", calendarTitle: "工作",
                          color: CalendarColor(red: 0.85, green: 0.25, blue: 0.25)),
        ]
        let apple = CalendarService(events: appleStore, preferences: CalendarPreferences(defaults: scratchDefaults()))
        apple.log = { _ in }
        apple.setEnabled(true)

        let teamsStore = LookTeamsStore()
        teamsStore.stored = [
            CalendarEvent(id: "t0", title: "外出", start: at(d, 0), end: at(d.adding(days: 1), 0), isAllDay: true,
                          calendarID: GraphCalendar.id, calendarTitle: GraphCalendar.title, color: GraphCalendar.color),
            CalendarEvent(id: "t1", title: "周会", start: at(d, 9), end: at(d, 10),
                          calendarID: GraphCalendar.id, calendarTitle: GraphCalendar.title, color: GraphCalendar.color),
            CalendarEvent(id: "t2", title: "明天的会", start: at(d.adding(days: 1), 9), end: at(d.adding(days: 1), 10),
                          calendarID: GraphCalendar.id, calendarTitle: GraphCalendar.title, color: GraphCalendar.color),
        ]
        let teams = TeamsService(store: teamsStore, auth: LookTeamsAuth(),
                                 preferences: TeamsPreferences(defaults: scratchDefaults()))
        teams.log = { _ in }
        teams.openURL = { _ in true }
        teams.setEnabled(true)
        await teams.reloadAndWait()

        let controller = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                              dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                              defaults: scratchDefaults(), frameAutosaveName: nil)
        controller.list.calendar = CombinedEventsProvider(apple: apple, teams: teams)
        let window = try XCTUnwrap(controller.window)
        window.setFrame(NSRect(x: 100, y: 100, width: 900, height: 600), display: true)
        window.orderBack(nil)
        controller.show(.today)
        controller.list.tableForTesting.layoutSubtreeIfNeeded()
        return controller
    }

    /// 三行事件（Teams 全天、Teams 09:00、Apple 11:00）在同一个灰底块里，行高/内边距/块下的空照日历。
    func testTeamsAndAppleEventsShareOneBlockWithTheCalendarRowMetrics() async throws {
        let controller = try await main()
        defer { controller.window?.close() }
        let table = controller.list.tableForTesting
        let rows = controller.list.modelForTesting.rows
        XCTAssertEqual(rows.prefix(3).compactMap { $0.event?.title }, ["外出", "周会", "晨会"],
                       "全天在前，其余按开始时间；两边交错在一段里")
        XCTAssertEqual(rows.prefix(3).map(\.eventBlock), [.first, .middle, .last], "一整块，不是三块")
        XCTAssertEqual(table.rect(ofRow: 0).height, TaskListModel.eventRowHeight + TaskListModel.eventBlockPadding)
        XCTAssertEqual(table.rect(ofRow: 1).height, TaskListModel.eventRowHeight)
        XCTAssertEqual(table.rect(ofRow: 2).height, TaskListModel.eventRowHeight + TaskListModel.eventBlockPadding
                       + TaskListModel.eventBlockGap)
        XCTAssertEqual(TaskListModel.eventRowHeight, 16)
        XCTAssertEqual(TaskListModel.eventBlockPadding, 8)
        XCTAssertEqual(table.rect(ofRow: 0).minY, 0)
        // 事件在任务上面，任务行照旧 28。
        XCTAssertEqual(table.rect(ofRow: 3).height, TaskListModel.rowHeight)
        XCTAssertLessThan(table.rect(ofRow: 2).maxY, table.rect(ofRow: 3).minY + 1)
        // 同一种只读行视图，没有为 Teams 另做一种。
        for row in 0..<3 {
            XCTAssertTrue(table.view(atColumn: 0, row: row, makeIfNecessary: true) is CalendarEventView, "第 \(row) 行")
        }
        XCTAssertFalse(table.view(atColumn: 0, row: 0, makeIfNecessary: true) is JiraIssueView)
        // 有时刻的两行都写时间（各按自己的开始时刻，系统的短时间格式），位置算法同一条（左边内缩 10）。
        XCTAssertNotNil(rows[1].eventTime)
        XCTAssertNotNil(rows[2].eventTime)
        XCTAssertNotEqual(rows[1].eventTime, rows[2].eventTime)
        XCTAssertNil(rows[0].eventTime, "全天画小竖条，不写时间")
        XCTAssertEqual(rows[0].eventColor, GraphCalendar.color)
        XCTAssertEqual(rows[0].eventSpoken, L10n.format("calendar.event.spoken", L10n["calendar.all_day"], "外出",
                                                       L10n.format("calendar.from_calendar", "Teams")))
    }

    /// 全天 Teams 会议的小竖条就是 Teams 紫（来源靠颜色区分）。**浅色、深色各一遍。**
    /// 取色照 JiraLookTests 的教训：位图带的是这台显示器的 ICC，期望色要换算到 `rep.colorSpace` 再比。
    func testTheTeamsAllDayBarIsTheTeamsCalendarColour() async throws {
        defer { NSApp.appearance = nil }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            NSApp.appearance = appearance
            let controller = try await main()
            defer { controller.window?.close() }
            let window = try XCTUnwrap(controller.window)
            window.appearance = appearance
            let table = controller.list.tableForTesting
            table.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(table.bitmapImageRepForCachingDisplay(in: table.bounds))
            table.cacheDisplay(in: table.bounds, to: rep)
            let space = try XCTUnwrap(rep.colorSpace)
            var teams = NSColor.black, apple = NSColor.black, block = NSColor.black
            table.effectiveAppearance.performAsCurrentDrawingAppearance {
                teams = Theme.calendarInk(GraphCalendar.color).usingColorSpace(space)!
                apple = Theme.calendarInk(CalendarColor(red: 0.85, green: 0.25, blue: 0.25)).usingColorSpace(space)!
                block = Theme.eventBlock.usingColorSpace(space)!
            }
            // 色标本身也钉住（在 sRGB 里比，和显示器的 ICC 无关）：改了 GraphCalendar.color 不会两边一起变还照样绿。
            if name == .aqua {
                // 动态色要在这一页窗口的外观里解析（同上面取 teams/apple/block 的写法）：放在闭包外面时
                // 解析用的是系统外观，深色系统下会拿到深色变体却和浅色 hex 比，假红（N54）。
                var srgb = NSColor.black
                table.effectiveAppearance.performAsCurrentDrawingAppearance {
                    srgb = Theme.calendarInk(GraphCalendar.color).usingColorSpace(.sRGB)!
                }
                let want = Theme.rgb(teamsLightHex)
                XCTAssertEqual(srgb.redComponent, want.redComponent, accuracy: 0.005)
                XCTAssertEqual(srgb.greenComponent, want.greenComponent, accuracy: 0.005)
                XCTAssertEqual(srgb.blueComponent, want.blueComponent, accuracy: 0.005)
            }
            // 位图是按窗口 backingScaleFactor 放大的（Retina 上 2×），下面这些坐标都是**点**，
            // 取像素前要换算到像素，否则读的是左上角四分之一那块（N54；写法照 ChecklistDesignTests）。
            // 1× 时 sx=sy=1，换算就是恒等，锁屏/非 Retina 下行为不变。
            let sx = CGFloat(rep.pixelsWide) / table.bounds.width
            let sy = CGFloat(rep.pixelsHigh) / table.bounds.height
            func same(_ x: Int, _ y: Int, _ want: NSColor, _ label: String) {
                guard let got = rep.colorAt(x: Int(CGFloat(x) * sx), y: Int(CGFloat(y) * sy)) else { return XCTFail("取不到像素 (\(x),\(y))") }
                XCTAssertEqual(got.redComponent, want.redComponent, accuracy: 0.02, "\(label) 红（\(name.rawValue)）")
                XCTAssertEqual(got.greenComponent, want.greenComponent, accuracy: 0.02, "\(label) 绿（\(name.rawValue)）")
                XCTAssertEqual(got.blueComponent, want.blueComponent, accuracy: 0.02, "\(label) 蓝（\(name.rawValue)）")
            }
            // 第一行（全天 Teams）的小竖条：块左边内缩 10，宽 3、高 8，垂直居中在 16pt 的行里。
            let barX = Int(ListMetrics.leading) + 10 + 1
            let barY = Int(TaskListModel.eventBlockPadding + TaskListModel.eventRowHeight / 2)
            same(barX, barY, teams, "Teams 小竖条")
            XCTAssertNotEqual(teams.redComponent, apple.redComponent, accuracy: 0.05,
                              "Teams 紫和这个日历的红不是同一个颜色（\(name.rawValue)）")
            // 竖条右边到标题之间是块底（不是竖条的颜色），左边也是块底：竖条只有 3pt 宽。
            same(barX + 4, barY, block, "竖条右边是块底")
            same(barX - 3, barY, block, "竖条左边是块底")
            // 块的左右边和复选框那条线、右边距对齐（照 CalendarLookTests）。
            let left = Int(ListMetrics.leading), right = Int(table.bounds.width - ListMetrics.trailing)
            same(left + 2, 4, block, "块从复选框那条线开始")
            same(right - 3, 4, block, "块到线的右边为止")
        }
    }

    /// 计划页：Teams 会议也在每一天标题下面，和 Apple 事件一样**没有**灰底块。
    func testUpcomingShowsTeamsMeetingsUnderEachDayWithoutABlock() async throws {
        let controller = try await main()
        defer { controller.window?.close() }
        controller.show(.upcoming)
        let rows = controller.list.modelForTesting.rows
        let events = rows.filter { $0.kind == .event }
        XCTAssertEqual(events.compactMap { $0.event?.title }, ["明天的会"])
        XCTAssertTrue(events.allSatisfy { $0.eventBlock == nil }, "计划里没有块")
        XCTAssertEqual(events.first?.section, .day(d.adding(days: 1)))
    }
}