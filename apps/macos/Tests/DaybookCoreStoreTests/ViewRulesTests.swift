// requirements.md §2.2 视图决策表，一行一个测试。D = 2026-12-18。
// 原来断言 B3 的 ViewRules.swift（界面自己的一份规则）；B5 删掉了那份实现，规则只在核心里
// （daybook-core 的 views.rs，B2 的 tests/views.rs 逐行覆盖）。这里用同样的行断言核心经 FFI
// 返回的结果，保证界面看到的与表一致。

import XCTest
import DaybookStore
@testable import DaybookCoreStore

@MainActor
final class ViewRulesTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var store: CoreTaskStore!

    override func setUp() async throws {
        store = try CoreTaskStore.inMemory(today: d)
    }

    /// 造一个任务，返回它出现在哪些系统视图和容器列表里。
    private func views(_ when: When, deadline: LocalDay? = nil, in container: Container = .none,
                       parentDormant: Bool = false) throws -> Set<ViewID> {
        let view: ViewID
        switch container {
        case .none: view = .anytime
        case .project:
            view = .project(try store.createProject("P", when: parentDormant ? .someday : .anytime))
        case .area: view = .area(try store.createArea("A"))
        }
        let id = try store.create(title: "t", notes: "", in: view, after: nil)
        if when == .inbox { try store.move([id], to: .inbox) } else if when != .anytime { try store.setWhen([id], when) }
        if let deadline { try store.setDeadline([id], deadline) }
        return try membership(of: id, also: view)
    }

    /// 系统视图、侧边栏里的列表，再加上 `also`（休眠项目不在侧边栏里）。
    private func system(_ views: Set<ViewID>) -> Set<ViewID> { views.intersection(ViewID.system) }

    private func membership(of id: TaskID, also: ViewID? = nil) throws -> Set<ViewID> {
        var lists = ViewID.system
        lists += try store.sidebar().projects.map { .project($0.id) }
        lists += try store.sidebar().areas.map { .area($0.id) }
        if let also, !lists.contains(also) { lists.append(also) }
        return Set(try lists.filter { try store.query($0).rows.contains { $0.id == id } })
    }

    func testUnfiledWithoutDeadlineIsInbox() throws {
        XCTAssertEqual(try views(.inbox), [.inbox])
    }

    func testAnytimeWithoutDeadlineIsAnytimeOnly() throws {
        XCTAssertEqual(try views(.anytime), [.anytime])
    }

    func testAnytimeWithFutureDeadlineIsAnytimeAndUpcomingUnderTheDeadline() throws {
        let due = d.adding(days: 7)
        XCTAssertEqual(try views(.anytime, deadline: due), [.anytime, .upcoming])
        let upcoming = try store.query(.upcoming)
        XCTAssertEqual(upcoming.sections.first { !$0.rows.isEmpty }?.kind, .day(due))
    }

    func testStartedTodayOrEarlierIsTodayAndAnytime() throws {
        XCTAssertEqual(try views(.on(d, evening: false)), [.today, .anytime])
        XCTAssertEqual(try views(.on(d.adding(days: -3), evening: false), deadline: d.adding(days: 9)), [.today, .anytime])
    }

    func testFutureStartIsUpcomingOnlyGroupedByStart() throws {
        let start = d.adding(days: 3)
        XCTAssertEqual(try views(.on(start, evening: false)), [.upcoming])
        XCTAssertEqual(try views(.on(start, evening: false), deadline: d.adding(days: 5)), [.upcoming])
        let groups = try store.query(.upcoming).sections.filter { !$0.rows.isEmpty }.map(\.kind)
        XCTAssertEqual(groups, [.day(start)], "start date wins over deadline")
    }

    func testAnytimeDueTodayOrOverdueIsTodayAndAnytime() throws {
        XCTAssertEqual(try views(.anytime, deadline: d), [.today, .anytime])
        XCTAssertEqual(try views(.anytime, deadline: d.adding(days: -1)), [.today, .anytime])
    }

    func testSomedayStaysOutOfUpcomingAndAnytime() throws {
        XCTAssertEqual(try views(.someday), [.someday])
        XCTAssertEqual(try views(.someday, deadline: d.adding(days: 4)), [.someday])
    }

    func testDueDeadlineOverridesFutureOrSomedayStartButOnlyInToday() throws {
        XCTAssertEqual(try views(.on(d.adding(days: 4), evening: false), deadline: d), [.today])
        XCTAssertEqual(try views(.someday, deadline: d.adding(days: -2)), [.today])
    }

    func testContainerViewIsAddedToTheDerivedViews() throws {
        let inProject = try views(.anytime, in: .project("p"))
        XCTAssertEqual(system(inProject), [.anytime])
        XCTAssertEqual(inProject.count, 2, "plus its project")
        let inArea = try views(.someday, in: .area("a"))
        XCTAssertEqual(system(inArea), [.someday])
        XCTAssertEqual(inArea.count, 2, "plus its area")
    }

    func testUnscheduledChildOfDormantProjectFollowsIt() throws {
        XCTAssertEqual(system(try views(.anytime, in: .project("p"), parentDormant: true)), [])
        // 子项自己到期或开始日已到，仍然进今天
        XCTAssertEqual(system(try views(.anytime, deadline: d, in: .project("p"), parentDormant: true)), [.today])
        XCTAssertEqual(system(try views(.on(d, evening: false), in: .project("p"), parentDormant: true)), [.today, .anytime])
    }

    func testTrashAndLogbookWinOverEverything() throws {
        try store.setLogMode(.immediate)
        let a = try store.create(title: "a", notes: "", in: .today, after: nil)
        try store.setStatus([a], .completed)
        XCTAssertEqual(try membership(of: a), [.logbook])
        try store.delete([a])
        XCTAssertEqual(try membership(of: a), [.trash])
    }

    func testClosedButNotLoggedIsFrozenOnItsClosedDay() throws {
        // 今天完成，次日模式下还没归档：仍是今天的成员，划线显示
        let a = try store.create(title: "a", notes: "", in: .today, after: nil)
        try store.setStatus([a], .completed)
        XCTAssertEqual(try membership(of: a), [.today, .anytime])
        // 完成时还在计划里的项，不因日期推进进入今天
        let future = try store.create(title: "f", notes: "", in: .anytime, after: nil)
        try store.setWhen([future], .on(d.adding(days: 2), evening: false))
        try store.setLogMode(.manual)
        try store.setStatus([future], .completed)
        try store.advance(to: d.adding(days: 5))
        XCTAssertEqual(try membership(of: future), [.upcoming])
    }

    func testClosedProjectNoLongerContributesActiveChildren() throws {
        let p = try store.createProject("P")
        let a = try store.create(title: "a", notes: "", in: .project(p), after: nil)
        try store.setStatus([p], .completed)
        XCTAssertEqual(system(try membership(of: a)), [])
    }

    func testEveningOnlyGroupsOnItsPlannedDay() throws {
        let a = try store.create(title: "a", notes: "", in: .today, after: nil)
        try store.setWhen([a], .on(d, evening: true))
        XCTAssertEqual(try store.query(.today).sections.map(\.kind), [.plain, .evening])
        try store.advance(to: d.adding(days: 1))
        XCTAssertEqual(try store.query(.today).sections.map(\.kind), [.plain],
                       "yesterday's evening falls back to today's normal group")
        XCTAssertEqual(try store.query(.today).rows.map(\.id), [a])
    }
}
