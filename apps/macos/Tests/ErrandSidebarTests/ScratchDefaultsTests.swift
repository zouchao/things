// N40：测试的临时偏好只在内存里。真的 UserDefaults 套件由 cfprefsd 管，整个用户账户共用一个进程：
// 用路径命名的套件写完马上读会偶尔读到旧值，套件建多了还会拖坏它（用户所有应用的设置都存不下来）。

import ErrandTestSupport
import Foundation
import XCTest

final class ScratchDefaultsTests: XCTestCase {
    /// 应用用到的读写方式都要走内存；漏掉一种就会读写到真的偏好里。
    func testEveryAccessorReadsBackWhatWasWritten() {
        let key = "errand.scratch.\(UUID().uuidString)"
        let d = scratchDefaults()
        XCTAssertNil(d.object(forKey: key))
        XCTAssertFalse(d.bool(forKey: key))
        d.set(["a", "b"], forKey: key)
        XCTAssertEqual(d.stringArray(forKey: key), ["a", "b"])
        XCTAssertEqual(d.array(forKey: key) as? [String], ["a", "b"])
        d.set([String](), forKey: key)
        XCTAssertEqual(d.stringArray(forKey: key), [])
        d.set(true, forKey: key)
        XCTAssertTrue(d.bool(forKey: key))
        XCTAssertEqual(d.object(forKey: key) as? Bool, true)
        d.set(7, forKey: key)
        XCTAssertEqual(d.integer(forKey: key), 7)
        d.set(1.5, forKey: key)
        XCTAssertEqual(d.double(forKey: key), 1.5)
        d.set("text", forKey: key)
        XCTAssertEqual(d.string(forKey: key), "text")
        d.set(Data([1, 2]), forKey: key)
        XCTAssertEqual(d.data(forKey: key), Data([1, 2]))
        d.set(["k": 1], forKey: key)
        XCTAssertEqual(d.dictionary(forKey: key) as? [String: Int], ["k": 1])
        XCTAssertNil(UserDefaults.standard.object(forKey: key), "nothing reaches the real preferences")
        XCTAssertNil(scratchDefaults().object(forKey: key), "each scratch store is its own")
        d.removeObject(forKey: key)
        XCTAssertNil(d.object(forKey: key))
        d.set("x", forKey: key)
        d.set(nil, forKey: key)
        XCTAssertNil(d.object(forKey: key), "setting nil removes the key")
    }

    /// 测试里不许再建真的套件；标准域只有窗口尺寸的自动保存用（AppKit 只认标准域，名字每次不同、用完清掉）。
    func testNoTestOpensARealSuiteOrSharesTheStandardDomain() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let files = try XCTUnwrap(FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 50)
        let me = URL(fileURLWithPath: #filePath).lastPathComponent
        for file in files where file.lastPathComponent != me {
            let code = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            XCTAssertFalse(code.contains("UserDefaults(suiteName:"), "\(file.lastPathComponent): use scratchDefaults()")
            if file.lastPathComponent != "WindowFrameTests.swift" {
                XCTAssertFalse(code.contains("UserDefaults.standard"), "\(file.lastPathComponent): use scratchDefaults()")
            }
        }
    }
}
