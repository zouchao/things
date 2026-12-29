// L3：Things 列表里的「显示 / 隐藏」开关都是列表里的一行灰字，就地展开或收起（someday-dashed-mac-dark.png 的
// 「Hide items from active projects」、project-completed-mac-dark.png 的「Hide logged items」、all-projects-mac.jpg
// 的「Show 4 later projects」、list-anytime.jpg 的「Show 18 more」，⇧⌘E 是「Show/Hide later items」）。
// 真实核心 + 真实 NSTableView，不需要屏幕。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class ListTogglesTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func controller(_ store: TaskStore, _ view: ViewID) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 800)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    /// #标题 是分组标题，~ 是开关那一行，… 是「显示另外 N 项」。
    private func outline(_ c: TaskListController) -> [String] {
        c.modelForTesting.rows.map {
            switch $0.kind {
            case .header: "#\($0.title)"
            case .more: "…\($0.title)"
            case .toggle: "~\($0.title)"
            case .logNow: "[\($0.title)]"
            case .event: "@\($0.title)"
            case .notice: "!\($0.title)"
            case .jira: "J\($0.title)"
            case .task: $0.title
            }
        }
    }

    private func press(_ c: TaskListController, _ title: String) throws {
        let row = try XCTUnwrap(c.modelForTesting.rows.first { $0.kind == .toggle && $0.title == title }, title)
        c.toggle(row)
    }

    func testSomedayShowsItemsFromActiveProjectsUnderAToggleThatHidesThem() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let studying = try store.createArea("Studying")
        let reading = try store.createProject("reading list", area: studying)
        let book = try store.create(title: "Clean Architecture", notes: "", in: .project(reading), after: nil)
        try store.setWhen([book], .someday)
        let idea = try store.create(title: "试一下 Notion Boost", notes: "", in: .anytime, after: nil)
        try store.setWhen([idea], .someday)
        let c = controller(store, .someday)
        // Things 默认展开（3.7.4：「Someday items from active projects are now expanded by default」）。
        XCTAssertEqual(outline(c), ["试一下 Notion Boost", "~隐藏活动项目里的项", "#reading list", "Clean Architecture"])
        try press(c, "隐藏活动项目里的项")
        XCTAssertEqual(outline(c), ["试一下 Notion Boost", "~显示活动项目里的项"])
        // 展开状态保留（同一个 Things 版本：「the expansion state is now preserved」）。
        c.show(.anytime)
        c.show(.someday)
        XCTAssertEqual(outline(c), ["试一下 Notion Boost", "~显示活动项目里的项"])
    }

    func testAProjectEndsWithShowLoggedItemsThatUnfoldsInPlace() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.immediate)
        let p = try store.createProject("Go 夜读")
        _ = try store.create(title: "还没做", notes: "", in: .project(p), after: nil)
        let done = try store.create(title: "确定分享时间", notes: "", in: .project(p), after: nil)
        try store.setStatus([done], .completed)
        let c = controller(store, .project(p))
        XCTAssertEqual(outline(c), ["还没做", "~显示已归档的项"])
        try press(c, "显示已归档的项")
        XCTAssertEqual(outline(c), ["还没做", "~隐藏已归档的项", "确定分享时间"])
        let logged = try XCTUnwrap(c.modelForTesting.taskRows.last)
        XCTAssertEqual(logged.status, .completed)
        XCTAssertEqual(logged.closedDate, "今天", "logged rows show their closing day in front, like Things' blue \"today\"")
        try press(c, "隐藏已归档的项")
        XCTAssertEqual(outline(c), ["还没做", "~显示已归档的项"])
    }

    /// 一套规则两种显示（L2 + L3）：打开的项目折在「显示已归档的项」后面；已完成的项目（project-completed-mac-dark.png）
    /// 直接列出打勾的任务，没有这一行。
    func testAClosedProjectListsItsLoggedToDosTickedWithoutTheToggle() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.immediate)
        let p = try store.createProject("Go 夜读")
        let a = try store.create(title: "检查 b 站", notes: "", in: .project(p), after: nil)
        let b = try store.create(title: "确定分享时间", notes: "", in: .project(p), after: a)
        try store.setStatus([a], .completed)
        try store.setStatus([b], .completed)
        try store.setStatus([p], .completed)
        try store.archiveCompleted()
        let c = controller(store, .project(p))
        XCTAssertFalse(outline(c).contains { $0.hasPrefix("~") }, "\(outline(c))")
        XCTAssertEqual(Set(c.modelForTesting.taskRows.map(\.title)), ["检查 b 站", "确定分享时间"])
        XCTAssertTrue(c.modelForTesting.taskRows.allSatisfy { $0.status == .completed && $0.closedDate == "今天" })
    }

    func testLaterItemsAreBelowTheActiveOnesWithTheShiftCommandEToggleBetween() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("p")
        let later = try store.create(title: "以后", notes: "", in: .project(p), after: nil)
        try store.setWhen([later], .on(d.adding(days: 3), evening: false))
        _ = try store.create(title: "现在", notes: "", in: .project(p), after: later)
        let c = controller(store, .project(p))
        XCTAssertEqual(outline(c), ["现在", "~隐藏以后的项", "以后"])
        XCTAssertEqual(c.header.laterCount, 1)
        try press(c, "隐藏以后的项")
        XCTAssertTrue(try store.hideLater(), "⇧⌘E's preference: one for all projects and areas")
        XCTAssertEqual(outline(c), ["现在", "~显示以后的 1 项"])
        try press(c, "显示以后的 1 项")
        XCTAssertFalse(try store.hideLater())
        // 系统列表没有这一行。
        c.show(.anytime)
        XCTAssertFalse(outline(c).contains { $0.hasPrefix("~") })
    }

    func testTheToggleRowIsAGreyButton() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("p")
        let later = try store.create(title: "以后", notes: "", in: .project(p), after: nil)
        try store.setWhen([later], .someday)
        let c = controller(store, .project(p))
        let i = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.kind == .toggle })
        let cell = try XCTUnwrap(c.tableView(c.tableForTesting, viewFor: nil, row: i) as? ShowMoreView)
        XCTAssertEqual(cell.button.title, "隐藏以后的项")
        cell.button.performClick(nil)
        XCTAssertEqual(outline(c), ["~显示以后的 1 项"])
        XCTAssertFalse(c.tableView(c.tableForTesting, shouldSelectRow: 0), "the toggle row is not a to-do")
    }
}
