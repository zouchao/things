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

    /// B4 §6 第 1 条：目录由核心导出。Swift 仍读打包的 catalog.json（C# 和契约也用它），两者必须一致。
    /// N55：ErrandCommands 保持零依赖（不为了读绑定给 UI 模块加一条到 Rust 核心的边），所以一致性靠这条
    /// 测试钉死——**九个字段逐条全比 ＋ 顺序 ＋ 条数**，任何一处漂移都要红。
    func testCatalogFromTheFFIMatchesTheBundledCatalog() {
        let exported = commandCatalog()
        let bundled = CommandCatalog.shared
        XCTAssertEqual(CatalogParity.spelling(exported.currentMilestone), bundled.currentMilestone, "current_milestone")
        XCTAssertEqual(exported.commands.count, bundled.commands.count, "条数")
        XCTAssertEqual(exported.commands.map(\.id), bundled.commands.map(\.id), "顺序（id 序列）")
        XCTAssertEqual(exported.commands.map(\.enabled), bundled.commands.map(\.isEnabled), "顺序（enabled 序列）")

        let ffi = exported.commands.map(CatalogParity.entry(fromFFI:))
        let json = bundled.commands.map(CatalogParity.entry(fromJSON:))
        for i in 0..<min(ffi.count, json.count) {
            for (a, b) in zip(ffi[i].fields, json[i].fields) where a.value != b.value {
                XCTFail("第 \(i) 条 \(json[i].id) 的 \(a.name) 不一致：FFI=\(a.value) JSON=\(b.value)")
            }
        }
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

/// 目录一致性核对（N55）：**取值**与**比较**分开。以后 FFI 类型化把 FfiCommandSpec 的
/// group / scope / milestone 变成枚举，只改 `entry(fromFFI:)` 里那几行映射回字符串，
/// `fields` 和测试里的比较逻辑一个字不用动。
private enum CatalogParity {
    struct Entry {
        let id: String
        let resourceKey: String
        let group: String
        let scope: String
        let batch: Bool
        let requiresSelection: Bool
        let requirement: String
        let milestone: String
        let isEnabled: Bool

        /// 九个字段的统一快照，顺序即比较顺序。
        var fields: [(name: String, value: String)] {
            [("id", id), ("resourceKey", resourceKey), ("group", group), ("scope", scope),
             ("batch", String(batch)), ("requiresSelection", String(requiresSelection)),
             ("requirement", requirement), ("milestone", milestone), ("enabled", String(isEnabled))]
        }
    }

    static func entry(fromFFI c: FfiCommandSpec) -> Entry {
        Entry(id: c.id, resourceKey: c.resourceKey, group: spelling(c.group), scope: spelling(c.scope),
              batch: c.batch, requiresSelection: c.requiresSelection, requirement: c.requirement,
              milestone: spelling(c.milestone), isEnabled: c.enabled)
    }

    // N58：绑定上是枚举，这里映射回字符串（穷尽 switch，加变体就编译报错）。
    static func spelling(_ g: FfiGroup) -> String {
        switch g {
        case .create: return "create"
        case .edit: return "edit"
        case .select: return "select"
        case .move: return "move"
        case .dates: return "dates"
        case .tags: return "tags"
        case .navigate: return "navigate"
        case .window: return "window"
        }
    }

    static func spelling(_ s: FfiScope) -> String {
        switch s {
        case .textEditing: return "text_editing"
        case .popover: return "popover"
        case .list: return "list"
        case .window: return "window"
        }
    }

    static func spelling(_ m: FfiMilestone) -> String {
        switch m {
        case .m1: return "m1"
        case .m2: return "m2"
        case .m3: return "m3"
        case .v11: return "v1.1"
        }
    }

    static func entry(fromJSON c: CommandSpec) -> Entry {
        Entry(id: c.id, resourceKey: c.resourceKey, group: c.group, scope: c.scope.rawValue,
              batch: c.batch, requiresSelection: c.requiresSelection, requirement: c.requirement,
              milestone: c.milestone, isEnabled: c.isEnabled)
    }
}
