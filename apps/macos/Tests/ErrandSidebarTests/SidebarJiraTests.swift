// N65（用户拍板，取代 N51 的侧边栏入口）：**外部源不在侧边栏放图标**。Jira 那一组去掉了，
// Teams／日历也没有侧边栏条目；三页的入口都在快速查找里（QuickFindExternalPagesTests）。
// 侧边栏从此只由核心快照驱动：没有任何应用层的开关输入，拨动 Jira 偏好一行也不会变
// （端到端那一条在 ErrandAppTests.ExternalPagesWiringTests）。

import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandSidebar

@MainActor
final class SidebarJiraTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 29)

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private struct Fixture {
        let store: CoreTaskStore
        let snapshot: SidebarSnapshot
        let area: String
        let project: String
        let inbox: TaskID
    }

    private func fixture() throws -> Fixture {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("工作")
        let project = try store.createProject("发布 1.0", area: area)
        let inbox = try store.create(title: "买牛奶", notes: "", in: .inbox, after: nil)
        return Fixture(store: store, snapshot: try store.sidebar(), area: area, project: project, inbox: inbox)
    }

    private func model(_ f: Fixture) -> SidebarModel {
        SidebarModel(snapshot: f.snapshot, collapse: SidebarCollapseState(defaults: scratchDefaults()), today: d)
    }

    /// Jira 既没有项也没有行（N51 的「启用后才显示」整条去掉了）。
    func testJiraHasNeitherItemNorRow() throws {
        let m = try model(fixture())
        XCTAssertFalse(m.items.contains { $0.view == .jira })
        XCTAssertFalse(m.rows.contains { $0.shape == .item(.jira) })
        XCTAssertFalse(m.items.contains { $0.title == "Jira" })
        XCTAssertFalse(m.items.contains { $0.icon == .jira })
    }

    /// Teams／日历也一样：侧边栏里没有它们。
    func testTheOtherExternalPagesHaveNoRowsEither() throws {
        let m = try model(fixture())
        for view in [ViewID.teams, .calendar] {
            XCTAssertFalse(m.items.contains { $0.view == view }, "\(view)")
            XCTAssertFalse(m.rows.contains { $0.shape == .item(view) }, "\(view)")
        }
    }

    /// 固定的那部分就是七个系统视图，没有第四组（垃圾箱有东西时才出现，N16）。
    func testTheFixedGroupsAreOnlyTheSystemViews() throws {
        let f = try fixture()
        let loose = try f.store.createProject("杂事", area: nil)
        try f.store.delete([f.inbox])
        let snap = try f.store.sidebar()
        XCTAssertGreaterThan(snap.trashCount, 0, "垃圾箱里有东西才显示它")
        let m = SidebarModel(snapshot: snap, collapse: SidebarCollapseState(defaults: scratchDefaults()), today: d)
        XCTAssertEqual(m.items.map(\.view),
                       [.inbox, .today, .upcoming, .anytime, .someday, .logbook, .trash,
                        .project(loose), .area(f.area), .project(f.project)])
    }

    /// 自己的列表紧接在横线后面：Jira 那一组连它前后的空行一起没了。
    func testOwnListsComeRightAfterTheSeparator() throws {
        let f = try fixture()
        let m = model(f)
        let separator = try XCTUnwrap(m.rows.firstIndex { $0.shape == .separator })
        // 横线前面是最后一个固定组（日志；垃圾箱空着不显示），不是空行＋Jira。
        XCTAssertEqual(m.rows[separator - 1].shape, .item(.logbook))
        // 横线后面紧接着第一个自己的列表（没有不属于领域的项目时就是第一个领域）。
        XCTAssertEqual(m.rows[separator + 1].shape, .item(.area(f.area)))
        XCTAssertEqual(m.rows.filter { $0.shape == .separator }.count, 1)
        XCTAssertEqual(m.rows.count, 6 + 2 + 1 + 2, "六个系统行 ＋ 两个组间空行 ＋ 横线 ＋ 领域和项目")
    }

    /// 表格的行和模型一致；选中 Jira 什么也选不到（它不是一行）。
    func testTheTableMatchesTheModelAndJiraSelectsNothing() throws {
        let f = try fixture()
        let sidebar = SidebarController(store: f.store, defaults: scratchDefaults())
        defer { sidebar.detach() }
        _ = sidebar.view
        let table = sidebar.tableForTesting
        XCTAssertEqual(table.numberOfRows, sidebar.rowsForTesting.count)
        sidebar.select(.inbox)
        XCTAssertEqual(table.selectedRow, sidebar.rowsForTesting.firstIndex { $0.shape == .item(.inbox) })
        sidebar.select(.jira)
        XCTAssertEqual(sidebar.selectedView, .jira)
        XCTAssertEqual(table.selectedRow, -1, "不在侧边栏里的列表哪一行都不选中（N34 同一条）")
    }

    /// 两个侧边栏（M2）行一样；关掉一个不影响另一个。
    func testTwoSidebarsHaveTheSameRowsAndDetachingOneKeepsTheOther() throws {
        let f = try fixture()
        let first = SidebarController(store: f.store, defaults: scratchDefaults())
        let second = SidebarController(store: f.store, defaults: scratchDefaults())
        XCTAssertEqual(first.items.map(\.view), second.items.map(\.view))
        first.detach()
        _ = try f.store.create(title: "又一条", notes: "", in: .inbox, after: f.inbox)
        XCTAssertEqual(second.items.first?.count, 2, "另一个窗口还在跟着核心变")
        XCTAssertEqual(first.items.first?.count, 1, "退订的那个不再跟着变")
        second.detach()
    }

    /// 退订以后不再跟着核心变（原来这条钉的是 Jira 订阅，现在只剩核心这一条）。
    func testDetachingStopsFollowingTheStore() throws {
        let f = try fixture()
        let sidebar = SidebarController(store: f.store, defaults: scratchDefaults())
        XCTAssertEqual(sidebar.items.first?.count, 1)
        sidebar.detach()
        _ = try f.store.create(title: "再一条", notes: "", in: .inbox, after: f.inbox)
        XCTAssertEqual(sidebar.items.first?.count, 1)
    }

    /// 核心的变更照旧重建侧边栏（去掉 Jira 输入没把这条路弄坏）。
    func testCoreChangesStillRebuildTheSidebar() throws {
        let f = try fixture()
        let sidebar = SidebarController(store: f.store, defaults: scratchDefaults())
        defer { sidebar.detach() }
        XCTAssertEqual(sidebar.items.first { $0.view == .project(f.project) }?.progress, 0)
        let id = try f.store.create(title: "项目里的活", notes: "", in: .project(f.project), after: nil)
        try f.store.setStatus([id], .completed)
        XCTAssertEqual(sidebar.items.first { $0.view == .project(f.project) }?.progress, 1)
        XCTAssertEqual(sidebar.items.first?.count, 1, "收件箱的数没动")
    }

    /// 三个外部页都不是拖放目标：任务拖不到它们上面（只读）。
    func testJiraIsNotADropTarget() throws {
        let f = try fixture()
        let m = model(f)
        XCTAssertNil(m.destination(for: .jira))
        XCTAssertNil(m.destination(for: .teams))
        XCTAssertNil(m.destination(for: .calendar))
        // 系统列表之间放不下项目（外部页连行都没有，更谈不上放在它上面）。
        XCTAssertNil(m.insertion(of: .project(f.project), above: 0))
        XCTAssertNil(m.insertion(of: .area(f.area), above: 1))
    }

    /// ⌘1…⌘7 还是那七个（外部页没有快捷键）。
    func testTheShortcutsStillCoverOnlyTheSevenSystemViews() {
        XCTAssertEqual((1...7).compactMap { SidebarModel.view(forShortcut: "\($0)") }, ViewID.system)
        XCTAssertNil(SidebarModel.view(forShortcut: "8"))
        XCTAssertNil(SidebarModel.view(forShortcut: "0"))
    }
}