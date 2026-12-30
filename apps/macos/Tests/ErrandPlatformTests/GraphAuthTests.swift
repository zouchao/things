// N52 Task 1：PKCE、OAuth authorize URL、Graph token 换取/刷新。
// 假的 HTTPPerforming 回 canned JSON，不出网、不弹浏览器。
// 钉住 RFC7636 附录 B 的 S256 向量（challenge 算错就登不上）和 public client 的表单形状（不带 secret）。

import ErrandPlatform
import Foundation
import XCTest

/// 按脚本回应的假 performer，记下每一个请求（含表单请求体）。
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
            return HTTPResponse(status: 200, headers: [:], body: Data(#"{"access_token":"a","expires_in":3600}"#.utf8))
        }
        return script.removeFirst()
    }

    var callCount: Int { lock.lock(); defer { lock.unlock() }; return requests.count }
    var lastRequest: URLRequest? { lock.lock(); defer { lock.unlock() }; return requests.last }

    /// 表单请求体解析回字典（百分号转义由 URLComponents 解）。
    var lastForm: [String: String] {
        guard let data = lastRequest?.httpBody, let text = String(data: data, encoding: .utf8) else { return [:] }
        var components = URLComponents()
        components.percentEncodedQuery = text
        var form: [String: String] = [:]
        for item in components.queryItems ?? [] { form[item.name] = item.value ?? "" }
        return form
    }
}

final class GraphAuthTests: XCTestCase {
    private let config = OAuthConfig(clientID: "client-123", redirectURI: "msauth.app.errand.dev://auth")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func ok(_ json: String) -> HTTPResponse {
        HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: Data(json.utf8))
    }

    private func client(_ http: HTTPPerforming) -> GraphTokenClient {
        let now = self.now
        return GraphTokenClient(http: http, config: config, now: { now })
    }

    private func query(_ url: URL) -> [String: String] {
        var result: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            result[item.name] = item.value ?? ""
        }
        return result
    }

    // MARK: PKCE

    func testChallengeIsBase64URLSHA256() {
        // RFC7636 附录 B 的向量。
        XCTAssertEqual(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testChallengeHasNoPaddingOrURLUnsafeCharacters() {
        for _ in 0..<64 {
            let challenge = PKCE.generate().challenge
            XCTAssertFalse(challenge.contains("="), "base64url 不带 padding")
            XCTAssertFalse(challenge.contains("+"), "'+' 要换成 '-'")
            XCTAssertFalse(challenge.contains("/"), "'/' 要换成 '_'")
            XCTAssertEqual(challenge.count, 43, "SHA256 的 base64url 是 43 个字符")
        }
    }

    func testGenerateVerifierLength() {
        let pair = PKCE.generate()
        XCTAssertTrue((43...128).contains(pair.verifier.count), "verifier 长度 \(pair.verifier.count) 不在 43…128")
        XCTAssertEqual(pair.challenge, PKCE.challenge(for: pair.verifier))
    }

    func testGenerateVerifierUsesUnreservedCharacters() {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        for _ in 0..<32 {
            XCTAssertTrue(PKCE.generate().verifier.allSatisfy { allowed.contains($0) })
        }
    }

    func testGenerateIsRandom() {
        XCTAssertNotEqual(PKCE.generate().verifier, PKCE.generate().verifier)
    }

    // MARK: 配置与 authorize URL

    func testDefaultConfigIsCommonWithOfflineAccessAndCalendarsRead() {
        let defaults = OAuthConfig(clientID: "c")
        XCTAssertEqual(defaults.authority, "common")
        XCTAssertEqual(defaults.scopes, ["openid", "profile", "offline_access", "Calendars.Read"])
        XCTAssertFalse(defaults.scopes.contains("OnlineMeetings.Read"), "只要 Calendars.Read")
    }

    func testCallbackSchemeComesFromRedirectURI() {
        XCTAssertEqual(config.callbackScheme, "msauth.app.errand.dev")
        XCTAssertEqual(OAuthConfig(clientID: "c", redirectURI: "http://localhost").callbackScheme, "http")
    }

    func testAuthorizeURLHasPKCEAndScope() {
        let url = GraphAuthURL.authorize(config: config, challenge: "chal", state: "st")
        XCTAssertEqual(url.host, "login.microsoftonline.com")
        XCTAssertEqual(url.path, "/common/oauth2/v2.0/authorize")
        let q = query(url)
        XCTAssertEqual(q["client_id"], "client-123")
        XCTAssertEqual(q["response_type"], "code")
        XCTAssertEqual(q["redirect_uri"], "msauth.app.errand.dev://auth")
        XCTAssertEqual(q["code_challenge"], "chal")
        XCTAssertEqual(q["code_challenge_method"], "S256")
        XCTAssertEqual(q["state"], "st")
        XCTAssertEqual(q["scope"], "openid profile offline_access Calendars.Read")
    }

    func testAuthorizeURLFollowsAuthority() {
        let url = GraphAuthURL.authorize(config: OAuthConfig(clientID: "c", authority: "organizations"),
                                        challenge: "chal", state: "st")
        XCTAssertEqual(url.path, "/organizations/oauth2/v2.0/authorize")
    }

    // MARK: 换取 token

    func testExchangeParsesToken() async throws {
        let http = FakeHTTP([ok(#"{"access_token":"acc","refresh_token":"ref","expires_in":3600}"#)])
        let token = try await client(http).exchange(code: "code-1", verifier: "ver-1")
        XCTAssertEqual(token.accessToken, "acc")
        XCTAssertEqual(token.refreshToken, "ref")
        XCTAssertEqual(token.expiresAt, now.addingTimeInterval(3600))
    }

    func testExchangePostsFormEncodedAuthorizationCodeGrant() async throws {
        let http = FakeHTTP([ok(#"{"access_token":"acc","expires_in":3600}"#)])
        _ = try await client(http).exchange(code: "code-1", verifier: "ver-1")
        let request = try XCTUnwrap(http.lastRequest)
        XCTAssertEqual(request.url?.absoluteString, "https://login.microsoftonline.com/common/oauth2/v2.0/token")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        let form = http.lastForm
        XCTAssertEqual(form["grant_type"], "authorization_code")
        XCTAssertEqual(form["code"], "code-1")
        XCTAssertEqual(form["code_verifier"], "ver-1")
        XCTAssertEqual(form["client_id"], "client-123")
        XCTAssertEqual(form["redirect_uri"], "msauth.app.errand.dev://auth")
        XCTAssertEqual(form["scope"], "openid profile offline_access Calendars.Read")
        XCTAssertNil(form["client_secret"], "public client 没有 secret")
    }

    func testRefreshSendsRefreshGrant() async throws {
        let http = FakeHTTP([ok(#"{"access_token":"acc2","refresh_token":"ref2","expires_in":7200}"#)])
        let token = try await client(http).refresh("ref-1")
        let form = http.lastForm
        XCTAssertEqual(form["grant_type"], "refresh_token")
        XCTAssertEqual(form["refresh_token"], "ref-1")
        XCTAssertEqual(form["client_id"], "client-123")
        XCTAssertNil(form["code"], "刷新不带 authorization code")
        XCTAssertEqual(token.accessToken, "acc2")
        XCTAssertEqual(token.refreshToken, "ref2")
        XCTAssertEqual(token.expiresAt, now.addingTimeInterval(7200))
    }

    func testRefreshResponseWithoutRefreshTokenIsNil() async throws {
        let http = FakeHTTP([ok(#"{"access_token":"acc2","expires_in":60}"#)])
        let token = try await client(http).refresh("ref-1")
        XCTAssertNil(token.refreshToken)
    }

    func testFormEncodingEscapesSpecialCharacters() async throws {
        let http = FakeHTTP([ok(#"{"access_token":"acc","expires_in":60}"#)])
        _ = try await client(http).exchange(code: "a&b=c+d e", verifier: "v~._-1")
        XCTAssertEqual(http.lastForm["code"], "a&b=c+d e")
        XCTAssertEqual(http.lastForm["verifier"] ?? http.lastForm["code_verifier"], "v~._-1")
        let body = String(data: http.lastRequest?.httpBody ?? Data(), encoding: .utf8) ?? ""
        XCTAssertFalse(body.contains("a&b=c"), "特殊字符必须转义，否则表单被截断")
    }

    func testMissingExpiresInFallsBackToOneHour() async throws {
        let http = FakeHTTP([ok(#"{"access_token":"acc"}"#)])
        let token = try await client(http).exchange(code: "c", verifier: "v")
        XCTAssertEqual(token.expiresAt, now.addingTimeInterval(3600))
    }

    // MARK: 出错

    func testNonSuccessThrowsWithServerDescription() async {
        let body = #"{"error":"invalid_grant","error_description":"AADSTS70000: 提供的授权码已过期"}"#
        let http = FakeHTTP([HTTPResponse(status: 400, headers: [:], body: Data(body.utf8))])
        do {
            _ = try await client(http).exchange(code: "c", verifier: "v")
            XCTFail("非 2xx 应该抛错")
        } catch let error as GraphTokenError {
            XCTAssertEqual(error, .http(status: 400, message: "AADSTS70000: 提供的授权码已过期"))
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
        XCTAssertEqual(http.callCount, 1, "400 不重试")
    }

    func testNonSuccessWithoutDescriptionFallsBackToErrorCode() async {
        let http = FakeHTTP([HTTPResponse(status: 500, headers: [:], body: Data(#"{"error":"server_error"}"#.utf8))])
        do {
            _ = try await client(http).refresh("ref")
            XCTFail("500 应该抛错")
        } catch let error as GraphTokenError {
            XCTAssertEqual(error, .http(status: 500, message: "server_error"))
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
    }

    func testMissingAccessTokenThrowsDecoding() async {
        let http = FakeHTTP([ok(#"{"expires_in":3600}"#)])
        do {
            _ = try await client(http).exchange(code: "c", verifier: "v")
            XCTFail("没有 access_token 应该抛错")
        } catch let error as GraphTokenError {
            guard case .decoding = error else { return XCTFail("应该是 decoding，实际 \(error)") }
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
    }

    func testBadJSONThrowsDecoding() async {
        let http = FakeHTTP([ok("not json")])
        do {
            _ = try await client(http).refresh("ref")
            XCTFail("坏 JSON 应该抛错")
        } catch let error as GraphTokenError {
            guard case .decoding = error else { return XCTFail("应该是 decoding，实际 \(error)") }
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
    }

    func testTokenIsAValueType() {
        let a = GraphToken(accessToken: "a", refreshToken: "r", expiresAt: now)
        XCTAssertEqual(a, GraphToken(accessToken: "a", refreshToken: "r", expiresAt: now))
        XCTAssertNotEqual(a, GraphToken(accessToken: "b", refreshToken: "r", expiresAt: now))
    }

    // MARK: N67 client_id 有没有真的注册过

    /// 占位（全零）和空白都不是「已配置」：拿它去 authorize 只会换来 AADSTS700038。
    func testThePlaceholderAndBlankClientIDsAreNotConfigured() {
        XCTAssertEqual(OAuthConfig.placeholderClientID, "00000000-0000-0000-0000-000000000000")
        XCTAssertFalse(OAuthConfig(clientID: OAuthConfig.placeholderClientID).isConfigured)
        XCTAssertFalse(OAuthConfig(clientID: "").isConfigured)
        XCTAssertFalse(OAuthConfig(clientID: "   ").isConfigured)
        XCTAssertFalse(OAuthConfig(clientID: "  " + OAuthConfig.placeholderClientID + "  ").isConfigured)
        XCTAssertTrue(OAuthConfig(clientID: "client-123").isConfigured)
        XCTAssertTrue(OAuthConfig(clientID: "  client-123  ").isConfigured)
    }

    /// client_id 是**用的时候**才读的：用户在设置里填完，授权 URL 和 token 请求下一次就用新值，
    /// 不用重启应用。两处共用同一个来源（config 是值类型，两份拷贝也要一起变）。
    func testTheClientIDIsReadWhenItIsUsed() async throws {
        let box = ClientIDBox("first-id")
        let config = OAuthConfig(clientID: { box.value })
        let http = FakeHTTP([ok(#"{"access_token":"a","expires_in":3600}"#),
                             ok(#"{"access_token":"b","expires_in":3600}"#)])
        let now = self.now
        let client = GraphTokenClient(http: http, config: config, now: { now })
        XCTAssertEqual(config.clientID, "first-id")
        XCTAssertTrue(config.isConfigured)
        XCTAssertEqual(query(GraphAuthURL.authorize(config: config, challenge: "ch", state: "st"))["client_id"], "first-id")
        _ = try await client.exchange(code: "c", verifier: "v")
        XCTAssertEqual(http.lastForm["client_id"], "first-id")

        box.value = "second-id"
        XCTAssertEqual(config.clientID, "second-id")
        XCTAssertEqual(query(GraphAuthURL.authorize(config: config, challenge: "ch", state: "st"))["client_id"], "second-id")
        _ = try await client.refresh("r")
        XCTAssertEqual(http.lastForm["client_id"], "second-id", "token 请求和授权 URL 读的是同一个来源")

        // 清空回到占位：isConfigured 也跟着变（不是构造时算一次的）。
        box.value = OAuthConfig.placeholderClientID
        XCTAssertFalse(config.isConfigured)
    }

}

/// 可变的 client_id 来源（假的用户偏好）：闭包要 @Sendable，所以加锁。
private final class ClientIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String

    init(_ value: String) { stored = value }

    var value: String {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); defer { lock.unlock() }; stored = newValue }
    }
}
