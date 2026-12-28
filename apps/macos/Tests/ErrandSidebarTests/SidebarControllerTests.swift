// 侧边栏与移动弹窗的 AppKit 控制器，在真实 NSTableView / NSTextField 上测，不上屏。

import AppKit
import ErrandList
import ErrandCoreStore
import ErrandStore
import ErrandCommands
import ErrandTestSupport
import XCTest
@testable import ErrandSidebar

@MainActor
final class SidebarControllerTests: XCTestCase {
    // 断言里的读屏和标题文案是中文：固定界面语言。
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func defaults() -> UserDefaults {
        scratchDefaults()
    }

    private func pasteboard(_ ids: [TaskID]) -> NSPasteboard {
        let pb = NSPasteboard(name: .init("errand.test.\(UUID())"))
        pb.clearContents()
        pb.writeObjects(ids.map { id in
            let item = NSPasteboardItem()
            item.setString(id, forType: .errandIDs)
            return item
        })
        return pb
    }

    func testCountsRefreshSynchronouslyAfterACommand() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let sidebar = SidebarController(store: store, defaults: defaults())
        _ = sidebar.view
        XCTAssertEqual(sidebar.items.first { $0.view == .inbox }?.count, 0)
        _ = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        // 同一轮主线程内已经刷新，远小于 T02 的 100ms
        XCTAssertEqual(sidebar.items.first { $0.view == .inbox }?.count, 1)
        let cell = try XCTUnwrap(sidebar.tableForTesting.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTableCellView)
        XCTAssertEqual(cell.accessibilityLabel(), "收件箱，1 项")
    }

    func testSelectingARowSwitchesTheList() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let p = try store.createProject("P")
        let sidebar = SidebarController(store: store, defaults: defaults())
        var selected: [ViewID] = []
        sidebar.onSelect = { selected.append($0) }
        _ = sidebar.view
        let row = try XCTUnwrap(sidebar.rowsForTesting.firstIndex { $0.shape == .item(.project(p)) })
        sidebar.tableForTesting.selectRowIndexes([row], byExtendingSelection: false)
        XCTAssertEqual(selected, [.project(p)])
    }

    func testDraggingTasksOntoAProjectRowMovesThemAndHighlightsTheTarget() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let p = try store.createProject("P")
        let a = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        let sidebar = SidebarController(store: store, defaults: defaults())
        _ = sidebar.view
        let table = sidebar.tableForTesting
        let row = try XCTUnwrap(sidebar.rowsForTesting.firstIndex { $0.shape == .item(.project(p)) })
        let drag = FakeDrag(pasteboard([a]))

        XCTAssertEqual(sidebar.tableView(table, validateDrop: drag, proposedRow: row, proposedDropOperation: .on), .move)
        XCTAssertEqual(sidebar.dropRowForTesting, row)
        XCTAssertTrue(sidebar.tableView(table, acceptDrop: drag, row: row, dropOperation: .on))
        XCTAssertNil(sidebar.dropRowForTesting)
        XCTAssertEqual(try store.query(.project(p)).rows.map(\.id), [a])
        XCTAssertEqual(try store.task(a).when, .anytime)
    }

    /// K4：项目在侧边栏里拖到另一个领域上就移过去（Things）；拖到别的项目上不行。
    func testDraggingAProjectOntoAnAreaMovesTheProject() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let home = try store.createArea("家")
        let work = try store.createArea("工作")
        let p = try store.createProject("搬家", area: home)
        let other = try store.createProject("别的")
        let sidebar = SidebarController(store: store, defaults: defaults())
        _ = sidebar.view
        let table = sidebar.tableForTesting
        let from = try XCTUnwrap(sidebar.rowsForTesting.firstIndex { $0.shape == .item(.project(p)) })
        let writer = try XCTUnwrap(sidebar.tableView(table, pasteboardWriterForRow: from) as? NSPasteboardItem)
        XCTAssertEqual(writer.string(forType: .errandIDs), p, "project rows can be dragged")
        let areaRow = try XCTUnwrap(sidebar.rowsForTesting.firstIndex { $0.shape == .item(.area(work)) })
        // N6：领域行也能拖（排序），但带的是领域自己的类型，不会被当成项目或任务放进别处。
        let areaWriter = try XCTUnwrap(sidebar.tableView(table, pasteboardWriterForRow: areaRow) as? NSPasteboardItem)
        XCTAssertNil(areaWriter.string(forType: .errandIDs), "an area is not dragged as a project or to-do")
        let drag = FakeDrag(pasteboard([p]))
        let onProject = try XCTUnwrap(sidebar.rowsForTesting.firstIndex { $0.shape == .item(.project(other)) })
        XCTAssertEqual(sidebar.tableView(table, validateDrop: drag, proposedRow: onProject, proposedDropOperation: .on), [],
                       "a project cannot go into a project")
        XCTAssertEqual(sidebar.tableView(table, validateDrop: drag, proposedRow: areaRow, proposedDropOperation: .on), .move)
        XCTAssertTrue(sidebar.tableView(table, acceptDrop: drag, row: areaRow, dropOperation: .on))
        XCTAssertEqual(try store.sidebar().projects.first { $0.id == p }?.areaID, work)
    }

    /// K4：点折叠箭头时按着 ⌘ / ⌥⌘ 就是全部翻转 / 只展开这一个（Things）。
    func testModifierClicksOnTheDisclosureReachTheModel() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let a = try store.createArea("家")
        let b = try store.createArea("工作")
        let sidebar = SidebarController(store: store, defaults: defaults())
        _ = sidebar.view
        sidebar.toggle(area: a, flags: [.command])
        XCTAssertEqual(sidebar.items.filter { if case .area = $0.view { $0.isCollapsed } else { false } }.count, 2)
        sidebar.toggle(area: b, flags: [.command, .option])
        XCTAssertEqual(sidebar.items.first { $0.view == .area(b) }?.isCollapsed, false)
        XCTAssertEqual(sidebar.items.first { $0.view == .area(a) }?.isCollapsed, true)
        sidebar.toggle(area: a, flags: [])
        XCTAssertEqual(sidebar.items.first { $0.view == .area(a) }?.isCollapsed, false, "a plain click toggles just this one")
        XCTAssertEqual(sidebar.items.first { $0.view == .area(b) }?.isCollapsed, false)
    }

    /// K4：领域行的右键菜单有「标签…」（Things 一样给领域打标签）；L2 加了重命名、删除领域…。
    func testAnAreaRowHasATagsContextMenu() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let a = try store.createArea("家")
        let sidebar = SidebarController(store: store, defaults: defaults())
        var asked: [String] = []
        sidebar.onEditAreaTags = { asked.append($0) }
        _ = sidebar.view
        let row = try XCTUnwrap(sidebar.rowsForTesting.firstIndex { $0.shape == .item(.area(a)) })
        let menu = try XCTUnwrap(sidebar.contextMenu(forRow: row))
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title), ["标签…", "重命名", "删除领域…", "共享"])
        let item = try XCTUnwrap(menu.items.first)
        _ = item.target?.perform(item.action, with: item)
        XCTAssertEqual(asked, [a])
    }

    func testUpcomingAndLogbookAreNotDropTargets() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let sidebar = SidebarController(store: store, defaults: defaults())
        _ = sidebar.view
        let drag = FakeDrag(pasteboard(["x"]))
        for view in [ViewID.upcoming, .logbook] {
            let row = try XCTUnwrap(sidebar.rowsForTesting.firstIndex { $0.shape == .item(view) })
            XCTAssertEqual(sidebar.tableView(sidebar.tableForTesting, validateDrop: drag, proposedRow: row, proposedDropOperation: .on), [])
        }
    }

    /// N16：别的窗口删东西、清空垃圾箱，这个窗口的垃圾箱行跟着出现、消失；选中的那一行不跳。
    func testTrashRowFollowsChangesFromAnyWindowWithoutMovingTheSelection() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let p = try store.createProject("P")
        let sidebar = SidebarController(store: store, defaults: defaults())
        _ = sidebar.view
        sidebar.select(.project(p))
        let table = sidebar.tableForTesting
        func trashRow() -> Int? { sidebar.rowsForTesting.firstIndex { $0.shape == .item(.trash) } }
        func selected() -> ViewID? { table.selectedRow >= 0 ? sidebar.rowsForTesting[table.selectedRow].item?.view : nil }
        XCTAssertNil(trashRow())
        XCTAssertEqual(table.numberOfRows, sidebar.rowsForTesting.count)

        let a = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        try store.delete([a])
        XCTAssertNotNil(trashRow(), "appears at once")
        XCTAssertEqual(table.numberOfRows, sidebar.rowsForTesting.count)
        XCTAssertEqual(selected(), .project(p), "the selection stays on the project")

        try store.base.emptyTrash()
        XCTAssertNil(trashRow(), "gone after Empty Trash")
        XCTAssertEqual(selected(), .project(p))
    }

    /// N16：垃圾箱打开着时清空，行留着、选中不变；切走之后收起。藏起来时不能当放置目标。
    func testAnOpenTrashStaysUntilNavigatingAwayAndAHiddenTrashTakesNoDrops() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        try store.delete([a])
        let sidebar = SidebarController(store: store, defaults: defaults())
        _ = sidebar.view
        let table = sidebar.tableForTesting
        func trashRow() -> Int? { sidebar.rowsForTesting.firstIndex { $0.shape == .item(.trash) } }
        sidebar.select(.trash)
        try store.base.emptyTrash()
        let row = try XCTUnwrap(trashRow(), "kept while open")
        XCTAssertEqual(table.selectedRow, row)
        XCTAssertEqual(sidebar.selectedView, .trash)

        var opened: [ViewID] = []
        sidebar.onSelect = { opened.append($0) }
        let inbox = try XCTUnwrap(sidebar.rowsForTesting.firstIndex { $0.shape == .item(.inbox) })
        table.selectRowIndexes([inbox], byExtendingSelection: false)
        XCTAssertEqual(opened, [.inbox])
        XCTAssertNil(trashRow(), "collapses once the user leaves")
        XCTAssertEqual(table.numberOfRows, sidebar.rowsForTesting.count)
        XCTAssertEqual(sidebar.rowsForTesting[table.selectedRow].item?.view, .inbox)

        // 没有垃圾箱这一行：任务拖到日志下面任何一行都不会放进垃圾箱。
        let b = try store.create(title: "b", notes: "", in: .inbox, after: nil)
        let drag = FakeDrag(pasteboard([b]))
        for r in 0..<sidebar.rowsForTesting.count {
            _ = sidebar.tableView(table, validateDrop: drag, proposedRow: r, proposedDropOperation: .on)
            _ = sidebar.tableView(table, acceptDrop: drag, row: r, dropOperation: .on)
        }
        XCTAssertTrue(try store.query(.trash).rows.isEmpty, "nothing could be dropped on a hidden Trash")
    }

    /// H2：组间的空行不能选、不能放；行高按 Things（组内紧凑，空行更矮）。
    func testGapRowsAreNotSelectableAndRowsAreCompact() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let sidebar = SidebarController(store: store, defaults: defaults())
        _ = sidebar.view
        let table = sidebar.tableForTesting
        XCTAssertEqual(sidebar.rowsForTesting[1].shape, .gap)
        XCTAssertFalse(sidebar.tableView(table, shouldSelectRow: 1))
        XCTAssertTrue(sidebar.tableView(table, shouldSelectRow: 2))
        XCTAssertEqual(sidebar.tableView(table, heightOfRow: 2), SidebarController.itemHeight)
        XCTAssertLessThanOrEqual(SidebarController.itemHeight, 24)
        XCTAssertLessThan(sidebar.tableView(table, heightOfRow: 1), SidebarController.itemHeight)
        let drag = FakeDrag(pasteboard(["x"]))
        XCTAssertEqual(sidebar.tableView(table, validateDrop: drag, proposedRow: 1, proposedDropOperation: .on), [])
        sidebar.select(.today)
        XCTAssertEqual(table.selectedRow, 2)
    }

    /// N22：横线那一行——上下各留一个组间距，和选中行一样左右缩进，颜色是系统的分隔线色。
    func testTheSeparatorRowIsAThinInsetLineWithAGroupGapOnBothSides() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        _ = try store.createProject("P")
        let sidebar = SidebarController(store: store, defaults: defaults())
        sidebar.view.frame = NSRect(x: 0, y: 0, width: 240, height: 600)
        sidebar.view.layoutSubtreeIfNeeded()
        let table = sidebar.tableForTesting
        let row = try XCTUnwrap(sidebar.rowsForTesting.firstIndex { $0.shape == .separator })
        XCTAssertEqual(table.rect(ofRow: row).height, 2 * SidebarController.gapHeight + 1)
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarSeparatorView)
        cell.layoutSubtreeIfNeeded()
        let line = cell.lineRect
        XCTAssertEqual(line.height, 1)
        XCTAssertEqual(line.minY, SidebarController.gapHeight)
        XCTAssertEqual(line.minX, SidebarRowView.inset, "starts where a selected row's grey starts")
        XCTAssertEqual(cell.bounds.width - line.maxX, SidebarRowView.inset)
        XCTAssertFalse(cell.isAccessibilityElement())
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            cell.appearance = NSAppearance(named: name)
            let rep = try XCTUnwrap(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
            cell.cacheDisplay(in: cell.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / cell.bounds.width
            func alpha(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? 0
            }
            XCTAssertGreaterThan(alpha(120, line.midY), 0.03, "\(name): the line is drawn")
            XCTAssertEqual(alpha(4, line.midY), 0, "\(name): not outside the inset")
            XCTAssertEqual(alpha(120, 4), 0, "\(name): nothing in the gap above")
        }
    }

    /// N22：横线跟着第一个 / 最后一个自己的列表出现、消失；不能选，方向键跳过它，任务放不上去，没有右键菜单。
    func testTheSeparatorFollowsLiveAndCannotBeSelectedOrDroppedOn() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let sidebar = SidebarController(store: store, defaults: defaults())
        _ = sidebar.view
        let table = sidebar.tableForTesting
        func line() -> Int? { sidebar.rowsForTesting.firstIndex { $0.shape == .separator } }
        XCTAssertNil(line())
        let bare = table.numberOfRows
        let work = try store.createArea("工作")
        let row = try XCTUnwrap(line(), "appears with the first area")
        XCTAssertEqual(table.numberOfRows, bare + 2)

        XCTAssertFalse(sidebar.tableView(table, shouldSelectRow: row))
        XCTAssertNil(sidebar.tableView(table, pasteboardWriterForRow: row))
        XCTAssertNil(sidebar.contextMenu(forRow: row))
        let a = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        for op in [NSTableView.DropOperation.on, .above] {
            XCTAssertEqual(sidebar.tableView(table, validateDrop: FakeDrag(pasteboard([a])), proposedRow: row, proposedDropOperation: op), [])
            XCTAssertNil(sidebar.dropRowForTesting)
        }
        XCTAssertFalse(sidebar.tableView(table, acceptDrop: FakeDrag(pasteboard([a])), row: row, dropOperation: .on))

        func press(_ key: UInt16, _ character: Int) throws {
            let text = String(UnicodeScalar(character)!)
            table.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0, windowNumber: 0,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: key)))
        }
        sidebar.select(.logbook)
        try press(125, NSDownArrowFunctionKey)
        XCTAssertEqual(sidebar.selectedView, .area(work), "↓ skips the line")
        try press(126, NSUpArrowFunctionKey)
        XCTAssertEqual(sidebar.selectedView, .logbook, "↑ skips it too")

        try store.base.deleteArea(work)
        XCTAssertNil(line(), "gone with the last one")
        XCTAssertEqual(table.numberOfRows, bare)
        try store.base.undo()
        XCTAssertNotNil(line(), "undo brings it back")
        try store.base.redo()
        XCTAssertNil(line())
        XCTAssertEqual(table.numberOfRows, bare)
    }

    func testTodayShowsTheRedDuePillOnlyWhenSomethingIsDue() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .today, after: nil)
        let sidebar = SidebarController(store: store, defaults: defaults())
        _ = sidebar.view
        func todayCell() throws -> SidebarCellView {
            let row = try XCTUnwrap(sidebar.rowsForTesting.firstIndex { $0.shape == .item(.today) })
            return try XCTUnwrap(sidebar.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView)
        }
        XCTAssertTrue(try todayCell().duePill.isHidden)
        try store.setDeadline([a], d)
        let cell = try todayCell()
        XCTAssertFalse(cell.duePill.isHidden)
        XCTAssertEqual(cell.duePill.stringValue, "1")
        XCTAssertTrue(cell.badge.isHidden, "nothing left for the grey number")
        XCTAssertEqual(cell.accessibilityLabel(), "今天，1 项到期或已过期")
        _ = try store.create(title: "b", notes: "", in: .today, after: nil)
        XCTAssertEqual(try todayCell().badge.stringValue, "1")
        XCTAssertEqual(try todayCell().accessibilityLabel(), "今天，1 项到期或已过期，另有 1 项")
        try store.setDeadline([a], nil)
        XCTAssertEqual(try todayCell().accessibilityLabel(), "今天，2 项")
    }

    /// N36：红色小块的右边和灰色数字对齐（sidebar-deadlines-mac.png）；没有灰色数字时它自己靠右，不留空位。
    func testTheRedPillTakesTheGreyNumbersPlaceWhenThereIsNone() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        let sidebar = SidebarController(store: store, defaults: defaults())
        sidebar.view.frame = NSRect(x: 0, y: 0, width: 240, height: 500)
        func cell(_ view: ViewID) throws -> SidebarCellView {
            let row = try XCTUnwrap(sidebar.rowsForTesting.firstIndex { $0.shape == .item(view) })
            let cell = try XCTUnwrap(sidebar.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView)
            cell.layoutSubtreeIfNeeded()
            return cell
        }
        let grey = try cell(.inbox).badge.frame.maxX
        try store.setDeadline([a], d)
        XCTAssertFalse(try cell(.inbox).duePill.isHidden, "the Inbox has a red number too")
        XCTAssertEqual(try cell(.inbox).duePill.frame.maxX, grey, accuracy: 3)
        _ = try store.create(title: "b", notes: "", in: .inbox, after: nil)
        XCTAssertLessThan(try cell(.inbox).duePill.frame.maxX, try cell(.inbox).badge.frame.minX, "red first, then grey")
    }

    func testBottomBarOffersNewProjectNewAreaAndSettings() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let sidebar = SidebarController(store: store, defaults: defaults())
        var commands: [String] = []
        sidebar.onCommand = { commands.append($0) }
        _ = sidebar.view
        // 「+ 新建列表」的弹窗（N14）：两行，点哪一行执行哪个命令，见 NewListMenuTests。
        XCTAssertEqual(sidebar.newListRows.map(\.command), ["project.create", "area.create"])
        XCTAssertEqual(sidebar.newListRows.map(\.title), ["新建项目", "新建领域"])
        sidebar.settingsButton.performClick(nil)
        XCTAssertEqual(commands, ["app.settings"])
        XCTAssertEqual(sidebar.newListButton.title, "新建列表")
    }

    func testLeftArrowCollapsesTheSelectedAreaAndItSticks() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let work = try store.createArea("工作")
        let p = try store.createProject("P", area: work)
        let prefs = defaults()
        let sidebar = SidebarController(store: store, defaults: prefs)
        _ = sidebar.view
        sidebar.select(.area(work))
        let left = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                                  isARepeat: false, keyCode: 123))
        sidebar.tableForTesting.keyDown(with: left)
        XCTAssertFalse(sidebar.items.contains { $0.view == .project(p) })
        let again = SidebarController(store: store, defaults: prefs)
        XCTAssertFalse(again.items.contains { $0.view == .project(p) })
    }
}

@MainActor
final class QuickMoveControllerTests: XCTestCase {
    // 断言里的读屏和标题文案是中文：固定界面语言。
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func type(_ text: String, in c: QuickMoveController) {
        c.field.stringValue = text
        c.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }

    private func press(_ selector: Selector, in c: QuickMoveController, textView: NSTextView = NSTextView()) -> Bool {
        c.control(c.field, textView: textView, doCommandBy: selector)
    }

    func testOpenFilterArrowAndConfirmMovesEverySelectedTask() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let work = try store.createArea("工作")
        let move = try store.createProject("搬家", area: work)
        let read = try store.createProject("搬砖手册", area: work)
        let a = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "b", notes: "", in: .inbox, after: a)
        var confirmed: ([TaskID], MoveDestination)?
        let c = QuickMoveController(snapshot: try store.sidebar(), ids: [a, b]) { confirmed = ($0, $1) }
        _ = c.view

        type("搬", in: c)
        XCTAssertEqual(c.visibleTitles, ["搬家", "搬砖手册"])
        XCTAssertTrue(press(#selector(NSResponder.moveDown(_:)), in: c))
        XCTAssertEqual(c.highlightedTitle, "搬砖手册")
        XCTAssertTrue(press(#selector(NSResponder.moveUp(_:)), in: c))
        XCTAssertTrue(press(#selector(NSResponder.insertNewline(_:)), in: c))

        let (ids, destination) = try XCTUnwrap(confirmed)
        XCTAssertEqual(ids, [a, b])
        XCTAssertEqual(destination, .project(move))
        try store.move(ids, to: destination)
        XCTAssertEqual(try store.query(.project(move)).rows.map(\.id), [a, b])
        _ = read
    }

    func testCompositionNeitherFiltersNorConfirms() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        _ = try store.createProject("搬家")
        var confirmed = false
        let c = QuickMoveController(snapshot: try store.sidebar(), ids: ["x"]) { _, _ in confirmed = true }
        _ = c.view
        let composing = NSTextView()
        composing.setMarkedText("ban", selectedRange: NSRange(location: 3, length: 0),
                                replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(press(#selector(NSResponder.insertNewline(_:)), in: c, textView: composing),
                       "Return goes to the IME to pick a candidate")
        XCTAssertFalse(confirmed)
    }

    func testEscapeCancels() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        var cancelled = false
        let c = QuickMoveController(snapshot: try store.sidebar(), ids: ["x"], onConfirm: { _, _ in }, onCancel: { cancelled = true })
        _ = c.view
        XCTAssertTrue(press(#selector(NSResponder.cancelOperation(_:)), in: c))
        XCTAssertTrue(cancelled)
    }
}

/// 只提供拖放回调会读的那部分 NSDraggingInfo。
@MainActor
final class FakeDrag: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    init(_ pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 0 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}

// L3：有截止日的项目在侧边栏右边显示（sidebar-deadlines-mac.png）：今天到期或已过期红字，一周内灰字「还剩 N 天」，
// 再往后灰色的短日期。
@MainActor
final class SidebarDeadlineTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    func testTheTextFollowsThings() {
        func f(_ day: LocalDay) -> String {
            let t = RowFormat.sidebarDeadline(day, today: d)
            return t.isDue ? "red:\(t.text)" : t.text
        }
        XCTAssertEqual(f(d), "red:今天")
        XCTAssertEqual(f(d.adding(days: -2)), "red:已过 2 天")
        XCTAssertEqual(f(d.adding(days: 4)), "还剩 4 天")
        XCTAssertEqual(f(d.adding(days: 7)), "还剩 7 天")
        XCTAssertEqual(f(d.adding(days: 8)), "12月26日")
        L10n.current = Localizer(languages: ["en"])
        XCTAssertEqual(RowFormat.sidebarDeadline(d, today: d).text, "today")
        XCTAssertEqual(RowFormat.sidebarDeadline(d.adding(days: 4), today: d).text, "4d left")
        XCTAssertEqual(RowFormat.sidebarDeadline(d.adding(days: -1), today: d).text, "1d ago")
        XCTAssertEqual(RowFormat.sidebarDeadline(LocalDay(year: 2027, month: 5, day: 16), today: d).text, "5/16")
    }

    func testAProjectRowShowsItsDeadlineAtTheRight() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let a = try store.createArea("SWM")
        let gtd = try store.createProject("Things: GTD", area: a)
        let roam = try store.createProject("RoamCN", area: a)
        _ = try store.createProject("Logo Design", area: a)
        try store.setDeadline([gtd], d)
        try store.setDeadline([roam], d.adding(days: 4))
        let sidebar = SidebarController(store: store, defaults: scratchDefaults())
        _ = sidebar.view
        func cell(_ id: String) throws -> SidebarCellView {
            let row = try XCTUnwrap(sidebar.rowsForTesting.firstIndex { $0.shape == .item(.project(id)) })
            return try XCTUnwrap(sidebar.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView)
        }
        let due = try cell(gtd)
        XCTAssertFalse(due.deadline.isHidden)
        XCTAssertEqual(due.deadline.stringValue, "今天")
        XCTAssertEqual(due.deadline.textColor, Theme.deadlineIcon, "due today is red, the flag's red")
        XCTAssertTrue(due.accessibilityLabel()?.contains("截止 今天") ?? false, due.accessibilityLabel() ?? "")
        let soon = try cell(roam)
        XCTAssertEqual(soon.deadline.stringValue, "还剩 4 天")
        XCTAssertEqual(soon.deadline.textColor, Theme.fg2, "a coming deadline is grey")
        let none = try sidebar.rowsForTesting.firstIndex { $0.item?.title == "Logo Design" }.map {
            try XCTUnwrap(sidebar.tableForTesting.view(atColumn: 0, row: $0, makeIfNecessary: true) as? SidebarCellView)
        }
        XCTAssertTrue(try XCTUnwrap(none).deadline.isHidden)
    }
}
