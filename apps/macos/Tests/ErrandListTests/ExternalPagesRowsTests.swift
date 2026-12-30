// N65：搜索里 Teams／日历两页的行。窗口内的会议／事件按天分组（照计划页：日标题 ＋ 只读事件行，没有灰底块），
// 只列有事件的那几天；页内筛选按标题客户端过滤（折叠照快速查找那套）；功能没打开时是引导去设置的空态。
// 三页都只读：不能选、不能拖、不进 ⌘A、打印不带它们。点一行交给**这一页自己的**来源。
// 会议、事件、工单全是假的：不出网、不碰系统日历、不读真钥匙串。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList

/// 假的事件来源（形状照 CalendarService／TeamsService：关着时 events(on:) 是空的）。
@MainActor
private final class FakeEvents: CalendarEventsProviding {
    var isEnabled = true
    var byDay: [LocalDay: [CalendarEvent]] = [:]
    private(set) var opened: [CalendarEvent] = []
    private(set) var opens = 0
    private var handlers: [UInt64: () -> Void] = [:]
    private var next: UInt64 = 1

    func events(on day: LocalDay) -> [CalendarEvent] { isEnabled ? (byDay[day] ?? []) : [] }
    func subscribe(_ handler: @escaping () -> Void) -> UInt64 {
        let token = next; next += 1; handlers[token] = handler; return token
    }
    func unsubscribe(_ token: UInt64) { handlers[token] = nil }
    func open(_ event: CalendarEvent) { opened.append(event) }
    func dayListOpened() { opens += 1 }
    func changed() { for h in handlers.values { h() } }
    var subscriberCount: Int { handlers.count }
}

@MainActor
private final class FakeJira: JiraIssuesProviding {
    var isEnabled = true
    var stored: [JiraIssue] = []
    private(set) var opened: [JiraIssue] = []
    private(set) var opens = 0
    private var handlers: [UInt64: () -> Void] = [:]
    private var next: UInt64 = 1

    func issues() -> [JiraIssue] { isEnabled ? stored : [] }
    func subscribe(_ handler: @escaping () -> Void) -> UInt64 {
        let token = next; next += 1; handlers[token] = handler; return token
    }
    func unsubscribe(_ token: UInt64) { handlers[token] = nil }
    func open(_ issue: JiraIssue) { opened.append(issue) }
    func listOpened() { opens += 1 }
    func changed() { for h in handlers.values { h() } }
    var subscriberCount: Int { handlers.count }
}

@MainActor
final class ExternalPagesRowsTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 29)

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

    private func event(_ id: String, _ title: String, _ day: LocalDay, hour: Int = 9,
                       calendar: String = "work") -> CalendarEvent {
        CalendarEvent(id: id, title: title, start: at(day, hour), end: at(day, hour + 1),
                      calendarID: calendar, calendarTitle: calendar == "work" ? "工作" : "Teams")
    }

    private struct Fixture {
        let store: CoreTaskStore
        let list: TaskListController
        let teams: FakeEvents
        let apple: FakeEvents
        let jira: FakeJira
    }

    private func fixture(_ view: ViewID, teamsOn: Bool = true, appleOn: Bool = true, jiraOn: Bool = true,
                         wire: Bool = true) throws -> Fixture {
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try store.create(title: "买牛奶", notes: "", in: .inbox, after: nil)
        let teams = FakeEvents()
        teams.isEnabled = teamsOn
        teams.byDay = [
            d.adding(days: -2): [event("t-2", "窗口前的会", d.adding(days: -2), calendar: "teams")],
            d.adding(days: -1): [event("t-1", "昨天复盘", d.adding(days: -1), calendar: "teams")],
            d: [event("t0", "周会", d, calendar: "teams")],
            d.adding(days: 1): [event("t1", "明天的会", d.adding(days: 1), calendar: "teams")],
            d.adding(days: 8): [event("t8", "第八天的会", d.adding(days: 8), calendar: "teams")],
            d.adding(days: 9): [event("t9", "窗口外的会", d.adding(days: 9), calendar: "teams")],
        ]
        let apple = FakeEvents()
        apple.isEnabled = appleOn
        apple.byDay = [
            d: [event("a0", "苹果的会", d, hour: 11)],
            d.adding(days: 1): [event("a1", "看牙", d.adding(days: 1), hour: 14)],
        ]
        let jira = FakeJira()
        jira.isEnabled = jiraOn
        jira.stored = [
            JiraIssue(id: "1", key: "PROJ-1", summary: "修登录超时", statusName: "进行中", statusCategory: "indeterminate"),
            JiraIssue(id: "2", key: "PROJ-2", summary: "补文档", statusName: "待办", statusCategory: "new"),
        ]
        let list = TaskListController(store: store, view: view)
        if wire {
            list.calendar = CombinedEventsProvider(apple: apple, teams: teams)
            list.teams = teams
            list.appleCalendar = apple
            list.jira = jira
        }
        list.view.frame = NSRect(x: 0, y: 0, width: 480, height: 600)
        list.tableForTesting.layoutSubtreeIfNeeded()
        return Fixture(store: store, list: list, teams: teams, apple: apple, jira: jira)
    }

    private func titles(_ f: Fixture) -> [String] { f.list.modelForTesting.rows.map(\.title) }

    // MARK: 按天分组

    /// Teams 页：窗口内的会议按天分组，日标题 ＋ 事件行；没有事件的那一天不出现。
    func testTeamsPageGroupsMeetingsByDay() throws {
        let f = try fixture(.teams)
        defer { f.list.detach() }
        let rows = f.list.modelForTesting.rows
        XCTAssertEqual(rows.map(\.kind), [.header, .event, .header, .event, .header, .event, .header, .event])
        XCTAssertEqual(rows.filter { $0.kind == .event }.compactMap { $0.event?.title },
                       ["昨天复盘", "周会", "明天的会", "第八天的会"])
        XCTAssertEqual(rows.filter { $0.kind == .header }.map(\.section),
                       [.day(d.adding(days: -1)), .day(d), .day(d.adding(days: 1)), .day(d.adding(days: 8))])
        XCTAssertEqual(rows.filter { $0.kind == .event }.map(\.section),
                       [.day(d.adding(days: -1)), .day(d), .day(d.adding(days: 1)), .day(d.adding(days: 8))])
        XCTAssertNil(rows.first?.eventBlock, "照计划页：没有灰底块")
        XCTAssertEqual(f.list.modelForTesting.taskRows.count, 0, "核心任务不进这一页")
    }

    /// 日历页只有 Apple 事件，Teams 会议不混进来（那是 Teams 页的事）。
    func testCalendarPageShowsOnlyAppleEvents() throws {
        let f = try fixture(.calendar)
        defer { f.list.detach() }
        let rows = f.list.modelForTesting.rows
        XCTAssertEqual(rows.map(\.kind), [.header, .event, .header, .event])
        XCTAssertEqual(rows.compactMap { $0.event?.title }, ["苹果的会", "看牙"])
        XCTAssertEqual(rows.compactMap { $0.event?.calendarID }, ["work", "work"])
    }

    /// 窗口＝昨天到往后八天（和 TeamsService 的默认滚动窗口逐字一致）：窗口外的一律不显示。
    func testTheWindowIsYesterdayThroughEightDaysOut() throws {
        XCTAssertEqual(ExternalEventWindow.before, 1)
        XCTAssertEqual(ExternalEventWindow.after, 8)
        XCTAssertEqual(ExternalEventWindow.days(today: d), (-1...8).map { d.adding(days: $0) })
        for view in [ViewID.teams, .calendar] {
            let f = try fixture(view)
            defer { f.list.detach() }
            let shown = f.list.modelForTesting.rows.compactMap { $0.event?.id }
            XCTAssertFalse(shown.contains("t-2"), "\(view) 不含窗口前的")
            XCTAssertFalse(shown.contains("t9"), "\(view) 不含窗口外的")
            if view == .teams {
                XCTAssertEqual(shown, ["t-1", "t0", "t1", "t8"])
            }
        }
    }

    /// 同一天里全天在前、其余按开始时间（照 CalendarDay.events）；跨天的续日也算。
    func testWithinADayTheOrderIsTheCalendarOrder() throws {
        let f = try fixture(.calendar)
        defer { f.list.detach() }
        f.apple.byDay[d] = [
            event("a-late", "下午的会", d, hour: 15),
            event("a-early", "早上的会", d, hour: 8),
            CalendarEvent(id: "a-all", title: "出差", start: at(d, 0), end: at(d.adding(days: 1), 0), isAllDay: true),
        ]
        f.apple.changed()
        XCTAssertEqual(f.list.modelForTesting.rows.compactMap { $0.event?.title }, ["出差", "早上的会", "下午的会", "看牙"])
        XCTAssertNil(f.list.modelForTesting.rows.first { $0.event?.id == "a-all" }?.eventTime, "全天不写时间")
    }

    // MARK: 只读行与行高

    /// 事件行就是今天／计划里那一种只读行：CalendarEventView、16pt 行距，不能选、不能拖。
    func testRowsUseTheReadOnlyEventRowAndItsMetrics() throws {
        for view in [ViewID.teams, .calendar] {
            let f = try fixture(view)
            defer { f.list.detach() }
            let table = f.list.tableForTesting
            let rows = f.list.modelForTesting.rows
            for (i, row) in rows.enumerated() where row.kind == .event {
                XCTAssertTrue(table.view(atColumn: 0, row: i, makeIfNecessary: true) is CalendarEventView, "\(view) 第 \(i) 行")
                XCTAssertFalse(f.list.tableView(table, shouldSelectRow: i), "\(view) 第 \(i) 行不能选")
                XCTAssertNil(f.list.tableView(table, pasteboardWriterForRow: i), "\(view) 第 \(i) 行不能拖")
                let last = i == rows.count - 1 || rows[i + 1].kind == .header
                XCTAssertEqual(table.rect(ofRow: i).height,
                               TaskListModel.eventRowHeight + (last ? TaskListModel.eventGroupGap : 0),
                               "\(view) 第 \(i) 行：一天最后一行下面留出到下一天的空")
            }
            _ = f.list.perform(commandID: "select.all")
            XCTAssertTrue(f.list.selection.isEmpty)
            XCTAssertEqual(try XCTUnwrap(f.list.printDocument(title: "\(view)", listTags: [])).blocks.count, 0)
        }
    }

    // MARK: 页内筛选

    /// 按标题客户端过滤：只剩匹配的行，空掉的整天连标题一起消失。
    func testFilterKeepsOnlyMatchingTitles() throws {
        let f = try fixture(.teams)
        defer { f.list.detach() }
        f.list.setExternalFilter("会")
        XCTAssertEqual(f.list.externalFilter, "会")
        let rows = f.list.modelForTesting.rows
        XCTAssertEqual(rows.compactMap { $0.event?.title }, ["周会", "明天的会", "第八天的会"])
        XCTAssertEqual(rows.filter { $0.kind == .header }.map(\.section),
                       [.day(d), .day(d.adding(days: 1)), .day(d.adding(days: 8))], "昨天复盘那天整组消失")
        f.list.setExternalFilter("")
        XCTAssertEqual(f.list.modelForTesting.rows.compactMap { $0.event?.title },
                       ["昨天复盘", "周会", "明天的会", "第八天的会"])
    }

    /// 折叠照快速查找那套：大小写、全角、首尾空白都不影响。
    func testTheFilterFoldsLikeQuickFind() throws {
        let f = try fixture(.teams)
        defer { f.list.detach() }
        f.teams.byDay[d] = [event("t0", "Weekly STANDUP", d)]
        f.teams.changed()
        for needle in ["standup", "STANDUP", "ｓｔａｎｄｕｐ", "  StandUp  "] {
            f.list.setExternalFilter(needle)
            XCTAssertEqual(f.list.modelForTesting.rows.compactMap { $0.event?.id }, ["t0"], "「\(needle)」")
        }
        f.list.setExternalFilter("nope")
        XCTAssertEqual(f.list.modelForTesting.rows.map(\.kind), [.notice])
    }

    /// Jira 页过滤的是已取回工单的 summary（服务端 JQL 搜索不在这一轮）。
    func testJiraFilterMatchesTheSummary() throws {
        let f = try fixture(.jira)
        defer { f.list.detach() }
        XCTAssertEqual(titles(f), ["修登录超时", "补文档"])
        f.list.setExternalFilter("登录")
        XCTAssertEqual(titles(f), ["修登录超时"])
        f.list.setExternalFilter("ＤＯＣ")
        XCTAssertEqual(f.list.modelForTesting.rows.map(\.kind), [.notice], "summary 里没有 DOC")
        f.list.setExternalFilter("文档")
        XCTAssertEqual(titles(f), ["补文档"])
        // 折叠对 Jira 也一样成立（M2 发现原来只钉了「不匹配」，正向那半没钉）：
        // 全角、大小写不同的写法要真的命中英文 summary。
        f.jira.stored = [JiraIssue(id: "3", key: "PROJ-3", summary: "Fix LOGIN timeout",
                                  statusName: "进行中", statusCategory: "indeterminate")]
        f.jira.changed()
        for needle in ["login", "LOGIN", "ｌｏｇｉｎ", "  Login  "] {
            f.list.setExternalFilter(needle)
            XCTAssertEqual(titles(f), ["Fix LOGIN timeout"], "「\(needle)」要命中")
        }
    }

    /// 筛选后一条都不剩：一行说明，不是一片白。
    func testNoMatchesShowsANotice() throws {
        for (view, key) in [(ViewID.teams, "teams"), (.calendar, "calendar"), (.jira, "jira")] {
            let f = try fixture(view)
            defer { f.list.detach() }
            f.list.setExternalFilter("绝不存在的字")
            let rows = f.list.modelForTesting.rows
            XCTAssertEqual(rows.map(\.kind), [.notice], key)
            XCTAssertEqual(rows.first?.title, L10n.format("external.no_matches", "绝不存在的字"), key)
            XCTAssertEqual(rows.first?.id, "\(key):no_matches", key)
            XCTAssertFalse(f.list.tableView(f.list.tableForTesting, shouldSelectRow: 0), key)
        }
    }

    /// 换列表就清空筛选（和标签筛选同一条规矩）。
    func testTheFilterResetsWhenLeavingThePage() throws {
        let f = try fixture(.teams)
        defer { f.list.detach() }
        f.list.setExternalFilter("周会")
        XCTAssertEqual(f.list.modelForTesting.rows.compactMap { $0.event?.title }, ["周会"])
        f.list.show(.calendar)
        XCTAssertEqual(f.list.externalFilter, "")
        XCTAssertEqual(f.list.modelForTesting.rows.compactMap { $0.event?.title }, ["苹果的会", "看牙"])
    }

    // MARK: 未启用 / 空态

    /// 功能没打开：页内是引导去设置的那一行（入口本身照旧显示）。
    func testDisabledShowsTheSettingsNotice() throws {
        for (view, key) in [(ViewID.teams, "teams"), (.calendar, "calendar"), (.jira, "jira")] {
            let f = try fixture(view, teamsOn: key != "teams", appleOn: key != "calendar", jiraOn: key != "jira")
            defer { f.list.detach() }
            let rows = f.list.modelForTesting.rows
            XCTAssertEqual(rows.map(\.kind), [.notice], key)
            XCTAssertEqual(rows.first?.title, L10n["\(key).disabled"], key)
            XCTAssertEqual(rows.first?.id, "\(key):disabled", key)
            XCTAssertFalse(rows.first!.title.isEmpty)
            XCTAssertTrue(f.list.tableForTesting.view(atColumn: 0, row: 0, makeIfNecessary: true) is JiraEmptyView, key)
            // 筛选也不改这一行：没打开就是没打开。
            f.list.setExternalFilter("会")
            XCTAssertEqual(f.list.modelForTesting.rows.first?.title, L10n["\(key).disabled"], key)
        }
    }

    /// 没接来源（列表演示、冒烟）也是「去设置打开」，不是一片白。
    func testAnUnwiredPageShowsTheSameNotice() throws {
        for (view, key) in [(ViewID.teams, "teams"), (.calendar, "calendar"), (.jira, "jira")] {
            let f = try fixture(view, wire: false)
            defer { f.list.detach() }
            XCTAssertEqual(f.list.modelForTesting.rows.map(\.kind), [.notice], key)
            XCTAssertEqual(f.list.modelForTesting.rows.first?.title, L10n["\(key).disabled"], key)
        }
    }

    /// 开着但这段时间没有东西：普通的空态说明（不是「去设置」）。
    func testEnabledButEmptyShowsTheEmptyNotice() throws {
        for (view, key) in [(ViewID.teams, "teams"), (.calendar, "calendar"), (.jira, "jira")] {
            let f = try fixture(view)
            defer { f.list.detach() }
            f.teams.byDay = [:]
            f.apple.byDay = [:]
            f.jira.stored = []
            f.teams.changed()
            f.apple.changed()
            f.jira.changed()
            let rows = f.list.modelForTesting.rows
            XCTAssertEqual(rows.map(\.kind), [.notice], key)
            XCTAssertEqual(rows.first?.title, L10n["\(key).empty"], key)
            XCTAssertEqual(rows.first?.id, "\(key):empty", key)
        }
    }

    // MARK: 点开

    /// 点一行交给这一页自己的来源：Teams 页 → Teams（joinUrl），日历页 → Apple 日历，Jira 页 → 浏览器。
    func testClickingRoutesToTheOwningSource() throws {
        let teamsPage = try fixture(.teams)
        defer { teamsPage.list.detach() }
        let teamsCell = try XCTUnwrap(teamsPage.list.tableView(teamsPage.list.tableForTesting, viewFor: nil, row: 1) as? CalendarEventView)
        XCTAssertTrue(teamsCell.accessibilityPerformPress())
        XCTAssertEqual(teamsPage.teams.opened.map(\.id), ["t-1"])
        XCTAssertTrue(teamsPage.apple.opened.isEmpty, "不经 Apple 日历")
        XCTAssertTrue(teamsPage.list.selection.isEmpty, "只读：点了也不选中")

        let calendarPage = try fixture(.calendar)
        defer { calendarPage.list.detach() }
        let appleCell = try XCTUnwrap(calendarPage.list.tableView(calendarPage.list.tableForTesting, viewFor: nil, row: 1) as? CalendarEventView)
        XCTAssertTrue(appleCell.accessibilityPerformPress())
        XCTAssertEqual(calendarPage.apple.opened.map(\.id), ["a0"])
        XCTAssertTrue(calendarPage.teams.opened.isEmpty, "不经 Teams")

        let jiraPage = try fixture(.jira)
        defer { jiraPage.list.detach() }
        let jiraCell = try XCTUnwrap(jiraPage.list.tableView(jiraPage.list.tableForTesting, viewFor: nil, row: 0) as? JiraIssueView)
        XCTAssertTrue(jiraCell.accessibilityPerformPress())
        XCTAssertEqual(jiraPage.jira.opened.map(\.key), ["PROJ-1"])
    }

    /// 打开这一页只通知它自己的来源；别的列表照旧走合并源。
    func testOpeningThePageTellsOnlyItsOwnSource() throws {
        let f = try fixture(.teams)
        defer { f.list.detach() }
        XCTAssertEqual(f.teams.opens, 1)
        XCTAssertEqual(f.apple.opens, 0)
        XCTAssertEqual(f.jira.opens, 0)
        f.list.show(.calendar)
        XCTAssertEqual(f.apple.opens, 1)
        XCTAssertEqual(f.teams.opens, 1)
        f.list.show(.jira)
        XCTAssertEqual(f.jira.opens, 1)
        f.list.show(.today)
        XCTAssertEqual(f.teams.opens, 2, "今天页照旧经合并源通知两侧")
        XCTAssertEqual(f.apple.opens, 2)
        XCTAssertEqual(f.jira.opens, 1)
    }

    // MARK: 订阅

    /// 来源变了就重查这一页；退订以后不再跟着变。
    func testAChangeReloadsThePageAndDetachingUnsubscribes() throws {
        let f = try fixture(.teams)
        XCTAssertEqual(f.list.modelForTesting.rows.compactMap { $0.event?.title }.count, 4)
        f.teams.byDay[d.adding(days: 2)] = [event("t2", "新加的会", d.adding(days: 2))]
        f.teams.changed()
        XCTAssertEqual(f.list.modelForTesting.rows.compactMap { $0.event?.title },
                       ["昨天复盘", "周会", "明天的会", "新加的会", "第八天的会"])
        XCTAssertEqual(f.teams.subscriberCount, 2, "合并源一份、Teams 页一份")
        XCTAssertEqual(f.apple.subscriberCount, 2)
        XCTAssertEqual(f.jira.subscriberCount, 1)
        f.list.detach()
        XCTAssertEqual(f.teams.subscriberCount, 0)
        XCTAssertEqual(f.apple.subscriberCount, 0)
        XCTAssertEqual(f.jira.subscriberCount, 0)
    }

    /// 今天／计划照旧显示合并后的事件，收件箱一条外部行也没有。
    func testOtherListsAreUnaffected() throws {
        let f = try fixture(.today)
        defer { f.list.detach() }
        XCTAssertEqual(f.list.modelForTesting.rows.prefix(2).compactMap { $0.event?.title }, ["周会", "苹果的会"])
        XCTAssertEqual(f.list.modelForTesting.rows.prefix(2).map(\.eventBlock), [.first, .last], "今天照旧一整块灰底")
        f.list.show(.inbox)
        XCTAssertEqual(f.list.modelForTesting.taskRows.map(\.title), ["买牛奶"])
        XCTAssertTrue(f.list.modelForTesting.rows.allSatisfy { $0.kind != .event })
    }
}