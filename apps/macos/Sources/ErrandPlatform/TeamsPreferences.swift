// Teams 的本机偏好（N52）：总开关；N67 起还有 Entra 应用注册的 client_id。
// **没有 token**——access/refresh token 是秘密，存 Keychain（SecretStore / GraphAuthenticator），
// 不进 UserDefaults 明文，更不进会随库同步的核心 settings 表。
// client_id **不是秘密**（登录时它就明摆在浏览器地址栏里），所以它进 UserDefaults、**不进 Keychain**。
//
// 模式逐字照 CalendarPreferences（SystemCalendarStore.swift）：UserDefaults.standard ＋
// 试用库（ERRAND_DATA_DIR）按库路径算的 SHA256 前缀。不另建 UserDefaults 套件（N40：
// 套件由 cfprefsd 管，建多了会拖坏整个账户的偏好）。

import CryptoKit
import Foundation

public struct TeamsPreferences {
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

    /// 默认关：要先在设置里打开（Things 一样，日历也是默认关）。打开也**不**自动弹 OAuth（F2，由 N53 的 TeamsService 保证）。
    public var enabled: Bool {
        get { defaults.object(forKey: prefix + "teams.enabled") as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: prefix + "teams.enabled") }
    }

    /// Entra 应用注册里的「应用程序(客户端) ID」（N67）。空＝没填。
    /// 这里只管存取；读序（偏好 → 环境变量 → 占位）在 `AppServices.teamsClientID`，
    /// 「能不能拿去登录」的判据在 `OAuthConfig.isConfigured`——各一处真相。
    public var clientID: String {
        get { defaults.string(forKey: prefix + "teams.clientID") ?? "" }
        nonmutating set { defaults.set(newValue, forKey: prefix + "teams.clientID") }
    }
}
