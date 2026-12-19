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

    func permission() async -> NotificationPermission { status }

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
        guard status == .authorized || status == .provisional else { throw Refused() }
        if addFailures.contains(n.identifier) { throw Refused() }
        pending.removeAll { $0.identifier == n.identifier }
        guard pending.count < limit else { throw Refused() }
        pending.append(n)
        added.append(n)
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

    /// 2026-12-18 12:00 UTC。
    static let noon = ISO8601DateFormatter().date(from: "2026-12-18T12:00:00Z")!

    func testReconcileBooksWhatThePlannerAsksAndCountsOnlyConfirmedAsCovered() async {
        planner.desired = [("item:a", "2026-12-18T18:00", "A"), ("item:b", "2026-12-19T09:00", "B")]
        await coordinator.reconcile(reason: .launch)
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
        await coordinator.reconcile(reason: .launch)
        planner.desired = [("item:a", "2026-12-21T18:00", "A")]
        await coordinator.reconcile(reason: .storeChanged)
        XCTAssertEqual(center.pending.map(\.identifier), ["item:a"])
        XCTAssertEqual(center.pending[0].fire.day, 21)
        XCTAssertTrue(center.removed.contains("item:b"))
        XCTAssertEqual(coordinator.status.covered, 1)
    }

    func testDeniedPermissionBooksNothingAndReportsEverythingUncovered() async {
        center.status = .denied
        planner.desired = [("item:a", "2026-12-18T18:00", "A"), ("item:b", "2026-12-19T09:00", "B")]
        await coordinator.reconcile(reason: .launch)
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
        await coordinator.reconcile(reason: .launch)
        XCTAssertEqual(center.requested, 0, "launch and smoke runs must not trigger the system prompt")
        XCTAssertTrue(center.added.isEmpty)
        XCTAssertEqual(coordinator.status.permission, .notDetermined)
        XCTAssertEqual(coordinator.status.uncovered, 1)
    }

    func testRequestingPermissionShowsWaitingThenBooks() async {
        center.status = .notDetermined
        center.answer = nil
        planner.desired = [("item:a", "2026-12-18T18:00", "A")]
        let task = Task { await coordinator.requestPermission() }
        await Task.yield()
        for _ in 0..<20 where !coordinator.status.awaitingPermission { await Task.yield() }
        XCTAssertTrue(coordinator.status.awaitingPermission, "the request can hang; the UI shows 等待授权")
        center.resolveHanging(true)
        await task.value
        XCTAssertFalse(coordinator.status.awaitingPermission)
        XCTAssertEqual(coordinator.status.permission, .authorized)
        XCTAssertEqual(center.pending.map(\.identifier), ["item:a"])
    }

    func testCapacityIsMeasuredFromWhatTheSystemAccepts() async {
        center.limit = 3
        planner.desired = (0..<5).map { ("item:\($0)", "2026-12-19T0\($0):00", "T\($0)") }
        await coordinator.reconcile(reason: .launch)
        XCTAssertEqual(center.pending.count, 3)
        XCTAssertEqual(coordinator.capacity, 3, "learned from the rejected adds")
        XCTAssertEqual(coordinator.status.covered, 3)
        XCTAssertEqual(coordinator.status.uncovered, 2)
        XCTAssertEqual(coordinator.status.earliestUncovered, "2026-12-19T03:00")
        // 下一次对账直接按实测容量规划，不再撞上限。
        center.added.removeAll()
        await coordinator.reconcile(reason: .storeChanged)
        XCTAssertEqual(planner.calls.last?.capacity, 3)
        XCTAssertTrue(center.added.isEmpty)
    }

    func testFailedAddIsRetriedOnTheNextReconcileAndStaysUncovered() async {
        center.addFailures = ["item:a"]
        planner.desired = [("item:a", "2026-12-18T18:00", "A")]
        await coordinator.reconcile(reason: .launch)
        XCTAssertEqual(coordinator.status.uncovered, 1)
        XCTAssertTrue(coordinator.status.lastError != nil)
        center.addFailures = []
        await coordinator.reconcile(reason: .retry)
        XCTAssertEqual(coordinator.status.covered, 1)
        XCTAssertNil(coordinator.status.lastError)
    }

    func testPlannerFailureKeepsTheSystemAsIs() async {
        planner.desired = [("item:a", "2026-12-18T18:00", "A")]
        await coordinator.reconcile(reason: .launch)
        planner.fail = NSError(domain: "core", code: 1)
        await coordinator.reconcile(reason: .storeChanged)
        XCTAssertEqual(center.pending.map(\.identifier), ["item:a"], "nothing removed on error")
        XCTAssertNotNil(coordinator.status.lastError)
    }

    func testConcurrentTriggersCoalesce() async {
        planner.desired = [("item:a", "2026-12-18T18:00", "A")]
        let c = coordinator!
        let tasks = [ReconcileReason.launch, .storeChanged, .wake].map { reason in Task { await c.reconcile(reason: reason) } }
        for t in tasks { await t.value }
        XCTAssertEqual(center.added.count, 1, "no duplicate bookings")
        XCTAssertEqual(center.pending.count, 1)
        // 对账一个接一个，不并发写系统：三个触发最多三轮（每轮规划两次），而不是交错的六次新增。
        XCTAssertLessThanOrEqual(planner.calls.count, 6)
    }

    func testMissedSummaryIsPublished() async {
        planner.missed = 3
        await coordinator.reconcile(reason: .wake)
        XCTAssertEqual(coordinator.status.missed, 3)
    }

    func testForeignNotificationsAreNotOurs() async {
        center.pending = [ScheduledNotification(identifier: "daybook.reminder.spike", title: "x",
                                                fire: DateComponents(year: 2026, month: 12, day: 19, hour: 9, minute: 0), userInfo: [:])]
        await coordinator.reconcile(reason: .launch)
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
