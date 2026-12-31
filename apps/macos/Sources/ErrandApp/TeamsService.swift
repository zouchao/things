// Teams 会议的应用层接线（N53）：持有 N52 的数据源和登录会话，按天给列表事件，把变更通知转给订阅者。
// 形状照 CalendarService，但有三处协调者拍板的语义（设计 F1/F2/F3）：
//
//   F1 显示范围与日历**完全一致**：今天／计划／明天／任意日期页（含 Jump Start 跳到的过去）。
//      默认抓 today-1 … today+8 的滚动窗口；窗口外的那一天按需补抓，抓完经订阅刷新。
//      **防重入**是硬约束：抓之前先把那一天记进 inFlight，成功后移进 fetchedDays；
//      否则 fetch → onChange → 订阅者重查 → events(on:) → fetch 会无限循环（Review Focus 4）。
//   F2 登录**只**由设置页的「登录 Microsoft」按钮显式触发。setEnabled／dayListOpened／events／clock
//      都不调 auth.login()、不调 store.requestAccess()（对 CalendarService 自动 requestIfNeeded 的有意偏离：
//      OAuth 弹的是浏览器，比系统权限框打扰得多，仅仅打开「今天」不该突然弹出来）。
//   F3 取数失败**保留上次缓存**，只把 status 设成 .error；只有从来没抓成功过才是空态。
//      失败也不自动弹登录（token 过期时旧数据照常显示，设置页的状态行是真相来源）。
//
// 刷新靠 DayClock：.tick 到了轮询间隔（默认 5 分钟）才取，.wake/.timeZoneChanged/.launch 立刻取；
// 打开列表、设置改动、手动刷新也取。只读：点一行跳 Teams 的 joinUrl（没有就 Outlook webLink），
// Errand 里不编辑、不完成会议，会议也不入库、不同步、不算角标、不进小组件。

import AppKit
import ErrandPlatform
import ErrandStore
import Foundation

/// 服务要的数据源：同步读缓存 ＋ 按范围抓 ＋ 点开用的链接。
/// 真实实现是 N52 的 `TeamsGraphStore`（这里只是把它认下来，不改它一个字节）；测试用假的。
@MainActor
public protocol TeamsEventStoring: CalendarEventStore {
    /// 抓 [from, to) 进缓存，完成后 fire onChange；失败原样抛且不清缓存。
    func fetch(from: Date, to: Date) async throws
    /// 点开一行的链接（joinUrl，没有就 webLink，只 https）。CalendarEvent 没有 URL 字段。
    func joinURL(for eventID: String) -> URL?
}

extension TeamsGraphStore: TeamsEventStoring {}

/// 服务要的登录：有没有凭证可试、client_id 配好了没有，以及**显式**登录。
/// 真实实现是 N52 的 `GraphAuthenticator`。
/// 注意 `isLoggedIn` 只表示「有凭证」：静默刷新失败后它仍是 true（设置页据此给「重新登录」）。
@MainActor
public protocol TeamsAuthenticating: AnyObject {
    var isLoggedIn: Bool { get }
    /// N67：Entra 应用注册过没有（client_id 不是空、也不是占位）。判据只有 `OAuthConfig.isConfigured` 一处，
    /// 服务只问结果，不自己再存一份 client_id。
    var isConfigured: Bool { get }
    func login() async throws
    /// N71：清掉会话凭证（`GraphAuthenticator.logout` 删 Keychain 里的三份），不开浏览器。
    func logout()
}

extension GraphAuthenticator: TeamsAuthenticating {}

/// 设置页状态行的来源。`.error` 带的是兜底文案；设置页按 `lastError` 分支接 en/zh-Hans。
/// `.needsConfiguration`（N67）：还没填 client_id，登录被挡在服务里，浏览器根本没打开。
public enum TeamsStatus: Equatable {
    case disabled, needsConfiguration, needsLogin, loading, ready, error(String)
}

@MainActor
public final class TeamsService: CalendarEventsProviding {
    private let store: TeamsEventStoring
    private let auth: TeamsAuthenticating
    public let preferences: TeamsPreferences
    private let now: () -> Date
    private let pollInterval: TimeInterval
    /// 滚动窗口：今天往前 before 天、往后 after 天（覆盖 Today／明天／计划的七天）。
    /// 默认值就是 N65 两个外部事件页显示的窗口（`ExternalEventWindow`），所以那两页不触发窗口外补抓。
    private let window: (before: Int, after: Int)

    private var subscribers: [UInt64: () -> Void] = [:]
    private var nextToken: UInt64 = 1
    /// 按天缓存；任何变更都整块作废（事件不多，重读一次比挑哪些天受影响简单）。
    private var cache: [LocalDay: [CalendarEvent]] = [:]
    /// **窗口外**按需补抓的账：已经抓过的天／正在抓的天／抓失败的天。
    /// 触发 fetch 之前先记 inFlight（防重入，Review Focus 4）。窗口里的天由窗口取数负责，不进这里。
    private var fetchedDays: Set<LocalDay> = []
    private var inFlight: Set<LocalDay> = []
    /// 抓失败的天不自己狂重试：等下一次显式刷新（打开列表／手动刷新／轮询）再试。
    private var failedDays: Set<LocalDay> = []
    /// 窗口成功抓过至少一次：打开列表时据此决定要不要补抓。
    private var windowFetched = false
    private var lastFetch: Date?
    /// 正在跑的那一趟窗口取数。同一时刻只跑一次：打开列表和 tick 撞一起时不发两遍请求。
    private var windowFetch: Task<Void, Never>?
    /// 窗口外的补抓，按那一天记。关掉时和 windowFetch 一起取消（N73）。
    private var dayFetches: [LocalDay: Task<Void, Never>] = [:]
    /// 第几代取数。关掉、退出登录时加一：在途的回来发现代次变了就作废，状态归后来的人管。
    private var generation = 0

    public private(set) var status: TeamsStatus
    /// 最近一次失败的结构化错误：设置页按 `TeamsGraphError` / `GraphAuthError` 分支取本地化文案，
    /// 服务端自己的话原样透传。成功、关着时为 nil。
    public private(set) var lastError: Error?
    /// 状态变了：设置页据此重画（出错时这里是唯一的真相来源）。
    public var onStatus: (() -> Void)?
    /// 打开 Teams 会议。测试替换掉，不真的启动别的应用、不抢前台。
    public var openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    public var log: (String) -> Void = { ErrandApplication.log($0) }

    public init(store: TeamsEventStoring, auth: TeamsAuthenticating, preferences: TeamsPreferences,
                now: @escaping () -> Date = Date.init, pollInterval: TimeInterval = 300,
                window: (before: Int, after: Int) = (ExternalEventWindow.before, ExternalEventWindow.after)) {
        self.store = store
        self.auth = auth
        self.preferences = preferences
        self.now = now
        self.pollInterval = pollInterval
        self.window = window
        if !preferences.enabled {
            status = .disabled
        } else {
            status = store.access.allowsReading ? .loading : .needsLogin
        }
        store.onChange { [weak self] in self?.invalidate() }
    }

    // MARK: 列表要的

    public func events(on day: LocalDay) -> [CalendarEvent] {
        guard preferences.enabled, store.access.allowsReading else { return [] }
        // F1：窗口外的那一天先补抓（返回当前缓存，抓完经订阅刷新）。
        fetchIfNeeded(day)
        if let hit = cache[day] { return hit }
        let (from, to) = range(around: day)
        let rows = CalendarDay.events(store.events(from: from, to: to), on: day)
        cache[day] = rows
        return rows
    }

    public func subscribe(_ handler: @escaping () -> Void) -> UInt64 {
        let token = nextToken
        nextToken += 1
        subscribers[token] = handler
        return token
    }

    public func unsubscribe(_ token: UInt64) { subscribers[token] = nil }

    /// 点一行：跳 Teams 的会议链接（数据源已经做好 joinUrl → webLink 的回退，且只给 https）。
    public func open(_ event: CalendarEvent) {
        guard let url = store.joinURL(for: event.id), url.scheme?.lowercased() == "https" else { return }
        log("opening teams meeting \(event.id)")
        _ = openURL(url)
    }

    /// 打开了一个按天显示的列表：确保窗口抓过，失败过的天再试一次。**不登录**（F2）。
    public func dayListOpened() {
        guard preferences.enabled else { return }
        guard store.access.allowsReading else {
            status = .needsLogin
            notify()
            return
        }
        failedDays.removeAll()
        if !windowFetched { reload() }
    }

    // MARK: 设置页要的

    public var isEnabled: Bool { preferences.enabled }

    /// 设置页的账号行：有没有 Microsoft 凭证可试。**不表示令牌一定有效**——静默刷新失败后仍是 true
    /// （有意的：按钮给「重新登录」，而不是让用户从零开始）。能不能显示数据看 `store.access`。
    public var isSignedIn: Bool { auth.isLoggedIn }

    /// 打开总开关。**不登录、不弹浏览器**（F2）：没登录就是空态＋设置页给登录入口。
    public func setEnabled(_ on: Bool) {
        preferences.enabled = on
        if on {
            let granted = store.access.allowsReading
            status = granted ? .loading : .needsLogin
            notify()
            if granted { reload() }
        } else {
            cancelFetches()
            lastError = nil
            // 缓存留着：重新打开时先看到上次的，再刷新。
            status = .disabled
            notify()
        }
    }

    /// 作废在途的取数（N73）：关掉、退出登录都用。结果回来时代次已经变了，不记账、不改状态，
    /// 也不挡住接下来的重新取数。
    private func cancelFetches() {
        generation += 1
        windowFetch?.cancel()
        windowFetch = nil
        for task in dayFetches.values { task.cancel() }
        dayFetches.removeAll()
        inFlight.removeAll()
    }

    /// 设置页的「登录 Microsoft」：唯一开浏览器的地方（F2）。成功后抓一次窗口。
    /// N67：client_id 还是占位/空的时候**不调 auth.login()**——拿全零的 client_id 开浏览器，
    /// 换回来的只会是微软的 AADSTS700038。改成一句引导（needsConfiguration），浏览器一下也不开。
    public func login() async {
        guard auth.isConfigured else {
            lastError = nil
            status = .needsConfiguration
            log("teams: sign-in needs a client_id first")
            notify()
            return
        }
        let previous = status
        do {
            try await auth.login()
            lastError = nil
            log("teams: signed in")
            await reloadAndWait()
        } catch GraphAuthError.cancelled {
            // 用户关掉了登录窗口：不是错误，回到登录前的状态（缓存照旧显示）。
            log("teams: sign-in cancelled")
            lastError = nil
            status = previous
            notify()
        } catch {
            lastError = error
            status = .error(Self.message(error))
            log("teams sign-in failed: \(Self.message(error))")
            notify()
        }
    }

    /// 设置页「退出登录」（N71）：清会话凭证（auth.logout 删 Keychain 三份）＋作废按天缓存，回到未登录态。
    /// **不开浏览器、不动总开关**（F2；退出≠关闭，开关留着，重新登录即可换账号）。
    /// 窗口外补抓的账一起清：否则上一个账号抓过的那一天不会重抓，旧会议就留给下一个账号看了。
    public func logout() {
        auth.logout()
        cancelFetches()
        cache.removeAll()
        fetchedDays.removeAll()
        failedDays.removeAll()
        windowFetched = false
        lastFetch = nil
        lastError = nil
        status = preferences.enabled ? .needsLogin : .disabled
        log("teams: signed out")
        notify()
    }

    /// 手动刷新／设置改动／轮询：排一次窗口取数就返回，界面不阻塞。
    public func reload() {
        Task { [weak self] in await self?.reloadAndWait() }
    }

    /// 取数本身。测试和需要「等它取完」的地方直接 await 这个。
    public func reloadAndWait() async {
        guard preferences.enabled else {
            status = .disabled
            notify()
            return
        }
        guard store.access.allowsReading else {
            status = .needsLogin
            notify()
            return
        }
        guard windowFetch == nil else { return }
        // 失败也记时间：下一次 tick 要等满轮询间隔，不狂重试。
        lastFetch = now()
        status = .loading
        onStatus?()
        // 显式刷新是重试的机会：窗口外抓失败过的天重新算。
        failedDays.removeAll()
        let days = windowDays()
        let (from, to) = bounds(of: days)
        let current = generation
        let task = Task { await self.fetchWindow(from: from, to: to, days: days.count, current) }
        windowFetch = task
        await task.value
    }

    private func fetchWindow(from: Date, to: Date, days: Int, _ current: Int) async {
        // 还没开始就关掉了：一个请求也不发。
        guard generation == current else { return }
        do {
            try await store.fetch(from: from, to: to)
            guard generation == current else { return }
            windowFetch = nil
            windowFetched = true
            lastError = nil
            status = .ready
            log("teams: \(days) days fetched")
            // 订阅者已经由数据源抓完那一次 onChange 通知过了，这里只让设置页重画。
            onStatus?()
        } catch {
            guard generation == current else { return }
            windowFetch = nil
            lastError = error
            status = .error(Self.message(error))
            log("teams fetch failed: \(Self.message(error))")
            // 数据源失败时不通知，这里补一次。缓存留着（F3）：作废的只是按天算出来的那一份，
            // 重读还是上次抓到的会议。
            invalidate()
        }
    }

    // MARK: DayClock

    /// 过了零点：窗口滚到新的一天，重新抓。
    public func dayChanged() {
        fetchedDays.removeAll()
        inFlight.removeAll()
        failedDays.removeAll()
        windowFetched = false
        invalidate()
        guard preferences.enabled, store.access.allowsReading else { return }
        reload()
    }

    public func clock(_ event: SystemEvent) {
        guard preferences.enabled, store.access.allowsReading else { return }
        switch event {
        case .tick:
            if let lastFetch, now().timeIntervalSince(lastFetch) < pollInterval { return }
        case .launch, .wake, .timeZoneChanged:
            break
        }
        reload()
    }

    // MARK: 按需补抓（F1）

    /// 窗口外的那一天，既没抓过、也不在抓、也不是刚抓失败过：补抓它和前后各一天，
    /// 抓完数据源会 fire onChange。**窗口里的天不在这里抓**——那是窗口取数（reload／轮询）的活，
    /// 两边都抓同一天就是重复请求。
    private func fetchIfNeeded(_ day: LocalDay) {
        let today = CalendarDay.day(of: now())
        guard !((-window.before)...window.after).contains(today.days(until: day)) else { return }
        guard !fetchedDays.contains(day), !inFlight.contains(day), !failedDays.contains(day) else { return }
        let days = [-1, 0, 1].map { day.adding(days: $0) }
        // **先记 inFlight 再 await**：否则 onChange → 订阅者 → events(on:) 会再触发一次（Review Focus 4）。
        inFlight.formUnion(days)
        let (from, to) = range(around: day)
        let current = generation
        dayFetches[day] = Task { [weak self] in
            // 开始前、等的时候关掉了：不发、不记账、不改状态，重新打开后那一天照常重抓。
            guard let self, self.generation == current else { return }
            do {
                try await self.store.fetch(from: from, to: to)
                guard self.generation == current else { return }
                self.dayFetches[day] = nil
                self.inFlight.subtract(days)
                self.fetchedDays.formUnion(days)
                // 通知由数据源的 onChange 发（抓完那一次），这里不再发一遍。
            } catch {
                guard self.generation == current else { return }
                self.dayFetches[day] = nil
                self.inFlight.subtract(days)
                self.failedDays.formUnion(days)
                self.lastError = error
                self.status = .error(Self.message(error))
                self.log("teams fetch for \(day) failed: \(Self.message(error))")
                // 只让设置页重画：**不通知订阅者**，否则重查又会走到这里（失败也不循环）。
                self.onStatus?()
            }
        }
    }

    private func windowDays() -> [LocalDay] {
        let today = CalendarDay.day(of: now())
        return (-window.before...window.after).map { today.adding(days: $0) }
    }

    /// 这几天在用户时区里的起止（用日历天算，不用 ±86400：夏令时那天会差一小时）。
    private func bounds(of days: [LocalDay]) -> (from: Date, to: Date) {
        let sorted = days.sorted()
        let first = sorted.first ?? CalendarDay.day(of: now())
        let last = sorted.last ?? first
        return (CalendarDay.bounds(first).start, CalendarDay.bounds(last.adding(days: 1)).start)
    }

    /// 读一天／补抓一天用的范围：前后各多一天，跨进来的会议也要找到。
    private func range(around day: LocalDay) -> (from: Date, to: Date) {
        (CalendarDay.bounds(day.adding(days: -1)).start, CalendarDay.bounds(day.adding(days: 2)).start)
    }

    private func invalidate() {
        cache.removeAll()
        notify()
    }

    private func notify() {
        onStatus?()
        for handler in subscribers.values { handler() }
    }

    /// 兜底文案（设置页按 lastError 分支接 en/zh-Hans，服务端的话原样透传）。
    private static func message(_ error: Error) -> String {
        if let graph = error as? TeamsGraphError { return graph.userMessage }
        if let auth = error as? GraphAuthError {
            switch auth {
            case .cancelled: return "登录已取消。"
            case .callbackError(let detail): return "Microsoft 登录没有完成：\(detail)"
            case .tokenExchange(let detail): return "换取 Microsoft 令牌失败：\(detail)"
            case .noRefreshToken: return "Microsoft 登录已过期，请在设置里重新登录。"
            }
        }
        return error.localizedDescription
    }
}