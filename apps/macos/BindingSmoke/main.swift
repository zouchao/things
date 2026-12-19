import Foundation

final class Recorder: ChangeListener, @unchecked Sendable {
    var changes: [FfiChange] = []
    func onChange(change: FfiChange) { changes.append(change) }
}

let core = try DaybookCore.openInMemory(day: "2026-12-18", time: "09:00")
let recorder = Recorder()
_ = core.subscribe(listener: recorder)

let id = try core.createTodo(title: "买猫粮")
try core.complete(ids: [id])
let rows = try core.query(view: "inbox")

precondition(rows.count == 1 && rows[0].status == "completed" && rows[0].closedDay == "2026-12-18")
precondition(recorder.changes.map(\.revision) == [1, 2])

do {
    try core.complete(ids: ["missing"])
    fatalError("expected not_found")
} catch FfiError.Failed(let code, _, let retryable) {
    precondition(code == "not_found" && !retryable)
}
print("Swift 调用 Rust 核心成功：\(rows[0].title) -> \(rows[0].status)，收到 \(recorder.changes.count) 次变更通知")
