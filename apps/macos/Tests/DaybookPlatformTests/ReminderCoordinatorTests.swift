// ReminderCoordinator 的对账逻辑（design.md §4.6）：用假的通知中心，不碰真实的 UNUserNotificationCenter。
// 规划器也是假的（按测试给的期望集合做差），核心的规划规则由 Rust 的 tests/reminders.rs 负责。

import Foundation
import XCTest
@testable import DaybookPlatform

/// 假的通知中心：记录收到的调用，可以设成拒绝新增、权限被拒或请求挂起。
@MainActor
final class FakeNotificationCenter: NotificationCenterClient {
    var status: NotificationPermission = .authorized
    var pending: [ScheduledNotification] = []
    /// 系统接受的待触发上限：超出的 `add` 抛错（像 macOS 的上限）。
    var limit = 64
    var addFailures: Set<String> = []
    var added: [ScheduledNotification] = []
    var removed: [String] = []
    var requested = 0
    /// 授权请求的回答；nil 表示挂起不回答。
    var answer: Bool? = true
    private var hanging: [CheckedContinuation<Bool, Never>] = []

    struct Refused: Error {}

    /// 读权限时停住，直到 openGate()：用来让几个触发真正重叠。
    var gate = false
    var permissionCalls = 0
    private var gated: [CheckedContinuation<Void, Never>] = []
    /// 写系统时停住（pauseAdd），或在写之前回调（onAdd）。
    var pauseAdd = false
    var onAdd: (() -> Void)?
    private var paused: [CheckedContinuation<Void, Never>] = []

    func resumeAdd() {
        pauseAdd = false
        for c in paused { c.resume() }
        paused.removeAll()
    }

    /// 每两次新增丢掉一次（像系统默默丢掉超出上限的预约，但永远收不紧）。
    var dropsEverySecond = false
    private var adds = 0

    func permission() async -> NotificationPermission {
        permissionCalls += 1
        if gate { await withCheckedContinuation { gated.append($0) } }
        return status
    }

    func openGate() {
        gate = false
        for c in gated { c.resume() }
        gated.removeAll()
    }

    func requestPermission() async -> Bool {
        requested += 1
        guard let answer else {
            return await withCheckedContinuation { hanging.append($0) }
        }
        status = answer ? .authorized : .denied
        return answer
    }

    func resolveHanging(_ granted: Bool) {
        status = granted ? .authorized : .denied
        for c in hanging { c.resume(returning: granted) }
        hanging.removeAll()
    }

    func pendingNotifications() async -> [ScheduledNotification] { pending }

    func add(_ n: ScheduledNotification) async throws {
        onAdd?()
        if pauseAdd { await withCheckedContinuation { paused.append($0) } }
        guard status == .authorized || status == .provisional else { throw Refused() }
        if addFailures.contains(n.identifier) { throw Refused() }
        pending.removeAll { $0.identifier == n.identifier }
        guard pending.count < limit else { throw Refused() }
        adds += 1
        added.append(n)
        if dropsEverySecond && adds % 2 == 0 { return }
        pending.append(n)
    }

    func remove(_ identifiers: [String]) {
        removed += identifiers
        pending.removeAll { identifiers.contains($0.identifier) }
    }
}

/// 假的规划器：期望集合 `desired`（键 → 本地墙钟），按时间填容量后与 pending 做差，统计覆盖。
@MainActor
final class FakePlanner {
    var desired: [(key: String, fire: String, title: String)] = []
    var missed = 0
    var calls: [(capacity: Int, pending: [ReminderPending])] = []
    var fail: Error?

    func plan(_ input: ReminderPlanInput) throws -> ReminderPlanResult {
        if let fail { throw fail }
        calls.append((input.capacity, input.pending))
        let sorted = desired.sorted { ($0.fire, $0.key) < ($1.fire, $1.key) }
        let target = sorted.prefix(input.capacity).map {
            ReminderBooking(key: $0.key, title: $0.title, fire: $0.fire)
        }
        let pendingKeys = Dictionary(input.pending.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let add = target.filter { pendingKeys[$0.key] == nil }
        let update = target.filter { t in pendingKeys[t.key].map { $0.fire != t.fire || $0.title != t.title } ?? false }
        let targetKeys = Set(target.map(\.key))
        let remove = input.pending.map(\.key).filter { $0.hasPrefix("item:") && !targetKeys.contains($0) }
        let covered = sorted.filter { d in input.pending.contains { $0.key == d.key && $0.fire == d.fire } }
        let uncovered = sorted.filter { d in !covered.contains { $0.key == d.key } }
        return ReminderPlanResult(add: add, remove: remove, update: update, desired: sorted.count, covered: covered.count,
                                  uncovered: uncovered.count, earliestUncovered: uncovered.first?.fire,
                                  beyondCapacity: max(0, sorted.count - input.capacity), missed: missed, earliestMissed: nil)
    }
}

@MainActor
final class ReminderCoordinatorTests: XCTestCase {
    private var center: FakeNotificationCenter!
    private var planner: FakePlanner!
    private var opened: [ReminderTarget] = []
    private var coordinator: ReminderCoordinator!

    override func setUp() async throws {
        center = FakeNotificationCenter()
        planner = FakePlanner()
        opened = []
        coordinator = makeCoordinator()
    }

    private func makeCoordinator(capacity: Int = 64) -> ReminderCoordinator {
        let planner = planner!
        let c = ReminderCoordinator(center: center, capacity: capacity, clock: { Self.noon },
                                    planner: { try planner.plan($0) }, open: { [weak self] in self?.opened.append($0) })
        c.retryDelays = []
        return c
    }

    /// 对账一次，最多等 5 秒：对账卡住时测试失败，而不是挂住整个套件。
    private func reconcile(_ reason: ReconcileReason, on c: ReminderCoordinator? = nil, file: StaticString = #filePath,
                           line: UInt = #line) async {
        let c = c ?? coordinator!
        let done = expectation(description: "reconcile \(reason.rawValue)")
        Task { await c.reconcile(reason: reason); done.fulfill() }
        await fulfillment(of: [done], timeout: 5)
    }

    /// 2026-12-18 12:00 UTC。
    static let noon = ISO8601DateFormatter().date(from: "2026-12-18T12:00:00Z")!

    func testReconcileBooksWhatThePlannerAsksAndCountsOnlyConfirmedAsCovered() async {
        planner.desired = [("item:a", "2026-12-18T18:00", "A"), ("item:b", "2026-12-19T09:00", "B")]
        await reconcile(.launch)
        XCTAssertEqual(center.pending.map(\.identifier).sorted(), ["item:a", "item:b"])
        let a = center.pending.first { $0.identifier == "item:a" }!
        XCTAssertEqual(a.title, "A")
        XCTAssertEqual(a.fire, DateComponents(year: 2026, month: 12, day: 18, hour: 18, minute: 0))
        XCTAssertNil(a.fire.timeZone, "wall clock, no time zone (design §4.6)")
        XCTAssertEqual(a.userInfo, ["key": "item:a", "url": "daybook://show?id=a"])
        // 状态来自系统确认的第二次规划，不是我们刚刚发出的请求。
        XCTAssertEqual(coordinator.status.covered, 2)
        XCTAssertEqual(coordinator.status.uncovered, 0)
        XCTAssertEqual(planner.calls.last?.pending.map(\.key).sorted(), ["item:a", "item:b"])
    }

    func testRemovesAndUpdatesUseTheSameIdentifier() async {
        planner.desired = [("item:a", "2026-12-18T18:00", "A"), ("item:b", "2026-12-19T09:00", "B")]
        await reconcile(.launch)
        planner.desired = [("item:a", "2026-12-21T18:00", "A")]
        await reconcile(.storeChanged)
        XCTAssertEqual(center.pending.map(\.identifier), ["item:a"])
        XCTAssertEqual(center.pending[0].fire.day, 21)
        XCTAssertTrue(center.removed.contains("item:b"))
        XCTAssertEqual(coordinator.status.covered, 1)
    }

    func testDeniedPermissionBooksNothingAndReportsEverythingUncovered() async {
        center.status = .denied
        planner.desired = [("item:a", "2026-12-18T18:00", "A"), ("item:b", "2026-12-19T09:00", "B")]
        await reconcile(.launch)
        XCTAssertTrue(center.added.isEmpty)
        XCTAssertEqual(center.requested, 0, "a denied app is never asked again")
        XCTAssertEqual(coordinator.status.permission, .denied)
        XCTAssertEqual(coordinator.status.uncovered, 2)
        XCTAssertEqual(coordinator.status.earliestUncovered, "2026-12-18T18:00")
        XCTAssertEqual(planner.calls.last?.capacity, 0, "nothing can be booked")
    }

    func testReconcileNeverAsksForPermissionByItself() async {
        center.status = .notDetermined
        planner.desired = [("item:a", "2026-12-18T18:00", "A")]
        await reconcile(.launch)
        XCTAssertEqual(center.requested, 0, "launch and smoke runs must not trigger the system prompt")
        XCTAssertTrue(center.added.isEmpty)
        XCTAssertEqual(coordinator.status.permission, .notDetermined)
        XCTAssertEqual(coordinator.status.uncovered, 1)
    }

    func testRequestingPermissionShowsWaitingThenBooks() async {
        center.status = .notDetermined
        center.answer = nil
        planner.desired = [("item:a", "2026-12-18T18:00", "A")]
        let c = coordinator!
        let answered = expectation(description: "permission answered")
        Task { await c.requestPermission(); answered.fulfill() }
        await Task.yield()
        for _ in 0..<20 where !coordinator.status.awaitingPermission { await Task.yield() }
        XCTAssertTrue(coordinator.status.awaitingPermission, "the request can hang; the UI shows 等待授权")
        center.resolveHanging(true)
        await fulfillment(of: [answered], timeout: 5)
        XCTAssertFalse(coordinator.status.awaitingPermission)
        XCTAssertEqual(coordinator.status.permission, .authorized)
        XCTAssertEqual(center.pending.map(\.identifier), ["item:a"])
    }

    func testCapacityIsMeasuredFromWhatTheSystemAccepts() async {
        center.limit = 3
        planner.desired = (0..<5).map { ("item:\($0)", "2026-12-19T0\($0):00", "T\($0)") }
        await reconcile(.launch)
        XCTAssertEqual(center.pending.count, 3)
        XCTAssertEqual(coordinator.capacity, 3, "learned from the rejected adds")
        XCTAssertEqual(coordinator.status.covered, 3)
        XCTAssertEqual(coordinator.status.uncovered, 2)
        XCTAssertEqual(coordinator.status.earliestUncovered, "2026-12-19T03:00")
        // 下一次对账直接按实测容量规划，不再撞上限。
        center.added.removeAll()
        await reconcile(.storeChanged)
        XCTAssertEqual(planner.calls.last?.capacity, 3)
        XCTAssertTrue(center.added.isEmpty)
    }

    func testFailedAddIsRetriedOnTheNextReconcileAndStaysUncovered() async {
        center.addFailures = ["item:a"]
        planner.desired = [("item:a", "2026-12-18T18:00", "A")]
        await reconcile(.launch)
        XCTAssertEqual(coordinator.status.uncovered, 1)
        XCTAssertTrue(coordinator.status.lastError != nil)
        center.addFailures = []
        await reconcile(.retry)
        XCTAssertEqual(coordinator.status.covered, 1)
        XCTAssertNil(coordinator.status.lastError)
    }

    func testPlannerFailureKeepsTheSystemAsIs() async {
        planner.desired = [("item:a", "2026-12-18T18:00", "A")]
        await reconcile(.launch)
        planner.fail = NSError(domain: "core", code: 1)
        await reconcile(.storeChanged)
        XCTAssertEqual(center.pending.map(\.identifier), ["item:a"], "nothing removed on error")
        XCTAssertNotNil(coordinator.status.lastError)
    }

    func testConcurrentTriggersCoalesce() async {
        planner.desired = [("item:a", "2026-12-18T18:00", "A")]
        center.gate = true
        let c = coordinator!
        let done = expectation(description: "all triggers")
        done.expectedFulfillmentCount = 3
        for reason in [ReconcileReason.launch, .storeChanged, .wake] {
            Task { await c.reconcile(reason: reason); done.fulfill() }
        }
        // 第一轮停在读权限上，另外两个触发此时到达：它们必须等，不能并发写系统。
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(center.permissionCalls, 1, "only one reconcile runs at a time")
        center.openGate()
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(center.added.count, 1, "no duplicate bookings")
        XCTAssertEqual(center.pending.count, 1)
        // 后来的两个触发合并成紧接着的一轮：共两轮，每轮规划两次。
        XCTAssertEqual(planner.calls.count, 4)
    }

    /// 系统总是默默丢掉预约（持有数永远比要求的少）：容量收紧最多立刻再对账一次，不能无限循环。
    func testACenterThatDropsBookingsDoesNotLoopForever() async {
        center.dropsEverySecond = true
        planner.desired = (0..<10).map { ("item:\($0)", "2026-12-19T0\($0):00", "T\($0)") }
        await reconcile(.launch)
        XCTAssertLessThanOrEqual(planner.calls.count, 4, "one reconcile plus at most one immediate re-run")
        XCTAssertGreaterThan(coordinator.status.uncovered, 0)
    }

    /// 另一个库（DAYBOOK_DATA_DIR 指向的试用库、冒烟测试）的预约同在这个 bundle 的系统列表里：
    /// 对账既不能把它们当成自己的去取消，也不能把自己的预约交到它们的名下。
    func testAnotherLibrarysBookingsSurviveAReconcile() async {
        let other = ScheduledNotification(identifier: "item:real-user-task", title: "真实任务",
                                          fire: DateComponents(year: 2026, month: 12, day: 19, hour: 9, minute: 0), userInfo: [:])
        center.pending = [other]
        let trial = LibraryNotificationCenter(center, library: URL(fileURLWithPath: "/tmp/daybook-trial/daybook.sqlite"))
        let planner = self.planner!
        let c = ReminderCoordinator(center: trial, clock: { Self.noon }, planner: { try planner.plan($0) }, open: { _ in })
        c.retryDelays = []
        planner.desired = [("item:mine", "2026-12-18T18:00", "M")]
        await reconcile(.launch, on: c)
        XCTAssertTrue(center.pending.contains(other), "the default library's booking is untouched")
        XCTAssertFalse(center.removed.contains("item:real-user-task"))
        XCTAssertEqual(planner.calls.first?.pending.map(\.key), [], "the trial library does not see it")
        let mine = center.pending.first { $0 != other }
        XCTAssertNotNil(mine)
        XCTAssertNotEqual(mine?.identifier, "item:mine", "a non-default library's identifiers are prefixed")
        XCTAssertEqual(c.status.covered, 1)

        // 试用库取消自己的预约时，不能碰默认库同名的那条。
        let sameKey = ScheduledNotification(identifier: "item:mine", title: "默认库同名", fire: other.fire, userInfo: [:])
        center.pending.append(sameKey)
        planner.desired = []
        await reconcile(.storeChanged, on: c)
        XCTAssertTrue(center.pending.contains(sameKey), "removing a trial booking leaves the default library's same key")
        XCTAssertFalse(center.pending.contains { $0.identifier == mine?.identifier }, "the trial booking itself is gone")
        center.pending.removeAll { $0 == sameKey }
        if let mine { center.pending.append(mine) }

        // 反过来：默认库看不到试用库的预约，也不会取消它。
        let defaultLib = LibraryNotificationCenter(center, library: nil)
        let d = ReminderCoordinator(center: defaultLib, clock: { Self.noon }, planner: { try planner.plan($0) }, open: { _ in })
        d.retryDelays = []
        planner.desired = []
        await reconcile(.launch, on: d)
        XCTAssertTrue(center.pending.contains { $0.identifier == mine?.identifier }, "the trial booking survives")
        XCTAssertFalse(center.pending.contains(other), "the default library removes its own stale booking")
    }

    func testNamespacesRoundTripAndIgnoreEachOther() {
        let a = ReminderNamespace(library: URL(fileURLWithPath: "/tmp/a/daybook.sqlite"))
        let b = ReminderNamespace(library: URL(fileURLWithPath: "/tmp/b/daybook.sqlite"))
        let plain = ReminderNamespace(library: nil)
        XCTAssertEqual(plain.identifier("item:x"), "item:x", "the default library keeps bare keys")
        XCTAssertEqual(a.key(a.identifier("item:x")), "item:x")
        XCTAssertNil(b.key(a.identifier("item:x")))
        XCTAssertNil(a.key("item:x"))
        XCTAssertNil(plain.key(a.identifier("item:x")), "the default library ignores prefixed identifiers")
        XCTAssertEqual(a.identifier("item:x"), ReminderNamespace(library: URL(fileURLWithPath: "/tmp/a/./daybook.sqlite")).identifier("item:x"),
                       "the prefix is stable for the same resolved path")
    }

    func testAClickForAnotherLibraryIsIgnored() {
        let trial = LibraryNotificationCenter(center, library: URL(fileURLWithPath: "/tmp/daybook-trial/daybook.sqlite"))
        XCTAssertNil(trial.localUserInfo(["key": "item:abc", "url": "daybook://show?id=abc"]))
        let mine = trial.localUserInfo(["key": trial.namespace.identifier("item:abc")])
        XCTAssertEqual(mine?["key"] as? String, "item:abc")
        let plain = LibraryNotificationCenter(center, library: nil)
        XCTAssertNil(plain.localUserInfo(["key": trial.namespace.identifier("item:abc")]))
        XCTAssertEqual(plain.localUserInfo(["key": "item:abc"])?["key"] as? String, "item:abc")
    }

    /// 关闭时：停掉的协调器不再对账、不重试、不报错，排队的触发也作废。
    func testStoppedCoordinatorDoesNothing() async {
        planner.desired = [("item:a", "2026-12-18T18:00", "A")]
        coordinator.stop()
        await reconcile(.storeChanged)
        let ask = expectation(description: "permission")
        let c = coordinator!
        Task { await c.requestPermission(); ask.fulfill() }
        await fulfillment(of: [ask], timeout: 5)
        XCTAssertTrue(planner.calls.isEmpty)
        XCTAssertTrue(center.added.isEmpty)
        XCTAssertEqual(center.requested, 0)
        XCTAssertEqual(center.permissionCalls, 0, "a stopped coordinator does not even talk to the system")
        XCTAssertNil(coordinator.status.lastError)
    }

    /// 第一轮已经走过检查、正在写系统时 stop：排队的第二轮作废，不再规划。
    func testStopDropsTheQueuedRunEvenAfterTheFirstPassedItsChecks() async {
        planner.desired = [("item:a", "2026-12-18T18:00", "A")]
        let c = coordinator!
        center.onAdd = { [weak self] in
            guard let self else { return }
            // 写系统时来了第二个触发，然后应用退出。
            Task { await c.reconcile(reason: .storeChanged) }
            self.center.onAdd = nil
        }
        center.pauseAdd = true
        let first = expectation(description: "first")
        Task { await c.reconcile(reason: .launch); first.fulfill() }
        for _ in 0..<50 { await Task.yield() }
        c.stop()
        center.resumeAdd()
        await fulfillment(of: [first], timeout: 5)
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(planner.calls.count, 1, "no read-back plan and no queued round after stop")
    }

    func testStopDuringAReconcileDropsTheQueuedRun() async {
        planner.desired = [("item:a", "2026-12-18T18:00", "A")]
        center.gate = true
        let c = coordinator!
        let done = expectation(description: "both")
        done.expectedFulfillmentCount = 2
        Task { await c.reconcile(reason: .launch); done.fulfill() }
        for _ in 0..<20 { await Task.yield() }
        Task { await c.reconcile(reason: .storeChanged); done.fulfill() }
        for _ in 0..<20 { await Task.yield() }
        c.stop()
        center.openGate()
        await fulfillment(of: [done], timeout: 5)
        XCTAssertTrue(center.added.isEmpty, "nothing written after stop")
        XCTAssertTrue(planner.calls.isEmpty)
    }

    func testMissedSummaryIsPublished() async {
        planner.missed = 3
        await reconcile(.wake)
        XCTAssertEqual(coordinator.status.missed, 3)
    }

    func testForeignNotificationsAreNotOurs() async {
        center.pending = [ScheduledNotification(identifier: "daybook.reminder.spike", title: "x",
                                                fire: DateComponents(year: 2026, month: 12, day: 19, hour: 9, minute: 0), userInfo: [:])]
        await reconcile(.launch)
        XCTAssertEqual(planner.calls.first?.pending.map(\.key), [], "only item: / occurrence: identifiers are ours")
    }

    func testClickResolvesItemAndOccurrenceKeys() {
        coordinator.handleClick(userInfo: ["key": "item:abc", "url": "daybook://show?id=abc"])
        coordinator.handleClick(userInfo: ["key": "occurrence:r1:2026-12-21"])
        coordinator.handleClick(userInfo: ["url": "daybook://show?id=xyz"])
        coordinator.handleClick(userInfo: ["key": "nonsense"])
        XCTAssertEqual(opened, [.item("abc"), .occurrence(rule: "r1", date: "2026-12-21"), .item("xyz")])
    }

    func testKeyParsing() {
        XCTAssertEqual(ReminderTarget(key: "item:abc"), .item("abc"))
        XCTAssertEqual(ReminderTarget(key: "occurrence:0193-ab:2026-12-21"), .occurrence(rule: "0193-ab", date: "2026-12-21"))
        XCTAssertNil(ReminderTarget(key: "item:"))
        XCTAssertNil(ReminderTarget(key: "occurrence:r1"))
        XCTAssertNil(ReminderTarget(key: "other:1"))
    }

    func testWallClockRoundTrip() {
        let c = ReminderClock.components("2027-03-28T03:00")
        XCTAssertEqual(c, DateComponents(year: 2027, month: 3, day: 28, hour: 3, minute: 0))
        XCTAssertEqual(ReminderClock.string(c!), "2027-03-28T03:00")
        XCTAssertNil(ReminderClock.components("2027-03-28"))
    }

    func testTimeZoneRulesCarryDSTTransitions() {
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        let start = ISO8601DateFormatter().date(from: "2026-12-18T12:00:00Z")!
        let rules = ReminderClock.zone(berlin, from: start, days: 400)
        XCTAssertEqual(rules.offsetMinutes, 60)
        XCTAssertEqual(rules.transitions.first?.utc, "2027-03-28T01:00")
        XCTAssertEqual(rules.transitions.first?.offsetMinutes, 120)
        XCTAssertEqual(rules.transitions.dropFirst().first?.utc, "2027-10-31T01:00")
        XCTAssertEqual(ReminderClock.now(start, in: berlin), "2026-12-18T13:00")
    }
}
