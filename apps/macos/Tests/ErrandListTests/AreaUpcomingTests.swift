// N8：领域页照用户的 Things 截图（领域「Review」）：现在的项 → 带红色日历图标、下面一条线的「Upcoming」标题 →
// 开始日在以后的项（标题前是日期块「18 Mar」）→ 最后一行「Hide later items」。某天的项在后面的「Someday」组。
// 两组的标题不能选中、不是放置目标；拖进去、⌘↓ 挪进去都不接受（Things 的 Upcoming 按日子排，组里没有手动顺序）。
// 真实核心 + 真实 NSTableView，不需要屏幕。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandList

@MainActor
final class AreaUpcomingTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func controller(_ store: TaskStore, _ view: ViewID, delay: Duration? = nil) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        if let delay { c.logDelay = delay }
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 800)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    /// #标题 是分组标题，~ 是开关那一行；行前有日期块时写成「[日期块] 标题」。
    private func outline(_ c: TaskListController) -> [String] {
        c.modelForTesting.rows.map {
            switch $0.kind {
            case .header: "#\($0.title)"
            case .more: "…\($0.title)"
            case .toggle: "~\($0.title)"
            case .logNow: "[\($0.title)]"
            case .event: "@\($0.title)"
            case .jira: "J\($0.title)"
            case .notice: "!\($0.title)"
            case .task: Self.chipped($0)
            }
        }
    }

    private static func chipped(_ row: TaskListModel.Row) -> String {
        row.dateChip.map { "[\($0)] \(row.title)" } ?? row.title
    }

    private struct Review {
        let store: CoreTaskStore
        let area: String
        let weekly: String
        let next: String
        let idea: String
    }

    /// 截图里的领域：今天的项目 weekly，开始日在以后的项目 weekly（重复项目的下一次），再加一个某天的任务。
    private func review() throws -> Review {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("Review")
        let weekly = try store.createProject("weekly", area: area, when: .on(d, evening: false))
        let next = try store.createProject("weekly", area: area, when: .on(LocalDay(year: 2027, month: 3, day: 18), evening: false))
        let idea = try store.create(title: "年度回顾", notes: "", in: .area(area), after: nil)
        try store.setWhen([idea], .someday)
        return Review(store: store, area: area, weekly: weekly, next: next, idea: idea)
    }

    func testCurrentRowsThenUpcomingWithDateChipsThenSomedayThenTheToggleLast() throws {
        let r = try review()
        let c = controller(r.store, .area(r.area))
        XCTAssertEqual(outline(c), ["weekly", "#计划", "[3月18日] weekly", "#某天", "年度回顾", "~隐藏以后的项"])
        XCTAssertTrue(c.modelForTesting.taskRows[0].showsTodayStar, "the current weekly carries the ★ like the picture")
    }

    func testTheUpcomingHeaderHasTheRedCalendarIconAndARuleUnderIt() throws {
        let r = try review()
        let c = controller(r.store, .area(r.area))
        let rows = c.modelForTesting.rows
        let upcoming = try XCTUnwrap(rows.firstIndex { $0.kind == .header && $0.section == .upcoming })
        let header = try XCTUnwrap(c.tableView(c.tableForTesting, viewFor: nil, row: upcoming) as? SectionHeaderView)
        XCTAssertEqual(header.style, .list(.upcoming, "计划"))
        XCTAssertFalse(header.icon.isHidden)
        XCTAssertEqual(header.label.font?.fontDescriptor.symbolicTraits.contains(.bold), true, "bold label")
        XCTAssertFalse(header.rule.isHidden)
        XCTAssertEqual(header.rule.fillColor, Theme.line, "the same rule as the other section headers")
        header.frame = NSRect(x: 0, y: 0, width: 600, height: c.modelForTesting.height(ofRowAt: upcoming))
        header.layoutSubtreeIfNeeded()
        XCTAssertLessThan(header.rule.frame.maxY, header.label.frame.minY, "the rule runs under the label")
        XCTAssertEqual(header.rule.frame.width, 600 - ListMetrics.leading - ListMetrics.trailing, accuracy: 1, "from the checkbox to the right edge of the text")
        let someday = try XCTUnwrap(rows.firstIndex { $0.kind == .header && $0.section == .someday })
        let somedayHeader = try XCTUnwrap(c.tableView(c.tableForTesting, viewFor: nil, row: someday) as? SectionHeaderView)
        XCTAssertEqual(somedayHeader.style, .list(.someday, "某天"))
    }

    func testHidingRemovesBothSectionsAndShowingBringsThemBack() throws {
        let r = try review()
        let c = controller(r.store, .area(r.area))
        let hide = try XCTUnwrap(c.modelForTesting.rows.first { $0.kind == .toggle })
        c.toggle(hide)
        XCTAssertEqual(outline(c), ["weekly", "~显示以后的 2 项"])
        let show = try XCTUnwrap(c.modelForTesting.rows.first { $0.kind == .toggle })
        c.toggle(show)
        XCTAssertEqual(outline(c), ["weekly", "#计划", "[3月18日] weekly", "#某天", "年度回顾", "~隐藏以后的项"])
    }

    func testTheHeadersCannotBeSelectedAndTheArrowKeySkipsThem() throws {
        let r = try review()
        let c = controller(r.store, .area(r.area))
        let table = c.tableForTesting
        let rows = c.modelForTesting.rows
        for (i, row) in rows.enumerated() where row.kind == .header {
            XCTAssertFalse(c.tableView(table, shouldSelectRow: i), "\(row.title) is not selectable")
        }
        c.selectIDs([r.weekly])
        let down = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: 0, context: nil, characters: "\u{F701}",
                                                  charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125))
        table.keyDown(with: down)
        XCTAssertEqual(c.selection, [r.next], "↓ goes from the current weekly straight to the scheduled one")
        table.keyDown(with: down)
        XCTAssertEqual(c.selection, [r.idea], "and over the Someday header")
    }

    func testRowsCannotBeDroppedIntoTheUpcomingOrSomedaySections() throws {
        let r = try review()
        let now = try r.store.create(title: "整理笔记", notes: "", in: .area(r.area), after: r.weekly)
        let c = controller(r.store, .area(r.area))
        let rows = c.modelForTesting.rows
        let upcoming = try XCTUnwrap(rows.firstIndex { $0.kind == .header && $0.section == .upcoming })
        XCTAssertTrue(c.acceptsReorder([now], toIndex: 0), "reordering the current rows still works")
        XCTAssertTrue(c.acceptsReorder([now], toIndex: upcoming), "the end of the current part, above the header")
        XCTAssertFalse(c.acceptsReorder([now], toIndex: upcoming + 1), "into Upcoming: refused, it would set no date")
        XCTAssertFalse(c.acceptsReorder([now], toIndex: rows.count), "below Someday: refused")
        XCTAssertFalse(c.acceptsReorder([r.next], toIndex: 0), "a scheduled row does not become current by dragging")
        // ⌘↓ on the last current row does not step into Upcoming either.
        c.selectIDs([now])
        c.nudgeSelection(by: 1)
        XCTAssertEqual(outline(c), ["weekly", "整理笔记", "#计划", "[3月18日] weekly", "#某天", "年度回顾", "~隐藏以后的项"])
        XCTAssertEqual(try r.store.task(now).when, .anytime)
    }

    func testTheTagFilterFiltersTheSections() throws {
        let r = try review()
        let tag = try r.store.createTag("月度")
        try r.store.editTags([r.next], add: [tag], remove: [])
        let c = controller(r.store, .area(r.area))
        c.setTagFilter(tag)
        XCTAssertEqual(outline(c), ["#计划", "[3月18日] weekly", "~隐藏以后的项"])
    }

    func testCompletingTheLastUpcomingRowClearsTheSection() throws {
        // 默认次日入日志：勾上后它回到现在的项里（打勾），计划组没有了。
        let r = try review()
        let c = controller(r.store, .area(r.area))
        c.toggleStatus([r.next], cancel: false)
        XCTAssertFalse(outline(c).contains("#计划"), "\(outline(c))")
        XCTAssertEqual(c.modelForTesting.rows.filter { $0.section == .upcoming }.count, 0)
    }

    func testCompletingTheLastUpcomingRowWithImmediateLoggingLeavesNoEmptyHeader() throws {
        let r = try review()
        try r.store.setLogMode(.immediate)
        let c = controller(r.store, .area(r.area), delay: .milliseconds(60))
        c.toggleStatus([r.next], cancel: false)
        XCTAssertTrue(c.isLeavingForTesting(r.next))
        // N7：分组只剩离开的那一行时，标题留在它上面，到时间一起走。
        XCTAssertEqual(outline(c), ["weekly", "#计划", "[3月18日] weekly", "#某天", "年度回顾", "~隐藏以后的项"])
        try RunLoopWait.until("the repeating row and its date header leave together") {
            !c.isLeavingForTesting(r.next) && !self.outline(c).contains("[3月18日] weekly")
        }
        XCTAssertEqual(outline(c), ["weekly", "#某天", "年度回顾", "~隐藏以后的项"])
    }

    /// ⌘N 在计划、某天组里时：新任务没有日期，放在现在的项的最后（不然存下来后会从计划组跳上去）。
    func testANewToDoFromAScheduledRowGoesToTheEndOfTheCurrentPart() throws {
        let r = try review()
        let c = controller(r.store, .area(r.area))
        c.selectIDs([r.next])
        XCTAssertTrue(c.perform(commandID: "todo.create"))
        let rows = c.modelForTesting.rows
        let pending = try XCTUnwrap(rows.firstIndex { TaskListModel.isPendingID($0.id) })
        XCTAssertEqual(rows[pending].section, .plain)
        XCTAssertEqual(rows[pending + 1].section, .upcoming, "right above the Upcoming header: \(outline(c))")
        XCTAssertEqual(rows[pending + 1].kind, .header)
    }

    func testANewToDoInAnAreaWithOnlyLaterItemsStartsAboveUpcoming() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("Review")
        _ = try store.createProject("weekly", area: area, when: .on(d.adding(days: 30), evening: false))
        let c = controller(store, .area(area))
        XCTAssertEqual(outline(c).first, "#计划")
        XCTAssertTrue(c.perform(commandID: "todo.create"))
        let first = try XCTUnwrap(c.modelForTesting.rows.first)
        XCTAssertTrue(TaskListModel.isPendingID(first.id), "\(outline(c))")
        XCTAssertEqual(first.section, .plain)
    }

    /// 项目页不分组（Things 的以后的项留在各自的分组标题下面）：开关照旧在第一个以后的项前面。
    func testProjectPagesAreUnchanged() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("p")
        let later = try store.create(title: "以后", notes: "", in: .project(p), after: nil)
        try store.setWhen([later], .on(d.adding(days: 3), evening: false))
        _ = try store.create(title: "现在", notes: "", in: .project(p), after: later)
        let c = controller(store, .project(p))
        XCTAssertEqual(outline(c), ["现在", "~隐藏以后的项", "[周一] 以后"])
    }
}
