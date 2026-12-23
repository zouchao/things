// L3：某天的项目图标画虚线圈（someday-dashed-mac-dark.png、list-someday.jpg：「Create Photo Book」的饼是虚线），
// 和某天任务的虚线复选框一样。出现的地方：某天列表的项目行、所有项目里以后的项目、移动菜单里以后的项目、
// 打开这个项目时的标题。重复项目（L4 的蓝色循环箭头）不受影响。真实核心 + 真实视图，不需要屏幕。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class SomedayDashedPieTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var mains: [MainWindowController] = []

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        mains.forEach { $0.window?.orderOut(nil) }
        mains = []
        super.tearDown()
    }

    private func window(_ store: CoreTaskStore) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: UserDefaults(suiteName: "daybook.test.\(UUID())")!, frameAutosaveName: nil)
        mains.append(main)
        _ = main.window
        return main
    }

    /// 家庭：游泳（某天）、罗马度假（现在）、装修（下个月开始）。
    private func world() throws -> (CoreTaskStore, area: String, swim: String, rome: String, later: String) {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("家庭")
        let swim = try store.createProject("游泳", area: area)
        _ = try store.create(title: "买泳镜", notes: "", in: .project(swim), after: nil)
        try store.setWhen([swim], .someday)
        let rome = try store.createProject("罗马度假", area: area)
        let later = try store.createProject("装修", area: area)
        try store.setWhen([later], .on(d.adding(days: 30), evening: false))
        return (store, area, swim, rome, later)
    }

    private func pie(_ list: TaskListController, _ id: String) throws -> ProgressPie {
        let i = try XCTUnwrap(list.modelForTesting.rows.firstIndex { $0.id == id }, id)
        let cell = try XCTUnwrap(list.tableForTesting.view(atColumn: 0, row: i, makeIfNecessary: true) as? TaskCellView)
        return cell.projectPie
    }

    func testSomedayListProjectRowsHaveADashedPie() throws {
        let (store, _, swim, _, _) = try world()
        let main = window(store)
        main.show(.someday)
        XCTAssertTrue(try pie(main.list, swim).isDashed)
    }

    func testAllProjectsDrawsSomedayProjectsDashedAndScheduledOnesSolid() throws {
        let (store, _, swim, rome, later) = try world()
        let main = window(store)
        main.show(.allProjects)
        for case let row in main.list.modelForTesting.rows where row.kind == .more { main.list.showMore(row.section) }
        XCTAssertTrue(try pie(main.list, swim).isDashed)
        XCTAssertFalse(try pie(main.list, rome).isDashed)
        XCTAssertFalse(try pie(main.list, later).isDashed, "only Someday is dashed; a start date is not")
    }

    func testTheTitleOfAnOpenSomedayProjectIsDashed() throws {
        let (store, _, swim, rome, _) = try world()
        let main = window(store)
        main.show(.project(swim))
        XCTAssertTrue(main.titleView.pie.isDashed)
        main.show(.project(rome))
        XCTAssertFalse(main.titleView.pie.isDashed)
    }

    func testTheMoveMenuFoldsLaterProjectsAndDrawsSomedayOnesDashed() throws {
        let (store, area, swim, rome, later) = try world()
        var model = MoveMenuModel(snapshot: try store.sidebar())
        // Things（move-mac-basics-sheet.jpg）：领域里现在的项目都在，以后的折在「显示另外 N 个以后的项目」后面。
        XCTAssertEqual(model.titles.drop { $0 != "家庭" }.prefix(3), ["家庭", "罗马度假", "显示另外 2 个以后的项目"])
        let more = try XCTUnwrap(model.rows.firstIndex { if case .showMore(area, 2) = $0.kind { true } else { false } })
        model.highlight(more)
        XCTAssertNil(model.confirm(composing: false))
        let swimRow = try XCTUnwrap(model.rows.first { $0.target == .project(swim) })
        XCTAssertTrue(swimRow.isSomeday)
        XCTAssertFalse(try XCTUnwrap(model.rows.first { $0.target == .project(later) }).isSomeday)
        XCTAssertFalse(try XCTUnwrap(model.rows.first { $0.target == .project(rome) }).isSomeday)
        // 搜索也找得到以后的项目。
        model.setQuery("游泳", composing: false)
        XCTAssertEqual(model.rows.first?.target, .project(swim))
    }

    /// 图标的优先级（L2、L3、L4）：完成的勾 > 重复的循环箭头 > 某天的虚线饼 > 饼。
    func testIconPriorityIsCompletedThenRepeatThenSomedayThenPie() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let swim = try store.createProject("游泳")
        try store.setWhen([swim], .someday)
        try store.setStatus([swim], .completed)
        let main = window(store)
        main.show(.project(swim))
        XCTAssertTrue(main.titleView.pie.isClosed, "the completed check wins over the dashed ring")
        XCTAssertFalse(main.titleView.pie.isHidden)
        let r = try store.createProject("每周回顾")
        try store.setWhen([r], .someday)
        try store.setRepeat(r, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
        main.show(.project(r))
        XCTAssertTrue(main.titleView.pie.isHidden, "a repeating project shows the blue circle arrow, not a pie")
        XCTAssertFalse(main.titleView.repeatIcon.isHidden)
    }

    func testADashedPieDrawsAGappedRingAndKeepsItsProgress() {
        let pie = ProgressPie()
        pie.isDashed = true
        pie.fraction = 0.5
        XCTAssertEqual(ProgressPie.ringDash(dashed: true).count, 2, "a dash pattern")
        XCTAssertTrue(ProgressPie.ringDash(dashed: false).isEmpty, "a solid ring")
        XCTAssertEqual(pie.fraction, 0.5)
    }
}
