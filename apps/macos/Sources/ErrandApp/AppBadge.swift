// 应用图标（Dock）上的数字（N36），和 Things 一样：设置 › 通用的「角标数量」有四项。Things 的支持文章
// 「Troubleshooting the Badge Count」：只在应用运行时显示，数任务和项目。
// 数字取侧边栏的计数，跟着数据源的变更通知走（命令、撤销、DayClock 跨日、CLI 都经它），不轮询。

import AppKit
import ErrandCoreStore
import ErrandStore

/// 数什么。Things 的四项：None、Deadlines Only、Today、Today + Inbox。
public enum AppBadgeMode: String, CaseIterable, Sendable {
    case off = "none"
    /// 今天里到期或已过期的（侧边栏的红色数字）。
    case deadlines
    /// 整个今天，包括今晚。
    case today
    case todayAndInbox = "today_inbox"

    func count(_ s: SidebarSnapshot) -> Int {
        switch self {
        case .off: 0
        case .deadlines: s.todayDue
        case .today: s.counts[.today] ?? 0
        // 收件箱里到期的也在今天里，只数一次。
        case .todayAndInbox: (s.counts[.today] ?? 0) + (s.counts[.inbox] ?? 0) - s.inboxDue
        }
    }
}

/// 设置里选的那一项：本机偏好，不进库。默认不显示。
public struct AppBadgePreference {
    static let key = "appBadge.count"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var mode: AppBadgeMode {
        get { defaults.string(forKey: Self.key).flatMap(AppBadgeMode.init) ?? .off }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.key) }
    }
}

@MainActor
public final class AppBadgeController {
    private let store: CoreTaskStore
    private let preference: AppBadgePreference
    /// 写到 Dock 图标上；nil 是没有角标。
    private let show: (String?) -> Void
    private var token: UInt64?
    private var label: String?

    public init(store: CoreTaskStore, preference: AppBadgePreference, show: @escaping (String?) -> Void) {
        self.store = store
        self.preference = preference
        self.show = show
        refresh()
        token = store.subscribe { [weak self] _ in self?.refresh() }
    }

    /// 应用退出、关库之前调用：Things 退出后图标上没有数字。
    public func stop() {
        if let token { store.unsubscribe(token) }
        token = nil
        set(nil)
    }

    /// 数据变了，或设置换了一项。
    public func refresh() {
        let mode = preference.mode
        guard mode != .off else { return set(nil) }
        // 读不到数时保留原来的数字，下次变更再读。
        guard let count = (try? store.sidebar()).map(mode.count) else { return }
        set(count > 0 ? String(count) : nil)
    }

    /// 系统刚允许显示角标：原来写的那次没有显示，再写一次。
    public func reapply() {
        show(label)
    }

    private func set(_ text: String?) {
        guard text != label else { return }
        label = text
        show(text)
    }
}
