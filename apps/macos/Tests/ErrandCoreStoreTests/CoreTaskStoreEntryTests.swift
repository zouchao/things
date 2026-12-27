// C2 的数据源入口：快速添加（自然语言）、Jump Start 输入框、多行粘贴（一次撤销）、日期预览、
// `errand://` 与 CLI socket。规则都在核心，这里验证 Swift 侧的转换和变更投递。

import XCTest
import ErrandStore
@testable import ErrandCoreStore

@MainActor
final class CoreTaskStoreEntryTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    func testQuickEntryParsesTheTitleAndNotifies() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        var seen: [StoreChange] = []
        _ = store.subscribe { seen.append($0) }
        let id = try store.quickEntry(title: "写周报 周三 20点", notes: "第 51 周")
        let row = try store.task(id)
        XCTAssertEqual(row.title, "写周报")
        XCTAssertEqual(row.when, .on(LocalDay(year: 2026, month: 12, day: 23), evening: false))
        XCTAssertEqual(row.notes, "第 51 周")
        XCTAssertEqual(try store.coreForTesting.item(id: id).reminderTime, "20:00")
        XCTAssertEqual(seen.count, 1)
        XCTAssertTrue(seen[0].views.contains(.upcoming))
        XCTAssertEqual(store.history.undoCommandID, "todo.create")
    }

    func testPreviewReportsUTF16RangesAndALocalizedSummary() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.parseDate("买牛奶 明天 下午3点")
        XCTAssertEqual(p.spans, [NSRange(location: 4, length: 2), NSRange(location: 7, length: 4)])
        XCTAssertEqual(p.when, .on(LocalDay(year: 2026, month: 12, day: 19), evening: false))
        XCTAssertEqual(p.reminderTime, "15:00")
        XCTAssertEqual(p.title, "买牛奶")
        let none = try store.parseDate("买猫粮")
        XCTAssertNil(none.when)
        XCTAssertEqual(try store.parseDate("tom", ignored: ["tom"]).when, nil)
        XCTAssertEqual(try store.parseDate("2月30日交报告").rejected, [NSRange(location: 0, length: 5)])
    }

    func testJumpStartTextSchedulesTheSelectionInOneStep() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "B", notes: "", in: .inbox, after: a)
        let before = store.revision
        try store.redate([a, b], .text("wed 8pm"))
        XCTAssertEqual(store.revision, before + 1)
        for id in [a, b] {
            XCTAssertEqual(try store.task(id).when, .on(LocalDay(year: 2026, month: 12, day: 23), evening: false))
            XCTAssertEqual(try store.coreForTesting.item(id: id).reminderTime, "20:00")
        }
        XCTAssertThrowsError(try store.redate([a], .text("2月30日"))) {
            XCTAssertEqual(($0 as? StoreError)?.code, "invalid_argument")
        }
    }

    /// 退出条件后半：粘贴是一个命令、一个撤销组，归属当前列表。
    func testPasteCreatesOneTaskPerLineInTheCurrentListAndUndoesAtOnce() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let first = try store.create(title: "已有", notes: "", in: .project(p), after: nil)
        let ids = try store.paste("- 打包\n* 订车\n1. 退押金\n[ ] 交钥匙", in: .project(p), after: first)
        XCTAssertEqual(ids.count, 4)
        XCTAssertEqual(try store.query(.project(p)).rows.map(\.title), ["已有", "打包", "订车", "退押金", "交钥匙"])
        XCTAssertEqual(store.history.undoCommandID, "edit.paste")
        try store.undo()
        XCTAssertEqual(try store.query(.project(p)).rows.map(\.title), ["已有"])

        let today = try store.paste("a\nb", in: .today, after: nil)
        XCTAssertEqual(try store.query(.today).rows.map(\.id), today)
        XCTAssertEqual(try store.paste("\n - \n", in: .inbox, after: nil), [])
        XCTAssertThrowsError(try store.paste("x", in: .logbook, after: nil))
    }

    func testURLsNeedTheSettingAndReturnWhatToShow() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        XCTAssertFalse(try store.externalAddAllowed())
        XCTAssertThrowsError(try store.openURL("errand://add?title=x")) {
            XCTAssertEqual(($0 as? StoreError)?.code, "external_add_disabled")
        }
        try store.setExternalAddAllowed(true)
        guard case .created(let id) = try store.openURL("errand://add?title=%E5%86%99&when=tom") else {
            return XCTFail("expected created")
        }
        XCTAssertEqual(try store.task(id).title, "写")
        XCTAssertEqual(try store.openURL("errand://show?id=\(id)"), .showItem(id))
        XCTAssertEqual(try store.openURL("errand://show?view=today"), .showView(.today))
        XCTAssertThrowsError(try store.openURL("errand://show?view=nowhere")) {
            XCTAssertEqual(($0 as? StoreError)?.code, "invalid_argument")
        }
    }

    /// CLI 经应用持有的 socket 新建：变更切回主线程投递，界面照常刷新。
    func testCLIRequestsThroughTheSocketReachTheMainThreadListeners() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setExternalAddAllowed(true)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("db-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let socket = dir.appendingPathComponent("errand.sock")
        let server = try store.startIPC(socket: socket, deadlineLabel: "")
        defer { server.stop() }

        let delivered = expectation(description: "change on main")
        _ = store.subscribe { change in
            XCTAssertTrue(Thread.isMainThread)
            if change.views.contains(.inbox) { delivered.fulfill() }
        }
        let reply = try CLIClientForTesting.send(socket: socket.path, line: "errand://add?title=cli")
        XCTAssertTrue(reply.contains("\"kind\":\"created\""), reply)
        wait(for: [delivered], timeout: 5)
        XCTAssertEqual(try store.query(.inbox).rows.map(\.title), ["cli"])

        XCTAssertThrowsError(try store.startIPC(socket: socket, deadlineLabel: "")) {
            XCTAssertEqual(($0 as? StoreError)?.code, "already_running")
        }
    }
}

/// 最小的 socket 客户端（测试用）：和 `errand` 命令行一样发一行、读一行。
enum CLIClientForTesting {
    static func send(socket: String, line: String) throws -> String {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        // 服务端不回话时 read 会一直等：收发各限 5 秒，超时 read 返回 -1，测试失败而不是卡住（K5）。
        var limit = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            _ = socket.utf8CString.withUnsafeBytes { src in memcpy(buf.baseAddress!, src.baseAddress!, min(buf.count - 1, src.count)) }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { throw POSIXError(.ECONNREFUSED) }
        let data = Array((line + "\n").utf8)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        var out = [UInt8]()
        var buf = [UInt8](repeating: 0, count: 1024)
        while true {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            out += buf[0..<n]
            if out.last == UInt8(ascii: "\n") { break }
        }
        return String(decoding: out, as: UTF8.self)
    }
}
