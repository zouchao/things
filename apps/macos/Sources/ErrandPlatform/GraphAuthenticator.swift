// Microsoft 登录的会话层（N52）：开系统浏览器 → 校验回调 → 换 token → 存 Keychain → 过期静默刷新。
//
// 两条硬约束（设计 F2/F3，Review Focus 1/2）：
// - 读 token 绝不弹浏览器。过期就用 refresh_token 静默换新的；刷新也失败就抛错，
//   **不清掉已有 token**、不自动开浏览器——上层保留上次缓存并在设置页给「重新登录」，由用户点。
// - 用户取消、回调带 error 都优雅抛错（isLoggedIn 仍为 false），不崩、不死循环。
//
// 真实浏览器会话和真 Keychain 不在单测里跑（没签名的测试进程会弹授权框）：单测用假的 web＋
// InMemorySecretStore，真实路径由 trial 运行验证。

import AppKit
import AuthenticationServices
import Foundation

/// 一次浏览器会话：打开 authorize URL，回回调 URL。真实实现是 ASWebAuthenticationSession。
/// 标 @MainActor（计划里没标）：ASWebAuthenticationSession 要在主线程创建/启动，还要一个窗口做 anchor。
@MainActor
public protocol WebAuthenticating: AnyObject {
    func authenticate(url: URL, callbackScheme: String) async throws -> URL
}

public enum GraphAuthError: Error, Equatable {
    /// 用户关掉了登录窗口。
    case cancelled
    /// 回调本身有问题：带 error、state 不匹配、没有 code。
    case callbackError(String)
    /// 换取或刷新 token 失败（服务端的话原样带上）。
    case tokenExchange(String)
    /// 没有 refresh_token：只能由用户重新登录。
    case noRefreshToken
}

/// 续体只能 resume 一次：`start()` 失败和 completion 回调理论上都可能发生。
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// 系统浏览器（可 SSO）。`prefersEphemeralWebBrowserSession = false`：私密会话读不到浏览器里
/// 已有的 Microsoft 登录状态，公司账号每次都要重输密码。
@MainActor
public final class ASWebAuthenticator: NSObject, WebAuthenticating, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private let anchor: () -> ASPresentationAnchor

    /// anchor 由调用方给（N53 传设置窗口）：macOS 上 ASWebAuthenticationSession 必须挂在某个窗口上。
    public init(anchor: @escaping () -> ASPresentationAnchor = {
        NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }) {
        self.anchor = anchor
        super.init()
    }

    public func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        let once = ResumeOnce()
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { [weak self] callbackURL, error in
                Task { @MainActor in self?.session = nil }
                guard once.claim() else { return }
                if let callbackURL {
                    continuation.resume(returning: callbackURL)
                } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: GraphAuthError.cancelled)
                } else {
                    continuation.resume(throwing: GraphAuthError.callbackError(error?.localizedDescription ?? "登录没有返回回调"))
                }
            }
            session.prefersEphemeralWebBrowserSession = false
            session.presentationContextProvider = self
            self.session = session
            if !session.start(), once.claim() {
                continuation.resume(throwing: GraphAuthError.callbackError("无法打开 Microsoft 登录窗口"))
            }
        }
    }

    public func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor() }
}

/// 登录状态与 access token。token 存 Keychain（service "teams"，account access/refresh/expires），
/// 不进 UserDefaults 明文，更不进会随库同步的核心 settings 表。
@MainActor
public final class GraphAuthenticator {
    public static let secretService = "teams"
    public static let accessAccount = "access"
    public static let refreshAccount = "refresh"
    public static let expiresAccount = "expires"

    private let tokenClient: GraphTokenClient
    private let web: WebAuthenticating
    private let secrets: SecretStore
    private let config: OAuthConfig
    private let now: () -> Date

    public init(tokenClient: GraphTokenClient, web: WebAuthenticating, secrets: SecretStore,
                config: OAuthConfig, now: @escaping () -> Date = Date.init) {
        self.tokenClient = tokenClient
        self.web = web
        self.secrets = secrets
        self.config = config
        self.now = now
    }

    /// N67：这个会话层拿着的 client_id 是不是注册过的应用（占位/空都不算）。
    /// 判据在 `OAuthConfig.isConfigured`，这里只转出去——服务据此决定要不要开浏览器。
    public var isConfigured: Bool { config.isConfigured }

    /// 有 access token，且要么还没过期、要么有 refresh_token 能静默续。
    /// 刷新失败后这里仍是 true：凭证还在，设置页据此给「重新登录」，列表继续显示上次缓存（F3）。
    public var isLoggedIn: Bool {
        guard !(accessTokenValue ?? "").isEmpty else { return false }
        if let expiresAt, expiresAt > now() { return true }
        return !(refreshTokenValue ?? "").isEmpty
    }

    /// 唯一的浏览器入口：只由设置页的「登录 Microsoft」按钮显式调用（F2）。
    public func login() async throws {
        let pkce = PKCE.generate()
        let state = GraphAuthURL.randomState()
        let url = GraphAuthURL.authorize(config: config, challenge: pkce.challenge, state: state)
        let callback = try await web.authenticate(url: url, callbackScheme: config.callbackScheme)
        let items = Self.queryItems(callback)
        if let error = items["error"], !error.isEmpty {
            let description = items["error_description"] ?? ""
            throw GraphAuthError.callbackError(description.isEmpty ? error : "\(error) \(description)")
        }
        guard items["state"] == state else {
            throw GraphAuthError.callbackError("回调的 state 与本次登录不一致，已丢弃")
        }
        guard let code = items["code"], !code.isEmpty else {
            throw GraphAuthError.callbackError("回调里没有授权码")
        }
        do {
            let token = try await tokenClient.exchange(code: code, verifier: pkce.verifier)
            try store(token)
        } catch let error as GraphAuthError {
            throw error
        } catch {
            throw GraphAuthError.tokenExchange(Self.message(error))
        }
    }

    /// 有效的 access token。过期→静默刷新；没有 refresh_token 或刷新失败→抛错（不清 token、不开浏览器）。
    public func accessToken() async throws -> String {
        if let access = accessTokenValue, !access.isEmpty, let expiresAt, expiresAt > now() {
            return access
        }
        guard let refresh = refreshTokenValue, !refresh.isEmpty else { throw GraphAuthError.noRefreshToken }
        do {
            let token = try await tokenClient.refresh(refresh)
            try store(token)
            return token.accessToken
        } catch let error as GraphAuthError {
            throw error
        } catch {
            throw GraphAuthError.tokenExchange(Self.message(error))
        }
    }

    public func logout() {
        for account in [Self.accessAccount, Self.refreshAccount, Self.expiresAccount] {
            try? secrets.delete(service: Self.secretService, account: account)
        }
    }

    // MARK: Keychain 里的三份

    private var accessTokenValue: String? {
        secrets.get(service: Self.secretService, account: Self.accessAccount)
    }

    private var refreshTokenValue: String? {
        secrets.get(service: Self.secretService, account: Self.refreshAccount)
    }

    private var expiresAt: Date? {
        guard let text = secrets.get(service: Self.secretService, account: Self.expiresAccount),
              let seconds = Double(text) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    private func store(_ token: GraphToken) throws {
        try secrets.set(token.accessToken, service: Self.secretService, account: Self.accessAccount)
        try secrets.set(String(token.expiresAt.timeIntervalSince1970),
                        service: Self.secretService, account: Self.expiresAccount)
        // 响应没带新的 refresh_token 就留着旧的：清掉会让下一次过期只能重新弹浏览器。
        if let refresh = token.refreshToken, !refresh.isEmpty {
            try secrets.set(refresh, service: Self.secretService, account: Self.refreshAccount)
        }
    }

    private static func queryItems(_ url: URL) -> [String: String] {
        var result: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            result[item.name] = item.value ?? ""
        }
        return result
    }

    /// 设置页要显示 Entra 自己的话（AADSTS… 码对排错有用）。
    private static func message(_ error: Error) -> String {
        switch error {
        case let error as GraphTokenError:
            switch error {
            case .http(let status, let message): return "\(message)（HTTP \(status)）"
            case .decoding(let message): return message
            }
        default:
            return error.localizedDescription
        }
    }
}
