// N12：任务转换为项目（Things：⌃-click → Convert to Project…，文章 8491676；Items → Convert to Project，文章 2803577）。
// - 行的右键菜单在「复制任务」和「删除任务」之间（Things 的顺序：Duplicate To-Do, Convert to Project…, …, Delete To-Do），
//   菜单栏的「项目」菜单里也有一项；没有快捷键（快捷键文章 2785159 没有这一项）；
// - 只对未关闭、不重复的任务可用：项目行、重复模板和副本（Things 3.17 禁用）、重复项目里的任务、
//   已完成、垃圾箱里的置灰；
// - 选中几个时（N33）各自变成一个项目，一次 ⌘Z 全部撤销；里面有一个不能转就整条命令置灰（Things 3.15.20：
//   混选重复和不重复的项时命令置灰）；转换后留在原来的列表，还看得见的新项目选中；
// - 转换后打开这个项目，侧边栏选中它，清单项是里面的任务；VoiceOver 播报「已转换为项目」；⌘Z 回到原来的列表。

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
final class ConvertToProjectTests: XCTestCase {
    private var main: MainWindowController?
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        main?.window?.close()
        main = nil
        super.tearDown()
    }

    private func open(_ store: CoreTaskStore, _ view: ViewID) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        self.main = main
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        main.window?.orderFront(nil)
        main.show(view)
        return main
    }

    private func enabled(_ main: MainWindowController) -> Bool {
        main.dispatcher.disabledReason(for: "todo.convert", in: main.focusContext) == nil
    }

    private func menuItem(_ main: MainWindowController, row id: TaskID) throws -> NSMenuItem {
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
        let menu = try XCTUnwrap(main.list.contextMenu(forRow: row))
        return try XCTUnwrap(menu.items.first { $0.representedObject as? String == "todo.convert" })
    }

    func testTheRowMenuHasConvertToProjectBetweenDuplicateAndDelete() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "换护照", notes: "", in: .inbox, after: nil)
        let main = open(store, .inbox)
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == a })
        let menu = try XCTUnwrap(main.list.contextMenu(forRow: row))
        XCTAssertEqual(menu.items.map { $0.isSeparatorItem ? "-" : $0.title },
                       ["计划…", "移动…", "标签…", "截止日期…", "完成", "快捷操作", "-", "重复…", "显示简介…", "复制任务",
                        "转换为项目", "转换为笔记", "删除任务", "-", "共享"])
        XCTAssertTrue(try menuItem(main, row: a).isEnabled)
        XCTAssertTrue(main.handler.handles("todo.convert"))

        L10n.current = Localizer(languages: ["en"])
        defer { L10n.current = Localizer(languages: ["zh-Hans"]) }
        // 右键菜单照用户的 Things 截图没有省略号（N18）；菜单栏的「项目」菜单里仍是「Convert to Project…」。
        XCTAssertEqual(main.list.contextMenuItems().first { $0.command == "todo.convert" }?.title, "Convert to Project")
    }

    func testTheItemsMenuHasItWithoutAKey() throws {
        for (language, items, title) in [("en", "Items", "Convert to Project…"), ("zh-Hans", "项目", "转换为项目…")] {
            let menu = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: [language]))
                .buildMainMenu(appName: "Errand")
            let top = try XCTUnwrap(menu.items.first { $0.title == items }?.submenu, language)
            let item = try XCTUnwrap(top.items.first { $0.identifier?.rawValue == "todo.convert" }, language)
            XCTAssertEqual(item.title, title)
            XCTAssertEqual(item.keyEquivalent, "", "Things has no shortcut for it")
        }
        XCTAssertNil(MacKeymap.standard.binding(for: "todo.convert"))
    }

    func testOnlyOpenNonRepeatingToDosCanBeConverted() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "b", notes: "", in: .anytime, after: a)
        let work = try store.createArea("工作")
        let p = try store.createProject("项目", area: work)
        let weekly = try store.create(title: "每周", notes: "", in: .anytime, after: b)
        try store.setRepeat(weekly, RepeatSetting(mode: .schedule, rule: "FREQ=DAILY", anchor: d))
        let done = try store.create(title: "做完了", notes: "", in: .anytime, after: b)
        let monthly = try store.createProject("每月")
        let inside = try store.create(title: "里面", notes: "", in: .project(monthly), after: nil)
        try store.setRepeat(monthly, RepeatSetting(mode: .schedule, rule: "FREQ=MONTHLY;BYMONTHDAY=1"))
        let main = open(store, .anytime)

        main.list.selectIDs([a])
        XCTAssertTrue(enabled(main), "one open to-do")
        main.list.selectIDs([a, b])
        XCTAssertTrue(enabled(main), "several open to-dos (N33)")
        main.list.selectIDs([])
        XCTAssertEqual(main.dispatcher.disabledReason(for: "todo.convert", in: main.focusContext), .noSelection)
        main.show(.area(work))
        main.list.selectIDs([p])
        XCTAssertEqual(main.list.selection, [p])
        XCTAssertEqual(main.dispatcher.disabledReason(for: "todo.convert", in: main.focusContext), .cannotConvert,
                       "a project row")
        main.show(.repeating)
        main.list.selectIDs([weekly])
        XCTAssertEqual(main.list.selection, [weekly])
        XCTAssertEqual(main.dispatcher.disabledReason(for: "todo.convert", in: main.focusContext), .cannotConvert,
                       "a repeating template (Things 3.17)")
        try store.setStatus([done], .completed)
        main.show(.anytime)
        main.list.selectIDs([done])
        XCTAssertEqual(main.dispatcher.disabledReason(for: "todo.convert", in: main.focusContext), .cannotConvert,
                       "a completed to-do")
        XCTAssertFalse(try menuItem(main, row: done).isEnabled, "the row menu greys it out too")
        main.list.selectIDs([a, done])
        XCTAssertEqual(main.dispatcher.disabledReason(for: "todo.convert", in: main.focusContext), .cannotConvert,
                       "a completed one among them")
        XCTAssertFalse(try menuItem(main, row: a).isEnabled)

        main.show(.project(monthly))
        main.list.selectIDs([inside])
        XCTAssertEqual(main.dispatcher.disabledReason(for: "todo.convert", in: main.focusContext), .cannotConvert,
                       "inside a repeating project")

        let copy = try XCTUnwrap(try store.query(.today).rows.first { $0.repeatBadge?.isCopy == true }?.id,
                                 "today's copy of the daily to-do")
        main.show(.today)
        main.list.selectIDs([copy])
        XCTAssertEqual(main.list.selection, [copy])
        XCTAssertEqual(main.dispatcher.disabledReason(for: "todo.convert", in: main.focusContext), .cannotConvert,
                       "a repeating copy")
        let plain = try store.create(title: "不重复", notes: "", in: .today, after: nil)
        main.list.selectIDs([plain])
        XCTAssertTrue(enabled(main))
        main.list.selectIDs([plain, copy])
        XCTAssertEqual(main.list.selection.count, 2)
        XCTAssertEqual(main.dispatcher.disabledReason(for: "todo.convert", in: main.focusContext), .cannotConvert,
                       "repeating and non-repeating mixed (Things 3.15.20)")

        XCTAssertEqual(L10n["disabled.cannot_convert"], "只能把未完成、不重复的任务转换为项目")
    }

    func testConvertingOpensTheNewProjectWithTheChecklistAsToDosAndUndoGoesBack() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let home = try store.createArea("家")
        let a = try store.create(title: "买菜", notes: "", in: .area(home), after: nil)
        let t = try store.create(title: "换护照", notes: "带上旧护照", in: .area(home), after: a)
        let first = try XCTUnwrap(try store.addChecklist(to: t, titles: ["收集材料", "预约", "取护照"], after: nil))
        try store.toggleChecklist(first)
        let main = open(store, .area(home))
        main.list.selectIDs([t])
        let item = try menuItem(main, row: t)
        _ = item.target?.perform(item.action, with: item)

        XCTAssertEqual(main.currentView, .project(t), "the new project opens")
        XCTAssertEqual(main.sidebar.selectedView, .project(t), "and is selected in the sidebar")
        XCTAssertEqual(try store.task(t).isProject, true)
        let rows = try store.query(.project(t)).rows
        XCTAssertEqual(rows.map(\.title), ["收集材料", "预约", "取护照"], "checklist order")
        XCTAssertEqual(rows.map(\.status), [.completed, .open, .open], "the checked item is a completed to-do")
        XCTAssertEqual(main.list.lastAnnouncement, "已转换为项目「换护照」")
        XCTAssertTrue(try store.sidebar().projects.contains { $0.id == t && $0.areaID == home })

        main.handler.perform("edit.undo")
        XCTAssertEqual(try store.task(t).isProject, false)
        XCTAssertEqual(main.currentView, .area(home), "the project page is gone; back where the to-do lives")
        XCTAssertEqual(main.list.selection, [t], "the to-do is selected again")
        XCTAssertNil(main.lastReportedErrorForTesting, "no error from the vanished project page")
        XCTAssertEqual(try store.checklist(of: t).map(\.title), ["收集材料", "预约", "取护照"])
        XCTAssertEqual(try store.checklist(of: t).map(\.isDone), [true, false, false])
        main.handler.perform("edit.redo")
        XCTAssertEqual(try store.task(t).isProject, true)
        XCTAssertEqual(main.currentView, .area(home), "redo leaves the window where it is")
        XCTAssertEqual(try store.query(.area(home)).rows.map(\.id).contains(t), true, "the project row is in the area")
    }

    func testTheItemsMenuConvertsTheSelectedToDo() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "装修", notes: "", in: .inbox, after: nil)
        _ = try store.addChecklist(to: t, titles: ["买瓷砖"], after: nil)
        let main = open(store, .inbox)
        main.list.selectIDs([t])
        let router = CommandRouter(dispatcher: main.dispatcher, context: { main.focusContext },
                                   perform: { main.handler.perform($0) }, typeTravel: { _ in })
        let menu = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: ["zh-Hans"]))
            .buildMainMenu(appName: "Errand", router: router)
        let item = try XCTUnwrap(menu.items.flatMap { $0.submenu?.items ?? [] }
            .first { $0.identifier?.rawValue == "todo.convert" })
        XCTAssertTrue(router.validateMenuItem(item))
        router.performMenuCommand(item)
        XCTAssertEqual(main.currentView, .project(t))
        XCTAssertEqual(try store.task(t).when, .anytime, "an Inbox to-do becomes an Anytime project")
        XCTAssertEqual(try store.query(.project(t)).rows.map(\.title), ["买瓷砖"])
    }

    // MARK: 几个一起（N33）

    func testSeveralInAnAreaStayInTheListSelectedAndOneUndoBringsThemBack() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let home = try store.createArea("家")
        let a = try store.create(title: "买菜", notes: "", in: .area(home), after: nil)
        let b = try store.create(title: "换护照", notes: "", in: .area(home), after: a)
        let c = try store.create(title: "装修", notes: "", in: .area(home), after: b)
        let first = try XCTUnwrap(try store.addChecklist(to: b, titles: ["预约", "取护照"], after: nil))
        try store.toggleChecklist(first)
        let main = open(store, .area(home))
        let before = main.list.modelForApp.rows
        main.list.selectIDs([b, c])
        let item = try menuItem(main, row: b)
        XCTAssertEqual(item.title, "将 2 个任务转换为项目")
        _ = item.target?.perform(item.action, with: item)

        XCTAssertEqual(main.currentView, .area(home), "no single project to open: the list stays")
        XCTAssertEqual(try [b, c].map { try store.task($0).isProject }, [true, true])
        XCTAssertEqual(Set(main.list.selection), [b, c], "the new projects are selected")
        XCTAssertNil(main.list.movedOutTitle, "all of them are still in sight")
        XCTAssertEqual(main.list.lastAnnouncement, "已将 2 个任务转换为项目")
        XCTAssertEqual(try store.query(.project(b)).rows.map(\.status), [.completed, .open])

        main.handler.perform("edit.undo")
        XCTAssertEqual(try [b, c].map { try store.task($0).isProject }, [false, false], "one ⌘Z")
        XCTAssertEqual(main.list.modelForApp.rows, before, "the same rows in the same places")
        XCTAssertEqual(try store.checklist(of: b).map(\.isDone), [true, false])
        XCTAssertEqual(main.currentView, .area(home))
        main.handler.perform("edit.redo")
        XCTAssertEqual(try [b, c].map { try store.task($0).isProject }, [true, true])
        XCTAssertNil(main.lastReportedErrorForTesting)
    }

    func testSeveralFromTheInboxLeaveANoteWhereTheyWereUntilTheNextStep() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "b", notes: "", in: .inbox, after: a)
        let c = try store.create(title: "c", notes: "", in: .inbox, after: b)
        let main = open(store, .inbox)
        main.list.selectIDs([b, c])
        main.handler.perform("todo.convert")

        XCTAssertEqual(main.currentView, .inbox)
        XCTAssertEqual(main.list.modelForApp.rows.map(\.title), ["a", "已将 2 个任务转换为项目"],
                       "projects are never in the Inbox: a line says where they went, like a move")
        XCTAssertEqual(main.list.selection, [])
        XCTAssertEqual(main.list.tableForFocus.numberOfRowsForTest, main.list.modelForApp.rows.count)
        XCTAssertTrue(try [b, c].allSatisfy { id in try store.sidebar().projects.contains { $0.id == id } }, "in the sidebar")

        main.handler.perform("edit.undo")
        XCTAssertEqual(main.list.modelForApp.rows.map(\.id), [a, b, c], "back in place, and the line is gone")
        XCTAssertEqual(main.list.tableForFocus.numberOfRowsForTest, 3)
    }

    /// 全选很多行时菜单要马上弹出来：每一项都问一次能不能用，不能每次都逐行查库。
    func testTheRowMenuOfALargeSelectionIsQuick() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("大项目")
        _ = try store.paste((0..<1000).map { "任务 \($0)" }.joined(separator: "\n"), in: .project(p), after: nil)
        let main = open(store, .project(p))
        main.list.perform(commandID: "select.all")
        XCTAssertEqual(main.list.selection.count, 1000)
        let start = Date()
        XCTAssertTrue(try menuItem(main, row: main.list.selection[0]).isEnabled)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }
}

private extension NSView {
    @MainActor var numberOfRowsForTest: Int { (self as? NSTableView)?.numberOfRows ?? -1 }
}
