// N4：新建、重命名领域、项目、分组标题都在原地（不弹窗）。
// - 新建项目（⌥⌘N）/ 新建领域：侧边栏在它的位置放一行，名字在那一行里输入（行的字体和缩进，没有边框）。
//   回车提交才写进库（一次撤销）；空名字回车或 Esc 取消：什么都不留，也没有撤销。提交后打开这个列表。
// - 新建分组标题（⇧⌘N）：在选中的任务下面（没有选中时在最后）插入一行，在行里输入；⌥⇧⌘N 把选中的任务放进去。
// - 双击侧边栏的项目、领域行，双击分组标题，分组 ··· 的「重命名」，侧边栏领域右键「重命名」：都在原地改；
//   空名字、Esc 保留原名。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
final class InPlaceNamingTests: XCTestCase {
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
        main.window?.setFrame(NSRect(x: 0, y: 0, width: 900, height: 640), display: false)
        main.window?.contentView?.layoutSubtreeIfNeeded()
        mains.append(main)
        return main
    }

    /// 没有任何模态窗口、没有警告框：命令同步返回就说明没有 runModal（那会一直卡在这里）。
    private func assertNoAlert(_ main: MainWindowController, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(NSApp.modalWindow, "no modal window", file: file, line: line)
        XCTAssertNil(main.window?.attachedSheet, "no sheet", file: file, line: line)
        XCTAssertFalse(NSApp.windows.contains { $0.isVisible && String(describing: type(of: $0)).contains("Alert") },
                       "no NSAlert panel", file: file, line: line)
    }

    private func enter(_ text: String, into field: NSTextField?) throws {
        let editor = try XCTUnwrap(field?.currentEditor() as? NSTextView, "the field is being edited")
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private func press(_ selector: Selector, in field: NSTextField?) throws {
        let editor = try XCTUnwrap(field?.currentEditor() as? NSTextView, "the field is being edited")
        editor.doCommand(by: selector)
    }

    private let returnKey = #selector(NSResponder.insertNewline(_:))
    private let escKey = #selector(NSResponder.cancelOperation(_:))

    private func sidebarTitles(_ main: MainWindowController) -> [String] {
        main.sidebar.rowsForTesting.compactMap(\.item).filter {
            switch $0.view {
            case .project, .area: true
            default: false
            }
        }.map(\.title)
    }

    // MARK: 新建项目、领域

    func testNewProjectIsNamedInTheSidebarRowAndCreatedOnReturnInTheCurrentArea() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let work = try store.createArea("工作")
        _ = try store.createProject("周报", area: work)
        let main = window(store)
        main.show(.area(work))
        let undoBefore = store.history.undoCommandID
        main.handler.perform("project.create")
        assertNoAlert(main)
        let field = try XCTUnwrap(main.sidebar.editingFieldForTesting, "a sidebar row is being named")
        XCTAssertEqual(field.placeholderString, "新建项目")
        XCTAssertEqual(main.sidebar.editingRowForTesting.flatMap { main.sidebar.rowsForTesting[$0].item?.depth }, 1,
                       "the new row sits in the area, indented like its projects")
        XCTAssertEqual(main.sidebar.tableForTesting.selectedRow, main.sidebar.editingRowForTesting, "and is selected")
        XCTAssertFalse(field.isBordered)
        XCTAssertFalse(field.isBezeled)
        XCTAssertEqual(field.font, Theme.Font.sidebar, "the row's own font")
        XCTAssertEqual((field.currentEditor() as? NSTextView)?.drawsBackground, false, "no white editor box")
        XCTAssertTrue(try store.sidebar().projects.count == 1, "nothing is written while naming")
        XCTAssertEqual(store.history.undoCommandID, undoBefore)

        try enter("罗马度假", into: field)
        try press(returnKey, in: field)
        let made = try XCTUnwrap(try store.sidebar().projects.first { $0.title == "罗马度假" })
        XCTAssertEqual(made.areaID, work, "in the area the current list is")
        XCTAssertEqual(main.currentView, .project(made.id), "the new project opens")
        XCTAssertNil(main.sidebar.editingFieldForTesting)
        XCTAssertEqual(store.history.undoCommandID, "project.create")
        try store.undo()
        XCTAssertNil(try store.sidebar().projects.first { $0.title == "罗马度假" }, "one undo removes it")
    }

    func testNewProjectInAProjectGoesIntoThatProjectsArea() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let work = try store.createArea("工作")
        let weekly = try store.createProject("周报", area: work)
        let main = window(store)
        main.show(.project(weekly))
        main.handler.perform("project.create")
        let field = main.sidebar.editingFieldForTesting
        try enter("年终总结", into: field)
        try press(returnKey, in: field)
        XCTAssertEqual(try store.sidebar().projects.first { $0.title == "年终总结" }?.areaID, work)
    }

    func testAnEmptyNameOrEscLeavesNoProjectAndNoUndo() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        main.show(.today)
        let undoBefore = store.history.undoCommandID
        for key in [returnKey, escKey] {
            main.handler.perform("project.create")
            let field = main.sidebar.editingFieldForTesting
            if key == escKey { try enter("半截名字", into: field) } else { try enter("   ", into: field) }
            try press(key, in: field)
            XCTAssertNil(main.sidebar.editingFieldForTesting)
            XCTAssertTrue(try store.sidebar().projects.isEmpty, "nothing left behind")
            XCTAssertEqual(sidebarTitles(main), [], "the draft row is gone")
            XCTAssertEqual(store.history.undoCommandID, undoBefore, "no undo entry")
            XCTAssertEqual(main.currentView, .today, "the list stays")
            XCTAssertEqual(main.sidebar.tableForTesting.selectedRow,
                           main.sidebar.rowsForTesting.firstIndex { $0.shape == .item(.today) }, "selection goes back")
        }
    }

    func testNewAreaIsNamedAtTheEndOfTheSidebar() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try store.createArea("工作")
        let main = window(store)
        main.show(.today)
        main.handler.perform("area.create")
        assertNoAlert(main)
        let field = try XCTUnwrap(main.sidebar.editingFieldForTesting)
        XCTAssertEqual(field.placeholderString, "新建领域")
        XCTAssertEqual(main.sidebar.editingRowForTesting, main.sidebar.rowsForTesting.count - 1, "at the end")
        XCTAssertEqual(field.font, Theme.Font.sidebarArea, "the area rows' bold font")
        try enter("家庭", into: field)
        try press(returnKey, in: field)
        let areas = try store.sidebar().areas
        XCTAssertEqual(areas.map(\.title), ["工作", "家庭"])
        XCTAssertEqual(main.currentView, .area(areas[1].id))
        XCTAssertEqual(store.history.undoCommandID, "area.create")

        let undoBefore = store.history.undoCommandID
        main.handler.perform("area.create")
        try press(escKey, in: main.sidebar.editingFieldForTesting)
        main.handler.perform("area.create")
        try press(returnKey, in: main.sidebar.editingFieldForTesting)
        XCTAssertEqual(try store.sidebar().areas.count, 2, "Esc and an empty Return leave no area")
        XCTAssertEqual(store.history.undoCommandID, undoBefore)
    }

    // MARK: 侧边栏原地改名

    /// N14：底栏「+ 新建列表」弹窗里点一行，和菜单命令一样在侧边栏里原地起名。
    func testTheNewListPopupRowsStartTheInlineDrafts() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        main.window?.orderFront(nil)
        main.sidebar.newListButton.performClick(nil)
        let menu = try XCTUnwrap(main.sidebar.newListPanel.controller as? NewListMenuController)
        XCTAssertTrue(main.sidebar.newListPanel.parent === main.window)
        menu.runRow(1)
        XCTAssertEqual(try XCTUnwrap(main.sidebar.editingFieldForTesting).placeholderString, "新建领域")
        try press(escKey, in: main.sidebar.editingFieldForTesting)
        main.sidebar.newListButton.performClick(nil)
        try XCTUnwrap(main.sidebar.newListPanel.controller as? NewListMenuController).runRow(0)
        XCTAssertEqual(try XCTUnwrap(main.sidebar.editingFieldForTesting).placeholderString, "新建项目")
        try press(escKey, in: main.sidebar.editingFieldForTesting)
    }

    func testDoubleClickingASidebarProjectOrAreaRenamesItInPlace() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let work = try store.createArea("工作")
        let weekly = try store.createProject("周报", area: work)
        let main = window(store)
        main.show(.today)
        for (view, new) in [(ViewID.project(weekly), "周报 2027"), (.area(work), "上班")] {
            let row = try XCTUnwrap(main.sidebar.rowsForTesting.firstIndex { $0.shape == .item(view) })
            main.sidebar.doubleClick(row: row)
            assertNoAlert(main)
            let field = try XCTUnwrap(main.sidebar.editingFieldForTesting, "double-click edits \(view)")
            XCTAssertEqual(field.stringValue, view == .area(work) ? "工作" : "周报")
            // 空名字：原名不变。
            try enter("  ", into: field)
            try press(returnKey, in: field)
            XCTAssertNil(main.sidebar.editingFieldForTesting)
            main.sidebar.doubleClick(row: row)
            try enter("别的名字", into: main.sidebar.editingFieldForTesting)
            try press(escKey, in: main.sidebar.editingFieldForTesting)
            main.sidebar.doubleClick(row: row)
            try enter(new, into: main.sidebar.editingFieldForTesting)
            try press(returnKey, in: main.sidebar.editingFieldForTesting)
        }
        XCTAssertEqual(try store.sidebar().projects.map(\.title), ["周报 2027"])
        XCTAssertEqual(try store.sidebar().areas.map(\.title), ["上班"])
    }

    func testTheSidebarAreaMenusRenameEditsTheRowInPlace() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.createArea("工作")
        let main = window(store)
        main.show(.today)
        let row = try XCTUnwrap(main.sidebar.rowsForTesting.firstIndex { $0.shape == .item(.area(a)) })
        let item = try XCTUnwrap(main.sidebar.contextMenu(forRow: row)?.items.first { $0.title == "重命名" })
        _ = item.target?.perform(item.action, with: item)
        assertNoAlert(main)
        XCTAssertEqual(main.sidebar.editingRowForTesting, row, "the sidebar row itself is edited")
        try enter("教英语", into: main.sidebar.editingFieldForTesting)
        try press(returnKey, in: main.sidebar.editingFieldForTesting)
        XCTAssertEqual(try store.sidebar().areas.map(\.title), ["教英语"])
    }

    // MARK: 分组标题

    private func listTitles(_ main: MainWindowController) -> [String] {
        main.list.modelForTesting.rows.filter { $0.kind == .task || $0.kind == .header }
            .map { $0.kind == .header ? "#\($0.title)" : $0.title }
    }

    func testNewHeadingIsInsertedUnderTheSelectedToDoAndNamedInTheRow() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let flights = try store.create(title: "订机票", notes: "", in: .project(p), after: nil)
        _ = try store.create(title: "订酒店", notes: "", in: .project(p), after: flights)
        let todo = try store.createHeading("要做的", in: p)
        _ = try store.create(title: "逛广场", notes: "", in: .heading(todo), after: nil)
        let main = window(store)
        main.show(.project(p))
        main.list.selectIDs([flights])
        let undoBefore = store.history.undoCommandID
        main.handler.perform("heading.create")
        assertNoAlert(main)
        let field = try XCTUnwrap(main.list.headingEditorForTesting, "the new heading row is being named")
        XCTAssertEqual(field.placeholderString, "新分组标题")
        XCTAssertEqual(field.font, Theme.Font.heading, "the heading row's style")
        XCTAssertFalse(field.isBezeled)
        XCTAssertEqual((field.currentEditor() as? NSTextView)?.drawsBackground, false, "no editor box")
        XCTAssertEqual(listTitles(main), ["订机票", "#", "订酒店", "#要做的", "逛广场"], "right under the selected to-do")
        XCTAssertEqual(store.history.undoCommandID, undoBefore, "nothing written yet")

        try enter("准备", into: field)
        try press(returnKey, in: field)
        XCTAssertNil(main.list.headingEditorForTesting)
        XCTAssertEqual(listTitles(main), ["订机票", "#准备", "订酒店", "#要做的", "逛广场"])
        XCTAssertEqual(store.history.undoCommandID, "heading.create")
        try store.undo()
        XCTAssertEqual(try store.headings(in: p).map(\.title), ["要做的"], "one undo removes it")
        XCTAssertEqual(listTitles(main), ["订机票", "订酒店", "#要做的", "逛广场"])
    }

    func testANewHeadingWithoutSelectionGoesAtTheEndAndEmptyOrEscRemovesIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        _ = try store.create(title: "订机票", notes: "", in: .project(p), after: nil)
        let main = window(store)
        main.show(.project(p))
        let undoBefore = store.history.undoCommandID
        for key in [returnKey, escKey] {
            main.handler.perform("heading.create")
            XCTAssertEqual(listTitles(main), ["订机票", "#"], "at the end")
            if key == escKey { try enter("准备", into: main.list.headingEditorForTesting) }
            try press(key, in: main.list.headingEditorForTesting)
            XCTAssertNil(main.list.headingEditorForTesting)
            XCTAssertEqual(listTitles(main), ["订机票"], "removed")
            XCTAssertTrue(try store.headings(in: p).isEmpty)
            XCTAssertEqual(store.history.undoCommandID, undoBefore, "no undo entry")
        }
    }

    func testNewHeadingWithSelectionMovesTheSelectedToDosUnderIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let a = try store.create(title: "订机票", notes: "", in: .project(p), after: nil)
        let b = try store.create(title: "订酒店", notes: "", in: .project(p), after: a)
        let c = try store.create(title: "换欧元", notes: "", in: .project(p), after: b)
        let main = window(store)
        main.show(.project(p))
        main.list.selectIDs([a, c])
        main.handler.perform("heading.create_from_selection")
        assertNoAlert(main)
        XCTAssertEqual(listTitles(main), ["订酒店", "#", "订机票", "换欧元"], "the selection sits under the new heading")
        try enter("出发前", into: main.list.headingEditorForTesting)
        try press(returnKey, in: main.list.headingEditorForTesting)
        XCTAssertEqual(listTitles(main), ["订酒店", "#出发前", "订机票", "换欧元"])
        let h = try XCTUnwrap(try store.headings(in: p).first)
        XCTAssertEqual(try store.task(a).headingID, h.id)
        XCTAssertEqual(try store.task(c).headingID, h.id)
        XCTAssertEqual(store.history.undoCommandID, "heading.create")
        try store.undo()
        XCTAssertNil(try store.task(a).headingID, "one undo puts them back")
    }

    func testDoubleClickingAHeadingOrItsRenameMenuEditsItInPlace() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let h = try store.createHeading("要做的", in: p)
        _ = try store.create(title: "逛广场", notes: "", in: .heading(h), after: nil)
        let main = window(store)
        main.show(.project(p))
        let row = try XCTUnwrap(main.list.modelForTesting.rows.firstIndex { $0.headingID == h })
        main.list.doubleClick(row: row)
        assertNoAlert(main)
        let field = try XCTUnwrap(main.list.headingEditorForTesting, "double-click edits the heading")
        XCTAssertEqual(field.stringValue, "要做的")
        try enter(" ", into: field)
        try press(returnKey, in: field)
        XCTAssertEqual(try store.headings(in: p).map(\.title), ["要做的"], "an empty name keeps the old one")

        main.list.performHeadingAction("heading.rename", on: h)
        assertNoAlert(main)
        try enter("别改", into: main.list.headingEditorForTesting)
        try press(escKey, in: main.list.headingEditorForTesting)
        XCTAssertEqual(try store.headings(in: p).map(\.title), ["要做的"], "Esc keeps the old name")
        XCTAssertEqual(listTitles(main), ["#要做的", "逛广场"])

        main.list.performHeadingAction("heading.rename", on: h)
        try enter("在罗马", into: main.list.headingEditorForTesting)
        try press(returnKey, in: main.list.headingEditorForTesting)
        XCTAssertEqual(try store.headings(in: p).map(\.title), ["在罗马"])
        XCTAssertEqual(listTitles(main), ["#在罗马", "逛广场"])
    }
}
