// N50 Task 2：HTTP 客户端与退避。Review Focus 3（429 按 Retry-After 退避，到上限放弃，不 hammer）。
// 不发真实网络请求：重试逻辑用假的 HTTPPerforming，URLSession 的转换用本地 URLProtocol 桩。

import ErrandPlatform
import Foundation
import XCTest

/// 按脚本回应的假 performer，并记下收到的请求。
private final class FakeHTTP: HTTPPerforming, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [Result<HTTPResponse, Error>]
    private(set) var requests: [URLRequest] = []
    /// 脚本用完后再被调用就记一笔并回 200，好让「不该再请求」的断言看得见。
    private(set) var extraCalls = 0

    init(_ responses: [HTTPResponse]) { script = responses.map { .success($0) } }
    init(_ results: [Result<HTTPResponse, Error>]) { script = results }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        try nextResult(for: request).get()
    }

    /// NSLock 不能在 async 上下文里用，取脚本这一步放在同步方法里。
    private func nextResult(for request: URLRequest) -> Result<HTTPResponse, Error> {
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
        guard !script.isEmpty else {
            extraCalls += 1
            return .success(HTTPResponse(status: 200, headers: [:], body: Data()))
        }
        return script.removeFirst()
    }

    var callCount: Int { lock.lock(); defer { lock.unlock() }; return requests.count }
}

/// 记下退避等了多久（不真睡）。
private final class WaitRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [TimeInterval] = []
    func record(_ v: TimeInterval) { lock.lock(); values.append(v); lock.unlock() }
    var delays: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return values }
}

final class HTTPClientTests: XCTestCase {
    private func response(_ status: Int, _ headers: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(status: status, headers: headers, body: Data())
    }

    // MARK: 纯函数 RetryPolicy

    func testRetryPolicyParsesRetryAfterSeconds() {
        let r = response(429, ["Retry-After": "7"])
        XCTAssertEqual(RetryPolicy.delay(for: r, attempt: 0), 7)
    }

    func testRetryPolicyNon429IsNil() {
        XCTAssertNil(RetryPolicy.delay(for: response(401), attempt: 0))
        XCTAssertNil(RetryPolicy.delay(for: response(400), attempt: 0))
        XCTAssertNil(RetryPolicy.delay(for: response(500), attempt: 0))
        XCTAssertNil(RetryPolicy.delay(for: response(200), attempt: 0))
    }

    func testRetryPolicyGivesUpAtMax() {
        let r = response(429, ["Retry-After": "1"])
        XCTAssertNil(RetryPolicy.delay(for: r, attempt: 4))   // maxAttempts = 4
        XCTAssertNotNil(RetryPolicy.delay(for: r, attempt: 3))
        XCTAssertNil(RetryPolicy.delay(for: r, attempt: 10, maxAttempts: 10))
    }

    func testRetryPolicyFallsBackToExponentialWithoutHeader() {
        let r = response(429)
        XCTAssertEqual(RetryPolicy.delay(for: r, attempt: 0), 1)
        XCTAssertEqual(RetryPolicy.delay(for: r, attempt: 1), 2)
        XCTAssertEqual(RetryPolicy.delay(for: r, attempt: 2), 4)
        XCTAssertEqual(RetryPolicy.delay(for: r, attempt: 3), 8)
        // 上限 30 秒：等再久也不 hammer，也不无限等。
        XCTAssertEqual(RetryPolicy.delay(for: r, attempt: 8, maxAttempts: 12), 30)
    }

    func testRetryPolicyParsesHTTPDate() throws {
        let when = Date().addingTimeInterval(30)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let r = response(429, ["Retry-After": f.string(from: when)])
        let delay = try XCTUnwrap(RetryPolicy.delay(for: r, attempt: 0))
        XCTAssertEqual(delay, 30, accuracy: 2)
    }

    func testRetryPolicyIgnoresUnparseableRetryAfter() {
        XCTAssertEqual(RetryPolicy.delay(for: response(429, ["Retry-After": "soon"]), attempt: 1), 2)
        // 过去的 HTTP-date 不等（也不回负数）。
        XCTAssertEqual(RetryPolicy.delay(for: response(429, ["Retry-After": "Wed, 21 Oct 2015 07:28:00 GMT"]), attempt: 0), 0)
        XCTAssertEqual(RetryPolicy.delay(for: response(429, ["Retry-After": "-5"]), attempt: 0), 0)
    }

    func testHeaderLookupIsCaseInsensitive() {
        let r = response(429, ["retry-after": "3"])
        XCTAssertEqual(r.value(forHeader: "Retry-After"), "3")
        XCTAssertEqual(RetryPolicy.delay(for: r, attempt: 0), 3)
        XCTAssertNil(r.value(forHeader: "missing"))
    }

    // MARK: RetryingHTTPClient

    func testRetryingClientRetries429ThenSucceeds() async throws {
        let fake = FakeHTTP([response(429, ["Retry-After": "0"]), response(200)])
        let waits = WaitRecorder()
        let client = RetryingHTTPClient(inner: fake, wait: { waits.record($0) })
        let r = try await client.send(URLRequest(url: URL(string: "https://example.com/x")!))
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(fake.callCount, 2)
        XCTAssertEqual(waits.delays, [0])
    }

    func testRetryingClientDoesNotRetry400() async throws {
        let body = Data(#"{"errorMessages":["JQL syntax error"]}"#.utf8)
        let fake = FakeHTTP([HTTPResponse(status: 400, headers: [:], body: body)])
        let waits = WaitRecorder()
        let client = RetryingHTTPClient(inner: fake, wait: { waits.record($0) })
        let r = try await client.send(URLRequest(url: URL(string: "https://example.com/x")!))
        XCTAssertEqual(r.status, 400)
        XCTAssertEqual(r.body, body, "错误体原样交给上层，设置页要显示 Jira 的消息")
        XCTAssertEqual(fake.callCount, 1)
        XCTAssertTrue(waits.delays.isEmpty)
    }

    func testRetryingClientDoesNotRetry401() async throws {
        let fake = FakeHTTP([response(401), response(200)])
        let client = RetryingHTTPClient(inner: fake, wait: { _ in })
        let r = try await client.send(URLRequest(url: URL(string: "https://example.com/x")!))
        XCTAssertEqual(r.status, 401)
        XCTAssertEqual(fake.callCount, 1, "凭证失效重试只会招来 CAPTCHA")
    }

    func testRetryingClientGivesUpAfterMaxAttempts() async throws {
        let fake = FakeHTTP([response(429, ["Retry-After": "1"]), response(429, ["Retry-After": "1"]),
                             response(429, ["Retry-After": "1"]), response(429, ["Retry-After": "1"])])
        let waits = WaitRecorder()
        let client = RetryingHTTPClient(inner: fake, maxAttempts: 4, wait: { waits.record($0) })
        let r = try await client.send(URLRequest(url: URL(string: "https://example.com/x")!))
        XCTAssertEqual(r.status, 429, "放弃时把最后一次响应交回去")
        XCTAssertEqual(fake.callCount, 4)
        XCTAssertEqual(fake.extraCalls, 0)
        XCTAssertEqual(waits.delays, [1, 1, 1], "最后一次失败后不再等")
    }

    func testRetryingClientPropagatesNetworkErrorWithoutRetrying() async {
        struct Boom: Error {}
        let fake = FakeHTTP([.failure(Boom())])
        let client = RetryingHTTPClient(inner: fake, wait: { _ in })
        do {
            _ = try await client.send(URLRequest(url: URL(string: "https://example.com/x")!))
            XCTFail("网络错误应该抛出去")
        } catch {
            XCTAssertTrue(error is Boom)
        }
        XCTAssertEqual(fake.callCount, 1)
    }

    /// N73：退避等着的时候集成被关掉（取数的 Task 取消）：不再发下一次，直接抛取消。
    func testRetryingClientStopsWhenCancelledWhileBackingOff() async {
        let fake = FakeHTTP([response(429, ["Retry-After": "60"]), response(200)])
        let client = RetryingHTTPClient(inner: fake, wait: { _ in withUnsafeCurrentTask { $0?.cancel() } })
        let task = Task { try await client.send(URLRequest(url: URL(string: "https://example.com/x")!)) }
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(fake.callCount, 1, "关了以后不再发请求")
    }

    // MARK: URLSessionHTTPClient（本地 URLProtocol 桩，不出网）

    func testURLSessionClientMapsStatusHeadersAndBody() async throws {
        StubURLProtocol.handler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 201,
                             httpVersion: "HTTP/1.1",
                             headerFields: ["Content-Type": "application/json", "X-Mixed-Case": "v"])!,
             Data("hi".utf8))
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let client = URLSessionHTTPClient(session: URLSession(configuration: config))
        let r = try await client.send(URLRequest(url: URL(string: "https://example.invalid/x")!))
        XCTAssertEqual(r.status, 201)
        XCTAssertEqual(r.body, Data("hi".utf8))
        XCTAssertEqual(r.headers["content-type"], "application/json", "头名规范化成小写")
        XCTAssertEqual(r.headers["x-mixed-case"], "v")
    }
}

/// 只在本测试里用的 URLProtocol：不连网，按 handler 造响应。
private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (response, data) = Self.handler!(request)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
