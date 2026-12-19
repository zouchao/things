// 开发包的端到端冒烟（B5 完成标准：新建 → 排期 → 完成 → 撤销 → 退出重开数据仍在 → 恢复快照）。
// 分两次启动跑：`--smoke=write` 写入后退出，`--smoke=verify` 重新打开同一个库检查并恢复快照。
// 只该对 DAYBOOK_DATA_DIR 指向的临时目录用，脚本 scripts/app-smoke.sh 负责这一点。

import DaybookCoreStore
import DaybookStore
import Foundation

@MainActor
struct SmokeRun {
    let store: CoreTaskStore
    var phase: String = CommandLine.arguments.first { $0.hasPrefix("--smoke=") }.map { String($0.dropFirst(8)) } ?? "write"

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private func check(_ ok: Bool, _ what: String) throws {
        DaybookApplication.log("smoke \(ok ? "ok  " : "FAIL") \(what)")
        if !ok { throw Failure(description: what) }
    }

    func run() throws {
        switch phase {
        case "write": try write()
        case "verify": try verify()
        default: throw Failure(description: "unknown smoke phase \(phase)")
        }
    }

    private func write() throws {
        let launch = try store.notify(.launch)
        try check(launch.snapshot != nil || (try store.snapshots().contains { $0.kind == .daily }), "daily snapshot on launch")
        let id = try store.create(title: "冒烟：买牛奶", notes: "", in: .inbox, after: nil)
        try check(try store.query(.inbox).rows.contains { $0.id == id }, "new to-do is in the inbox")
        try store.setWhen([id], .on(store.today, evening: false))
        try check(try store.query(.today).rows.contains { $0.id == id }, "scheduled for today")
        try store.setStatus([id], .completed)
        try check(try store.task(id).status == .completed, "completed")
        try store.undo()
        try check(try store.task(id).status == .open, "undo reopened it")
        try check(try store.query(.today).rows.contains { $0.id == id && $0.status == .open }, "still in today after undo")
        try "\(id)\n".write(to: marker, atomically: true, encoding: .utf8)
        DaybookApplication.log("smoke write done id=\(id)")
    }

    private func verify() throws {
        let id = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try store.notify(.launch)
        let row = try store.task(id)
        try check(row.title == "冒烟：买牛奶" && row.status == .open && row.isInToday, "after relaunch the to-do is still there, open, in today")
        try check(!store.history.canUndo, "undo history cleared by the restart")
        let daily = try store.snapshots().filter { $0.kind == .daily }
        try check(!daily.isEmpty, "a daily snapshot is listed")
        // 快照是第一次启动时、新建之前做的：恢复后这条任务就不在了。
        let extra = try store.create(title: "冒烟：恢复前新建", notes: "", in: .inbox, after: nil)
        try store.restore(snapshot: daily.last!)
        try check((try? store.task(id)) == nil, "restored snapshot predates the to-do")
        try check((try? store.task(extra)) == nil, "restore replaced later changes")
        try check(try store.snapshots().contains { $0.kind == .preRestore }, "a pre-restore snapshot was kept")
        DaybookApplication.log("smoke verify done")
    }

    private var marker: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["DAYBOOK_DATA_DIR"] ?? NSTemporaryDirectory())
            .appendingPathComponent("smoke-id.txt")
    }
}
