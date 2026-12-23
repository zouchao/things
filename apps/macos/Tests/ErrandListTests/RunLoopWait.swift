// 测试里等主线程的工作走完（K5）：按条件轮询，不固定睡；每个等待都有截止时间，不会把整个套件卡住。

import AppKit

@MainActor
enum RunLoopWait {
    /// 转主线程的 run loop，直到条件成立或到截止时间。返回条件最后是否成立；超时由调用方的断言报出来。
    @discardableResult
    static func until(timeout: TimeInterval = 2, _ done: () throws -> Bool) rethrows -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try done() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return try done()
    }

    /// 行高动画（0.18 秒）走完：每个看得见的行视图都和表格给它的行一样高，并且连着两轮没再变。
    /// 锁屏时动画不跑，行视图停在旧高度，等到截止时间为止（调用方断言照常报）。
    static func rowsSettled(_ table: NSTableView, timeout: TimeInterval = 2) {
        var last: [CGFloat] = []
        var stable = 0
        until(timeout: timeout) {
            table.window?.layoutIfNeeded()
            let range = table.rows(in: table.visibleRect)
            let heights = (range.location..<range.location + range.length).map {
                table.rowView(atRow: $0, makeIfNecessary: false)?.frame.height ?? -1
            }
            let matches = zip(range.location..<range.location + range.length, heights).allSatisfy { row, h in
                h < 0 || abs(h - table.rect(ofRow: row).height) < 0.5
            }
            stable = matches && heights == last ? stable + 1 : 0
            last = heights
            return stable >= 2
        }
    }
}
