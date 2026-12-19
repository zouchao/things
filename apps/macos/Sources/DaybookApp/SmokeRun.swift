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
        try organize()
        try "\(id)\n".write(to: marker, atomically: true, encoding: .utf8)
        DaybookApplication.log("smoke write done id=\(id)")
    }

    /// C3：在磁盘库（已跑第 5 版 heading_versions 迁移）上走一遍清单、标签、分组标题、关闭项目时的剩余子项、搜索。
    private func organize() throws {
        let p = try store.createProject("冒烟：搬家")
        let h = try store.createHeading("打包", in: p)
        let a = try store.create(title: "冒烟：装箱", notes: "", in: .heading(h), after: nil)
        try store.addChecklist(to: a, titles: ["衣服", "电脑"], after: nil)
        try check(try store.task(a).checklist == ChecklistProgress(done: 0, total: 2), "checklist shows 0/2")
        let tag = try store.createTag("冒烟标签")
        try store.editTags([a], add: [tag], remove: [])
        try check(try store.page(.tag(tag), filter: ListFilter()).result.rows.map(\.id) == [a], "tag view lists the tagged to-do")
        try check(try store.openChildren([p]) == 1, "closing the project would leave 1 open to-do")
        try store.close([p], .completed, remaining: .cancelAll)
        try check(try store.task(a).status == .canceled, "remaining to-do canceled with the project")
        try store.undo()
        try check(try store.task(a).status == .open, "one undo reopens both")
        try check(try store.fullSearch("冒烟标签").contains { $0.id == a }, "continue search finds the to-do by its tag")
        try store.moveHeading(h, after: nil, before: nil)
        try check(try store.headings(in: p).first?.version ?? 0 >= 1, "heading has a version (migration 5)")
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
