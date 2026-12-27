// J3：标题前的灰色日期块，照 Things 3（sidebar-project-mac.png 的「Nov 13 Print handouts for attendees」）。
// - 项目、领域、随时、标签列表：排在以后某天开始的任务，标题前一块灰色的开始日（一周内写星期「周四」，否则「11月13日」）；
// - 日志：没有灰色块，完成日是蓝字（N34c，LogbookListTests）；
// - 计划：没有（已经按天分组）；收件箱、今天、某天也没有。今天 / 今晚的项照旧是 ⭐ / 🌙。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class DateChipRowTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    /// 2026-12-21 周一。
    private let d = LocalDay(year: 2026, month: 12, day: 21)

    private func chips(_ store: CoreTaskStore, _ view: ViewID) throws -> [String: String] {
        let model = TaskListModel(result: try store.query(view), today: d)
        return Dictionary(uniqueKeysWithValues: model.taskRows.compactMap { row in row.dateChip.map { (row.title, $0) } })
    }

    func testAFutureStartDateShowsAGreyChipInProjectAreaAnytimeAndTagLists() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let work = try store.createArea("工作")
        let p = try store.createProject("准备演示", area: work)
        let print = try store.create(title: "打印讲义", notes: "", in: .project(p), after: nil)
        let rehearse = try store.create(title: "彩排", notes: "", in: .project(p), after: print)
        let plain = try store.create(title: "改幻灯片", notes: "", in: .project(p), after: rehearse)
        let today = try store.create(title: "查数据", notes: "", in: .project(p), after: plain)
        let loose = try store.create(title: "订会议室", notes: "", in: .area(work), after: nil)
        try store.setWhen([print], .on(LocalDay(year: 2027, month: 1, day: 13), evening: false))
        try store.setWhen([rehearse], .on(d.adding(days: 3), evening: false))
        try store.setWhen([today], .on(d, evening: false))
        try store.setWhen([loose], .on(d.adding(days: 1), evening: false))

        XCTAssertEqual(try chips(store, .project(p)), ["打印讲义": "1月13日", "彩排": "周四"],
                       "start date: a month day, or the weekday within a week; Today keeps its star")
        XCTAssertEqual(try chips(store, .area(work)), ["订会议室": "周二"])
        let model = TaskListModel(result: try store.query(.project(p)), today: d)
        XCTAssertTrue(try XCTUnwrap(model.taskRows.first { $0.id == today }).showsTodayStar)

        // 随时只有已开始的项；排在以后的在计划里，计划已按天分组、不再加日期块。
        XCTAssertEqual(try chips(store, .upcoming), [:], "Upcoming is grouped by day already")
        XCTAssertEqual(try chips(store, .today), [:])

        let tag = try store.createTag("差事", on: [print, plain])
        XCTAssertEqual(try chips(store, .tag(tag)), ["打印讲义": "1月13日"])
    }

    func testTheLogbookShowsTheCompletionDateInsteadOfAChip() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.immediate)
        let a = try store.create(title: "交报告", notes: "", in: .anytime, after: nil)
        try store.setWhen([a], .on(d.adding(days: 5), evening: false))
        try store.setStatus([a], .completed)
        XCTAssertEqual(try chips(store, .logbook), [:], "its start date does not matter any more")
        XCTAssertEqual(TaskListModel(result: try store.query(.logbook), today: d).taskRows.first?.closedDate, "今天")
        // 跨过午夜：昨天完成的写「12月21日」（已经过去，不写星期）。
        try store.setToday(d.adding(days: 1))
        let model = TaskListModel(result: try store.query(.logbook), today: d.adding(days: 1))
        XCTAssertEqual(model.taskRows.first?.closedDate, "12月21日")
    }

    func testTheChipSitsBetweenTheCheckboxAndTheTitle() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("准备演示")
        let a = try store.create(title: "打印讲义", notes: "", in: .project(p), after: nil)
        try store.setWhen([a], .on(LocalDay(year: 2027, month: 1, day: 13), evening: false))
        let c = TaskListController(store: store, view: .project(p))
        // 放进窗口：不在窗口里时文字框量不出宽度，日期块会被压窄。
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = c.view
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        c.tableForTesting.layoutSubtreeIfNeeded()
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == a })
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        cell.frame.size = NSSize(width: 600, height: c.tableForTesting.rect(ofRow: row).height)
        cell.layoutSubtreeIfNeeded()
        XCTAssertFalse(cell.dateChip.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(cell.dateChip.stringValue, "1月13日")
        let chip = cell.dateChip.convert(cell.dateChip.bounds, to: cell)
        XCTAssertGreaterThanOrEqual(chip.minX, cell.checkbox.convert(cell.checkbox.bounds, to: cell).maxX)
        // 日期块和标题之间留出和复选框后一样的空隙，不贴着标题（Things 的「Nov 13 Print handouts」）。
        XCTAssertGreaterThanOrEqual(cell.titleLabel.convert(cell.titleLabel.bounds, to: cell).minX - chip.maxX, TaskCellView.titleGap)
        XCTAssertTrue(cell.accessibilityLabel()?.hasPrefix("1月13日") ?? false, "VoiceOver reads the date first")
    }
}
