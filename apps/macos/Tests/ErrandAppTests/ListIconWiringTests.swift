// I1：同一个列表在侧边栏、列表标题、移动弹窗、快速查找和菜单栏菜单里用同一个彩色图标（ListIcon）。
// 在真实视图上测，不需要屏幕。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandQuickFind
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
final class ListIconWiringTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private func window(_ store: CoreTaskStore) -> MainWindowController {
        MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                             dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                             defaults: scratchDefaults(), frameAutosaveName: nil)
    }

    private func icons(in view: NSView) -> [ListIconView] {
        ((view as? ListIconView).map { [$0] } ?? []) + view.subviews.flatMap { icons(in: $0) }
    }

    func testSidebarRowsShowTheirListIconAt16pt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("工作")
        let project = try store.createProject("发布", area: area)
        // 垃圾箱有东西才在侧边栏（N16）。
        try store.delete([try store.create(title: "旧", notes: "", in: .inbox, after: nil)])
        let main = window(store)
        let sidebar = main.sidebar
        _ = sidebar.view
        let table = sidebar.tableForTesting
        var seen: [ViewID: ListIconView] = [:]
        for (row, r) in sidebar.rowsForTesting.enumerated() {
            guard let item = r.item, let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) else { continue }
            let found = icons(in: cell).filter { !$0.isHidden }
            if case .project = item.view {
                XCTAssertTrue(found.isEmpty, "projects keep the progress pie")
                continue
            }
            XCTAssertEqual(found.count, 1, "\(item.view)")
            seen[item.view] = found.first
        }
        for view in ViewID.system + [.area(area)] {
            let icon = try XCTUnwrap(seen[view], "\(view)")
            XCTAssertEqual(icon.icon, ListIcon(view), "\(view)")
            XCTAssertEqual(icon.side, ListIcon.sidebarSize)
        }
        XCTAssertEqual(sidebar.items.first { $0.view == .project(project) }?.icon, .project)
    }

    func testTheListTitleShowsTheBigIconNextToTheName() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("家庭")
        let project = try store.createProject("罗马度假", area: area)
        let main = window(store)
        _ = main.window
        let expectations: [(ViewID, String, ListIcon?)] = [
            (.today, "今天", .today), (.upcoming, "计划", .upcoming), (.anytime, "随时", .anytime),
            (.inbox, "收件箱", .inbox), (.logbook, "日志", .logbook), (.area(area), "家庭", .area),
            (.project(project), "罗马度假", .project),
            (.tomorrow, "明天", .tomorrow), (.day(d.adding(days: 3)), "12月21日 周一", .day), (.notes, "笔记", .notes),
            (.repeating, "重复任务", .repeating), (.deadlines, "有截止日期", .deadlines),
            (.allProjects, "所有项目", .allProjects), (.loggedProjects, "已归档项目", .loggedProjects),
        ]
        for (view, title, icon) in expectations {
            main.show(view)
            XCTAssertEqual(main.titleView.label.stringValue, title, "\(view)")
            XCTAssertEqual(main.titleView.icon.icon, icon, "\(view)")
            if case .project = view {} else { XCTAssertFalse(main.titleView.icon.isHidden, "\(view)") }
            XCTAssertTrue(main.titleView.repeatIcon.isHidden, "\(view): only for a repeating project")
            XCTAssertEqual(main.titleView.icon.side, ListIcon.titleSize)
            XCTAssertEqual(main.titleView.label.font, Theme.Font.title)
        }
    }

    func testMoveRowsShowTheDestinationIcon() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("工作")
        _ = try store.createProject("发布", area: area)
        let move = QuickMoveController(snapshot: try store.sidebar(), ids: ["x"]) { _, _ in }
        _ = move.view
        let table = move.listForTesting
        let shown = (0..<table.numberOfRows).map { row in
            icons(in: table.view(atColumn: 0, row: row, makeIfNecessary: true)!).first?.icon
        }
        XCTAssertEqual(shown, [.inbox, .area, .project])
    }

    func testQuickFindListRowsShowTheirIcons() throws {
        let controller = QuickFindController(localizer: Localizer(languages: ["zh-Hans"]), search: { _ in [] })
        controller.open(typing: nil)
        let panel = QuickFindPanelController(controller: controller, localizer: Localizer(languages: ["zh-Hans"]))
        _ = panel.view
        panel.viewDidAppear()
        let table = panel.tableForTesting
        var shown: [ListIcon] = []
        for row in 0..<table.numberOfRows {
            if let icon = icons(in: table.view(atColumn: 0, row: row, makeIfNecessary: true)!).first?.icon { shown.append(icon) }
        }
        XCTAssertEqual(shown, [.inbox, .today, .upcoming, .anytime, .someday, .logbook, .trash,
                               .tomorrow, .deadlines, .repeating, .allProjects, .loggedProjects, .notes,
                               // N65：外部源的三页也各有自己的图标（设置页那几栏同族）。
                               .jira, .teams, .calendar],
                       "every list has its icon (N34: the quick jumps too, as in Things)")
        panel.viewWillDisappear()
    }

    func testTheStatusMenuTodayLineHasTheStar() throws {
        let c = StatusMenuController(store: try CoreTaskStore.inMemory(today: d), localizer: Localizer(languages: ["zh-Hans"]))
        let today = try XCTUnwrap(c.menu.items.first { $0.identifier?.rawValue == "status.today" })
        XCTAssertEqual(ListIcon.icon(of: today.image), .today)
        XCTAssertEqual(today.image?.size, NSSize(width: ListIcon.sidebarSize, height: ListIcon.sidebarSize))
        c.stop()
    }
}
