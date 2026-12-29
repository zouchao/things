// N50 Task 1：秘密存储的契约。真实 Keychain 不在单测里跑——没签名的测试进程会弹钥匙串授权框
// 或者直接失败（计划里写明由 app-smoke／trial 验证）。这里测内存假实现，以及任何实现都要满足的契约。

import ErrandPlatform
import XCTest

final class SecretStoreTests: XCTestCase {
    func testSetGetDeleteRoundTrip() throws {
        let s = InMemorySecretStore()
        XCTAssertNil(s.get(service: "jira", account: "token"))
        try s.set("secret-token", service: "jira", account: "token")
        XCTAssertEqual(s.get(service: "jira", account: "token"), "secret-token")
        try s.set("new", service: "jira", account: "token")   // upsert，不是报错
        XCTAssertEqual(s.get(service: "jira", account: "token"), "new")
        try s.delete(service: "jira", account: "token")
        XCTAssertNil(s.get(service: "jira", account: "token"))
    }

    func testServiceAccountIsolation() throws {
        let s = InMemorySecretStore()
        try s.set("jira-token", service: "jira", account: "token")
        try s.set("teams-token", service: "teams", account: "token")
        try s.set("other-account", service: "jira", account: "refresh")
        XCTAssertEqual(s.get(service: "jira", account: "token"), "jira-token")
        XCTAssertEqual(s.get(service: "teams", account: "token"), "teams-token")
        XCTAssertEqual(s.get(service: "jira", account: "refresh"), "other-account")
        try s.delete(service: "jira", account: "token")
        XCTAssertEqual(s.get(service: "teams", account: "token"), "teams-token")
        XCTAssertEqual(s.get(service: "jira", account: "refresh"), "other-account")
    }

    /// 协议契约：换任何一个实现（Keychain 也一样）都得这样。
    func testProtocolContract() throws {
        let store: SecretStore = InMemorySecretStore()
        try assertContract(store)
    }

    private func assertContract(_ store: SecretStore) throws {
        XCTAssertNil(store.get(service: "svc", account: "acct"), "没存过就是 nil")
        try store.delete(service: "svc", account: "acct")   // 删不存在的算成功
        try store.set("one", service: "svc", account: "acct")
        XCTAssertEqual(store.get(service: "svc", account: "acct"), "one")
        try store.set("two", service: "svc", account: "acct")
        XCTAssertEqual(store.get(service: "svc", account: "acct"), "two")
        try store.delete(service: "svc", account: "acct")
        XCTAssertNil(store.get(service: "svc", account: "acct"))
    }

    /// 空串和 Unicode 原样存回（token 是 ASCII，但契约不该悄悄丢字符）。
    func testStoresEmptyAndUnicodeValuesVerbatim() throws {
        let s = InMemorySecretStore()
        try s.set("", service: "jira", account: "token")
        XCTAssertEqual(s.get(service: "jira", account: "token"), "")
        try s.set("密钥🔑", service: "jira", account: "token")
        XCTAssertEqual(s.get(service: "jira", account: "token"), "密钥🔑")
    }
}
