// 秘密存储（N50，Jira/Teams 共用）：API token 这类东西存 Keychain。
// 这是对日历偏好 UserDefaults 模式的有意偏离——日历没有秘密，token 不能明文进 UserDefaults，
// 更不能进会随库同步、备份、被别的平台读到的核心 settings 表（设计 §约束「凭证存储」）。
//
// 单测只测内存假实现和协议契约：没签名的测试进程碰真 Keychain 会弹授权框或者直接失败，
// 真实路径由 app-smoke／试用运行验证。

import Foundation
import Security

/// 一条秘密由 (service, account) 定位，例如 ("jira", "token")。
public protocol SecretStore: AnyObject {
    /// 写入或覆盖（upsert）：换 token 时不该报「已存在」。
    func set(_ secret: String, service: String, account: String) throws
    func get(service: String, account: String) -> String?
    /// 删不存在的也算成功。
    func delete(service: String, account: String) throws
}

/// Keychain 返回了预料之外的 OSStatus。
public enum SecretStoreError: Error, Equatable {
    case unexpectedStatus(OSStatus)
}

/// 测试和预览用的假实现：只在内存里，进程结束就没了。
public final class InMemorySecretStore: SecretStore {
    private var values: [String: String] = [:]

    public init() {}

    public func set(_ secret: String, service: String, account: String) throws {
        values[Self.key(service, account)] = secret
    }

    public func get(service: String, account: String) -> String? {
        values[Self.key(service, account)]
    }

    public func delete(service: String, account: String) throws {
        values[Self.key(service, account)] = nil
    }

    /// service 和 account 之间用不可能出现在里面的分隔符，免得 ("a|b", "c") 和 ("a", "b|c") 撞车。
    private static func key(_ service: String, _ account: String) -> String {
        "\(service)\u{0}\(account)"
    }
}

/// 真实实现：Keychain 的通用密码项。解锁后一直可读（后台轮询要在锁屏后也能拿到 token）。
public final class KeychainSecretStore: SecretStore {
    public init() {}

    public func set(_ secret: String, service: String, account: String) throws {
        let data = Data(secret.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var add = query(service: service, account: account)
        for (key, value) in attributes { add[key] = value }
        let status = SecItemAdd(add as CFDictionary, nil)
        switch status {
        case errSecSuccess:
            return
        case errSecDuplicateItem:
            let update = SecItemUpdate(query(service: service, account: account) as CFDictionary,
                                       attributes as CFDictionary)
            guard update == errSecSuccess else { throw SecretStoreError.unexpectedStatus(update) }
        default:
            throw SecretStoreError.unexpectedStatus(status)
        }
    }

    public func get(service: String, account: String) -> String? {
        var find = query(service: service, account: account)
        find[kSecReturnData as String] = true
        find[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(find as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func delete(service: String, account: String) throws {
        let status = SecItemDelete(query(service: service, account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError.unexpectedStatus(status)
        }
    }

    private func query(service: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}
