// 数据目录里的诊断日志（N25）：写得进、会轮换、只有本用户能读。

import Foundation
import XCTest
@testable import ErrandPlatform

final class DiagnosticLogTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("errand-log-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func text(_ name: String) -> String {
        (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? ""
    }

    func testLinesAreAppendedWithATimeAcrossLaunches() throws {
        let date = Date(timeIntervalSince1970: 0)
        DiagnosticLog(directory: dir, clock: { date }).write("one")
        DiagnosticLog(directory: dir, clock: { date }).write("two\nlines")
        let lines = text("errand.log").split(separator: "\n")
        XCTAssertEqual(lines.count, 2, "one entry, one line")
        XCTAssertTrue(lines[0].hasSuffix("] one"), String(lines[0]))
        XCTAssertTrue(lines[0].hasPrefix("1970-01-01T") || lines[0].hasPrefix("1969-12-31T"), String(lines[0]))
        XCTAssertTrue(lines[1].hasSuffix("] two lines"))
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("errand.log").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testItRotatesAndKeepsOnlyOneOldFile() {
        let log = DiagnosticLog(directory: dir, limit: 1000)
        for i in 0..<100 { log.write("entry \(i) " + String(repeating: "x", count: 50)) }
        XCTAssertTrue(text("errand.log").contains("entry 99 "))
        XCTAssertLessThanOrEqual(text("errand.log").utf8.count, 1100)
        XCTAssertFalse(text("errand.log.1").isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), ["errand.log", "errand.log.1"])
    }

    func testAnUnwritableDirectoryIsIgnored() {
        DiagnosticLog(directory: dir.appendingPathComponent("missing")).write("x")
    }
}
