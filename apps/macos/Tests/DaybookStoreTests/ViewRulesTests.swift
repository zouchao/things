// requirements.md §2.2 视图决策表，一行一个测试。D = 2026-12-18。
// 这些规则在 B2 交付后由核心负责；模拟端照同一张表实现，界面才能先接上。

import XCTest
@testable import DaybookStore

final class ViewRulesTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func views(_ when: When, deadline: LocalDay? = nil, in container: Container = .none,
                       parentDormant: Bool = false) -> Set<ViewID> {
        ViewRules.views(for: TaskFacts(when: when, deadline: deadline, container: container,
                                       parentDormant: parentDormant), today: d)
    }

    func testUnfiledWithoutDeadlineIsInbox() {
        XCTAssertEqual(views(.inbox), [.inbox])
    }

    func testAnytimeWithoutDeadlineIsAnytimeOnly() {
        XCTAssertEqual(views(.anytime), [.anytime])
    }

    func testAnytimeWithFutureDeadlineIsAnytimeAndUpcomingUnderTheDeadline() {
        let due = d.adding(days: 7)
        XCTAssertEqual(views(.anytime, deadline: due), [.anytime, .upcoming])
        XCTAssertEqual(ViewRules.upcomingDay(for: TaskFacts(when: .anytime, deadline: due), today: d), due)
    }

    func testStartedTodayOrEarlierIsTodayAndAnytime() {
        XCTAssertEqual(views(.on(d, evening: false)), [.today, .anytime])
        XCTAssertEqual(views(.on(d.adding(days: -3), evening: false), deadline: d.adding(days: 9)), [.today, .anytime])
    }

    func testFutureStartIsUpcomingOnlyGroupedByStart() {
        let start = d.adding(days: 3)
        XCTAssertEqual(views(.on(start, evening: false)), [.upcoming])
        XCTAssertEqual(views(.on(start, evening: false), deadline: d.adding(days: 5)), [.upcoming])
        let facts = TaskFacts(when: .on(start, evening: false), deadline: d.adding(days: 5))
        XCTAssertEqual(ViewRules.upcomingDay(for: facts, today: d), start, "start date wins over deadline")
    }

    func testAnytimeDueTodayOrOverdueIsTodayAndAnytime() {
        XCTAssertEqual(views(.anytime, deadline: d), [.today, .anytime])
        XCTAssertEqual(views(.anytime, deadline: d.adding(days: -1)), [.today, .anytime])
    }

    func testSomedayStaysOutOfUpcomingAndAnytime() {
        XCTAssertEqual(views(.someday), [.someday])
        XCTAssertEqual(views(.someday, deadline: d.adding(days: 4)), [.someday])
    }

    func testDueDeadlineOverridesFutureOrSomedayStartButOnlyInToday() {
        XCTAssertEqual(views(.on(d.adding(days: 4), evening: false), deadline: d), [.today])
        XCTAssertEqual(views(.someday, deadline: d.adding(days: -2)), [.today])
    }

    func testContainerViewIsAddedToTheDerivedViews() {
        XCTAssertEqual(views(.anytime, in: .project("p")), [.anytime, .project("p")])
        XCTAssertEqual(views(.someday, in: .area("a")), [.someday, .area("a")])
    }

    func testUnscheduledChildOfDormantProjectFollowsIt() {
        XCTAssertEqual(views(.anytime, in: .project("p"), parentDormant: true), [.project("p")])
        // 子项自己到期或开始日已到，仍然进今天
        XCTAssertEqual(views(.anytime, deadline: d, in: .project("p"), parentDormant: true), [.today, .project("p")])
        XCTAssertEqual(views(.on(d, evening: false), in: .project("p"), parentDormant: true),
                       [.today, .anytime, .project("p")])
    }

    func testTrashAndLogbookWinOverEverything() {
        var facts = TaskFacts(when: .on(d, evening: false))
        facts.logged = true
        XCTAssertEqual(ViewRules.views(for: facts, today: d), [.logbook])
        facts.trashed = true
        XCTAssertEqual(ViewRules.views(for: facts, today: d), [.trash])
    }

    func testClosedButNotLoggedIsFrozenOnItsClosedDay() {
        // 昨天在今天视图里完成，次日模式下还没归档：按关闭日算，仍是"今天"那一天的成员
        var facts = TaskFacts(when: .on(d.adding(days: -1), evening: false))
        facts.status = .completed
        facts.closedDay = d.adding(days: -1)
        XCTAssertEqual(ViewRules.views(for: facts, today: d), [.today, .anytime])
        // 完成时还在计划里的项，不因日期推进进入今天
        var future = TaskFacts(when: .on(d.adding(days: 2), evening: false))
        future.status = .completed
        future.closedDay = d
        XCTAssertEqual(ViewRules.views(for: future, today: d.adding(days: 5)), [.upcoming])
    }

    func testClosedProjectNoLongerContributesActiveChildren() {
        var facts = TaskFacts(when: .anytime, container: .project("p"))
        facts.parentClosed = true
        XCTAssertEqual(ViewRules.views(for: facts, today: d), [])
    }

    func testEveningOnlyGroupsOnItsPlannedDay() {
        XCTAssertTrue(ViewRules.isEvening(.on(d, evening: true), today: d))
        XCTAssertFalse(ViewRules.isEvening(.on(d.adding(days: -1), evening: true), today: d),
                       "yesterday's evening falls back to today's normal group")
    }
}
