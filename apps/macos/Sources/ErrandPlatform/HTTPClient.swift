// HTTP 客户端与退避（N50，Jira/Teams 共用）：这是本应用第一个 HTTP 客户端。
// 契约很小——发一个 URLRequest，回状态码＋头＋体——这样数据源能在单测里用假 performer 跑，
// 不用出网，也不用 URLProtocol 全局注册。
//
// 退避（Review Focus 3）：只有 429 才重试，按 Retry-After（秒数或 HTTP-date）等；没有这个头就指数退避
// （1、2、4、8…上限 30 秒）；到 maxAttempts 就放弃，把最后一次响应交回上层。400/401 一律不重试：
// Jira 连续失败会触发 CAPTCHA（设计 §约束「Jira API」）。

import Foundation

/// 一次响应。头名规范化成小写（URLSession 那边），读取用 `value(forHeader:)` 做大小写无关的查找。
public struct HTTPResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public func value(forHeader name: String) -> String? {
        let wanted = name.lowercased()
        for (key, value) in headers where key.lowercased() == wanted { return value }
        return nil
    }

    public var isSuccess: Bool { (200..<300).contains(status) }
}

public protocol HTTPPerforming: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
}

/// 响应不是 HTTP（理论上只发生在自定义 URLProtocol 里）。
public enum HTTPError: Error, Equatable {
    case invalidResponse
}

/// URLSession 的包装。网络错误原样抛（URLError），由上层映射成自己的错误类型。
public final class URLSessionHTTPClient: HTTPPerforming {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw HTTPError.invalidResponse }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let name = key as? String, let value = value as? String { headers[name.lowercased()] = value }
        }
        return HTTPResponse(status: http.statusCode, headers: headers, body: data)
    }
}

/// 纯函数：这次响应之后该等多久再试，nil = 不再试。
public enum RetryPolicy {
    /// 没有 Retry-After 时的指数退避上限。
    public static let maxBackoff: TimeInterval = 30

    public static func delay(for response: HTTPResponse, attempt: Int, maxAttempts: Int = 4) -> TimeInterval? {
        guard response.status == 429, attempt < maxAttempts else { return nil }
        if let header = response.value(forHeader: "Retry-After") {
            if let seconds = TimeInterval(header.trimmingCharacters(in: .whitespaces)) {
                return max(0, seconds)
            }
            if let date = httpDate(header) {
                return max(0, date.timeIntervalSinceNow)
            }
        }
        return min(pow(2, Double(attempt)), maxBackoff)
    }

    /// RFC 1123（HTTP-date 的首选格式）：`Wed, 21 Oct 2015 07:28:00 GMT`。
    private static func httpDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text.trimmingCharacters(in: .whitespaces))
    }
}

/// 给任何 performer 加上 429 退避。`wait` 可注入：测试里记录等了多久，不真睡。
public final class RetryingHTTPClient: HTTPPerforming {
    private let inner: HTTPPerforming
    private let maxAttempts: Int
    private let wait: @Sendable (TimeInterval) async -> Void

    public init(inner: HTTPPerforming, maxAttempts: Int = 4,
                wait: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) {
        self.inner = inner
        self.maxAttempts = maxAttempts
        self.wait = wait
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponse {
        var attempt = 0
        while true {
            let response = try await inner.send(request)
            attempt += 1
            // 最后一次尝试之后不再等：maxAttempts 是总共发几次，不是重试几次。
            guard attempt < maxAttempts,
                  let delay = RetryPolicy.delay(for: response, attempt: attempt - 1, maxAttempts: maxAttempts) else {
                return response
            }
            await wait(delay)
            // 等的时候被取消了（集成关掉，N73）：不再发下一次。
            try Task.checkCancellation()
        }
    }
}
