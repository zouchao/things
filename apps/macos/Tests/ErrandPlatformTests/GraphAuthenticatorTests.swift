// N52 Task 2：GraphAuthenticator——浏览器会话、Keychain 持久化、静默刷新。
// 假的 WebAuthenticating（不开真浏览器）＋假 http＋InMemorySecretStore（不碰真钥匙串）。
// 钉住 Review Focus 1（过期→静默刷新；刷新失败→抛错但不清缓存 token、不弹浏览器）
// 和 Review Focus 2（用户取消 / 回调带 error → 优雅抛错，未登录）。

import ErrandPlatform
import Foundation
import XCTest

/// 假的浏览器会话：记下打开过的 authorize URL，按闭包造回调 URL。
@MainActor
private final class FakeWeb: WebAuthenticating {
    private(set) var urls: [URL] = []
    /// 默认照抄发起来的 state，回一个 code。
    var respond: (URL) throws -> URL = { url in
        let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "state" }?.value ?? ""
        return URL(string: "msauth.app.errand.dev://auth?code=code-1&state=\(state)")!
    }

    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        urls.append(url)
        return try respond(url)
    }
}

private final class FakeHTTP: HTTPPerforming, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [HTTPResponse]
    private var requests: [URLRequest] = []

    init(_ responses: [HTTPResponse]) { script = responses }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        nextResult(for: request)
    }

    /// 锁只在同步函数里用：NSLock.unlock 在 async 上下文里不可用。
    private func nextResult(for request: URLRequest) -> HTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
        guard !script.isEmpty else {
            return HTTPResponse(status: 200, headers: [:], body: Data(#"{"access_token":"acc","expires_in":3600}"#.utf8))
        }
        return script.removeFirst()
    }

    var callCount: Int { lock.lock(); defer { lock.unlock() }; return requests.count }

    var lastForm: [String: String] {
        lock.lock(); defer { lock.unlock() }
        guard let data = requests.last?.httpBody, let text = String(data: data, encoding: .utf8) else { return [:] }
        var components = URLComponents()
        components.percentEncodedQuery = text
        var form: [String: String] = [:]
        for item in components.queryItems ?? [] { form[item.name] = item.value ?? "" }
        return form
    }
}

@MainActor
final class GraphAuthenticatorTests: XCTestCase {
    private let config = OAuthConfig(clientID: "client-123", redirectURI: "msauth.app.errand.dev://auth")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var secrets: InMemorySecretStore!
    private var web: FakeWeb!

    override func setUp() {
        super.setUp()
        secrets = InMemorySecretStore()
        web = FakeWeb()
    }

    private func ok(_ json: String) -> HTTPResponse {
        HTTPResponse(status: 200, headers: [:], body: Data(json.utf8))
    }

    private func authenticator(_ http: HTTPPerforming) -> GraphAuthenticator {
        let now = self.now
        return GraphAuthenticator(tokenClient: GraphTokenClient(http: http, config: config, now: { now }),
                                  web: web, secrets: secrets, config: config, now: { now })
    }

    /// N67：换一个 client_id 造会话层（其余照旧：假 web、假 http、内存秘密）。
    private func authenticator(clientID: String) -> GraphAuthenticator {
        let config = OAuthConfig(clientID: clientID)
        let now = self.now
        return GraphAuthenticator(tokenClient: GraphTokenClient(http: FakeHTTP([]), config: config, now: { now }),
                                  web: web, secrets: secrets, config: config, now: { now })
    }

    private func stored(_ account: String) -> String? {
        secrets.get(service: GraphAuthenticator.secretService, account: account)
    }

    /// 直接塞一份 token（模拟上次运行留在 Keychain 里的）。
    private func seed(access: String?, expires: Date?, refresh: String?) throws {
        if let access { try secrets.set(access, service: "teams", account: "access") }
        if let expires {
            try secrets.set(String(expires.timeIntervalSince1970), service: "teams", account: "expires")
        }
        if let refresh { try secrets.set(refresh, service: "teams", account: "refresh") }
    }

    private func query(_ url: URL, _ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    // MARK: 登录

    func testLoginStoresTokens() async throws {
        let http = FakeHTTP([ok(#"{"access_token":"acc","refresh_token":"ref","expires_in":3600}"#)])
        let auth = authenticator(http)
        try await auth.login()
        XCTAssertEqual(stored("access"), "acc")
        XCTAssertEqual(stored("refresh"), "ref")
        XCTAssertEqual(stored("expires").flatMap(Double.init), now.addingTimeInterval(3600).timeIntervalSince1970)
        XCTAssertTrue(auth.isLoggedIn)
        let read = try await auth.accessToken()
        XCTAssertEqual(read, "acc")
        XCTAssertEqual(http.callCount, 1, "有效期内不再请求")
    }

    func testLoginUsesPKCEAndRandomState() async throws {
        let http = FakeHTTP([ok(#"{"access_token":"acc","refresh_token":"ref","expires_in":3600}"#)])
        try await authenticator(http).login()
        let url = try XCTUnwrap(web.urls.first)
        XCTAssertEqual(url.host, "login.microsoftonline.com")
        XCTAssertEqual(url.path, "/common/oauth2/v2.0/authorize")
        let challenge = try XCTUnwrap(query(url, "code_challenge"))
        let verifier = try XCTUnwrap(http.lastForm["code_verifier"])
        XCTAssertEqual(challenge, PKCE.challenge(for: verifier), "发出去的 challenge 必须是换取时那个 verifier 的 S256")
        XCTAssertEqual(query(url, "code_challenge_method"), "S256")
        XCTAssertFalse(try XCTUnwrap(query(url, "state")).isEmpty)
        XCTAssertEqual(http.lastForm["code"], "code-1")
    }

    func testLoginStateIsFreshEachTime() async throws {
        let http = FakeHTTP([ok(#"{"access_token":"a","expires_in":60}"#), ok(#"{"access_token":"b","expires_in":60}"#)])
        let auth = authenticator(http)
        try await auth.login()
        try await auth.login()
        XCTAssertEqual(web.urls.count, 2)
        XCTAssertNotEqual(query(web.urls[0], "state"), query(web.urls[1], "state"))
    }

    func testLoginStateMismatchThrows() async throws {
        web.respond = { _ in URL(string: "msauth.app.errand.dev://auth?code=code-1&state=someone-elses-state")! }
        let http = FakeHTTP([ok(#"{"access_token":"acc","expires_in":3600}"#)])
        let auth = authenticator(http)
        do {
            try await auth.login()
            XCTFail("state 不匹配应该抛错")
        } catch let error as GraphAuthError {
            guard case .callbackError = error else { return XCTFail("应该是 callbackError，实际 \(error)") }
        }
        XCTAssertNil(stored("access"))
        XCTAssertFalse(auth.isLoggedIn)
        XCTAssertEqual(http.callCount, 0, "state 不对就不该拿 code 去换 token")
    }

    func testUserCancelThrowsCancelled() async throws {
        web.respond = { _ in throw GraphAuthError.cancelled }
        let http = FakeHTTP([ok(#"{"access_token":"acc","expires_in":3600}"#)])
        let auth = authenticator(http)
        do {
            try await auth.login()
            XCTFail("用户取消应该抛 cancelled")
        } catch let error as GraphAuthError {
            XCTAssertEqual(error, .cancelled)
        }
        XCTAssertFalse(auth.isLoggedIn)
        XCTAssertNil(stored("access"))
        XCTAssertEqual(http.callCount, 0)
    }

    func testCallbackErrorThrows() async throws {
        web.respond = { url in
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "state" }?.value ?? ""
            return URL(string: "msauth.app.errand.dev://auth?error=access_denied&error_description=user+declined&state=\(state)")!
        }
        let http = FakeHTTP([ok(#"{"access_token":"acc","expires_in":3600}"#)])
        let auth = authenticator(http)
        do {
            try await auth.login()
            XCTFail("回调带 error 应该抛错")
        } catch let error as GraphAuthError {
            guard case .callbackError(let message) = error else { return XCTFail("应该是 callbackError，实际 \(error)") }
            XCTAssertTrue(message.contains("access_denied"), "错误文案要带上服务端给的 error：\(message)")
        }
        XCTAssertFalse(auth.isLoggedIn)
        XCTAssertNil(stored("access"))
        XCTAssertEqual(http.callCount, 0)
    }

    func testCallbackWithoutCodeThrows() async throws {
        web.respond = { url in
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "state" }?.value ?? ""
            return URL(string: "msauth.app.errand.dev://auth?state=\(state)")!
        }
        let auth = authenticator(FakeHTTP([]))
        do {
            try await auth.login()
            XCTFail("回调没有 code 应该抛错")
        } catch let error as GraphAuthError {
            guard case .callbackError = error else { return XCTFail("应该是 callbackError，实际 \(error)") }
        }
        XCTAssertFalse(auth.isLoggedIn)
    }

    func testLoginExchangeFailureStoresNothing() async throws {
        let http = FakeHTTP([HTTPResponse(status: 400, headers: [:],
                                          body: Data(#"{"error":"invalid_grant","error_description":"bad code"}"#.utf8))])
        let auth = authenticator(http)
        do {
            try await auth.login()
            XCTFail("换取失败应该抛错")
        } catch let error as GraphAuthError {
            guard case .tokenExchange(let message) = error else { return XCTFail("应该是 tokenExchange，实际 \(error)") }
            XCTAssertTrue(message.contains("bad code"))
        }
        XCTAssertNil(stored("access"))
        XCTAssertFalse(auth.isLoggedIn)
    }

    // MARK: access token（Review Focus 1）

    func testAccessTokenReturnsCachedWhenValid() async throws {
        try seed(access: "cached", expires: now.addingTimeInterval(600), refresh: "ref")
        let http = FakeHTTP([])
        let read = try await authenticator(http).accessToken()
        XCTAssertEqual(read, "cached")
        XCTAssertEqual(http.callCount, 0, "没过期就不该刷新")
        XCTAssertTrue(web.urls.isEmpty, "读 token 绝不弹浏览器")
    }

    func testAccessTokenRefreshesWhenExpired() async throws {
        try seed(access: "old", expires: now.addingTimeInterval(-1), refresh: "ref-1")
        let http = FakeHTTP([ok(#"{"access_token":"fresh","refresh_token":"ref-2","expires_in":3600}"#)])
        let auth = authenticator(http)
        let read = try await auth.accessToken()
        XCTAssertEqual(read, "fresh")
        XCTAssertEqual(http.lastForm["grant_type"], "refresh_token")
        XCTAssertEqual(http.lastForm["refresh_token"], "ref-1")
        XCTAssertEqual(stored("access"), "fresh")
        XCTAssertEqual(stored("refresh"), "ref-2")
        XCTAssertEqual(stored("expires").flatMap(Double.init), now.addingTimeInterval(3600).timeIntervalSince1970)
        XCTAssertTrue(web.urls.isEmpty, "静默刷新，不开浏览器")
    }

    func testAccessTokenRefreshesWhenExpiresIsMissing() async throws {
        try seed(access: "old", expires: nil, refresh: "ref-1")
        let http = FakeHTTP([ok(#"{"access_token":"fresh","expires_in":3600}"#)])
        let read = try await authenticator(http).accessToken()
        XCTAssertEqual(read, "fresh")
        XCTAssertEqual(http.callCount, 1)
    }

    func testRefreshFailureThrowsAndKeepsTokens() async throws {
        try seed(access: "old", expires: now.addingTimeInterval(-1), refresh: "ref-1")
        let http = FakeHTTP([HTTPResponse(status: 400, headers: [:],
                                          body: Data(#"{"error":"invalid_grant","error_description":"refresh token expired"}"#.utf8))])
        let auth = authenticator(http)
        do {
            _ = try await auth.accessToken()
            XCTFail("刷新失败应该抛错")
        } catch let error as GraphAuthError {
            guard case .tokenExchange = error else { return XCTFail("应该是 tokenExchange，实际 \(error)") }
        }
        // 不清缓存 token：上层（N53 的 TeamsService）保留上次数据＋设置页报错，由用户显式重新登录。
        XCTAssertEqual(stored("access"), "old")
        XCTAssertEqual(stored("refresh"), "ref-1")
        XCTAssertTrue(auth.isLoggedIn, "还留着凭证，设置页据此给「重新登录」而不是从零开始")
        XCTAssertTrue(web.urls.isEmpty, "刷新失败不自动弹浏览器（F2）")
    }

    func testRefreshKeepsOldRefreshTokenWhenResponseOmitsIt() async throws {
        try seed(access: "old", expires: now.addingTimeInterval(-1), refresh: "ref-1")
        let http = FakeHTTP([ok(#"{"access_token":"fresh","expires_in":3600}"#)])
        _ = try await authenticator(http).accessToken()
        XCTAssertEqual(stored("access"), "fresh")
        XCTAssertEqual(stored("refresh"), "ref-1", "响应没带新的 refresh_token 就留着旧的")
    }

    func testExpiredWithoutRefreshTokenThrowsNoRefreshToken() async throws {
        try seed(access: "old", expires: now.addingTimeInterval(-1), refresh: nil)
        let http = FakeHTTP([])
        let auth = authenticator(http)
        do {
            _ = try await auth.accessToken()
            XCTFail("没有 refresh_token 应该抛 noRefreshToken")
        } catch let error as GraphAuthError {
            XCTAssertEqual(error, .noRefreshToken)
        }
        XCTAssertEqual(http.callCount, 0)
        XCTAssertFalse(auth.isLoggedIn)
    }

    func testNoTokensThrowsAndIsNotLoggedIn() async throws {
        let auth = authenticator(FakeHTTP([]))
        XCTAssertFalse(auth.isLoggedIn)
        do {
            _ = try await auth.accessToken()
            XCTFail("没有 token 应该抛错")
        } catch let error as GraphAuthError {
            XCTAssertEqual(error, .noRefreshToken)
        }
    }

    // MARK: 登出与存储位置

    func testLogoutClears() async throws {
        let http = FakeHTTP([ok(#"{"access_token":"acc","refresh_token":"ref","expires_in":3600}"#)])
        let auth = authenticator(http)
        try await auth.login()
        auth.logout()
        XCTAssertNil(stored("access"))
        XCTAssertNil(stored("refresh"))
        XCTAssertNil(stored("expires"))
        XCTAssertFalse(auth.isLoggedIn)
    }

    func testLogoutWithoutTokensIsHarmless() {
        let auth = authenticator(FakeHTTP([]))
        auth.logout()
        XCTAssertFalse(auth.isLoggedIn)
    }

    func testTokensLiveUnderTeamsServiceAccounts() async throws {
        XCTAssertEqual(GraphAuthenticator.secretService, "teams")
        let http = FakeHTTP([ok(#"{"access_token":"acc","refresh_token":"ref","expires_in":3600}"#)])
        try await authenticator(http).login()
        XCTAssertEqual(secrets.get(service: "teams", account: "access"), "acc")
        XCTAssertEqual(secrets.get(service: "teams", account: "refresh"), "ref")
        XCTAssertNotNil(secrets.get(service: "teams", account: "expires"))
        XCTAssertNil(secrets.get(service: "jira", account: "token"), "别写进 Jira 的位置")
    }

    // MARK: N67 有没有真的 client_id

    /// 服务据此决定要不要开浏览器：占位、空、纯空白都不算配置好；注册过的才算。
    func testIsConfiguredIsFalseForThePlaceholderAndBlank() {
        XCTAssertFalse(authenticator(clientID: OAuthConfig.placeholderClientID).isConfigured)
        XCTAssertFalse(authenticator(clientID: "").isConfigured)
        XCTAssertFalse(authenticator(clientID: "   ").isConfigured)
        XCTAssertTrue(authenticator(clientID: "client-123").isConfigured)
    }

}
