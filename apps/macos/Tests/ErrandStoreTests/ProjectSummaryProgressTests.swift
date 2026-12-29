// N55 Task 1：ProjectSummary.progress 是 open/done 配对的唯一出口（侧边栏、项目行、移动弹窗都用它）。
// 这里钉住配对方向和 fraction 口径，免得以后有人把 open/done 写反。

import XCTest
@testable import ErrandStore

final class ProjectSummaryProgressTests: XCTestCase {
    func testProgressPairsOpenWithOpenCountAndDoneWithDoneCount() {
        let p = ProjectSummary(id: "p", title: "Rome", areaID: nil, openCount: 1, doneCount: 2)
        XCTAssertEqual(p.progress, ProjectProgress(open: 1, done: 2))
        XCTAssertEqual(p.progress.open, 1)
        XCTAssertEqual(p.progress.done, 2)
        XCTAssertEqual(p.progress.fraction, 2.0 / 3.0, accuracy: 1e-12)
    }

    /// 没有任务时是 0，不是 NaN；全未完成、全已完成是两端。
    func testFractionAtTheEdges() {
        func fraction(_ open: Int, _ done: Int) -> Double {
            ProjectSummary(id: "p", title: "P", areaID: nil, openCount: open, doneCount: done).progress.fraction
        }
        XCTAssertEqual(fraction(0, 0), 0)
        XCTAssertEqual(fraction(3, 0), 0)
        XCTAssertEqual(fraction(0, 3), 1)
    }

    /// 计算属性跟着字段走：改了计数，进度跟着变（不是存下来的快照）。
    func testProgressFollowsMutatedCounts() {
        var p = ProjectSummary(id: "p", title: "P", areaID: nil, openCount: 2, doneCount: 0)
        XCTAssertEqual(p.progress.fraction, 0)
        p.openCount = 1
        p.doneCount = 1
        XCTAssertEqual(p.progress, ProjectProgress(open: 1, done: 1))
        XCTAssertEqual(p.progress.fraction, 0.5)
    }
}
