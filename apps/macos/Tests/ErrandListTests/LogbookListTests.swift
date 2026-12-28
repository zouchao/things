// N34c：日志照 Things（logbook-mac-*.png）分组：今天、昨天，再往前一个月一组；普通的粗体小标题。
// 行：蓝字的完成日期（不是灰色块），标题是正文色、不划线，只有取消的划线；项目、领域名和标题对齐。
// 「已归档项目」的行一样。真实核心 + 真实 NSTableView，不需要屏幕。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class LogbookListTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func immediate() throws -> CoreTaskStore {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.immediate)
        return store
    }

    /// 在 `day` 那天完成（或取消）一个新任务。
    @discardableResult
    private func close(_ title: String, _ day: LocalDay, _ store: CoreTaskStore, _ status: TaskStatus = .completed,
                       in place: ViewID = .anytime) throws -> TaskID {
        try store.setToday(day)
        let id = try store.create(title: title, notes: "", in: place, after: nil)
        try store.setStatus([id], status)
        return id
    }

    private var window: NSWindow?

    override func tearDown() {
        window = nil
        super.tearDown()
    }

    private func controller(_ store: TaskStore, _ view: ViewID = .logbook) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        // 放进窗口（不显示）：不在窗口里时文字框量不出宽度。
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 800), styleMask: [.titled], backing: .buffered, defer: true)
        window?.isReleasedWhenClosed = false
        window?.contentView = c.view
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 800)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    private func outline(_ c: TaskListController) -> [String] {
        c.modelForTesting.rows.map { $0.kind == .header ? "#\($0.title)" : $0.title }
    }

    private func cell(_ c: TaskListController, _ id: String) throws -> TaskCellView {
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == id }, "row \(id)")
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        cell.frame.size = NSSize(width: 600, height: c.tableForTesting.rect(ofRow: row).height)
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    private func attribute(_ key: NSAttributedString.Key, _ cell: TaskCellView) -> Any? {
        cell.titleLabel.attributedStringValue.attribute(key, at: 0, effectiveRange: nil)
    }

    private func visible(_ view: NSView) -> Bool { !view.isHiddenOrHasHiddenAncestor && view.alphaValue > 0 }

    // MARK: 分组

    private func library(_ store: CoreTaskStore) throws {
        for (title, day) in [("年终总结", LocalDay(year: 2025, month: 12, day: 31)), ("交季度税", LocalDay(year: 2026, month: 10, day: 9)),
                             ("寄明信片", LocalDay(year: 2026, month: 12, day: 2)), ("修自行车", d.adding(days: -1)), ("买牛奶", d)] {
            try close(title, day, store)
        }
    }

    func testTodayYesterdayAndThenMonths() throws {
        let store = try immediate()
        try library(store)
        XCTAssertEqual(outline(controller(store)),
                       ["#今天", "买牛奶", "#昨天", "修自行车", "#12月", "寄明信片", "#10月", "交季度税", "#2025年12月", "年终总结"])
        L10n.current = Localizer(languages: ["en"])
        XCTAssertEqual(outline(controller(store)).filter { $0.hasPrefix("#") },
                       ["#Today", "#Yesterday", "#December", "#October", "#December 2025"])
    }

    func testEveryTitleIsPlainAndEquallyTallAndSpokenAsWritten() throws {
        L10n.current = Localizer(languages: ["en"])
        let store = try immediate()
        try library(store)
        let c = controller(store)
        var heights: [CGFloat] = []
        for (n, row) in c.modelForTesting.rows.enumerated() where row.kind == .header {
            let header = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: n, makeIfNecessary: true) as? SectionHeaderView)
            guard case .plain = header.style else { return XCTFail("\(row.title) is \(header.style)") }
            XCTAssertEqual(header.accessibilityLabel(), L10n.format("section.spoken_pair", row.title, L10n.format("section.count", 1)))
            if n > 0 { heights.append(c.modelForTesting.height(ofRowAt: n)) }
        }
        XCTAssertEqual(Set(heights).count, 1, "\(heights)")
    }

    /// 开着日志过零点：今天 → 昨天 → 月份。任务早就入了日志，跨日的通知里没有它。
    func testTheOpenLogbookFollowsMidnight() throws {
        let store = try immediate()
        try store.notify(.launch)
        try close("买牛奶", d, store)
        let c = controller(store)
        XCTAssertEqual(outline(c), ["#今天", "买牛奶"])
        try store.setToday(d.adding(days: 1))
        try store.notify(.tick)
        XCTAssertEqual(outline(c), ["#昨天", "买牛奶"])
        try store.setToday(d.adding(days: 2))
        try store.notify(.tick)
        XCTAssertEqual(outline(c), ["#12月", "买牛奶"])
    }

    func testATagFilterLeavesNoEmptySection() throws {
        let store = try immediate()
        try library(store)
        let tagged = try close("寄包裹", LocalDay(year: 2026, month: 11, day: 5), store)
        try store.setToday(d)
        let tag = try store.createTag("跑腿", on: [tagged])
        let page = try store.page(.logbook, filter: ListFilter(tags: [tag]))
        XCTAssertEqual(page.result.sections.map(\.kind), [.month(LocalDay(year: 2026, month: 11, day: 1))])
        XCTAssertEqual(page.result.rows.map(\.id), [tagged])
    }

    // MARK: 行

    func testTheClosingDateIsTodayAMonthDayOrHasTheYear() {
        func date(_ day: LocalDay) -> String { RowFormat.closedDate(day, today: d) }
        XCTAssertEqual([date(d), date(d.adding(days: -1)), date(LocalDay(year: 2026, month: 1, day: 1)), date(LocalDay(year: 2025, month: 12, day: 31))],
                       ["今天", "12月17日", "1月1日", "2025年12月31日"])
        L10n.current = Localizer(languages: ["en"])
        XCTAssertEqual([date(d), date(d.adding(days: -1)), date(LocalDay(year: 2026, month: 1, day: 1)), date(LocalDay(year: 2025, month: 12, day: 31))],
                       ["today", "Dec 17", "Jan 1", "Dec 31, 2025"])
    }

    func testTheDateIsBlueTextAndTheTitleIsNotStruck() throws {
        let store = try immediate()
        let work = try store.createArea("工作")
        let id = try close("交季度税", LocalDay(year: 2026, month: 10, day: 9), store, in: .area(work))
        let dropped = try close("学织毛衣", LocalDay(year: 2026, month: 10, day: 9), store, .canceled)
        let plain = try close("寄明信片", LocalDay(year: 2026, month: 10, day: 9), store)
        try store.setToday(d)
        let c = controller(store)
        let row = try cell(c, id)
        XCTAssertTrue(visible(row.closedDateLabel))
        XCTAssertEqual(row.closedDateLabel.stringValue, "10月9日")
        XCTAssertEqual(row.closedDateLabel.textColor, Theme.accent, "the colour of the ticked box")
        XCTAssertFalse(visible(row.dateChip), "no grey chip")
        XCTAssertNil(attribute(.strikethroughStyle, row))
        XCTAssertEqual(attribute(.foregroundColor, row) as? NSColor, Theme.fg)
        XCTAssertTrue(row.accessibilityLabel()?.hasPrefix("10月9日") ?? false, "VoiceOver reads the date first")
        // 只有取消的划线（Things：「Canceled to-dos now show strikethrough, as on the Mac」）。
        XCTAssertEqual(attribute(.strikethroughStyle, try cell(c, dropped)) as? Int, NSUnderlineStyle.single.rawValue)

        // 日期、标题、领域名的位置：领域名在标题下面，和标题对齐（Things）；没有所属的行标题在同一列。
        func x(_ v: NSView, _ cell: TaskCellView) -> CGFloat { v.convert(v.bounds, to: cell).minX }
        XCTAssertTrue(visible(row.containerLabel))
        XCTAssertEqual(x(row.containerLabel, row), x(row.titleLabel, row), accuracy: 0.5)
        XCTAssertGreaterThan(x(row.titleLabel, row), row.closedDateLabel.convert(row.closedDateLabel.bounds, to: row).maxX)
        let other = try cell(c, plain)
        XCTAssertEqual(x(other.titleLabel, other), x(row.titleLabel, row), accuracy: 0.5)
        XCTAssertGreaterThan(row.closedDateLabel.frame.width, 30)
    }

    func testAReusedRowGoesBackToItsNormalLook() throws {
        let store = try immediate()
        let work = try store.createArea("工作")
        let id = try close("交季度税", d, store, in: .area(work))
        let row = try cell(controller(store), id)
        try store.setStatus([id], .open)
        let task = try store.task(id)
        row.configure(TaskListModel.Row(task, view: .tag("x"), today: d), task: task, expanded: false, draft: nil, today: d)
        row.layoutSubtreeIfNeeded()
        XCTAssertFalse(visible(row.closedDateLabel))
        XCTAssertEqual(row.containerLabel.frame.minX, row.titleLabel.frame.minX, accuracy: 0.5)
        XCTAssertTrue(row.leadingIcons.isHidden)
    }

    func testLoggedProjectsHaveTheSameRows() throws {
        let store = try immediate()
        let work = try store.createArea("工作")
        try store.setToday(LocalDay(year: 2025, month: 12, day: 31))
        let id = try store.createProject("年终总结", area: work)
        try store.setStatus([id], .completed)
        try store.setToday(d)
        let row = try cell(controller(store, .loggedProjects), id)
        XCTAssertEqual(row.closedDateLabel.stringValue, "2025年12月31日")
        XCTAssertFalse(visible(row.dateChip))
        XCTAssertNil(attribute(.strikethroughStyle, row))
        XCTAssertEqual(attribute(.foregroundColor, row) as? NSColor, Theme.fg)
        XCTAssertTrue((attribute(.font, row) as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) ?? false)
    }

    /// 项目页里已归档的项（project-completed-mac-dark.png）：同样是蓝字日期、不划线，标题是灰的。
    /// 打开的项目折在「显示已归档的项」后面，完成了的项目直接列出来；完成了还没归档的照旧划线。
    func testLoggedItemsInAProjectAreGreyWithTheBlueDate() throws {
        let store = try immediate()
        let p = try store.createProject("Go 夜读")
        let id = try close("确定分享时间", d, store, in: .project(p))
        let c = controller(store, .project(p))
        c.toggle(try XCTUnwrap(c.modelForTesting.rows.first { $0.kind == .toggle }))
        func check(_ row: TaskCellView, _ place: String) {
            XCTAssertEqual(row.closedDateLabel.stringValue, "今天", place)
            XCTAssertTrue(visible(row.closedDateLabel), place)
            XCTAssertNil(attribute(.strikethroughStyle, row), place)
            XCTAssertEqual(attribute(.foregroundColor, row) as? NSColor, Theme.textCompleted, place)
        }
        check(try cell(c, id), "open project")

        try store.setLogMode(.manual)
        let waiting = try close("写提纲", d, store, in: .project(p))
        c.show(.project(p))
        let pending = try cell(c, waiting)
        XCTAssertFalse(visible(pending.closedDateLabel), "not logged yet")
        XCTAssertNotNil(attribute(.strikethroughStyle, pending))

        try store.setStatus([p], .completed)
        try store.archiveCompleted()
        c.show(.project(p))
        check(try cell(c, id), "closed project")
        check(try cell(c, waiting), "closed project")
    }

    /// 以后某天开始的任务提前做完：归档前照旧是灰色的开始日，归档后只有蓝字的完成日。
    func testAnEarlyFinisherHasOneDateInFront() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.manual)
        let p = try store.createProject("准备演示")
        let id = try store.create(title: "打印讲义", notes: "", in: .project(p), after: nil)
        try store.setWhen([id], .on(d.adding(days: 3), evening: false))
        try store.setStatus([id], .completed)
        func dates(_ view: ViewID) throws -> [String?] {
            let row = try XCTUnwrap(TaskListModel(result: try store.query(view), today: d).taskRows.first { $0.id == id }
                ?? TaskListModel.Row(try store.task(id), view: view, today: d))
            return [row.dateChip, row.closedDate]
        }
        XCTAssertEqual(try dates(.project(p)), ["周一", nil])
        try store.archiveCompleted()
        XCTAssertEqual(try dates(.project(p)), [nil, "今天"])
        XCTAssertEqual(try dates(.logbook), [nil, "今天"])
    }

    /// 垃圾箱没变：没有日期，完成了的划线。
    func testTheTrashLooksAsBefore() throws {
        let store = try immediate()
        let id = try close("旧的", d, store)
        try store.delete([id])
        let row = try cell(controller(store, .trash), id)
        XCTAssertFalse(visible(row.closedDateLabel))
        XCTAssertNotNil(attribute(.strikethroughStyle, row))
    }
}
