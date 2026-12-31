// N65：搜索里 Jira／Teams／日历三页在 Errand.app 得到的外观里量一遍（N24、N38；AppLookHost）。
// 判据照今天／计划里那一种只读事件行（quickfind-lists-311.png，1px = 1pt）：13pt 字、16pt 行距，
// 按天分组时**没有**灰底块（照计划页），一天最后一行下面留 8 到下一天。
// 页内筛选框只在这三页出现。**浅色、深色各一遍**；会议、事件、工单全是假的，不出网、不碰系统日历。
//
// 取色的两条坑照 JiraLookTests／TeamsLookTests：位图带的是这台显示器的 ICC，期望色要换算到
// `rep.colorSpace` 再比；位图按 backingScaleFactor 放大，点坐标要乘 sx/sy 才是像素。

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
private final class LookPagesJiraStore: JiraIssueStore {
    var stored: [JiraIssue] = []
    var isConfigured: Bool { true }
    func fetchIssues() async throws -> [JiraIssue] { stored }
}

/// 假的 Apple 事件库（照 TeamsLookTests 里那一份）。
@MainActor
private final class LookPagesCalendarStore: CalendarEventStore {
    var stored: [CalendarEvent] = []
    var items: [CalendarInfo] = []
    var access: CalendarAccess { .granted }
    func requestAccess() async -> CalendarAccess { .granted }
    func calendars() -> [CalendarInfo] { items }
    func events(from: Date, to: Date) -> [CalendarEvent] { stored.filter { $0.start < to && $0.end > from } }
    func onChange(_ handler: @escaping () -> Void) {}
}

/// 假的 Teams 数据源：抓一次就把会议放进缓存（照 TeamsGraphStore 的可观察行为）。
@MainActor
private final class LookPagesTeamsStore: TeamsEventStoring {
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
        cache = stored.filter { $0.start < to && $0.end > from }
        handler?()
    }
    func joinURL(for eventID: String) -> URL? { URL(string: "https://teams.microsoft.com/l/meetup-join/\(eventID)") }
}

@MainActor
private final class LookPagesTeamsAuth: TeamsAuthenticating {
    var isLoggedIn: Bool { true }
    var isConfigured: Bool { true }
    func login() async throws {}
    func logout() {}   // 布局假实现恒 isLoggedIn=true，退出用不上（N71）
}

@MainActor
final class ExternalPagesLookTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 29)
    private let appleColor = CalendarColor(red: 0.85, green: 0.25, blue: 0.25)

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

    private func main(teamsOn: Bool = true, appleOn: Bool = true, jiraOn: Bool = true) async throws -> MainWindowController {
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try store.create(title: "买牛奶", notes: "", in: .inbox, after: nil)

        let appleStore = LookPagesCalendarStore()
        appleStore.items = [CalendarInfo(id: "work", title: "工作", color: appleColor, sourceTitle: "iCloud")]
        appleStore.stored = [
            CalendarEvent(id: "a-all", title: "生日", start: at(d, 0), end: at(d.adding(days: 1), 0), isAllDay: true,
                          calendarID: "work", calendarTitle: "工作", color: appleColor),
            CalendarEvent(id: "a0", title: "晨会", start: at(d, 11), end: at(d, 12),
                          calendarID: "work", calendarTitle: "工作", color: appleColor),
        ]
        let applePreferences = CalendarPreferences(defaults: scratchDefaults())
        applePreferences.enabled = appleOn
        let apple = CalendarService(events: appleStore, preferences: applePreferences)
        apple.log = { _ in }
        apple.openURL = { _ in true }

        let teamsStore = LookPagesTeamsStore()
        teamsStore.stored = [
            CalendarEvent(id: "t-all", title: "外出", start: at(d, 0), end: at(d.adding(days: 1), 0), isAllDay: true,
                          calendarID: GraphCalendar.id, calendarTitle: GraphCalendar.title, color: GraphCalendar.color),
            CalendarEvent(id: "t0", title: "周会", start: at(d, 9), end: at(d, 10),
                          calendarID: GraphCalendar.id, calendarTitle: GraphCalendar.title, color: GraphCalendar.color),
            CalendarEvent(id: "t1", title: "明天的会", start: at(d.adding(days: 1), 9), end: at(d.adding(days: 1), 10),
                          calendarID: GraphCalendar.id, calendarTitle: GraphCalendar.title, color: GraphCalendar.color),
        ]
        let auth = LookPagesTeamsAuth()
        let teamsPreferences = TeamsPreferences(defaults: scratchDefaults())
        teamsPreferences.enabled = teamsOn
        let noon = at(d, 12)
        let teams = TeamsService(store: teamsStore, auth: auth, preferences: teamsPreferences, now: { noon })
        teams.log = { _ in }
        teams.openURL = { _ in true }
        await teams.reloadAndWait()

        let jiraStore = LookPagesJiraStore()
        jiraStore.stored = [
            JiraIssue(id: "1", key: "PROJ-1", summary: "修登录超时", statusName: "进行中", statusCategory: "indeterminate",
                      dueDate: d.adding(days: 2), projectKey: "PROJ"),
            JiraIssue(id: "2", key: "PROJ-2", summary: "补文档", statusName: "待办", statusCategory: "new", projectKey: "PROJ"),
        ]
        let jiraPreferences = JiraPreferences(defaults: scratchDefaults())
        jiraPreferences.site = "example.atlassian.net"
        jiraPreferences.email = "me@example.com"
        jiraPreferences.jql = "assignee = currentUser()"
        jiraPreferences.enabled = jiraOn
        let jira = JiraService(store: jiraStore, preferences: jiraPreferences)
        jira.log = { _ in }
        jira.openURL = { _ in true }
        await jira.reloadAndWait()

        let controller = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                              dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                              defaults: scratchDefaults(), frameAutosaveName: nil)
        controller.list.calendar = CombinedEventsProvider(apple: apple, teams: teams)
        controller.list.teams = teams
        controller.list.appleCalendar = apple
        controller.list.jira = jira
        let window = try XCTUnwrap(controller.window)
        window.setFrame(NSRect(x: 100, y: 100, width: 900, height: 600), display: true)
        window.orderBack(nil)
        return controller
    }

    /// 三页的行：事件行 16pt（一天最后一行下面 +8），日标题照计划页那一档，单元格还是那两种只读行。
    /// 浅色、深色各一遍。
    func testTheThreePagesKeepTheReadOnlyRowMetricsInBothAppearances() async throws {
        defer { NSApp.appearance = nil }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            NSApp.appearance = appearance
            let controller = try await main()
            defer { controller.window?.close() }
            try XCTUnwrap(controller.window).appearance = appearance
            for (view, kinds) in [(ViewID.teams, [TaskListModel.Row.Kind.header, .event, .event, .header, .event]),
                                  (.calendar, [.header, .event, .event]),
                                  (.jira, [.jira, .jira])] {
                controller.show(view)
                let table = controller.list.tableForTesting
                table.layoutSubtreeIfNeeded()
                let rows = controller.list.modelForTesting.rows
                XCTAssertEqual(rows.map(\.kind), kinds, "\(view)（\(name.rawValue)）")
                XCTAssertEqual(table.numberOfRows, rows.count)
                XCTAssertEqual(table.rect(ofRow: 0).minY, 0)
                for (i, row) in rows.enumerated() {
                    let cell = table.view(atColumn: 0, row: i, makeIfNecessary: true)
                    switch row.kind {
                    case .event:
                        XCTAssertTrue(cell is CalendarEventView, "\(view) 第 \(i) 行（\(name.rawValue)）")
                        let last = i == rows.count - 1 || rows[i + 1].kind == .header
                        XCTAssertEqual(table.rect(ofRow: i).height,
                                       TaskListModel.eventRowHeight + (last ? TaskListModel.eventGroupGap : 0),
                                       "\(view) 第 \(i) 行（\(name.rawValue)）")
                        XCTAssertNil(row.eventBlock, "\(view) 没有灰底块")
                    case .header:
                        XCTAssertTrue(cell is SectionHeaderView, "\(view) 第 \(i) 行（\(name.rawValue)）")
                        let afterRows = i > 0 && rows[i - 1].kind != .header
                        XCTAssertEqual(table.rect(ofRow: i).height,
                                       TaskListModel.dayHeaderHeight + (afterRows ? TaskListModel.dayHeaderGap : 0),
                                       "\(view) 第 \(i) 行日标题（\(name.rawValue)）")
                    case .jira:
                        XCTAssertTrue(cell is JiraIssueView, "\(view) 第 \(i) 行（\(name.rawValue)）")
                        XCTAssertEqual(table.rect(ofRow: i).height, TaskListModel.jiraRowHeight)
                    default:
                        XCTFail("\(view) 第 \(i) 行不该是 \(row.kind)")
                    }
                }
                XCTAssertEqual(table.accessibilityLabel(), RowFormat.listTitle(view, today: d), "\(view) 的标题")
            }
        }
    }

    /// 全天事件的小竖条就是那一侧日历的颜色（Teams 紫 / 工作红），线左边什么都不画，也没有灰底块。
    /// 浅色、深色各一遍；期望色换算到 `rep.colorSpace` 再比，坐标乘 sx/sy。
    func testTheAllDayBarIsTheOwningCalendarColourAndThereIsNoBlock() async throws {
        defer { NSApp.appearance = nil }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            NSApp.appearance = appearance
            let controller = try await main()
            defer { controller.window?.close() }
            try XCTUnwrap(controller.window).appearance = appearance
            for (view, source) in [(ViewID.teams, GraphCalendar.color), (.calendar, appleColor)] {
                controller.show(view)
                let table = controller.list.tableForTesting
                table.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(table.bitmapImageRepForCachingDisplay(in: table.bounds))
                table.cacheDisplay(in: table.bounds, to: rep)
                let space = try XCTUnwrap(rep.colorSpace)
                var ink = NSColor.black, bg = NSColor.black, block = NSColor.black
                table.effectiveAppearance.performAsCurrentDrawingAppearance {
                    ink = Theme.calendarInk(source).usingColorSpace(space)!
                    bg = Theme.bg.usingColorSpace(space)!
                    block = Theme.eventBlock.usingColorSpace(space)!
                }
                let sx = CGFloat(rep.pixelsWide) / table.bounds.width
                let sy = CGFloat(rep.pixelsHigh) / table.bounds.height
                func same(_ x: Int, _ y: Int, _ want: NSColor, _ label: String) {
                    guard let got = rep.colorAt(x: Int(CGFloat(x) * sx), y: Int(CGFloat(y) * sy)) else {
                        return XCTFail("取不到像素 (\(x),\(y))")
                    }
                    XCTAssertEqual(got.redComponent, want.redComponent, accuracy: 0.02, "\(label) 红（\(view) \(name.rawValue)）")
                    XCTAssertEqual(got.greenComponent, want.greenComponent, accuracy: 0.02, "\(label) 绿（\(view) \(name.rawValue)）")
                    XCTAssertEqual(got.blueComponent, want.blueComponent, accuracy: 0.02, "\(label) 蓝（\(view) \(name.rawValue)）")
                }
                // 第 0 行是日标题，第 1 行是全天事件：没有块，所以内容直接从复选框那条线开始（不内缩 10）。
                let row = table.rect(ofRow: 1)
                let left = Int(ListMetrics.leading)
                same(left + 1, Int(row.minY + TaskListModel.eventRowHeight / 2), ink, "全天小竖条")
                same(left - 4, Int(row.midY), bg, "线左边什么都不画")
                same(left - 20, Int(row.midY), bg, "没有复选框")
                same(left + 1, Int(row.minY + 1), bg, "竖条上面是正文底，不是灰底块")
                XCTAssertNotEqual(block.redComponent, bg.redComponent, accuracy: 0.002,
                                  "灰底块和正文底本来是两个颜色，这条断言才有意义")
            }
        }
    }

    /// 页内筛选框只在这三页出现，别的列表没有；打了字就只剩匹配的行。
    func testTheFilterFieldAppearsOnlyOnThesePagesAndFilters() async throws {
        let controller = try await main()
        defer { controller.window?.close() }
        let window = try XCTUnwrap(controller.window)
        for view in [ViewID.teams, .calendar, .jira] {
            controller.show(view)
            window.contentView?.layoutSubtreeIfNeeded()
            let field = try XCTUnwrap(controller.headerBar.searchFieldForTesting, "\(view) 有筛选框")
            XCTAssertFalse(controller.headerBar.isHidden, "\(view) 的头部这一行看得见")
            XCTAssertEqual(field.placeholderString, L10n["external.filter_placeholder"])
            XCTAssertGreaterThan(field.frame.width, 0)
            XCTAssertGreaterThan(field.frame.height, 0)
        }
        for view in [ViewID.inbox, .today, .upcoming, .anytime, .someday, .logbook] {
            controller.show(view)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertNil(controller.headerBar.searchFieldForTesting, "\(view) 没有筛选框")
        }
        controller.show(.teams)
        controller.headerBar.onSearch?("周会")
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.list.modelForTesting.rows.compactMap { $0.event?.title }, ["周会"])
        XCTAssertEqual(controller.headerBar.searchFieldForTesting?.stringValue, "周会")
        controller.headerBar.onSearch?("")
        XCTAssertEqual(controller.list.modelForTesting.rows.compactMap { $0.event?.title }, ["外出", "周会", "明天的会"])
    }

    /// 功能关着：三页各自是「去设置打开」的一行说明（77pt 的空态行），不是一片白。浅色、深色各一遍。
    func testDisabledPagesShowTheSettingsNoticeInBothAppearances() async throws {
        defer { NSApp.appearance = nil }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            NSApp.appearance = appearance
            let controller = try await main(teamsOn: false, appleOn: false, jiraOn: false)
            defer { controller.window?.close() }
            try XCTUnwrap(controller.window).appearance = appearance
            for (view, key) in [(ViewID.teams, "teams"), (.calendar, "calendar"), (.jira, "jira")] {
                controller.show(view)
                let table = controller.list.tableForTesting
                table.layoutSubtreeIfNeeded()
                XCTAssertEqual(controller.list.modelForTesting.rows.map(\.kind), [.notice], "\(view)（\(name.rawValue)）")
                XCTAssertEqual(controller.list.modelForTesting.rows.first?.title, L10n["\(key).disabled"])
                XCTAssertEqual(table.numberOfRows, 1)
                XCTAssertEqual(table.rect(ofRow: 0).height, TaskListModel.noticeHeight)
                XCTAssertTrue(table.view(atColumn: 0, row: 0, makeIfNecessary: true) is JiraEmptyView)
            }
        }
    }
}