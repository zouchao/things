// 模拟端的命令与查询。规则来自 requirements.md §2.2/§2.3、ui-design.md §5.14，
// 这些测试同时是交给 B2 的行为样例：真实核心接上后，同样的断言应当成立。

import XCTest
@testable import DaybookStore

@MainActor
final class MockTaskStoreTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func ids(_ store: MockTaskStore, _ view: ViewID) throws -> [TaskID] {
        try store.query(view).rows.map(\.id)
    }

    private func titles(_ store: MockTaskStore, _ view: ViewID) throws -> [String] {
        try store.query(view).rows.map(\.title)
    }

    // MARK: 创建

    func testCreateUsesTheListDefaults() throws {
        let store = MockTaskStore(today: d)
        let p = store.addProject("搬家")
        let a = try store.create(title: "收", notes: "", in: .inbox, after: nil)
        let t = try store.create(title: "今", notes: "", in: .today, after: nil)
        let s = try store.create(title: "某", notes: "", in: .someday, after: nil)
        let x = try store.create(title: "项", notes: "", in: .project(p), after: nil)

        XCTAssertEqual(try ids(store, .inbox), [a])
        XCTAssertEqual(try ids(store, .today), [t])
        XCTAssertEqual(try ids(store, .someday), [s])
        XCTAssertEqual(try ids(store, .project(p)), [x])
        XCTAssertEqual(try ids(store, .anytime).sorted(), [t, x].sorted())
    }

    func testCreateAfterASelectedRowInsertsBelowIt() throws {
        let store = MockTaskStore(today: d)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let c = try store.create(title: "C", notes: "", in: .inbox, after: a)
        let b = try store.create(title: "B", notes: "", in: .inbox, after: a)
        XCTAssertEqual(try ids(store, .inbox), [a, b, c])
    }

    func testCreateIsRefusedInLogbookAndTrash() {
        let store = MockTaskStore(today: d)
        XCTAssertThrowsError(try store.create(title: "x", notes: "", in: .logbook, after: nil))
        XCTAssertThrowsError(try store.create(title: "x", notes: "", in: .trash, after: nil))
    }

    // MARK: 排期（T04）

    func testSettingWhenMovesTheTaskBetweenViewsImmediately() throws {
        let store = MockTaskStore(today: d)
        let id = try store.create(title: "A", notes: "", in: .inbox, after: nil)

        try store.setWhen([id], .on(d.adding(days: 3), evening: false))
        XCTAssertEqual(try ids(store, .upcoming), [id])
        XCTAssertEqual(try ids(store, .inbox), [])

        try store.setWhen([id], .on(d, evening: true))
        let today = try store.query(.today)
        XCTAssertEqual(today.sections.map(\.kind), [.plain, .evening])
        XCTAssertEqual(today.sections[1].rows.map(\.id), [id])
    }

    func testDeadlineOnAnInboxTaskTurnsItIntoAnytime() throws {
        let store = MockTaskStore(today: d)
        let id = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        try store.setDeadline([id], d.adding(days: 6))
        XCTAssertEqual(try store.task(id).when, .anytime)
        XCTAssertEqual(try ids(store, .anytime), [id])
        XCTAssertEqual(try ids(store, .upcoming), [id])
        XCTAssertEqual(try store.query(.anytime).rows[0].deadline, d.adding(days: 6))
    }

    func testCrossingMidnightMovesDatedTaskIntoTodayAndNotifies() throws {
        let store = MockTaskStore(today: d)
        let id = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        try store.setWhen([id], .on(d.adding(days: 1), evening: false))
        var changes: [StoreChange] = []
        _ = store.subscribe { changes.append($0) }

        store.advance(to: d.adding(days: 1))

        XCTAssertEqual(try ids(store, .today), [id])
        XCTAssertTrue(changes.last?.views.contains(.today) ?? false)
    }

    // MARK: 计划视图（T06）

    func testUpcomingHasSevenDayGroupsThenMonthsIncludingTwoEmptyOnes() throws {
        let store = MockTaskStore(today: d)
        let late = try store.create(title: "late", notes: "", in: .anytime, after: nil)
        try store.setWhen([late], .on(LocalDay(year: 2027, month: 4, day: 2), evening: false))

        let kinds = try store.query(.upcoming).sections.map(\.kind)
        let days = (1...7).map { TaskSection.Kind.day(d.adding(days: $0)) }
        XCTAssertEqual(Array(kinds.prefix(7)), days)
        XCTAssertEqual(Array(kinds.dropFirst(7)), [
            .month(LocalDay(year: 2027, month: 1, day: 1)),
            .month(LocalDay(year: 2027, month: 2, day: 1)),
            .month(LocalDay(year: 2027, month: 4, day: 1)),
        ])
    }

    func testDroppingIntoAnUpcomingGroupReschedulesAllSelectedTasks() throws {
        let store = MockTaskStore(today: d)
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "B", notes: "", in: .anytime, after: nil)
        try store.setDeadline([b], d.adding(days: 20))

        let before = store.commandCount
        try store.move([a, b], in: .upcoming, to: .day(d.adding(days: 2)), after: nil, before: nil)
        XCTAssertEqual(store.commandCount, before + 1, "a multi-row drop is one command")

        XCTAssertEqual(try store.task(a).when, .on(d.adding(days: 2), evening: false))
        XCTAssertEqual(try store.task(b).deadline, d.adding(days: 20), "deadline does not follow the drag")

        try store.move([a], in: .upcoming, to: .month(LocalDay(year: 2027, month: 1, day: 1)), after: nil, before: nil)
        XCTAssertEqual(try store.task(a).when, .on(LocalDay(year: 2027, month: 1, day: 1), evening: false))
    }

    // MARK: 排序（T08）

    func testTodayOrderAndProjectOrderAreIndependent() throws {
        let store = MockTaskStore(today: d)
        let p = store.addProject("P")
        let a = try store.create(title: "A", notes: "", in: .project(p), after: nil)
        let b = try store.create(title: "B", notes: "", in: .project(p), after: a)
        let c = try store.create(title: "C", notes: "", in: .project(p), after: b)
        try store.setWhen([a, b, c], .on(d, evening: false))

        try store.move([c], in: .today, to: .plain, after: nil, before: a)
        XCTAssertEqual(try ids(store, .today), [c, a, b])
        XCTAssertEqual(try ids(store, .project(p)), [a, b, c], "today order does not touch the project")

        try store.move([a], in: .project(p), to: .plain, after: c, before: nil)
        XCTAssertEqual(try ids(store, .project(p)), [b, c, a])
        XCTAssertEqual(try ids(store, .today), [c, a, b], "project order does not touch today")
    }

    func testMoveWithOnlyABeforeNeighbourGoesToTheTop() throws {
        let store = MockTaskStore(today: d)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "B", notes: "", in: .inbox, after: a)
        let c = try store.create(title: "C", notes: "", in: .inbox, after: b)
        try store.move([c, b], in: .inbox, to: .plain, after: nil, before: a)
        XCTAssertEqual(try ids(store, .inbox), [b, c, a], "moved rows keep their list order")
    }

    func testDroppingIntoTheEveningGroupSetsEveningInOneCommand() throws {
        let store = MockTaskStore(today: d)
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        let b = try store.create(title: "B", notes: "", in: .today, after: a)
        let before = store.commandCount

        try store.move([a], in: .today, to: .evening, after: nil, before: nil)

        XCTAssertEqual(try store.task(a).when, .on(d, evening: true))
        XCTAssertEqual(try store.query(.today).sections.map { $0.rows.map(\.id) }, [[b], [a]])
        XCTAssertEqual(store.commandCount, before + 1)

        try store.move([a], in: .today, to: .plain, after: nil, before: b)
        XCTAssertEqual(try store.query(.today).sections.map { $0.rows.map(\.id) }, [[a, b]])
    }

    func testMovingWithinAReadOnlyListIsRefused() throws {
        let store = MockTaskStore(today: d)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        try store.setStatus([a], .completed)
        try store.archiveCompleted()
        XCTAssertThrowsError(try store.move([a], in: .logbook, to: .plain, after: nil, before: nil))
    }

    // MARK: 移动到列表（T08 拖到侧边栏、T26b）

    func testMovingAnInboxTaskIntoAProjectMakesItAnytime() throws {
        let store = MockTaskStore(today: d)
        let p = store.addProject("P")
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        try store.move([a], to: .project(p))
        XCTAssertEqual(try store.task(a).when, .anytime)
        XCTAssertEqual(try ids(store, .project(p)), [a])
        XCTAssertEqual(try ids(store, .inbox), [])
    }

    func testMovingToInboxClearsContainerAndSchedule() throws {
        let store = MockTaskStore(today: d)
        let p = store.addProject("P")
        let a = try store.create(title: "A", notes: "", in: .project(p), after: nil)
        try store.setWhen([a], .on(d, evening: true))
        try store.move([a], to: .inbox)
        let t = try store.task(a)
        XCTAssertEqual(t.when, .inbox)
        XCTAssertEqual(t.container, .none)
    }

    func testMovingToTodayKeepsTheContainer() throws {
        let store = MockTaskStore(today: d)
        let area = store.addArea("工作")
        let a = try store.create(title: "A", notes: "", in: .area(area), after: nil)
        try store.move([a], to: .today)
        XCTAssertEqual(try ids(store, .today), [a])
        XCTAssertEqual(try ids(store, .area(area)), [a])
    }

    func testMovingToTrashOnlyShowsInTrash() throws {
        let store = MockTaskStore(today: d)
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        try store.move([a], to: .trash)
        XCTAssertEqual(try ids(store, .trash), [a])
        XCTAssertEqual(try ids(store, .today), [])
        XCTAssertEqual(try ids(store, .anytime), [])
    }

    func testMoveToUnknownProjectFailsWithoutChangingAnything() throws {
        let store = MockTaskStore(today: d)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let before = store.commandCount
        XCTAssertThrowsError(try store.move([a], to: .project("nope"))) { error in
            XCTAssertEqual((error as? StoreError)?.code, "not_found")
        }
        XCTAssertEqual(try ids(store, .inbox), [a])
        XCTAssertEqual(store.commandCount, before)
    }

    func testABatchWithOneUnknownIDChangesNothing() throws {
        let store = MockTaskStore(today: d)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        XCTAssertThrowsError(try store.setStatus([a, "ghost"], .completed))
        XCTAssertEqual(try store.task(a).status, .open, "no partial success (ui-design §11)")
    }

    // MARK: 完成与日志（§2.3）

    func testNextDayModeKeepsCompletedTaskStruckThroughUntilTomorrow() throws {
        let store = MockTaskStore(today: d)
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        try store.setStatus([a], .completed)

        XCTAssertEqual(try store.query(.today).rows.map(\.status), [.completed])
        XCTAssertEqual(try store.sidebar().counts[.today], 0, "count drops immediately")

        store.advance(to: d.adding(days: 1))
        XCTAssertEqual(try ids(store, .today), [])
        XCTAssertEqual(try ids(store, .logbook), [a])
    }

    func testImmediateModeLogsOnClose() throws {
        let store = MockTaskStore(today: d, logMode: .immediate)
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        try store.setStatus([a], .canceled)
        XCTAssertEqual(try ids(store, .today), [])
        XCTAssertEqual(try store.query(.logbook).sections.map(\.kind), [.closedOn(d)])
    }

    func testArchiveCompletedTwiceHasNoSideEffect() throws {
        let store = MockTaskStore(today: d, logMode: .manual)
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        try store.setStatus([a], .completed)
        try store.archiveCompleted()
        try store.archiveCompleted()
        XCTAssertEqual(try ids(store, .logbook), [a])
    }

    func testReopenRestoresTheActiveLists() throws {
        let store = MockTaskStore(today: d, logMode: .immediate)
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        try store.setStatus([a], .completed)
        try store.setStatus([a], .open)
        XCTAssertEqual(try ids(store, .today), [a])
        XCTAssertEqual(try ids(store, .logbook), [])
    }

    // MARK: 编辑

    func testEditChangesOnlyTheGivenTaskAndFieldsAndIsOneCommand() throws {
        let store = MockTaskStore(today: d)
        let a = try store.create(title: "A", notes: "n", in: .inbox, after: nil)
        let b = try store.create(title: "B", notes: "", in: .inbox, after: a)
        try store.edit(a, title: "A2", notes: nil)
        XCTAssertEqual(try store.task(a).title, "A2")
        XCTAssertEqual(try store.task(a).notes, "n")
        XCTAssertEqual(try store.task(b).title, "B")
        XCTAssertEqual(store.edits.map(\.id), [a])
    }

    // MARK: 侧边栏（T02）

    func testSidebarCountsOpenTasksAndHidesDormantProjects() throws {
        let store = MockTaskStore(today: d)
        let area = store.addArea("工作")
        let p = store.addProject("P", area: area)
        let dormant = store.addProject("以后", when: .someday)
        _ = try store.create(title: "1", notes: "", in: .inbox, after: nil)
        let t = try store.create(title: "2", notes: "", in: .today, after: nil)
        _ = try store.create(title: "3", notes: "", in: .project(p), after: nil)
        let done = try store.create(title: "4", notes: "", in: .project(p), after: nil)
        try store.setStatus([done], .completed)
        _ = t

        let sidebar = try store.sidebar()
        XCTAssertEqual(sidebar.counts[.inbox], 1)
        XCTAssertEqual(sidebar.counts[.today], 1)
        XCTAssertEqual(sidebar.projects.map(\.id), [p])
        XCTAssertFalse(sidebar.projects.contains { $0.id == dormant })
        XCTAssertEqual(sidebar.projects[0].openCount, 1)
        XCTAssertEqual(sidebar.projects[0].doneCount, 1)
        XCTAssertEqual(sidebar.areas.map(\.title), ["工作"])
    }

    func testRowsInAggregateViewsCarryTheirProjectNameAndTodayStar() throws {
        let store = MockTaskStore(today: d)
        let p = store.addProject("搬家")
        let a = try store.create(title: "A", notes: "", in: .project(p), after: nil)
        try store.setWhen([a], .on(d, evening: false))
        let row = try store.query(.anytime).rows[0]
        XCTAssertEqual(row.containerTitle, "搬家")
        XCTAssertTrue(row.isInToday)
    }

    // MARK: 订阅

    func testChangeNamesTheViewsBeforeAndAfter() throws {
        let store = MockTaskStore(today: d)
        let p = store.addProject("P")
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        var changes: [StoreChange] = []
        let token = store.subscribe { changes.append($0) }

        try store.move([a], to: .project(p))

        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes[0].ids, [a])
        XCTAssertTrue(changes[0].views.isSuperset(of: [.inbox, .anytime, .project(p)]))
        XCTAssertTrue(store.unsubscribe(token))
        XCTAssertFalse(store.unsubscribe(token), "second unsubscribe returns false")
        try store.edit(a, title: "x", notes: nil)
        XCTAssertEqual(changes.count, 1)
    }

    func testFailedCommandDoesNotNotify() throws {
        let store = MockTaskStore(today: d)
        var notified = false
        _ = store.subscribe { _ in notified = true }
        XCTAssertThrowsError(try store.edit("ghost", title: "x", notes: nil))
        XCTAssertFalse(notified)
    }
}
