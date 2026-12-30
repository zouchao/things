// Microsoft Graph 的 OAuth（N52）：auth code ＋ PKCE(S256)，public client 没有 secret。
// 只用系统浏览器（ASWebAuthenticationSession，见 GraphAuthenticator）＋手动 PKCE，比 MSAL 轻：
// MSAL 的 macOS 版用内嵌 WKWebView，没签名时每次都要钥匙串密码。
//
// 几个来自 Entra 规范的硬约束：
// - authority＝`common`（用户选定：工作/学校账号＋个人 Microsoft 账号都能登）；
// - scope 里必须有 `offline_access`，否则不发 refresh_token，过期就只能重新弹浏览器；
// - 只读日历用 delegated `Calendars.Read`，**不需要** OnlineMeetings.Read；
// - token 端点收 form-encoded，不是 JSON。

import CryptoKit
import Foundation

/// PKCE（RFC 7636）：verifier 留在本机，challenge＝BASE64URL(SHA256(verifier)) 发给授权端点。
public enum PKCE {
    /// RFC 7636 的 unreserved 字符集（verifier 只能用这些）。
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    public static func generate() -> (verifier: String, challenge: String) {
        var generator = SystemRandomNumberGenerator()
        // 64 个字符：规范允许 43…128，取中间值，熵足够又不会顶到 URL 长度限制。
        let verifier = String((0..<64).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &generator)] })
        return (verifier, challenge(for: verifier))
    }

    public static func challenge(for verifier: String) -> String {
        base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// base64url：'+'→'-'，'/'→'_'，去掉 '=' padding。
    static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// 一个已注册的 Entra public client。clientID 由使用者提供：N67 起正式值存在本机偏好里
/// （设置 › 集成 › Teams 那一栏），建造期是占位；能不能拿去登录看 `isConfigured`。
public struct OAuthConfig: Sendable {
    /// 建造期的占位 client_id：Entra 会拒绝它（AADSTS700038），所以占位时根本不开浏览器（N67）。
    /// **全仓只有这一处定义**，`AppServices.teamsClientIDPlaceholder` 是它的别名。
    public static let placeholderClientID = "00000000-0000-0000-0000-000000000000"

    /// `offline_access` 才发 refresh_token；只要 `Calendars.Read`（会议就在 calendarView 里）。
    public static let defaultScopes = ["openid", "profile", "offline_access", "Calendars.Read"]
    /// 自定义 scheme 回调：`msauth.<bundle-id>://auth`（要在 Info.plist 的 CFBundleURLTypes 里注册）。
    public static let defaultRedirectURI = "msauth.app.errand.dev://auth"

    /// client_id 的来源（N67）：默认是构造时给定的常量；应用工厂给的是读偏好的闭包，
    /// 所以用户在设置里填完，下一次授权 URL 和 token 请求就用新值，**不用重启应用**。
    /// config 是值类型，authenticator 和 token client 各拿一份拷贝，但读的是同一个来源，不会两半不一致。
    private let clientIDProvider: @Sendable () -> String
    public var clientID: String { clientIDProvider() }
    public let authority: String
    public let redirectURI: String
    public let scopes: [String]

    public init(clientID: String, authority: String = "common",
                redirectURI: String = OAuthConfig.defaultRedirectURI,
                scopes: [String] = OAuthConfig.defaultScopes) {
        self.init(clientID: { clientID }, authority: authority, redirectURI: redirectURI, scopes: scopes)
    }

    public init(clientID: @escaping @Sendable () -> String, authority: String = "common",
                redirectURI: String = OAuthConfig.defaultRedirectURI,
                scopes: [String] = OAuthConfig.defaultScopes) {
        self.clientIDProvider = clientID
        self.authority = authority
        self.redirectURI = redirectURI
        self.scopes = scopes
    }

    /// 注册过的应用才能登录：空、纯空白、占位都不算配置好（N67 的防占位判据，只有这一处）。
    public var isConfigured: Bool {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        return !id.isEmpty && id != Self.placeholderClientID
    }

    /// ASWebAuthenticationSession 认的回调 scheme（redirectURI 的 scheme 部分）。
    public var callbackScheme: String { URL(string: redirectURI)?.scheme ?? "" }

    /// scope 参数是空格分隔的一串。
    public var scopeValue: String { scopes.joined(separator: " ") }

    public var authorizeEndpoint: URL { endpoint("authorize") }
    public var tokenEndpoint: URL { endpoint("token") }

    /// authority 只允许字母数字和 `.-`（common / organizations / 租户 GUID）；转义后拼进常量主机，URL 一定成立。
    private func endpoint(_ name: String) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))
        let path = authority.addingPercentEncoding(withAllowedCharacters: allowed) ?? "common"
        return URL(string: "https://login.microsoftonline.com/\(path)/oauth2/v2.0/\(name)")!
    }
}

/// 授权端点的 URL（浏览器打开的那个）。
public enum GraphAuthURL {
    public static func authorize(config: OAuthConfig, challenge: String, state: String) -> URL {
        var components = URLComponents(url: config.authorizeEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "response_mode", value: "query"),
            URLQueryItem(name: "scope", value: config.scopeValue),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        return components.url!
    }

    /// 防 CSRF 的一次性 state：每次登录都不同，回调里必须原样回来。
    public static func randomState() -> String {
        PKCE.base64url(Data((0..<24).map { _ in UInt8.random(in: 0...255) }))
    }
}

/// 一次换取的结果。expiresAt 是绝对时刻（本机时钟 ＋ expires_in）。
public struct GraphToken: Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date

    public init(accessToken: String, refreshToken: String? = nil, expiresAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }
}

/// token 端点自己的错误。上层（GraphAuthenticator）把它映射成 GraphAuthError.tokenExchange。
public enum GraphTokenError: Error, Equatable {
    case http(status: Int, message: String)
    case decoding(String)
}

/// 换取和刷新 token。form-encoded POST 到 `login.microsoftonline.com/<authority>/oauth2/v2.0/token`。
public final class GraphTokenClient: Sendable {
    private let http: HTTPPerforming
    private let config: OAuthConfig
    /// @Sendable（计划里没标）：Swift 6 严格并发下这个类要能跨隔离域传，时钟闭包也得是 Sendable。
    private let now: @Sendable () -> Date

    public init(http: HTTPPerforming, config: OAuthConfig, now: @escaping @Sendable () -> Date = Date.init) {
        self.http = http
        self.config = config
        self.now = now
    }

    public func exchange(code: String, verifier: String) async throws -> GraphToken {
        try await post(["grant_type": "authorization_code",
                        "code": code,
                        "code_verifier": verifier,
                        "redirect_uri": config.redirectURI])
    }

    public func refresh(_ refreshToken: String) async throws -> GraphToken {
        try await post(["grant_type": "refresh_token", "refresh_token": refreshToken])
    }

    private func post(_ fields: [String: String]) async throws -> GraphToken {
        var form = fields
        form["client_id"] = config.clientID
        form["scope"] = config.scopeValue
        var request = URLRequest(url: config.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(Self.formEncode(form).utf8)

        let response = try await http.send(request)
        guard response.isSuccess else {
            throw GraphTokenError.http(status: response.status, message: Self.serverMessage(response))
        }
        guard let json = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any] else {
            throw GraphTokenError.decoding("token 响应不是 JSON 对象")
        }
        guard let access = json["access_token"] as? String, !access.isEmpty else {
            throw GraphTokenError.decoding("token 响应里没有 access_token")
        }
        return GraphToken(accessToken: access,
                          refreshToken: json["refresh_token"] as? String,
                          expiresAt: now().addingTimeInterval(Self.expiresIn(json["expires_in"])))
    }

    /// expires_in 是秒；没给就按 Entra 的默认一小时算（宁可早一点刷新，也不要拿着过期 token 去请求）。
    private static func expiresIn(_ raw: Any?) -> TimeInterval {
        if let number = raw as? NSNumber { return number.doubleValue }
        if let text = raw as? String, let seconds = TimeInterval(text) { return seconds }
        return 3600
    }

    /// 设置页要显示 Entra 自己的话（AADSTS… 那些码对用户排错有用）。
    private static func serverMessage(_ response: HTTPResponse) -> String {
        if let json = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any] {
            if let description = json["error_description"] as? String, !description.isEmpty { return description }
            if let code = json["error"] as? String, !code.isEmpty { return code }
        }
        return HTTPURLResponse.localizedString(forStatusCode: response.status)
    }

    /// application/x-www-form-urlencoded：只留 unreserved 字符，其余百分号转义（空格变 %20）。
    /// 不转义的话 code 里的 '&'、'=' 会把表单截断。
    private static func formEncode(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.sorted { $0.key < $1.key }.map { key, value in
            let name = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let escaped = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(name)=\(escaped)"
        }.joined(separator: "&")
    }
}
