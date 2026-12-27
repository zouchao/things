// 提醒对账（design.md §4.6）：核心的 ReminderPlanner 算出该有哪些预约，这里把它交给系统、读回系统
// 实际接受的预约再算覆盖。UNUserNotificationCenter 藏在 NotificationCenterClient 后面，测试换成假的。
//
// 规则：
// - 只承诺系统已接受的预约：状态里的「已覆盖」来自 `pendingNotifications()` 回读后的第二次规划。
// - 系统满了不报错：macOS 27 每个 bundle ID 一共留 100 条，再加就悄悄丢掉一条已有的（N25 实测）。所以每次加完都回读，
//   少了的再交一遍，直到补齐或用完 `refillFactor` 的额度；补不齐才按实际持有数收紧容量，保住最近的。
// - 收紧只是暂时的：启动、跨日、唤醒、重试、手动对账、权限变化都按完整的 64 重新测。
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
    /// 系统会不会显示应用图标上的数字（N36）。还没决定过通知权限时会。
    func badgeAllowed() async -> Bool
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
    /// 设置 › 提醒里关掉了通知：什么都不预约，是用户自己的选择。
    public let turnedOff: Bool

    public init(add: [ReminderBooking], remove: [String], update: [ReminderBooking], desired: Int, covered: Int,
                uncovered: Int, earliestUncovered: String?, beyondCapacity: Int, missed: Int, earliestMissed: String?,
                turnedOff: Bool = false) {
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
        self.turnedOff = turnedOff
    }
}

/// 有提醒没交给系统的原因，界面按它说明该怎么办（N25）。
public enum ReminderGap: String, Equatable, Sendable {
    /// 设置 › 提醒里关掉了。
    case turnedOff = "turned_off"
    /// 系统通知权限被拒 / 还没问过。
    case permissionOff = "permission_off", notAsked = "not_asked"
    /// 超出我们一次交给系统的数量：近的都交了，远的等前面的响过再补。
    case overLimit = "over_limit"
    /// 该收下的系统没收下（或收下后又丢了）。
    case rejected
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
    /// 没交给系统的原因；全部交了是 nil。
    public var gap: ReminderGap?
    /// 还会自动再试：界面先不提示。
    public var willRetry = false
    /// 上次对账之后错过的提醒数，只报告一次。
    public var missed = 0
    public var earliestMissed: String?
    /// 最近一次对账失败的原因；成功后清空。
    public var lastError: String?

    public init() {}

    /// 真的缺了、用户又能做点什么，才值得提示：自己关掉的、超出数量轮候的、还在自动重试的都不算。
    public var needsAttention: Bool {
        guard uncovered > 0 else { return false }
        switch gap {
        case .permissionOff, .notAsked: return true
        case .rejected: return !willRetry
        case .turnedOff, .overLimit, nil: return false
        }
    }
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

    /// 数据变更和回到前台很频繁，沿用上次测得的容量；其余都重新测。
    var remeasures: Bool { self != .storeChanged && self != .undo && self != .authorization }
}

@MainActor
public final class ReminderCoordinator {
    public typealias Planner = @MainActor (ReminderPlanInput) throws -> ReminderPlanResult

    /// 一次最多交给系统的数量。macOS 27 实测能留 100 条，但名额按 bundle ID 共用（试用库也算），满了会悄悄丢，留出余量。
    public static let defaultCapacity = 64
    /// 系统丢掉的重新交：一次对账里最多再交 `refillFactor × 64` 条。
    static let refillFactor = 4

    private let center: NotificationCenterClient
    private let clock: () -> Date
    private let timeZone: () -> TimeZone
    private let planner: Planner
    private let open: @MainActor (ReminderTarget) -> Void
    /// 没收紧时的容量；`capacity` 是这次用的。
    private let limit: Int
    public private(set) var capacity: Int
    private var remeasure = false
    private var measuredDay = ""
    private var measuredPermission: NotificationPermission?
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
    private var lastSummary = ""

    public init(center: NotificationCenterClient, capacity: Int = ReminderCoordinator.defaultCapacity,
                clock: @escaping () -> Date = Date.init, timeZone: @escaping () -> TimeZone = { .current },
                planner: @escaping Planner, open: @escaping @MainActor (ReminderTarget) -> Void) {
        self.center = center
        limit = capacity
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
        if reason.remeasures { remeasure = true }
        if running {
            again = true
            await withCheckedContinuation { waiters.append($0) }
            return
        }
        running = true
        repeat {
            again = false
            await reconcileOnce(reason: reason)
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

    /// 一次对账里做了多少事，写日志用。
    private struct Work {
        var add = 0, update = 0, remove = 0, rounds = 0, refilled = 0, held = 0
        var failed: Set<String> = []
        var errors: [String] = []
        var any: Bool { add + update + remove + refilled > 0 || !errors.isEmpty }
    }

    private func reconcileOnce(reason: ReconcileReason) async {
        let permission = await center.permission()
        guard !stopped else { return }
        let day = String(ReminderClock.now(clock(), in: timeZone()).prefix(10))
        if remeasure || day != measuredDay || permission != measuredPermission { capacity = limit }
        remeasure = false
        measuredDay = day
        measuredPermission = permission
        // 状态攒到最后一次发布：中途发布的话，提示条会闪一下「没收下」再说「还会重试」。
        var next = status
        next.permission = permission
        var work = Work()
        do {
            let pending = await systemPending()
            guard !stopped else { return }
            work.held = pending.count
            let allowed = permission.allowsBooking
            let first = try planner(input(pending, capacity: allowed ? capacity : 0))
            var plan = first
            if allowed {
                plan = try await book(first, &work)
                guard !stopped else { return }
                // 补不齐：系统实际留下的数量就是眼下的容量，按它再来一遍，留下的才是最近的。
                if !(plan.add + plan.update).isEmpty, work.held > 0, work.held < capacity {
                    capacity = work.held
                    plan = try await book(try planner(input(await systemPending(), capacity: capacity)), &work)
                    guard !stopped else { return }
                }
            }
            fill(&next, plan, missed: first, gap: gap(plan, permission: permission))
        } catch {
            guard !stopped else { return }
            work.errors.append(String(describing: error))
        }
        next.lastError = work.errors.isEmpty ? nil : work.errors.joined(separator: "; ")
        if work.errors.isEmpty && next.gap != .rejected {
            failures = 0
            retryTask?.cancel()
            retryTask = nil
        } else {
            scheduleRetry()
        }
        next.willRetry = retryTask != nil
        next.awaitingPermission = status.awaitingPermission
        status = next
        record(reason, work)
    }

    /// 把计划交给系统，回读；系统悄悄丢掉的再交，返回按最后一次回读算的计划（里面还要新增的就是没留住的）。
    private func book(_ plan: ReminderPlanResult, _ work: inout Work) async throws -> ReminderPlanResult {
        center.remove(plan.remove)
        work.remove += plan.remove.count
        work.add += plan.add.count
        work.update += plan.update.count
        var next = plan.update + plan.add
        var budget = limit * Self.refillFactor
        while true {
            for booking in next {
                do {
                    try await center.add(notification(booking))
                } catch {
                    // 明确报错的不在这里反复试，留给定时重试。
                    if work.failed.insert(booking.key).inserted { work.errors.append("\(booking.key): \(error)") }
                }
                guard !stopped else { return plan }
            }
            work.rounds += 1
            let held = await systemPending()
            guard !stopped else { return plan }
            work.held = held.count
            // 只算系统确认的：回读后再规划一次。途中到点弹出的不在期望里，不会被当成丢失。
            let checked = try planner(input(held, capacity: capacity))
            next = (checked.update + checked.add).filter { !work.failed.contains($0.key) }
            guard !next.isEmpty, budget >= next.count else { return checked }
            budget -= next.count
            work.refilled += next.count
        }
    }

    private func gap(_ plan: ReminderPlanResult, permission: NotificationPermission) -> ReminderGap? {
        guard plan.uncovered > 0 else { return nil }
        if plan.turnedOff { return .turnedOff }
        guard permission.allowsBooking else { return permission == .notDetermined ? .notAsked : .permissionOff }
        return capacity < limit || !(plan.add + plan.update).isEmpty ? .rejected : .overLimit
    }

    /// 一次对账一行。编辑任务会频繁触发对账，什么都没做、结果也没变的不写。
    private func record(_ reason: ReconcileReason, _ work: Work) {
        let s = status
        let summary = "permission=\(s.permission.rawValue) desired=\(s.desired) covered=\(s.covered) uncovered=\(s.uncovered) "
            + "earliest=\(s.earliestUncovered ?? "-") held=\(work.held) capacity=\(capacity)/\(limit) "
            + "gap=\(s.gap?.rawValue ?? "none") will_retry=\(s.willRetry)"
        guard work.any || summary != lastSummary || reason.remeasures else { return }
        lastSummary = summary
        log("reminders \(reason.rawValue): \(summary) add=\(work.add) update=\(work.update) remove=\(work.remove) "
            + "rounds=\(work.rounds) refilled=\(work.refilled) errors=\(work.errors.count)")
        if let error = s.lastError { log("reminder errors: \(error.prefix(500))") }
    }

    /// 错过的提醒只出现在这一轮的第一次规划里（第二次规划的区间为空），所以从 `missed` 取。
    private func fill(_ s: inout ReminderStatus, _ plan: ReminderPlanResult, missed: ReminderPlanResult, gap: ReminderGap?) {
        s.desired = plan.desired
        s.covered = plan.covered
        s.uncovered = plan.uncovered
        s.earliestUncovered = plan.earliestUncovered
        s.beyondCapacity = plan.beyondCapacity
        s.gap = gap
        s.missed = missed.missed
        s.earliestMissed = missed.earliestMissed
    }

    private func scheduleRetry() {
        guard retryTask == nil, failures < retryDelays.count else { return }
        let delay = retryDelays[failures]
        failures += 1
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, self?.stopped == false else { return }
            self?.retryTask = nil
            await self?.reconcile(reason: .retry)
        }
    }

    private func notification(_ b: ReminderBooking) -> ScheduledNotification {
        ScheduledNotification(identifier: b.key, title: b.title, fire: ReminderClock.components(b.fire) ?? DateComponents(),
                              userInfo: Self.userInfo(b.key))
    }

    /// userInfo 带稳定键；普通项另带 `errand://show?id=`，和外部入口共用定位（design.md §9.1）。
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
