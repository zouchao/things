// Jira 的应用层接线（N50）：持有数据源和本机偏好，给列表只读的工单，把变更通知转给订阅者。
// 形状照 CalendarService，但有一处有意的偏离（协调者拍板的 F3）：
//
//   **取数失败时保留上次缓存**，只把 status 设成 .error；只有从来没成功过才是空态。
//   token 过期是最常见的失败，旧数据照常显示，设置页的状态行是真相来源。
//   失败也不自动弹登录、不跳浏览器（狂重试还会招来 Jira 的 CAPTCHA）。
//
// 刷新靠 DayClock：.tick 到了轮询间隔（默认 5 分钟）才取，.wake/.timeZoneChanged/.launch 立刻取；
// 打开列表、设置改动、手动刷新也取。只读：点一行跳浏览器，Errand 里不编辑、不完成外部项。

import AppKit
import ErrandPlatform
import ErrandStore
import Foundation

@MainActor
public final class JiraService: JiraIssuesProviding {
    private let store: JiraIssueStore
    public let preferences: JiraPreferences
    private let now: () -> Date
    private let pollInterval: TimeInterval

    private var subscribers: [UInt64: () -> Void] = [:]
    private var nextToken: UInt64 = 1
    /// nil = 从来没成功取过（这时才空态）。成功才整块替换；失败保留（F3）。
    private var cache: [JiraIssue]?
    private var lastFetch: Date?
    /// 正在跑的那一趟。同一时刻只跑一次取数：打开列表和 tick 撞一起时不发两遍请求。
    /// 关掉时取消它（N73）：429 退避也跟着停，不会关了以后还接着发。
    private var fetch: Task<Void, Never>?
    /// 第几趟。关掉时加一：在途那趟回来发现代次变了就作废，状态归后来的人管。
    private var generation = 0

    public private(set) var status: JiraStatus
    /// 最近一次取数的错误（N51 给设置页用）：`status` 里的 `.error` 只有已拼好的兜底文案，
    /// 设置页要按 `JiraError` 分支接 en/zh-Hans，所以这里把结构化的错误也留着。成功、关着时为 nil。
    public private(set) var lastError: JiraError?
    /// 状态变了：设置页据此重画（出错时这里是唯一的真相来源）。
    public var onStatus: (() -> Void)?
    /// 打开浏览器。测试替换掉，不真的启动别的应用、不抢前台。
    public var openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    public var log: (String) -> Void = { ErrandApplication.log($0) }

    public init(store: JiraIssueStore, preferences: JiraPreferences,
                now: @escaping () -> Date = Date.init, pollInterval: TimeInterval = 300) {
        self.store = store
        self.preferences = preferences
        self.now = now
        self.pollInterval = pollInterval
        if !preferences.enabled {
            status = .disabled
        } else {
            status = store.isConfigured ? .loading : .needsConfiguration
        }
    }

    // MARK: 列表要的

    public func issues() -> [JiraIssue] {
        guard preferences.enabled else { return [] }
        return cache ?? []
    }

    public func subscribe(_ handler: @escaping () -> Void) -> UInt64 {
        let token = nextToken
        nextToken += 1
        subscribers[token] = handler
        return token
    }

    public func unsubscribe(_ token: UInt64) { subscribers[token] = nil }

    public func open(_ issue: JiraIssue) {
        guard let url = browseURL(issue) else { return }
        log("opening jira issue \(issue.key)")
        _ = openURL(url)
    }

    /// 工单在浏览器里的地址。站点没填就没有链接（不做任何兜底跳转）。
    public func browseURL(_ issue: JiraIssue) -> URL? {
        let host = preferences.siteHost
        guard !host.isEmpty else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._")
        let key = issue.key.addingPercentEncoding(withAllowedCharacters: allowed) ?? issue.key
        return URL(string: "https://\(host)/browse/\(key)")
    }

    public func listOpened() {
        guard preferences.enabled else { return }
        reload()
    }

    // MARK: 设置页要的

    public var isEnabled: Bool { preferences.enabled }

    public func setEnabled(_ on: Bool) {
        preferences.enabled = on
        if on {
            status = store.isConfigured ? .loading : .needsConfiguration
            notify()
            reload()
        } else {
            generation += 1
            fetch?.cancel()
            fetch = nil
            lastError = nil
            // 缓存留着：重新打开时先看到上次的，再刷新。
            status = .disabled
            notify()
        }
    }

    /// 手动刷新／设置改动：排一次取数就返回，界面不阻塞。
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
        guard store.isConfigured else {
            status = .needsConfiguration
            notify()
            return
        }
        guard fetch == nil else { return }
        // 失败也记时间：下一次 tick 要等满轮询间隔，不狂重试。
        lastFetch = now()
        status = .loading
        onStatus?()
        let current = generation
        let task = Task { await self.fetchIssues(current) }
        fetch = task
        await task.value
    }

    private func fetchIssues(_ current: Int) async {
        // 还没开始就关掉了：一个请求也不发。
        guard generation == current else { return }
        do {
            let fetched = try await store.fetchIssues()
            guard generation == current else { return }
            cache = fetched
            lastError = nil
            status = .ready(count: fetched.count)
            log("jira: \(fetched.count) issues")
        } catch {
            guard generation == current else { return }
            lastError = error as? JiraError
            let message = lastError?.userMessage ?? error.localizedDescription
            status = .error(message)
            log("jira fetch failed: \(message)")
        }
        fetch = nil
        notify()
    }

    // MARK: DayClock

    /// 过了零点：重新取（工单的到期日按本地日显示）。
    public func dayChanged() {
        guard preferences.enabled else { return }
        reload()
    }

    public func clock(_ event: SystemEvent) {
        guard preferences.enabled else { return }
        switch event {
        case .tick:
            if let lastFetch, now().timeIntervalSince(lastFetch) < pollInterval { return }
        case .launch, .wake, .timeZoneChanged:
            break
        }
        reload()
    }

    private func notify() {
        onStatus?()
        for handler in subscribers.values { handler() }
    }
}
