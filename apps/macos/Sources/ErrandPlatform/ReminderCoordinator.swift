// 提醒对账（design.md §4.6）：核心的 ReminderPlanner 算出该有哪些预约，这里把它交给系统、读回系统
// 实际接受的预约再算覆盖。UNUserNotificationCenter 藏在 NotificationCenterClient 后面，测试换成假的。
//
// 规则：
// - 只承诺系统已接受的预约：状态里的「已覆盖」来自 `pendingNotifications()` 回读后的第二次规划。
// - 容量不写死：从 64 开始，系统拒收新增时按当时已持有的数量收紧，下次按实测容量规划。
// - 对账永远不弹权限请求（启动、冒烟测试都不能弹窗）；请求只在用户操作后由 `requestPermission` 发出，
//   请求可能无限期挂起，期间状态为「等待授权」。
// - 同时到达的触发合并成一次接一次的对账，不并发写系统，避免重复预约。失败按 `retryDelays` 重试。

import Foundation
import UserNotifications

/// 通知权限，对应 UNAuthorizationStatus。
public enum NotificationPermission: String, Equatable, Sendable {
    case notDetermined, denied, authorized, provisional

    public init(_ status: UNAuthorizationStatus) {
        switch status {
        case .authorized, .ephemeral: self = .authorized
        case .provisional: self = .provisional
        case .notDetermined: self = .notDetermined
        case .denied: self = .denied
        @unknown default: self = .denied
        }
    }

    public var allowsBooking: Bool { self == .authorized || self == .provisional }
}

/// 一条系统预约：标识符是稳定键，触发分量是不带时区的本地墙钟。
public struct ScheduledNotification: Equatable, Sendable {
    public let identifier: String
    public let title: String
    public let fire: DateComponents
    public let userInfo: [String: String]

    public init(identifier: String, title: String, fire: DateComponents, userInfo: [String: String]) {
        self.identifier = identifier
        self.title = title
        self.fire = fire
        self.userInfo = userInfo
    }
}

/// 通知中心的最小接口。真实实现是 `SystemNotificationCenter`，测试用假的。
@MainActor
public protocol NotificationCenterClient: AnyObject {
    func permission() async -> NotificationPermission
    /// 弹出系统权限请求。用户不回答时可能一直不返回。
    func requestPermission() async -> Bool
    func pendingNotifications() async -> [ScheduledNotification]
    func add(_ notification: ScheduledNotification) async throws
    func remove(_ identifiers: [String])
}

/// 规划器的输入：本地墙钟、时区规则、容量、系统当前持有的（只含我们的键）。
public struct ReminderPlanInput: Equatable, Sendable {
    public let now: String
    public let zone: ReminderZone
    public let capacity: Int
    public let pending: [ReminderPending]
}

public struct ReminderZone: Equatable, Sendable {
    public let offsetMinutes: Int32
    public let transitions: [(utc: String, offsetMinutes: Int32)]

    public static func == (a: ReminderZone, b: ReminderZone) -> Bool {
        a.offsetMinutes == b.offsetMinutes && a.transitions.map(\.utc) == b.transitions.map(\.utc)
            && a.transitions.map(\.offsetMinutes) == b.transitions.map(\.offsetMinutes)
    }
}

public struct ReminderPending: Equatable, Sendable {
    public let key: String
    public let fire: String
    public let title: String

    public init(key: String, fire: String, title: String) {
        self.key = key
        self.fire = fire
        self.title = title
    }
}

/// 一条要交给系统的预约。
public struct ReminderBooking: Equatable, Sendable {
    public let key: String
    public let title: String
    /// 本地墙钟 `YYYY-MM-DDTHH:MM`。
    public let fire: String

    public init(key: String, title: String, fire: String) {
        self.key = key
        self.title = title
        self.fire = fire
    }
}

/// 核心 `plan_reminders` 的结果（应用层从 FfiReminderPlan 转过来）。
public struct ReminderPlanResult: Equatable, Sendable {
    public let add: [ReminderBooking]
    public let remove: [String]
    public let update: [ReminderBooking]
    public let desired: Int
    public let covered: Int
    public let uncovered: Int
    public let earliestUncovered: String?
    public let beyondCapacity: Int
    public let missed: Int
    public let earliestMissed: String?

    public init(add: [ReminderBooking], remove: [String], update: [ReminderBooking], desired: Int, covered: Int,
                uncovered: Int, earliestUncovered: String?, beyondCapacity: Int, missed: Int, earliestMissed: String?) {
        self.add = add
        self.remove = remove
        self.update = update
        self.desired = desired
        self.covered = covered
        self.uncovered = uncovered
        self.earliestUncovered = earliestUncovered
        self.beyondCapacity = beyondCapacity
        self.missed = missed
        self.earliestMissed = earliestMissed
    }
}

/// 界面显示的状态：设置 › 提醒、列表上方的未覆盖提示。
public struct ReminderStatus: Equatable, Sendable {
    public var permission: NotificationPermission = .notDetermined
    /// 权限请求已发出、用户还没回答（请求可能一直挂着）。
    public var awaitingPermission = false
    public var desired = 0
    public var covered = 0
    public var uncovered = 0
    /// 本地墙钟 `YYYY-MM-DDTHH:MM`。
    public var earliestUncovered: String?
    public var beyondCapacity = 0
    /// 上次对账之后错过的提醒数，只报告一次。
    public var missed = 0
    public var earliestMissed: String?
    /// 最近一次对账失败的原因；成功后清空。
    public var lastError: String?

    public init() {}
}

/// 点通知后要定位的目标。
public enum ReminderTarget: Equatable, Sendable {
    case item(String)
    /// 预测期次：先按规则和期次键落实副本（`repeat.materialise`）再定位。
    case occurrence(rule: String, date: String)

    public init?(key: String) {
        if key.hasPrefix("item:") {
            let id = String(key.dropFirst(5))
            guard !id.isEmpty else { return nil }
            self = .item(id)
            return
        }
        guard key.hasPrefix("occurrence:") else { return nil }
        let rest = key.dropFirst(11)
        // 期次键是 YYYY-MM-DD，规则 ID 自身可能含 `-`，所以从后往前切。
        guard let colon = rest.lastIndex(of: ":") else { return nil }
        let rule = String(rest[..<colon]), date = String(rest[rest.index(after: colon)...])
        guard !rule.isEmpty, date.count == 10 else { return nil }
        self = .occurrence(rule: rule, date: date)
    }
}

/// 对账的触发原因，写日志用。
public enum ReconcileReason: String, Sendable {
    case launch, storeChanged = "store_changed", undo, authorization, dayChanged = "day_changed", wake
    case timeZone = "time_zone", restore, retry, settings
}

@MainActor
public final class ReminderCoordinator {
    public typealias Planner = @MainActor (ReminderPlanInput) throws -> ReminderPlanResult

    /// macOS 每个应用待触发通知的上限一般是 64；以系统实际接受的为准，按拒收收紧。
    public static let defaultCapacity = 64

    private let center: NotificationCenterClient
    private let clock: () -> Date
    private let timeZone: () -> TimeZone
    private let planner: Planner
    private let open: @MainActor (ReminderTarget) -> Void
    public private(set) var capacity: Int
    public private(set) var status = ReminderStatus() {
        didSet { if status != oldValue { onStatus?(status) } }
    }
    public var onStatus: ((ReminderStatus) -> Void)?
    public var log: (String) -> Void = { _ in }
    /// 对账失败后的重试间隔（秒）。测试设成空。
    public var retryDelays: [TimeInterval] = [5, 30, 120]
    private var running = false
    /// `stop()` 之后：不再对账、不重试、不请求权限（库已关闭）。
    private var stopped = false
    private var again = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var retryTask: Task<Void, Never>?
    private var failures = 0

    public init(center: NotificationCenterClient, capacity: Int = ReminderCoordinator.defaultCapacity,
                clock: @escaping () -> Date = Date.init, timeZone: @escaping () -> TimeZone = { .current },
                planner: @escaping Planner, open: @escaping @MainActor (ReminderTarget) -> Void) {
        self.center = center
        self.capacity = capacity
        self.clock = clock
        self.timeZone = timeZone
        self.planner = planner
        self.open = open
    }

    /// 关闭库之前调用：取消重试、作废排队的触发；已交给系统的预约不动（退出后照样弹出）。
    public func stop() {
        stopped = true
        again = false
        retryTask?.cancel()
        retryTask = nil
        onStatus = nil
    }

    /// 对账一次。正在对账时再来的触发合并成紧接着的一次，调用方等到包含自己的那次结束。
    public func reconcile(reason: ReconcileReason) async {
        guard !stopped else { return }
        if running {
            again = true
            await withCheckedContinuation { waiters.append($0) }
            return
        }
        running = true
        // 容量收紧要求的立刻重跑只允许一次：系统行为异常（持有数一直少于要求）时不能无限循环。
        var remeasured = false
        repeat {
            again = false
            let tightened = await reconcileOnce(reason: reason, mayTighten: !remeasured)
            remeasured = remeasured || tightened
            if tightened { again = !stopped }
        } while again && !stopped
        running = false
        let done = waiters
        waiters.removeAll()
        for w in done { w.resume() }
    }

    /// 用户操作后（设置 › 提醒的「去授权」、第一次设置提醒）才请求权限；请求期间显示「等待授权」。
    public func requestPermission() async {
        guard !stopped else { return }
        let current = await center.permission()
        guard !stopped else { return }
        guard current == .notDetermined else {
            status.permission = current
            return
        }
        status.awaitingPermission = true
        log("notification permission requested")
        _ = await center.requestPermission()
        status.awaitingPermission = false
        guard !stopped else { return }
        await reconcile(reason: .authorization)
    }

    /// 通知点击（delegate 的 didReceive，冷启动时也走这里）。
    public func handleClick(userInfo: [AnyHashable: Any]) {
        if let key = userInfo["key"] as? String, let target = ReminderTarget(key: key) {
            open(target)
        } else if let url = (userInfo["url"] as? String).flatMap(URL.init(string:)), let id = DeepLink.taskID(from: url) {
            open(.item(id))
        }
    }

    private static func ours(_ id: String) -> Bool { id.hasPrefix("item:") || id.hasPrefix("occurrence:") }

    private func systemPending() async -> [ReminderPending] {
        await center.pendingNotifications().filter { Self.ours($0.identifier) }.compactMap { n in
            ReminderClock.string(n.fire).map { ReminderPending(key: n.identifier, fire: $0, title: n.title) }
        }
    }

    private func input(_ pending: [ReminderPending], capacity: Int) -> ReminderPlanInput {
        let now = clock(), zone = timeZone()
        return ReminderPlanInput(now: ReminderClock.now(now, in: zone), zone: ReminderClock.zone(zone, from: now, days: 400),
                                 capacity: capacity, pending: pending)
    }

    /// 返回这一轮是否收紧了容量（调用方据此最多再跑一轮）。
    @discardableResult
    private func reconcileOnce(reason: ReconcileReason, mayTighten: Bool) async -> Bool {
        var tightened = false
        let permission = await center.permission()
        guard !stopped else { return false }
        status.permission = permission
        var errors: [String] = []
        do {
            let pending = await systemPending()
            guard !stopped else { return false }
            let allowed = permission.allowsBooking
            let first = try planner(input(pending, capacity: allowed ? capacity : 0))
            var plan = first
            if allowed {
                center.remove(first.remove)
                var attempted = Set(pending.map(\.key)).subtracting(first.remove)
                for booking in first.update + first.add {
                    attempted.insert(booking.key)
                    do {
                        try await center.add(notification(booking))
                    } catch {
                        errors.append("\(booking.key): \(error)")
                    }
                    guard !stopped else { return false }
                }
                // 只算系统确认的：回读后再规划一次（不交给系统，只取覆盖统计）。
                let held = await systemPending()
                guard !stopped else { return false }
                // 要求系统持有的比它实际持有的多：系统拒收或默默丢掉了，它持有的数量就是实测容量。
                // 每次启动从默认值重新测；收紧后立刻再对账一次，让规划器按新容量保留最近的。
                if mayTighten, held.count < attempted.count, held.count > 0, held.count < capacity {
                    log("notification capacity measured at \(held.count) (was \(capacity))")
                    capacity = held.count
                    tightened = true
                }
                plan = try planner(input(held, capacity: capacity))
            }
            publish(plan, missed: first)
            log("reminders reconciled (\(reason.rawValue)): desired=\(plan.desired) covered=\(plan.covered) "
                + "uncovered=\(plan.uncovered) capacity=\(allowed ? capacity : 0) permission=\(permission.rawValue)")
        } catch {
            errors.append(String(describing: error))
        }
        status.lastError = errors.isEmpty ? nil : errors.joined(separator: "; ")
        if errors.isEmpty {
            failures = 0
        } else {
            log("reminder reconcile failed: \(status.lastError ?? "")")
            scheduleRetry()
        }
        return tightened
    }

    /// 错过的提醒只出现在这一轮的第一次规划里（第二次规划的区间为空），所以从 `missed` 取。
    private func publish(_ plan: ReminderPlanResult, missed: ReminderPlanResult) {
        var s = status
        s.desired = plan.desired
        s.covered = plan.covered
        s.uncovered = plan.uncovered
        s.earliestUncovered = plan.earliestUncovered
        s.beyondCapacity = plan.beyondCapacity
        s.missed = missed.missed
        s.earliestMissed = missed.earliestMissed
        status = s
    }

    private func scheduleRetry() {
        guard failures < retryDelays.count else { return }
        let delay = retryDelays[failures]
        failures += 1
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, self?.stopped == false else { return }
            await self?.reconcile(reason: .retry)
        }
    }

    private func notification(_ b: ReminderBooking) -> ScheduledNotification {
        ScheduledNotification(identifier: b.key, title: b.title, fire: ReminderClock.components(b.fire) ?? DateComponents(),
                              userInfo: Self.userInfo(b.key))
    }

    /// userInfo 带稳定键；普通项另带 `daybook://show?id=`，和外部入口共用定位（design.md §9.1）。
    /// 预测期次没有任务 ID，点击时按键先落实副本。
    static func userInfo(_ key: String) -> [String: String] {
        guard case .item(let id) = ReminderTarget(key: key) else { return ["key": key] }
        return ["key": key, "url": DeepLink.show(taskID: id).absoluteString]
    }
}

/// 本地墙钟字符串与 DateComponents、时区规则之间的换算。
public enum ReminderClock {
    /// `YYYY-MM-DDTHH:MM` → 不带时区的日期分量。
    public static func components(_ s: String) -> DateComponents? {
        let parts = s.split(separator: "T")
        guard parts.count == 2 else { return nil }
        let d = parts[0].split(separator: "-").compactMap { Int($0) }
        let t = parts[1].split(separator: ":").compactMap { Int($0) }
        guard d.count == 3, t.count == 2 else { return nil }
        return DateComponents(year: d[0], month: d[1], day: d[2], hour: t[0], minute: t[1])
    }

    public static func string(_ c: DateComponents) -> String? {
        guard let y = c.year, let m = c.month, let d = c.day, let h = c.hour, let mi = c.minute else { return nil }
        return String(format: "%04d-%02d-%02dT%02d:%02d", y, m, d, h, mi)
    }

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }

    public static func now(_ date: Date, in zone: TimeZone) -> String {
        string(calendar(zone).dateComponents([.year, .month, .day, .hour, .minute], from: date))!
    }

    /// 当前偏移和接下来 `days` 天内的切换点（夏令时），交给核心换算缺失与重叠的时刻。
    public static func zone(_ zone: TimeZone, from start: Date, days: Int) -> ReminderZone {
        let utc = TimeZone(identifier: "UTC")!
        var transitions: [(utc: String, offsetMinutes: Int32)] = []
        var cursor = start
        let end = start.addingTimeInterval(TimeInterval(days) * 86_400)
        while let next = zone.nextDaylightSavingTimeTransition(after: cursor), next < end {
            transitions.append((now(next, in: utc), Int32(zone.secondsFromGMT(for: next) / 60)))
            cursor = next
        }
        return ReminderZone(offsetMinutes: Int32(zone.secondsFromGMT(for: start) / 60), transitions: transitions)
    }
}
