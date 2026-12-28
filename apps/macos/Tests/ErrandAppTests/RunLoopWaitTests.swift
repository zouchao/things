// N46：等界面的辅助方法本身的测试。以前 rowsSettled 只等行视图、until 超时又默默返回，
// 于是负载下收起的卡片行已经 28pt、单元格还停在 315pt，断言看到旧高度（N44 报告里那次偶发）。
// 这里用一张真表格把「单元格比行晚到位」摆出来：新的等待要等到单元格，等不到要就地失败。

import AppKit
import ErrandTestSupport
import XCTest

@MainActor
final class RunLoopWaitTests: XCTestCase {
    private var window: NSWindow?
    private var rows: Rows?

    override func tearDown() {
        window?.orderOut(nil)
        window = nil
        rows = nil
        super.tearDown()
    }

    /// 高度被钉在旧值上的视图：行视图已经到位、单元格还没跟上的那段时间（负载下动画和布局错开的样子）。
    /// 钉住 setFrameSize，表格再怎么 tile 也改不动它，所以「晚到」是确定的，不靠机器忙不忙。
    private final class StuckView: NSView {
        var stuckAt: CGFloat?

        override func setFrameSize(_ newSize: NSSize) {
            var size = newSize
            if let stuckAt { size.height = stuckAt }
            super.setFrameSize(size)
        }
    }

    private final class StuckRow: NSTableRowView {
        var stuckAt: CGFloat?

        override func setFrameSize(_ newSize: NSSize) {
            var size = newSize
            if let stuckAt { size.height = stuckAt }
            super.setFrameSize(size)
        }
    }

    @MainActor
    private final class Rows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let heights: [CGFloat]
        let cells: [StuckView]
        let rowViews: [StuckRow]

        init(heights: [CGFloat]) {
            self.heights = heights
            self.cells = heights.map { _ in StuckView() }
            self.rowViews = heights.map { _ in StuckRow() }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { heights.count }
        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { heights[row] }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? { cells[row] }
        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { rowViews[row] }
    }

    /// 让定时器闭包（@Sendable）能拿到主线程上的视图，和截图探针里的 Box 一样。
    private final class Box: @unchecked Sendable {
        let cell: StuckView
        let height: CGFloat
        init(_ cell: StuckView, _ height: CGFloat) { self.cell = cell; self.height = height }
    }

    private final class Flag: @unchecked Sendable { var value = false }

    /// 一张真表格，行高就是给定的最终高度；窗口 orderBack，不抢前台。
    private func fixture(heights: [CGFloat]) throws -> NSTableView {
        let rows = Rows(heights: heights)
        self.rows = rows
        let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 320, height: 400))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.width = 320
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = rows
        table.delegate = rows
        // 表格必须在滚动视图里（AppKit 的 tile / visibleRect 都指着它），和真实的列表一样。
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 400))
        scroll.documentView = table
        scroll.hasVerticalScroller = false
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scroll
        // close() 默认会再释放一次窗口，和 ARC 的强引用撞成过度释放；照仓库夹具用 orderOut。
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        self.window = window
        table.reloadData()
        window.layoutIfNeeded()
        return table
    }

    /// 行视图先到位、单元格晚 0.2 秒才跟上。rowsSettled 必须等到单元格也到位。
    /// 旧的实现只看行视图，会在 0.02 秒左右就返回，下面的断言看到 315pt 的旧单元格——正是 N44 那次偶发。
    func testRowsSettledWaitsForACellThatSettlesLaterThanItsRow() throws {
        let table = try fixture(heights: [28, 28])
        let cell = try XCTUnwrap(rows?.cells[0])
        cell.stuckAt = 315
        cell.frame.size.height = 315
        let rowHeight = try XCTUnwrap(table.rowView(atRow: 0, makeIfNecessary: false)).frame.height
        XCTAssertEqual(rowHeight, 28, accuracy: 0.5, "the row view is already at its final height")
        XCTAssertEqual(cell.frame.height, 315, accuracy: 0.5, "the cell is still at the old height")

        nonisolated(unsafe) let box = Box(cell, 28)
        let timer = Timer(timeInterval: 0.2, repeats: false) { _ in
            MainActor.assumeIsolated {
                box.cell.stuckAt = nil
                box.cell.frame.size.height = box.height
            }
        }
        RunLoop.main.add(timer, forMode: .default)
        defer { timer.invalidate() }

        try RunLoopWait.rowsSettled(table)
        XCTAssertEqual(cell.frame.height, table.rect(ofRow: 0).height, accuracy: 0.5,
                       "after rowsSettled the cell fills its row")
    }

    /// 单元格永远跟不上：rowsSettled 要抛错，不能当作等到了返回，让调用方拿着旧界面继续断言。
    func testRowsSettledFailsLoudlyWhenACellNeverCatchesUp() throws {
        let table = try fixture(heights: [28])
        let cell = try XCTUnwrap(rows?.cells[0])
        cell.stuckAt = 315
        cell.frame.size.height = 315
        XCTAssertThrowsError(try RunLoopWait.rowsSettled(table, timeout: 0.3)) { error in
            XCTAssertTrue("\(error)".contains("cell"), "the message says what it waited for: \(error)")
        }
    }

    /// 行视图自己到不了位时也一样要抛错（以前 nil 的行视图被当成「稳定」放过去）。
    func testRowsSettledFailsLoudlyWhenARowViewNeverReachesItsHeight() throws {
        let table = try fixture(heights: [28])
        let rowView = try XCTUnwrap(rows?.rowViews[0])
        rowView.stuckAt = 315
        rowView.frame.size.height = 315
        XCTAssertThrowsError(try RunLoopWait.rowsSettled(table, timeout: 0.3)) { error in
            XCTAssertTrue("\(error)".contains("row"), "\(error)")
        }
    }

    /// 已经稳定下来的表格：立刻返回，不白等（也不因为更严的检查卡住）。
    func testRowsSettledReturnsPromptlyWhenEverythingAlreadyMatches() throws {
        let table = try fixture(heights: [28, 44, 28])
        let start = Date()
        try RunLoopWait.rowsSettled(table)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "already settled: no long wait")
    }

    /// until 超时不再默默返回 false：抛出带着「在等什么」和调用位置的错。
    func testUntilThrowsWhenTheConditionNeverHolds() throws {
        XCTAssertThrowsError(try RunLoopWait.until("a flag that never flips", timeout: 0.2) { false }) { error in
            XCTAssertTrue("\(error)".contains("a flag that never flips"), "\(error)")
            XCTAssertTrue("\(error)".contains("RunLoopWaitTests"), "the message points at the caller: \(error)")
        }
    }

    /// 条件一成立就返回，不把截止时间等满。
    func testUntilReturnsAsSoonAsTheConditionHolds() throws {
        nonisolated(unsafe) let box = Flag()
        let timer = Timer(timeInterval: 0.1, repeats: false) { _ in MainActor.assumeIsolated { box.value = true } }
        RunLoop.main.add(timer, forMode: .default)
        defer { timer.invalidate() }
        let start = Date()
        try RunLoopWait.until("the flag flips", timeout: 5) { box.value }
        let took = Date().timeIntervalSince(start)
        XCTAssertGreaterThanOrEqual(took, 0.09, "it really waited for the flag")
        XCTAssertLessThan(took, 2, "and did not wait out the timeout")
    }

    /// spin 是故意转满这段时间（证明「什么都不该发生」），不是等条件，所以不会失败。
    func testSpinRunsTheLoopForTheWholeDurationWithoutFailing() throws {
        nonisolated(unsafe) let box = Flag()
        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in MainActor.assumeIsolated { box.value = true } }
        RunLoop.main.add(timer, forMode: .default)
        defer { timer.invalidate() }
        let start = Date()
        RunLoopWait.spin(for: 0.2)
        let took = Date().timeIntervalSince(start)
        XCTAssertGreaterThanOrEqual(took, 0.19, "it turns the loop for the whole duration")
        XCTAssertTrue(box.value, "the run loop really turned")
    }

    /// N47：两个测试目标共用同一份 RunLoopWait（ErrandTestSupport），不再各留一份复制。
    /// 谁把复制件放回自己的模块，同模块的同名类型会盖住导入的那个，这条断言就地失败。
    func testHelperComesFromTheSharedSupportModule() {
        XCTAssertEqual(String(reflecting: RunLoopWait.self), "ErrandTestSupport.RunLoopWait",
                       "RunLoopWait must resolve to the shared test-support module")
    }
}
