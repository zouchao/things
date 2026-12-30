// K4：领域照 Things（article 6037627「Split Up Areas」、2803581「Using Tags」）。
// - 领域标题后面的 ···：标签…（和项目一样走标签编辑器），没有完成 / 取消；标题旁显示领域的标签。
// - 领域的标签由里面的任务继承：今天的标签筛选条出现这个标签，筛选后只剩这个领域的任务；行上不画继承来的胶囊。
// - 设置 → 常规「在今天列表中分组」：今天按领域、项目分组（立方体 / 饼 + 粗体名字 + ›），行上不再有灰字；点标题打开那个列表。
// - 文件 → 新建领域在菜单里，没有快捷键（Things 的快捷键表里也没有）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class AreasThingsTests: XCTestCase {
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
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        mains.append(main)
        return main
    }

    /// 摄影社领域、它的项目学生展览，今天里还有一个不属于任何列表的任务。
    private func club() throws -> (CoreTaskStore, area: String, project: String, tag: String) {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.createArea("摄影社")
        let p = try store.createProject("学生展览", area: a)
        _ = try store.create(title: "倒垃圾", notes: "", in: .today, after: nil)
        let venue = try store.create(title: "订场地", notes: "", in: .area(a), after: nil)
        let caption = try store.create(title: "写照片说明", notes: "", in: .project(p), after: nil)
        try store.setWhen([venue, caption], .on(d, evening: false))
        let tag = try store.createTag("社团")
        return (store, a, p, tag)
    }

    private func titles(_ main: MainWindowController) -> [String] {
        main.list.modelForTesting.rows.filter { $0.kind == .task }.map(\.title)
    }

    // MARK: 领域菜单与标签

    func testTheAreaTitleHasAMoreMenuWithTagsButNoComplete() throws {
        let (store, a, _, _) = try club()
        let main = window(store)
        main.show(.area(a))
        XCTAssertFalse(main.titleView.more.isHidden, "··· next to the area title like a project")
        let items = try XCTUnwrap(main.areaMenu(from: main.titleView.more)).items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertTrue(items.contains("标签…"), "\(items)")
        XCTAssertFalse(items.contains { $0.contains("完成") || $0.contains("取消") }, "areas are ongoing: \(items)")
    }

    func testTaggingAnAreaShowsTheTagsByTheTitle() throws {
        let (store, a, _, tag) = try club()
        let main = window(store)
        main.show(.area(a))
        try store.editTags([a], add: [tag], remove: [])
        main.refreshHeader()
        // N15：标签在标题下面单独一行（胶囊），不再是标题后面的灰字。
        XCTAssertEqual(main.headerFields.tagRow.titles, ["社团"])
        XCTAssertFalse(main.headerFields.tagRow.isHidden)
        main.show(.anytime)
        XCTAssertTrue(main.headerFields.tagRow.isHidden, "only areas and projects show their tags")
    }

    func testTodayFiltersByATagInheritedFromTheArea() throws {
        let (store, a, _, tag) = try club()
        try store.editTags([a], add: [tag], remove: [])
        let main = window(store)
        main.show(.today)
        XCTAssertEqual(main.list.header.tags.map(\.id), [tag], "the inherited tag is in the filter bar")
        main.list.setTagFilter(tag)
        XCTAssertEqual(titles(main), ["订场地", "写照片说明"])
        XCTAssertTrue(main.list.modelForTesting.rows.allSatisfy { $0.tagTitles.isEmpty },
                      "inherited tags are not drawn as pills (Things)")
    }

    // MARK: 今天分组

    func testGroupedTodayShowsAHeaderPerAreaAndProject() throws {
        let (store, a, p, _) = try club()
        try store.setGroupToday(true)
        let main = window(store)
        main.show(.today)
        let rows = main.list.modelForTesting.rows
        XCTAssertEqual(rows.map(\.title), ["倒垃圾", "摄影社", "订场地", "学生展览", "写照片说明"])
        XCTAssertEqual(rows[1].section, .container(.area, id: a, title: "摄影社"))
        XCTAssertEqual(rows[3].section, .container(.project, id: p, title: "学生展览"))
        XCTAssertTrue(rows.allSatisfy { $0.containerTitle == nil }, "no grey subtitle under the rows")
        // 标题（L3，Mac 的 today-grouped-mac.png）：图标 + 粗体名字，没有 ›（› 是 iOS 的样子）；字和间距跟别的分组标题一样（N38）。
        let cell = try XCTUnwrap(main.list.tableView(main.list.tableForTesting, viewFor: nil, row: 1) as? SectionHeaderView)
        XCTAssertEqual(cell.style, .openable(.area, "摄影社"))
        XCTAssertEqual(cell.label.font, Theme.Font.heading)
        XCTAssertEqual(cell.subviews.compactMap { $0 as? NSImageView }, [cell.icon], "no › after the name")
        XCTAssertEqual(main.list.modelForTesting.height(ofRowAt: 1), TaskListModel.headerHeight + TaskListModel.headerGap)
        // 点标题打开那个列表。
        main.list.openHeader(at: 3)
        XCTAssertEqual(main.currentView, .project(p))
    }

    /// K3 的内容区颜色也用在分组的今天（today-grouped-ios.jpg）：领域是绿色立方体，项目是蓝色的真实进度饼（含今晚的组）。
    func testGroupedTodayHeadersUseTheContentColoursAndRealPies() throws {
        let (store, _, p, _) = try club()
        let done = try store.create(title: "选照片", notes: "", in: .project(p), after: nil)
        try store.setStatus([done], .completed)
        let night = try store.create(title: "洗照片", notes: "", in: .project(p), after: nil)
        try store.setWhen([night], .on(d, evening: true))
        try store.setGroupToday(true)
        let main = window(store)
        main.show(.today)
        let rows = main.list.modelForTesting.rows
        let table = main.list.tableForTesting
        func header(_ i: Int) throws -> SectionHeaderView {
            try XCTUnwrap(main.list.tableView(table, viewFor: nil, row: i) as? SectionHeaderView)
        }
        let areaRow = try XCTUnwrap(rows.firstIndex { $0.kind == .header && $0.title == "摄影社" })
        let area = try header(areaRow)
        XCTAssertFalse(area.icon.isHidden)
        XCTAssertEqual(area.icon.contentTintColor, ListIcon.area.color(in: .content), "green cube")
        let projectRows = rows.indices.filter { rows[$0].kind == .header && rows[$0].title == "学生展览" }
        XCTAssertEqual(projectRows.count, 2, "day and evening groups")
        for i in projectRows {
            let cell = try header(i)
            XCTAssertFalse(cell.pie.isHidden, "a real pie, not the grey symbol")
            XCTAssertEqual(cell.pie.color, Theme.projectContent)
            // 1 已完成、2 未完成（写照片说明、洗照片）。
            XCTAssertEqual(cell.pie.fraction, 1.0 / 3, accuracy: 0.001)
        }
    }

    func testDraggingInsideATodayGroupReordersToday() throws {
        let (store, a, _, _) = try club()
        let second = try store.create(title: "印海报", notes: "", in: .area(a), after: nil)
        try store.setWhen([second], .on(d, evening: false))
        try store.setGroupToday(true)
        let main = window(store)
        main.show(.today)
        XCTAssertEqual(titles(main), ["倒垃圾", "订场地", "印海报", "写照片说明"])
        main.list.selectIDs([second])
        main.list.nudgeSelection(by: -1)
        XCTAssertEqual(titles(main), ["倒垃圾", "印海报", "订场地", "写照片说明"])
        XCTAssertEqual(try store.query(.today).sections[1].rows.map(\.title), ["印海报", "订场地"], "saved in the core")
    }

    func testTheSettingIsInGeneral() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = SettingsWindowController(store: store, paths: AppPaths(directory: dir), localizer: Localizer(languages: ["zh-Hans"]),
                                                secrets: InMemorySecretStore())
        XCTAssertEqual(settings.groupToday.title, "在今天列表中分组待办事项")
        XCTAssertEqual(settings.groupToday.state, .off)
        settings.groupToday.state = .on
        settings.groupTodayChanged()
        XCTAssertTrue(try store.groupToday())
    }

    // MARK: 新建领域

    func testNewAreaIsInTheFileMenuWithoutAShortcut() throws {
        XCTAssertNil(MacKeymap.standard.binding(for: "area.create"), "Things has no shortcut for New Area")
        XCTAssertEqual(CommandCatalog.shared["area.create"]?.group, "create", "in File (the create group)")
        let menu = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: ["zh-Hans"]))
            .buildMainMenu(appName: "Errand")
        let file = try XCTUnwrap(menu.items.first { $0.title == "文件" }?.submenu)
        XCTAssertTrue(file.items.contains { $0.title == "新建领域" }, "\(file.items.map(\.title))")
    }
}
