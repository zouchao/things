// N29：显示 › 前往（Things 的 View → Go To）。Things 写明了这些（文章 2803584、2785159 的提示）：默认列表 ⌘1…⌘6，
// 平时不在侧边栏里的「明天」「有截止日期」「重复」「所有项目」「已归档项目」也在这里（Things 没有键位），最后是 Errand 自己的「笔记」（N34）。⇧⌘O 的导航弹窗照旧单独一项。
// 菜单项来自命令目录，键位来自同一张键位表；点一项经 CommandRouter → AppCommandHandler 打开那个列表。

import AppKit
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandCommands
import ErrandList

@MainActor
final class GoToMenuTests: XCTestCase {
    private var main: MainWindowController?

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    override func tearDown() {
        main?.window?.close()
        main = nil
        super.tearDown()
    }

    private func menuBar(_ language: String, router: CommandRouter? = nil) -> NSMenu {
        CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: [language]))
            .buildMainMenu(appName: "Errand", router: router)
    }

    private func view(_ bar: NSMenu, _ title: String) throws -> NSMenu {
        try XCTUnwrap(bar.items.compactMap(\.submenu).first { $0.title == title })
    }

    private func goTo(_ bar: NSMenu, view title: String = "View", _ name: String = "Go To") throws -> NSMenu {
        try XCTUnwrap(view(bar, title).items.first { $0.title == name }?.submenu, "\(title) › \(name)")
    }

    func testTheSubmenuListsTheListsInThingsOrderWithTheirKeys() throws {
        let menu = try goTo(menuBar("en"))
        XCTAssertEqual(menu.items.map { $0.isSeparatorItem ? "—" : $0.title },
                       ["Inbox", "Today", "Upcoming", "Anytime", "Someday", "Logbook", "Trash", "—",
                        "Tomorrow", "Deadlines", "Repeating", "All Projects", "Logged Projects", "Notes"])
        XCTAssertEqual(menu.items.map(\.keyEquivalent), ["1", "2", "3", "4", "5", "6", "7", "", "", "", "", "", "", ""])
        for item in menu.items.prefix(7) { XCTAssertEqual(item.keyEquivalentModifierMask, .command, item.title) }
    }

    func testChineseTitles() throws {
        let menu = try goTo(menuBar("zh-Hans"), view: "显示", "前往")
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title),
                       ["收件箱", "今天", "计划", "随时", "某天", "日志", "垃圾箱", "明天", "有截止日期", "重复任务",
                        "所有项目", "已归档项目", "笔记"])
    }

    func testTheNavigationPopoverStaysInTheViewMenuAndTheListsLeaveIt() throws {
        let items = try view(menuBar("en"), "View").items
        let popover = try XCTUnwrap(items.first { $0.identifier?.rawValue == "nav.popover" })
        XCTAssertEqual(popover.title, "Show Navigation Popover", "Things' name; 'Go To…' next to 'Go To ›' would read the same")
        XCTAssertEqual(popover.keyEquivalent, "o")
        XCTAssertFalse(items.contains { ["nav.inbox", "nav.trash", "nav.deadlines"].contains($0.identifier?.rawValue) },
                       "the lists are only in the submenu")
        let at = try XCTUnwrap(items.firstIndex { $0.title == "Go To" })
        XCTAssertEqual(items[at - 1].identifier?.rawValue, "nav.popover", "right after the popover")
    }

    /// N34：每一项前面是那个列表自己的图标，和标题、Quick Find 里同一个。
    func testEachItemHasTheIconOfItsList() throws {
        let bar = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: ["en"]))
            .buildMainMenu(appName: "Errand", listIcon: AppCommandHandler.icon(for:))
        for item in try goTo(bar).items where !item.isSeparatorItem {
            let id = try XCTUnwrap(item.identifier?.rawValue)
            let view = try XCTUnwrap(AppCommandHandler.navigation[id])
            XCTAssertEqual(ListIcon.icon(of: item.image), try XCTUnwrap(ListIcon(view)), item.title)
            XCTAssertEqual(item.image?.size, NSSize(width: 16, height: 16))
        }
        XCTAssertNil(try self.view(bar, "View").items.first { $0.identifier?.rawValue == "nav.quick_find" }?.image)
    }

    /// 能打开列表的命令和子菜单里的是同一批：加一个列表不会漏掉菜单。
    func testEveryNavigationCommandIsInTheSubmenu() {
        XCTAssertEqual(Set(CommandMenuBuilder.goTo.joined()), Set(AppCommandHandler.navigation.keys))
    }

    func testEachItemOpensItsListEvenWhenTheSidebarHidesIt() throws {
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["en"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        self.main = main
        let router = CommandRouter(dispatcher: main.dispatcher, context: { main.focusContext },
                                   perform: { main.handler.perform($0) }, typeTravel: { _ in })
        XCTAssertFalse(main.sidebar.items.map(\.view).contains(.trash), "an empty Trash is hidden in the sidebar (N16)")
        let expected: [ViewID] = [.today, .upcoming, .anytime, .someday, .logbook, .trash,
                                  .tomorrow, .deadlines, .repeating, .allProjects, .loggedProjects, .notes, .inbox]
        let items = try goTo(menuBar("en", router: router)).items.filter { !$0.isSeparatorItem }
        // 收件箱放在最后：每一项都要从别的列表换过来。
        for (item, view) in zip(items.dropFirst() + items.prefix(1), expected) {
            XCTAssertTrue(router.validateMenuItem(item), item.title)
            XCTAssertTrue(item.target === router, item.title)
            router.performMenuCommand(item)
            XCTAssertEqual(main.list.currentView, view, item.title)
        }
    }
}
