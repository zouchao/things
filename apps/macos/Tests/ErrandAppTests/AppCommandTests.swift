// 应用层接线：目录里每条已启用的命令都有去处；排期类命令作用于选中项、一次撤销；
// 焦点上下文、点到列表外收起卡片、DayClock 事件来源、错误码文案。

import AppKit
import ErrandCommands
import ErrandCore
import ErrandCoreStore
import ErrandList
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp

@MainActor
final class AppCommandTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func window(_ store: CoreTaskStore) -> MainWindowController {
        let defaults = scratchDefaults()
        return MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                    dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard), defaults: defaults)
    }

    func testEveryEnabledCatalogCommandIsHandled() throws {
        let handler = AppCommandHandler(store: try CoreTaskStore.inMemory(today: d), window: nil, list: { nil })
        let missing = CommandCatalog.shared.commands.filter { $0.isEnabled && !handler.handles($0.id) }.map(\.id)
        XCTAssertEqual(missing, [], "enabled commands with no handler")
    }

    func testSchedulingCommandsActOnTheSelectionAsOneUndoStep() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        main.show(.inbox)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "B", notes: "", in: .inbox, after: a)
        main.list.selectIDs([a, b])
        let before = store.revision
        main.handler.perform("when.evening")
        XCTAssertEqual(store.revision, before + 1, "one command for the whole selection")
        XCTAssertEqual(try store.query(.today).sections.last?.kind, .evening)
        main.handler.perform("edit.undo")
        XCTAssertEqual(try store.query(.inbox).rows.map(\.id), [a, b])
    }

    func testNavigationCommandsSwitchTheListAndSidebar() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        main.handler.perform("nav.someday")
        XCTAssertEqual(main.list.currentView, .someday)
        XCTAssertEqual(main.sidebar.selectedView, .someday)
        main.handler.perform("nav.sidebar_prev")
        XCTAssertEqual(main.list.currentView, .anytime)
    }

    /// H2：侧边栏底栏的设置图标打开设置窗口（和 ⌘, 同一条命令）。
    func testTheSidebarSettingsButtonOpensSettings() throws {
        let main = window(try CoreTaskStore.inMemory(today: d))
        var opened = 0
        main.onSettings = { opened += 1 }
        main.sidebar.settingsButton.performClick(nil)
        XCTAssertEqual(opened, 1)
    }

    func testRevealShowsTheTaskInItsProject() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let p = try store.createProject("P")
        let a = try store.create(title: "A", notes: "", in: .project(p), after: nil)
        try store.setWhen([a], .on(d, evening: false))
        main.show(.today)
        main.list.selectIDs([a])
        main.handler.perform("nav.reveal")
        XCTAssertEqual(main.list.currentView, .project(p))
        XCTAssertEqual(main.list.selection, [a])
    }

    func testFocusContextFollowsTheListSelection() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        main.show(.inbox)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        main.list.selectIDs([a])
        main.window?.makeFirstResponder(main.list.tableForFocus)
        let context = main.focusContext
        XCTAssertEqual(context.view, .inbox)
        XCTAssertEqual(context.selectionCount, 1)
        XCTAssertTrue(context.listFocused)
        XCTAssertFalse(context.isTextEditing)
        main.handler.perform("nav.logbook")
        XCTAssertEqual(main.focusContext.view, .logbook)
        // 日志里新建置灰（§5.12），工具栏和菜单用同一套条件
        let create = main.toolbarForTesting.buttons.first { $0.commandID == "todo.create" }
        XCTAssertEqual(create?.isEnabled, false)
    }

    func testClickingOutsideTheListCollapsesTheCardAndCommits() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let main = window(store.base)
        main.show(.inbox)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        main.list.draftSaveDelay = .seconds(10)
        main.list.expandCard(a)
        XCTAssertEqual(main.list.modelForApp.expandedID, a)
        main.list.updateDraftForApp(title: "A 改过")
        // 侧边栏成为第一响应者（点了侧边栏的空白处）
        main.window?.makeFirstResponder(main.sidebar.view)
        XCTAssertNil(main.list.modelForApp.expandedID)
        XCTAssertEqual(try store.task(a).title, "A 改过")
    }

    func testDayClockDriverSendsLaunchTickWakeAndTimeZone() throws {
        var events: [SystemEvent] = []
        let workspace = NotificationCenter()
        let center = NotificationCenter()
        let driver = DayClockDriver { events.append($0) }
        driver.start(workspace: workspace, center: center, interval: 0.05)
        XCTAssertEqual(events, [.launch])
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        center.post(name: .NSSystemTimeZoneDidChange, object: nil)
        try RunLoopWait.until("a tick after the first three events") { events.dropFirst(3).contains(.tick) }
        XCTAssertEqual(Array(events.prefix(3)), [.launch, .wake, .timeZoneChanged])
        XCTAssertTrue(events.dropFirst(3).contains(.tick), "a tick every interval")
        driver.stop()
        let count = events.count
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(events.count, count, "stopped driver no longer listens")
    }

    func testEveryCoreErrorCodeHasTextInBothLanguages() {
        for code in errorCodes() {
            for language in ["en", "zh-Hans"] {
                XCTAssertNotNil(Localizer.bundledTables[language]?["error.\(code)"], "\(language) is missing error.\(code)")
            }
        }
    }

    func testCatalogFromTheFFIMatchesTheBundledCatalog() {
        // B4 §6 第 1 条：目录由核心导出。Swift 仍读打包的 catalog.json（C# 和契约也用它），两者必须一致。
        let exported = commandCatalog()
        XCTAssertEqual(exported.currentMilestone, CommandCatalog.shared.currentMilestone)
        XCTAssertEqual(exported.commands.map(\.id), CommandCatalog.shared.commands.map(\.id))
        XCTAssertEqual(exported.commands.map(\.enabled), CommandCatalog.shared.commands.map(\.isEnabled))
    }

    func testShortcutHelpListsExactlyTheEnabledCommands() {
        let help = ShortcutHelpWindowController(help: ShortcutHelp(catalog: .shared, keymap: .standard),
                                                localizer: Localizer(languages: ["en"]))
        XCTAssertEqual(help.rowCount, CommandCatalog.shared.commands.filter(\.isEnabled).count)
    }

    func testMenuIsBuiltFromTheCatalogWithTheRouter() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let dispatcher = KeyDispatcher(catalog: .shared, keymap: .standard)
        var performed: [String] = []
        let router = CommandRouter(dispatcher: dispatcher, context: { main.focusContext },
                                   perform: { performed.append($0) }, typeTravel: { _ in })
        let menu = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: ["en"]))
            .buildMainMenu(appName: "Errand", router: router)
        let items = menu.items.flatMap { $0.submenu?.items ?? [] }
        let settings = try XCTUnwrap(items.first { $0.identifier?.rawValue == "app.settings" })
        router.performMenuCommand(settings)
        XCTAssertEqual(performed, ["app.settings"])
    }

    /// N1：应用菜单写的是 Errand（中文界面也不翻译），窗口标题同样。
    func testTheAppMenuAndWindowSayErrand() throws {
        for language in ["en", "zh-Hans"] {
            let localizer = Localizer(languages: [language])
            let menu = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: localizer)
                .buildMainMenu(appName: ErrandApplication.name)
            let app = try XCTUnwrap(menu.items.first?.submenu)
            XCTAssertEqual(app.title, "Errand")
            let titles = app.items.map(\.title)
            for key in ["menu.app.about", "menu.app.hide", "menu.app.quit"] {
                XCTAssertTrue(titles.contains("\(localizer[key]) Errand"), "\(language): \(titles)")
            }
            XCTAssertFalse(titles.contains { $0.localizedCaseInsensitiveContains("daybook") }, "\(language): \(titles)")
        }
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        XCTAssertEqual(main.window?.title, "Errand")
    }
}
