// N42：应用侧的发布。每次提交后把库复制进共享容器，再让系统重画；一串连续的变更只写一份。

import ErrandCoreStore
import ErrandList
import ErrandStore
import XCTest
@testable import ErrandWidgets

@MainActor
final class WidgetShareTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("errand-share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func store() throws -> CoreTaskStore {
        try CoreTaskStore.open(at: dir.appendingPathComponent("errand.sqlite"),
                               today: LocalDay(year: 2026, month: 12, day: 18))
    }

    private var library: WidgetLibrary { WidgetLibrary(directory: dir.appendingPathComponent("Widgets")) }

    func testLaunchingPublishesACopyAndAsksForARedraw() throws {
        let store = try store()
        _ = try store.create(title: "买牛奶", notes: "", in: .anytime, after: nil)
        var reloads = 0
        let share = WidgetShareController(store: store, library: library, reload: { reloads += 1 })
        defer { share.stop() }

        XCTAssertEqual(reloads, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.libraryURL.path))
        XCTAssertNil(share.lastError)
    }

    func testACommitPublishesAgainAfterTheCoalescingWindow() throws {
        let store = try store()
        var reloads = 0
        let share = WidgetShareController(store: store, library: library, coalesce: 0.05, reload: { reloads += 1 })
        defer { share.stop() }

        let a = try store.create(title: "一", notes: "", in: .anytime, after: nil)
        _ = try store.create(title: "二", notes: "", in: .anytime, after: a)
        XCTAssertEqual(reloads, 1, "两次提交合并成一次发布")
        let done = expectation(description: "published")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { done.fulfill() }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(reloads, 2)
    }

    func testStoppedControllerStopsPublishing() throws {
        let store = try store()
        var reloads = 0
        let share = WidgetShareController(store: store, library: library, coalesce: 0.05, reload: { reloads += 1 })
        share.stop()
        _ = try store.create(title: "一", notes: "", in: .anytime, after: nil)
        let done = expectation(description: "quiet")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { done.fulfill() }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(reloads, 1, "只有启动那一次")
    }

    func testAFailedPublishIsReportedNotThrown() throws {
        let store = try store()
        // 共享目录的位置被一个普通文件占着：建目录会失败。
        let blocked = dir.appendingPathComponent("blocked")
        try Data("x".utf8).write(to: blocked)
        var messages: [String] = []
        let share = WidgetShareController(store: store, library: WidgetLibrary(directory: blocked),
                                          reload: { XCTFail("nothing to redraw") },
                                          report: { messages.append($0) })
        defer { share.stop() }
        XCTAssertNotNil(share.lastError)
        XCTAssertEqual(messages.count, 1)
    }
}