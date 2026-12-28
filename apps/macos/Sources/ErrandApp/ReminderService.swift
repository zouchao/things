// 提醒的应用层接线（design.md §4.6、§4.2）：持有 SystemNotificationCenter 与 ReminderCoordinator，
// 在这些时候对账：启动、每次影响提醒的数据变更（含撤销/重做——它们也是数据变更）、权限变化（应用回到前台时
// 重读）、DayClock 跨日、系统唤醒、时区变化、恢复备份。规划器是核心的 plan_reminders。
//
// 点通知：普通项走和 `errand://show?id=` 相同的定位；预测期次先 `repeat.materialise` 落实副本再定位。
// 通知代理在 applicationWillFinishLaunching 里构造本对象时就装上；那时到达的点击先存着，库打开后再处理。

import AppKit
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandStore

@MainActor
public final class ReminderService {
    public let center: NotificationCenterClient
    private let system: SystemNotificationCenter?
    public private(set) var coordinator: ReminderCoordinator?
    private var store: CoreTaskStore?
    private var storeToken: UInt64?
    private var activeObserver: NSObjectProtocol?
    private var pendingTargets: [ReminderTarget] = []
    /// 定位一个任务（与 URLHandler 的 show 相同）。
    public var reveal: ((TaskID) -> Void)?
    public var report: ((Error) -> Void)?
    public var onStatus: ((ReminderStatus) -> Void)?
    private let clock: () -> Date
    /// 对账与通知点击的日志。应用里另写一份到数据目录的 errand.log（DiagnosticLog）。
    public var log: (String) -> Void = { ErrandApplication.log($0) }

    /// 应用用这个：真实通知中心，代理立刻装上。`customLibrary` 是非默认库（ERRAND_DATA_DIR）的路径：
    /// 系统预约按 bundle ID 共用，非默认库只读写自己命名空间下的标识符，不碰用户正式库的预约。
    public convenience init(customLibrary: URL? = nil) {
        let system = SystemNotificationCenter()
        self.init(center: system, system: system, library: customLibrary)
    }

    /// 测试用：注入假的通知中心。
    public init(center: NotificationCenterClient, system: SystemNotificationCenter? = nil, library: URL? = nil,
                clock: @escaping () -> Date = Date.init) {
        let scoped = LibraryNotificationCenter(center, library: library)
        self.center = scoped
        self.clock = clock
        self.system = system
        system?.onClick { [weak self, scoped] info in
            // 别的库的通知（同一 bundle 的另一个数据目录）不归这个实例处理。
            guard let local = scoped.localUserInfo(info) else {
                ErrandApplication.log("ignored a notification click for another library")
                return
            }
            self?.clicked(local)
        }
    }

    /// 库打开后接上核心，做第一次对账。不会弹出权限请求。
    public func start(store: CoreTaskStore) {
        self.store = store
        let coordinator = ReminderCoordinator(
            center: center, clock: clock,
            planner: { [weak store] input in
                guard let store else { throw StoreError.invalid("library closed") }
                guard ReminderPreferences.enabled else {
                    // 设置里关了通知：不预约，已有的全部取消；状态按未覆盖显示。
                    let p = try store.planReminders(now: input.now, offsetMinutes: input.zone.offsetMinutes,
                                                    transitions: input.zone.transitions, capacity: 0, pending: [])
                    return Self.result(p, removeAll: input.pending.map(\.key))
                }
                let p = try store.planReminders(
                    now: input.now, offsetMinutes: input.zone.offsetMinutes, transitions: input.zone.transitions,
                    capacity: input.capacity,
                    pending: input.pending.map { ReminderPlanEntry(key: $0.key, title: $0.title, fire: $0.fire) })
                return Self.result(p, removeAll: nil)
            },
            open: { [weak self] target in self?.open(target) })
        coordinator.log = log
        coordinator.onStatus = { [weak self] in self?.onStatus?($0) }
        self.coordinator = coordinator
        // 数据变更（命令、撤销/重做、DayClock 的补生成、恢复）都经这个回调；对账自己做差，不必挑哪些变更相关。
        storeToken = store.subscribe { [weak self] _ in self?.trigger(.storeChanged) }
        // 用户可能在系统设置里改了权限：回到前台时重读。
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.trigger(.authorization) }
        }
        trigger(.launch)
        let early = pendingTargets
        pendingTargets.removeAll()
        for t in early { open(t) }
    }

    /// 关闭库之前调用：先停协调器（取消重试、作废排队的对账），再断开数据源。
    public func stop() {
        coordinator?.stop()
        coordinator = nil
        if let storeToken { store?.unsubscribe(storeToken) }
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        storeToken = nil
        activeObserver = nil
        store = nil
    }

    /// DayClock 的系统事件转来的对账（跨日、唤醒、时区变化）。
    public func trigger(_ reason: ReconcileReason) {
        // 不让排队的 Task 延长协调器的生命：stop() 之后它就不在了。
        Task { [weak coordinator] in await coordinator?.reconcile(reason: reason) }
    }

    /// 设置 › 提醒的「去授权」或第一次设置提醒：这是唯一会弹出系统权限请求的地方。
    public func requestPermission() {
        Task { [weak coordinator] in await coordinator?.requestPermission() }
    }

    /// 图标上的数字（N36）系统会不会显示。`request`：用户刚选了要显示，已有通知权限但早先没要角标时补上；
    /// 没决定过或拒绝了的不请求。
    func badgeAllowed(request: Bool) async -> Bool {
        if await center.badgeAllowed() { return true }
        guard request, await center.permission().allowsBooking else { return false }
        _ = await center.requestPermission()
        return await center.badgeAllowed()
    }

    public var status: ReminderStatus { coordinator?.status ?? ReminderStatus() }

    private static func result(_ p: ReminderPlanSummary, removeAll: [String]?) -> ReminderPlanResult {
        let booking = { (e: ReminderPlanEntry) in ReminderBooking(key: e.key, title: e.title, fire: e.fire) }
        return ReminderPlanResult(add: removeAll == nil ? p.add.map(booking) : [], remove: removeAll ?? p.remove,
                                  update: removeAll == nil ? p.update.map(booking) : [], desired: p.desired,
                                  covered: removeAll == nil ? p.covered : 0, uncovered: removeAll == nil ? p.uncovered : p.desired,
                                  earliestUncovered: p.earliestUncovered, beyondCapacity: p.beyondCapacity,
                                  missed: p.missed, earliestMissed: p.earliestMissed, turnedOff: removeAll != nil)
    }

    func clicked(_ userInfo: [AnyHashable: Any]) {
        if let coordinator {
            coordinator.handleClick(userInfo: userInfo)
        } else if let key = userInfo["key"] as? String, let target = ReminderTarget(key: key) {
            pendingTargets.append(target)
        } else if let url = (userInfo["url"] as? String).flatMap(URL.init(string:)), let id = DeepLink.taskID(from: url) {
            pendingTargets.append(.item(id))
        }
    }

    /// 点击回跳：期次先落实副本（已经落实过的直接找那份副本），然后定位。
    func open(_ target: ReminderTarget) {
        guard let store else {
            pendingTargets.append(target)
            return
        }
        log("opened from notification \(target)")
        do {
            switch target {
            case .item(let id):
                _ = try store.task(id)
                reveal?(id)
            case .occurrence(let rule, let date):
                guard let template = try store.template(ofRule: rule) else {
                    throw StoreError(code: "not_found", message: "repeat rule \(rule)")
                }
                let existing = try store.repeatCopies(of: template).first { $0.repeatBadge?.occurrence?.description == date }
                let id = try existing?.id ?? store.materialiseOccurrence(template, on: date)
                reveal?(id)
            }
        } catch {
            report?(error)
        }
    }
}
