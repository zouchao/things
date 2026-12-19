// 绑定测试：在 Swift 侧重放 core/fixtures/contract/*.json，和 Rust 的
// contract_fixtures.rs 读同一批文件。样例只用稳定字符串（命令 ID、视图名、错误码）。

import Foundation
import XCTest
@testable import DaybookCore

final class ContractFixtureTests: XCTestCase {
    func testEveryContractFixtureReplays() throws {
        let dir = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertFalse(files.isEmpty, "no fixtures in \(dir.path)")

        for file in files {
            let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
            try Replayer(name: file.lastPathComponent, fixture: fixture).run()
        }
    }
}

/// 收集回调。UniFFI 可能在任意线程调用，所以用锁保护。
private final class Recorder: ChangeListener, @unchecked Sendable {
    private let lock = NSLock()
    private var changes: [FfiChange] = []

    func onChange(change: FfiChange) {
        lock.withLock { changes.append(change) }
    }

    func last() -> FfiChange? {
        lock.withLock { changes.last }
    }
}

private struct Replayer {
    let name: String
    let fixture: [String: Any]

    func run() throws {
        let clock = fixture["clock"] as! [String: String]
        let core = try DaybookCore.openInMemory(day: clock["day"]!, time: clock["time"]!)
        let recorder = Recorder()
        _ = core.subscribe(listener: recorder)
        var aliases: [String: String] = [:]

        for (n, step) in (fixture["steps"] as! [[String: Any]]).enumerated() {
            let at = "\(name) step \(n)"
            if let action = step["do"] as? [String: Any] {
                do {
                    let created = try perform(action, on: core, aliases: aliases)
                    XCTAssertNil(step["expect_error"], "\(at): expected an error, command succeeded")
                    if let alias = step["save_created_as"] as? String {
                        aliases[alias] = try XCTUnwrap(created, "\(at): command created nothing")
                    }
                    if let expected = step["expect_change"] as? [String: Any] {
                        let change = try XCTUnwrap(recorder.last(), "\(at): no change callback")
                        XCTAssertEqual(change.revision, (expected["revision"] as! NSNumber).uint64Value, at)
                        XCTAssertEqual(change.ids, resolve(expected["ids"], aliases), at)
                        XCTAssertEqual(change.views, expected["views"] as! [String], at)
                    }
                } catch let FfiError.Failed(code, _, retryable) {
                    let expected = try XCTUnwrap(step["expect_error"] as? [String: Any], "\(at): unexpected error \(code)")
                    XCTAssertEqual(code, expected["code"] as? String, at)
                    XCTAssertEqual(retryable, expected["retryable"] as? Bool, at)
                }
            } else if let view = step["query"] as? String {
                let rows = try core.query(view: view)
                let expected = step["expect_rows"] as! [[String: Any]]
                XCTAssertEqual(rows.count, expected.count, "\(at): row count")
                for (got, want) in zip(rows, expected) {
                    XCTAssertEqual(got.id, resolve([want["id"] as! String], aliases)[0], at)
                    XCTAssertEqual(got.title, want["title"] as? String, at)
                    XCTAssertEqual(got.status, want["status"] as? String, at)
                    XCTAssertEqual(got.closedDay, want["closed_day"] as? String, at)
                }
            } else {
                XCTFail("\(at): step needs `do` or `query`")
            }
        }
    }

    /// 按稳定命令 ID 分派到绑定方法；返回创建出的 ID。
    private func perform(_ action: [String: Any], on core: DaybookCore, aliases: [String: String]) throws -> String? {
        switch action["command"] as! String {
        case "todo.create":
            return try core.createTodo(title: action["title"] as! String)
        case "todo.complete":
            try core.complete(ids: resolve(action["ids"], aliases))
            return nil
        case let other:
            XCTFail("\(name): unknown command id `\(other)`")
            return nil
        }
    }

    private func resolve(_ tokens: Any?, _ aliases: [String: String]) -> [String] {
        (tokens as! [String]).map { $0.hasPrefix("$") ? aliases[String($0.dropFirst()), default: $0] : $0 }
    }
}
