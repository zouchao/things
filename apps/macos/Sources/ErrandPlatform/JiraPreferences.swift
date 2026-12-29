// Jira 的本机偏好（N50）：总开关、站点、邮箱、JQL。**没有 token**——API token 是秘密，
// 存 Keychain（SecretStore），不进 UserDefaults 明文，更不进会随库同步的核心 settings 表。
//
// 模式逐字照 CalendarPreferences（SystemCalendarStore.swift）：UserDefaults.standard ＋
// 试用库（ERRAND_DATA_DIR）按库路径算的 SHA256 前缀。不另建 UserDefaults 套件（N40：
// 套件由 cfprefsd 管，建多了会拖坏整个账户的偏好）。

import CryptoKit
import Foundation

public struct JiraPreferences {
    private let defaults: UserDefaults
    private let prefix: String

    public init(defaults: UserDefaults = .standard, library: URL? = nil) {
        self.defaults = defaults
        guard let library else {
            prefix = ""
            return
        }
        let path = library.standardizedFileURL.resolvingSymlinksInPath().path
        let digest = SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        prefix = "lib-\(digest)/"
    }

    /// 默认关：要先在设置里打开，侧边栏也才出现「Jira」（用户拍板）。
    public var enabled: Bool {
        get { defaults.object(forKey: prefix + "jira.enabled") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: prefix + "jira.enabled") }
    }

    /// 站点，例如 `x.atlassian.net`。用户可能连 https:// 和末尾斜杠一起粘进来，读的时候统一用 siteHost。
    public var site: String {
        get { defaults.string(forKey: prefix + "jira.site") ?? "" }
        nonmutating set { defaults.set(newValue, forKey: prefix + "jira.site") }
    }

    public var email: String {
        get { defaults.string(forKey: prefix + "jira.email") ?? "" }
        nonmutating set { defaults.set(newValue, forKey: prefix + "jira.email") }
    }

    public var jql: String {
        get { defaults.string(forKey: prefix + "jira.jql") ?? "" }
        nonmutating set { defaults.set(newValue, forKey: prefix + "jira.jql") }
    }

    /// 规范化成主机名：去空白、去 scheme、去末尾斜杠。REST 数据源和 browse 链接共用它。
    public var siteHost: String {
        var host = site.trimmingCharacters(in: .whitespacesAndNewlines)
        for scheme in ["https://", "http://"] where host.lowercased().hasPrefix(scheme) {
            host = String(host.dropFirst(scheme.count))
        }
        while host.hasSuffix("/") { host.removeLast() }
        return host.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
