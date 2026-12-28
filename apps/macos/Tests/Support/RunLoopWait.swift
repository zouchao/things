// 测试里等主线程的工作走完（K5）：按条件轮询，不固定睡；每个等待都有截止时间，不会把整个套件卡住。
// N46：超时不再当成「等到了」。以前 until 超时后默默返回，rowsSettled 又只等行视图、不等单元格，
// 于是负载下收起的卡片行已经 28pt、单元格还停在 315pt，断言看到的是旧高度（N44 报告里那次偶发）。
// 现在等不到就抛错，而且行视图和单元格都到位、连着两轮没再变才算稳定。
// N47：以前 ErrandAppTests 和 ErrandListTests 各留一份字节相同的副本，改一处要记得改两处。
// 现在只有这一份，放在 ErrandTestSupport（Tests/Support，不进产品），两个测试目标都依赖它。

import AppKit

@MainActor
public enum RunLoopWait {
    /// 到了截止时间条件还不成立。抛出来让测试就地失败，而不是拿着没到位的界面继续往下断言。
    public struct TimedOut: Error, CustomStringConvertible {
        public let what: String
        public let timeout: TimeInterval
        public let file: StaticString
        public let line: UInt

        public var description: String {
            "RunLoopWait: timed out after \(timeout)s waiting for \(what) (\(file):\(line))"
        }
    }

    /// 转主线程的 run loop，直到条件成立；到截止时间还不成立就抛 TimedOut。
    /// `what` 写清在等什么：超时信息里带上它和调用位置，一眼看得出是哪一步没等到。
    ///
    /// 上限 10 秒是防挂死的天花板，不是性能指标（整轮另有 SWIFT_TEST_TIMEOUT 兜底）。
    /// 以前超时不报错，所以上限短也无所谓；现在超时就失败，上限必须留足机器忙时的余量，
    /// 否则只是把「静默通过」换成「大声偶发」。实测 3 秒在满载时不够（ImeTypingTests 的存盘等待）。
    /// 真的要断言「必须很快」的地方自己传短的 timeout。
    @discardableResult
    public static func until(_ what: String, timeout: TimeInterval = 10,
                             file: StaticString = #filePath, line: UInt = #line,
                             _ done: () throws -> Bool) throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try done() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        guard try done() else { throw TimedOut(what: what, timeout: timeout, file: file, line: line) }
        return true
    }

    /// 故意把 run loop 转满这段时间：用来证明「这段时间里什么都不该发生」。
    /// 不是等条件，所以没有超时失败——要等条件用 until。
    public static func spin(for duration: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(duration))
    }

    /// 行高动画（0.18 秒）走完：每个看得见的行，行视图**和单元格**都和表格给它的行一样高，并且连着两轮没再变。
    /// 等不到就抛 TimedOut，并说清是哪一行的行视图还是单元格没到位。
    /// 锁屏时动画不跑：调用方要么先跳过（requireAwakeDisplay），要么显式 `try?` 走自己的退路。
    ///
    /// 上限给到 10 秒（不是 2）：它是防挂死的天花板，不是性能指标——整轮另有 SWIFT_TEST_TIMEOUT 兜底。
    /// 实测中等负载下最慢一次 1.411 秒，重负载下 2 秒根本不够（2.4 / 2.7 秒时单元格还停在旧高度），
    /// 机器被占满时 run loop 单次 turn 就能冲过 8.8 秒。等的是条件，不是时间，所以放宽上限不会白等。
    public static func rowsSettled(_ table: NSTableView, timeout: TimeInterval = 10,
                                   file: StaticString = #filePath, line: UInt = #line) throws {
        var last: [CGFloat] = []
        var stable = 0
        var stuck = "no visible rows"
        do {
            try until("the table's rows and cells to settle", timeout: timeout, file: file, line: line) {
                table.window?.layoutIfNeeded()
                let range = table.rows(in: table.visibleRect)
                var heights: [CGFloat] = []
                var offender: String?
                for row in range.location..<range.location + range.length {
                    let want = table.rect(ofRow: row).height
                    // 行视图和单元格都得在、都得和行一样高；缺一个就继续等（以前缺行视图算「稳定」）。
                    func check(_ height: CGFloat?, _ what: String) {
                        heights.append(height ?? -1)
                        guard offender == nil else { return }
                        guard let height else { offender = "row \(row) has no \(what)"; return }
                        if abs(height - want) >= 0.5 { offender = "row \(row) \(what) is \(height)pt, its row is \(want)pt" }
                    }
                    check(table.rowView(atRow: row, makeIfNecessary: false)?.frame.height, "view")
                    for column in 0..<table.numberOfColumns {
                        check(table.view(atColumn: column, row: row, makeIfNecessary: false)?.frame.height, "cell")
                    }
                }
                stuck = offender ?? "no visible rows"
                stable = offender == nil && heights == last ? stable + 1 : 0
                last = heights
                return stable >= 2
            }
        } catch let error as TimedOut {
            throw TimedOut(what: "the table to settle (\(stuck))", timeout: error.timeout, file: file, line: line)
        }
    }
}