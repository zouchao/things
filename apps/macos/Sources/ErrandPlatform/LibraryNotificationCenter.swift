// 按库隔离系统预约。系统的待触发列表按 bundle ID 共用，不按库分开：ERRAND_DATA_DIR 指向的试用库、
// 冒烟测试和用户的正式库都在同一张表里。不隔离的话，试用库对账时会把正式库的 item: 预约当成失效项取消。
// 默认库沿用不带前缀的键（已有的预约照常有效）；其他库的标识符加上由库的绝对路径算出的稳定前缀。

import CryptoKit
import Foundation

public struct ReminderNamespace: Sendable, Equatable {
    public let prefix: String

    /// `library` 为 nil 表示默认库。
    public init(library: URL?) {
        guard let library else {
            prefix = ""
            return
        }
        let path = library.standardizedFileURL.resolvingSymlinksInPath().path
        let digest = SHA256.hash(data: Data(path.utf8)).prefix(12)
        prefix = "lib-" + digest.map { String(format: "%02x", $0) }.joined() + "/"
    }

    public func identifier(_ key: String) -> String { prefix + key }

    /// 系统标识符 → 本库的键；别的库的（或不是我们的）返回 nil。
    public func key(_ identifier: String) -> String? {
        guard identifier.hasPrefix(prefix) else { return nil }
        let key = String(identifier.dropFirst(prefix.count))
        return ReminderTarget(key: key) == nil ? nil : key
    }
}

/// 包住任意 NotificationCenterClient：只读写本库命名空间下的标识符。
@MainActor
public final class LibraryNotificationCenter: NotificationCenterClient {
    private let base: NotificationCenterClient
    public let namespace: ReminderNamespace

    public init(_ base: NotificationCenterClient, library: URL?) {
        self.base = base
        namespace = ReminderNamespace(library: library)
    }

    public func permission() async -> NotificationPermission { await base.permission() }
    public func requestPermission() async -> Bool { await base.requestPermission() }
    public func badgeAllowed() async -> Bool { await base.badgeAllowed() }

    public func pendingNotifications() async -> [ScheduledNotification] {
        await base.pendingNotifications().compactMap { n in
            namespace.key(n.identifier).map {
                ScheduledNotification(identifier: $0, title: n.title, fire: n.fire, userInfo: n.userInfo)
            }
        }
    }

    public func add(_ n: ScheduledNotification) async throws {
        var info = n.userInfo
        if info["key"] != nil { info["key"] = namespace.identifier(n.identifier) }
        try await base.add(ScheduledNotification(identifier: namespace.identifier(n.identifier), title: n.title,
                                                 fire: n.fire, userInfo: info))
    }

    public func remove(_ identifiers: [String]) { base.remove(identifiers.map(namespace.identifier)) }

    /// 点击的 userInfo 换回本库的键；别的库的点击返回 nil（忽略）。
    public func localUserInfo(_ info: [AnyHashable: Any]) -> [AnyHashable: Any]? {
        guard let raw = info["key"] as? String else {
            // 只带 url 的旧格式通知（spike）只属于默认库。
            return namespace.prefix.isEmpty ? info : nil
        }
        guard let key = namespace.key(raw) else { return nil }
        var out = info
        out["key"] = key
        return out
    }
}
