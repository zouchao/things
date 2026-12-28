// 在 Errand.app 得到的系统外观里跑测试（N24）。系统按程序链接的 SDK 决定标题栏高度、侧边栏、滚动视图的样子：
// SwiftPM 给 Errand 标的是部署目标（13），`swift test` 的宿主 xctest 标的是 Xcode 的 SDK，两边画出来不一样。
// 这里把 xctest 复制一份，标成和刚构建的 Errand 一样，用它再跑指定的测试。

import Foundation
import XCTest

enum AppLookHost {
    private static let flag = "ERRAND_TEST_APP_LOOK"

    /// 正在这个宿主里跑。
    static var isCurrent: Bool { ProcessInfo.processInfo.environment[flag] != nil }

    /// 跑 `tests`（逗号分隔，xctest 的写法），返回退出码和全部输出。
    static func run(_ tests: String, in bundle: Bundle) throws -> (status: Int32, output: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("errand-xctest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let app = bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("Errand").path
        let build = try execute("/usr/bin/xcrun", ["vtool", "-show-build", app]).output
        func version(_ key: String) throws -> String {
            let words = build.split(separator: "\n").map { $0.split(separator: " ") }
            return String(try XCTUnwrap(words.first { $0.first == Substring(key) }?.last, build))
        }
        let xctest = try execute("/usr/bin/xcrun", ["-f", "xctest"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = dir.appendingPathComponent("xctest").path
        let tag = try execute("/usr/bin/xcrun", ["vtool", "-set-build-version", "macos", version("minos"), version("sdk"),
                                                 "-replace", "-output", host, xctest])
        XCTAssertEqual(tag.status, 0, tag.output)
        let sign = try execute("/usr/bin/codesign", ["-f", "-s", "-", host])
        XCTAssertEqual(sign.status, 0, sign.output)

        // 宿主挪了地方，@rpath 找不到 XCTest：指回 Xcode 里的。
        let developer = URL(fileURLWithPath: xctest).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Platforms/MacOSX.platform/Developer").path
        return try execute(host, ["-XCTest", tests, bundle.bundlePath], environment: ProcessInfo.processInfo.environment.merging([
            flag: "1",
            "DYLD_FRAMEWORK_PATH": "\(developer)/Library/Frameworks",
            "DYLD_LIBRARY_PATH": "\(developer)/usr/lib",
        ]) { $1 })
    }

    private static func execute(_ path: String, _ arguments: [String],
                                environment: [String: String]? = nil) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        if let environment { process.environment = environment }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        // 卡住时不拖住整个套件。
        let watchdog = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: watchdog)
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        watchdog.cancel()
        return (process.terminationStatus, output)
    }
}
