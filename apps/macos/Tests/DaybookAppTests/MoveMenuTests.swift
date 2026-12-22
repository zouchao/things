// I2：像 Things 3 一样移动（文章 9651894）。从入口到结果走一遍真实的窗口和核心：
// - ⇧⌘M（选中行、打开的卡片里）、→ 工具栏按钮都打开同一个深色移动菜单，当前所在的地方打勾，多选一起移；
// - 选了项目：移进去；移出当前列表时原位置出现「1 项已移出收件箱 [好]」，点「好」、下一个操作、过几秒都会消失；
// - 输入没有匹配的名字：最后一行「新建项目“…”」，建项目和移进去一次撤销；
// - 无项目：去掉项目和领域，计划日期不变（右键菜单的「从项目中移除」也是它）；
// - 右键菜单：Things 的各项，每项是一条已有命令；
// - 分组标题 ··· 的「移动」只列项目；项目标题的 ··· 里「移动」列无领域和领域；
// - 快速添加的「收件箱」按钮打开同一个菜单，新任务存进选中的项目。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookPlatform
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class MoveMenuTests: XCTestCase {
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
                                        defaults: UserDefaults(suiteName: "move.\(UUID())")!, frameAutosaveName: nil)
        self.main = main
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        main.window?.orderFront(nil)
        main.show(view)
        return main
    }

    private func type(_ text: String, in menu: MoveMenuController) {
        menu.field.stringValue = text
        menu.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }

    private func press(_ selector: Selector, in menu: MoveMenuController) {
        _ = menu.control(menu.field, textView: NSTextView(), doCommandBy: selector)
    }

    private func shiftCommandM(_ main: MainWindowController) -> DispatchResult {
        main.dispatcher.dispatch(KeyPress(key: .character("m"), modifiers: [.command, .shift], text: "M"), in: main.focusContext)
    }

    func testCommandShiftMOnSelectedRowsOpensTheMenuWithTheInboxTickedAndMovesThemAll() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let rome = try store.createProject("罗马度假", area: try store.createArea("家庭"))
        let a = try store.create(title: "借 Emma 的旅行指南", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "看看树屋", notes: "", in: .inbox, after: a)
        let c = try store.create(title: "换走廊的灯", notes: "", in: .inbox, after: b)
        let main = open(store, .inbox)
        main.list.selectIDs([a, b])
        main.window?.makeFirstResponder(main.list.tableForFocus)
        XCTAssertEqual(shiftCommandM(main), .perform("todo.move", layer: .list))
        main.handler.perform("todo.move")
        let menu = try XCTUnwrap(main.moveMenuForTesting, "⇧⌘M opens the Move menu")
        XCTAssertEqual(main.isPopoverOpenForTesting, .move)
        XCTAssertEqual(Array(menu.titles.prefix(2)), ["收件箱", "无项目"])
        XCTAssertEqual(menu.currentTitles, ["收件箱"], "the current destination is ticked")
        XCTAssertEqual(menu.field.placeholderAttributedString?.string, "移动")

        type("罗马", in: menu)
        press(#selector(NSResponder.insertNewline(_:)), in: menu)

        XCTAssertNil(main.isPopoverOpenForTesting)
        XCTAssertEqual(try store.query(.project(rome)).rows.map(\.id), [a, b])
        XCTAssertEqual(try store.query(.inbox).rows.map(\.id), [c])
        XCTAssertEqual(main.list.movedOutTitle, "2 项已移出收件箱")
        let rows = main.list.modelForApp.rows
        XCTAssertEqual(rows.map(\.kind), [.notice, .task], "the bar sits where the moved rows were")
        try store.undo()
        XCTAssertEqual(try store.query(.inbox).rows.map(\.id), [a, b, c], "one undo step")
    }

    func testTheMovedOutBarGoesAwayOnOKOnTheNextActionAndByItself() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("树屋")
        let a = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "b", notes: "", in: .inbox, after: a)
        let c = try store.create(title: "c", notes: "", in: .inbox, after: b)
        let main = open(store, .inbox)
        main.list.move([b], toTarget: .project(p))
        XCTAssertEqual(main.list.movedOutTitle, "1 项已移出收件箱")
        XCTAssertEqual(main.list.modelForApp.rows.map(\.id), [a, "notice:moved", c], "in place of the moved row")
        try store.edit(a, title: "a2", notes: nil)
        XCTAssertEqual(main.list.movedOutTitle, "1 项已移出收件箱", "a reload keeps the bar")
        XCTAssertEqual(main.list.modelForApp.rows.map(\.id), [a, "notice:moved", c])

        let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
        let bar = try XCTUnwrap(table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? MovedOutView)
        XCTAssertEqual(bar.title, "1 项已移出收件箱")
        bar.okButton.performClick(nil)
        XCTAssertNil(main.list.movedOutTitle, "OK dismisses it")

        main.list.move([c], toTarget: .project(p))
        XCTAssertNotNil(main.list.movedOutTitle)
        main.list.selectIDs([a])
        main.handler.perform("todo.move_down")
        XCTAssertNil(main.list.movedOutTitle, "the next action dismisses it")

        main.list.movedOutDuration = .milliseconds(50)
        main.list.move([a], toTarget: .project(p))
        XCTAssertNotNil(main.list.movedOutTitle)
        RunLoopWait.until { main.list.movedOutTitle == nil }
        XCTAssertNil(main.list.movedOutTitle, "it goes away by itself after a few seconds")

        let x = try store.create(title: "x", notes: "", in: .project(p), after: nil)
        main.show(.project(p))
        main.list.move([x], toTarget: .heading(id: try store.createHeading("准备", in: p), project: p))
        XCTAssertNil(main.list.movedOutTitle, "still in this list: no bar")
    }

    func testNewProjectFromTheMenuCreatesItAndMovesTheItemsInOneUndoStep() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try store.createProject("Buy a New Bike")
        let a = try store.create(title: "Check out trees", notes: "", in: .inbox, after: nil)
        let main = open(store, .inbox)
        main.list.selectIDs([a])
        main.handler.perform("todo.move")
        let menu = try XCTUnwrap(main.moveMenuForTesting)
        type("Build a tre", in: menu)
        XCTAssertEqual(menu.titles, ["新建项目“Build a tre”"])
        type("Build a treehouse", in: menu)
        press(#selector(NSResponder.insertNewline(_:)), in: menu)

        let project = try XCTUnwrap(try store.sidebar().projects.first { $0.title == "Build a treehouse" })
        XCTAssertNil(project.areaID, "the new project is in no area")
        XCTAssertEqual(try store.query(.project(project.id)).rows.map(\.id), [a])
        XCTAssertEqual(main.currentView, .inbox, "stays in the Inbox like Things")
        XCTAssertEqual(main.list.movedOutTitle, "1 项已移出收件箱")
        XCTAssertEqual(store.history.undoCommandID, "project.create")
        try store.undo()
        XCTAssertFalse(try store.sidebar().projects.contains { $0.title == "Build a treehouse" }, "one undo removes the project")
        XCTAssertEqual(try store.query(.inbox).rows.map(\.id), [a], "and puts the to-do back")
    }

    func testNoProjectAndRemoveFromProjectKeepTheDate() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let work = try store.createArea("工作")
        let p = try store.createProject("搬家", area: work)
        let a = try store.create(title: "a", notes: "", in: .project(p), after: nil)
        let b = try store.create(title: "b", notes: "", in: .area(work), after: nil)
        try store.setWhen([a, b], .on(d, evening: false))
        let main = open(store, .project(p))
        main.list.selectIDs([a])
        main.handler.perform("todo.move")
        let menu = try XCTUnwrap(main.moveMenuForTesting)
        XCTAssertEqual(menu.currentTitles, ["搬家"])
        menu.clickRow(titled: "无项目")
        XCTAssertEqual(try store.task(a).container, .none)
        XCTAssertEqual(try store.task(a).when, .on(d, evening: false), "the When date is kept")

        main.show(.area(work))
        main.list.selectIDs([b])
        main.handler.perform("todo.remove_from_project")
        XCTAssertEqual(try store.task(b).container, .none)
        XCTAssertEqual(try store.task(b).when, .on(d, evening: false))
        XCTAssertEqual(main.list.movedOutTitle, "1 项已移出工作")
    }

    func testCommandShiftMInsideAnOpenCardOpensTheMenuUnderItsMoveButton() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        let main = open(store, .inbox)
        main.list.expandCard(a)
        RunLoopWait.until { main.focusContext.isTextEditing }
        XCTAssertTrue(main.focusContext.isTextEditing, "the caret is in the card's title")
        XCTAssertEqual(shiftCommandM(main), .perform("todo.move", layer: .list))
        main.handler.perform("todo.move")
        XCTAssertNotNil(main.moveMenuForTesting)
        let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == a })
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TaskCellView)
        let anchor = try XCTUnwrap(main.lastPopoverAnchorForTesting)
        XCTAssertEqual(anchor.rect, cell.moveButton.convert(cell.moveButton.bounds, to: table), "hangs from the card's → button")
    }

    func testToolbarArrowOpensTheSameMenu() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .today, after: nil)
        let main = open(store, .today)
        main.list.selectIDs([a])
        main.refreshToolbar()
        let button = try XCTUnwrap(main.toolbarForTesting.buttons.first { $0.commandID == "todo.move" })
        XCTAssertTrue(button.isEnabled)
        main.handler.perform(button.commandID)
        XCTAssertNotNil(main.moveMenuForTesting)
        XCTAssertEqual(main.moveMenuForTesting?.currentTitles, ["无项目"], "a to-do in no project ticks No Project")
    }

    func testContextMenuListsThingsItemsAndEachRunsItsCommand() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let a = try store.create(title: "买面包", notes: "", in: .project(p), after: nil)
        let b = try store.create(title: "交报告", notes: "", in: .project(p), after: a)
        let main = open(store, .project(p))
        let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == b })
        let menu = try XCTUnwrap(main.list.contextMenu(forRow: row))
        XCTAssertEqual(main.list.selection, [b], "right-clicking a row selects it")
        XCTAssertEqual(menu.items.map { $0.isSeparatorItem ? "-" : $0.title },
                       ["计划…", "移动…", "标签…", "截止日期…", "完成", "-", "重复…", "复制任务", "删除任务",
                        "-", "从项目中移除", "在项目中显示"])
        XCTAssertEqual(menu.items[4].submenu?.items.map(\.title), ["标为完成", "标为取消"])
        let commands = main.list.contextMenuItems().flatMap { [$0] + $0.submenu }.compactMap(\.command)
        for id in commands {
            XCTAssertTrue(main.handler.handles(id), "\(id) has a handler")
            XCTAssertTrue(CommandCatalog.shared[id]?.isEnabled ?? false, "\(id) is an enabled catalog command")
        }
        _ = table
        main.list.selectIDs([a, b])
        XCTAssertNotNil(main.list.contextMenu(forRow: row))
        XCTAssertEqual(Set(main.list.selection), [a, b], "a right-click inside the selection keeps it")
        let move = try XCTUnwrap(menu.items.first { $0.title == "移动…" })
        _ = move.target?.perform(move.action, with: move)
        XCTAssertNotNil(main.moveMenuForTesting, "Move… opens the Move menu")
        let remove = try XCTUnwrap(menu.items.first { $0.title == "从项目中移除" })
        _ = remove.target?.perform(remove.action, with: remove)
        XCTAssertEqual(try store.task(a).container, .none)
        XCTAssertEqual(try store.task(b).container, .none, "acts on the whole selection")

        let inbox = try store.create(title: "c", notes: "", in: .inbox, after: nil)
        main.show(.inbox)
        let r = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == inbox })
        XCTAssertFalse(try XCTUnwrap(main.list.contextMenu(forRow: r)).items.contains { $0.title == "从项目中移除" },
                       "Remove From Project only for to-dos in a project or area")
    }

    func testHeadingMoveListsOnlyProjectsAndTakesItsToDos() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let fam = try store.createArea("家庭")
        let rome = try store.createProject("罗马度假", area: fam)
        let faroe = try store.createProject("法罗群岛")
        let h = try store.createHeading("准备", in: rome)
        let a = try store.create(title: "订机票", notes: "", in: .project(rome), after: nil)
        try store.move([a], toHeading: h)
        let main = open(store, .project(rome))
        XCTAssertTrue(main.list.headingActions(h).map(\.id).contains("heading.move"))
        main.list.performHeadingAction("heading.move", on: h)
        let menu = try XCTUnwrap(main.moveMenuForTesting)
        XCTAssertFalse(menu.titles.contains("收件箱"))
        XCTAssertFalse(menu.titles.contains("家庭"), "areas are not heading destinations")
        XCTAssertEqual(menu.currentTitles, ["罗马度假"])
        menu.clickRow(titled: "法罗群岛")
        XCTAssertEqual(try store.headings(in: faroe).map(\.title), ["准备"])
        XCTAssertEqual(try store.task(a).container, .project(faroe))
    }

    func testProjectMoreMenuMovesTheProjectBetweenAreas() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let fam = try store.createArea("家庭")
        let work = try store.createArea("工作")
        let p = try store.createProject("罗马度假", area: fam)
        let main = open(store, .project(p))
        main.refreshHeader()
        let more = main.titleView.more
        XCTAssertFalse(more.isHidden, "a project's title has a ··· button")
        let items = try XCTUnwrap(main.projectMenu(from: more)).items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(items, ["完成项目", "计划…", "标签…", "截止日期…", "移动…", "重复…", "复制项目", "删除项目"])
        main.showMoveProject(p, from: more)
        let menu = try XCTUnwrap(main.moveMenuForTesting)
        XCTAssertEqual(menu.titles.filter { !$0.isEmpty }, ["无领域", "家庭", "工作"])
        XCTAssertEqual(menu.currentTitles, ["家庭"])
        menu.clickRow(titled: "工作")
        XCTAssertEqual(try store.sidebar().projects.first { $0.id == p }?.areaID, work)
        main.showMoveProject(p, from: more)
        try XCTUnwrap(main.moveMenuForTesting).clickRow(titled: "无领域")
        XCTAssertNil(try store.sidebar().projects.first { $0.id == p }?.areaID)
        main.show(.inbox)
        XCTAssertTrue(main.titleView.more.isHidden, "only projects have it")
    }

    func testQuickEntryDestinationButtonOpensTheMenuAndSavesIntoTheProject() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("Build a treehouse")
        let name = "daybook.test.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let quick = QuickAddCoordinator(store: store, localizer: Localizer(languages: ["zh-Hans"]), defaults: defaults)
        let button = quick.panel.destinationButton
        XCTAssertFalse(button.isHidden)
        XCTAssertEqual(button.title, "收件箱")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(button)
        window.orderFront(nil)
        defer { window.close() }
        quick.chooseDestination(from: button)
        let menu = try XCTUnwrap(quick.destinationMenu?.contentViewController as? MoveMenuController)
        XCTAssertEqual(menu.currentTitles, ["收件箱"])
        XCTAssertTrue(menu.titles.contains("无项目"), "J3: No Project too, like the Move menu (DatesThingsTests)")
        type("build", in: menu)
        XCTAssertEqual(menu.titles, ["Build a treehouse"], "Quick Entry does not offer New Project")
        press(#selector(NSResponder.insertNewline(_:)), in: menu)
        XCTAssertEqual(button.title, "Build a treehouse")
        try quick.create(QuickAddDraft(title: "Check out trees in the backyard"))
        XCTAssertEqual(try store.query(.project(p)).rows.map(\.title), ["Check out trees in the backyard"])
    }
}
