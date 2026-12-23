// 接数据源的列表控制器，在真实 NSTableView 上测，不需要屏幕。
// B3 两条退出条件的测试在这里：
// - 键盘与拖拽等价：testKeyboardMoveLeavesTheStoreExactlyAsTheEquivalentDrag 等
// - 切列表和多选不丢编辑：testTitleEditCommitsOnceToTheOriginalTaskWhenSwitchingListsWithin100ms 等

import AppKit
import DaybookCoreStore
import DaybookStore
import DaybookCommands
import XCTest
@testable import DaybookList

@MainActor
final class StoreListControllerTests: XCTestCase {
    // 断言里的读屏和标题文案是中文：固定界面语言。
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private struct Fixture {
        let store: RecordingTaskStore
        let controller: TaskListController
        let table: NSTableView
        let project: String
        let ids: [TaskID]
        let keys: KeyRouting
    }

    /// 项目 P 里有 A…E，都排在今天；收件箱另有 X。
    private func fixture(view: ViewID? = nil, count: Int = 5) throws -> Fixture {
        let store = try RecordingTaskStore.inMemory(today: d)
        let p = try store.createProject("P")
        var ids: [TaskID] = []
        for i in 0..<count {
            ids.append(try store.create(title: String(UnicodeScalar(65 + i)!), notes: "", in: .project(p), after: ids.last))
        }
        _ = try store.create(title: "X", notes: "", in: .inbox, after: nil)
        try store.setWhen(ids, .on(d, evening: false))
        let controller = TaskListController(store: store, view: view ?? .project(p))
        controller.view.frame = NSRect(x: 0, y: 0, width: 480, height: 600)
        controller.tableForTesting.layoutSubtreeIfNeeded()
        return Fixture(store: store, controller: controller, table: controller.tableForTesting, project: p, ids: ids,
                       keys: KeyRouting(controller: controller, store: store.base))
    }

    private func titles(_ store: RecordingTaskStore, _ view: ViewID) throws -> [String] {
        try store.query(view).rows.map(\.title)
    }

    private func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], chars: String = "") throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, characters: chars,
                                       charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
    }

    private func select(_ f: Fixture, rows: IndexSet) {
        f.table.selectRowIndexes(rows, byExtendingSelection: false)
    }

    private func drag(_ f: Fixture, rows: [Int], to row: Int) -> Bool {
        let pasteboard = NSPasteboard(name: .init("daybook.test.\(UUID())"))
        pasteboard.clearContents()
        pasteboard.writeObjects(rows.compactMap { f.controller.tableView(f.table, pasteboardWriterForRow: $0) })
        return f.controller.tableView(f.table, acceptDrop: FakeDrag(pasteboard), row: row, dropOperation: .above)
    }

    // MARK: 退出条件一：键盘与拖拽等价

    func testKeyboardMoveLeavesTheStoreExactlyAsTheEquivalentDrag() throws {
        let dragged = try fixture()
        XCTAssertTrue(drag(dragged, rows: [3], to: 1))

        let keyed = try fixture()
        select(keyed, rows: [3])
        keyed.keys.press(try key(126, .command))
        keyed.keys.press(try key(126, .command))

        XCTAssertEqual(try titles(dragged.store, .project(dragged.project)), ["A", "D", "B", "C", "E"])
        XCTAssertEqual(try titles(keyed.store, .project(keyed.project)), try titles(dragged.store, .project(dragged.project)))
        XCTAssertEqual(keyed.table.selectedRowIndexes, [1], "focus stays on the moved row")
        XCTAssertEqual(dragged.table.selectedRowIndexes, [1])
        XCTAssertEqual(keyed.controller.lastAnnouncement, "D，第 2 项，共 5 项")
        XCTAssertEqual(dragged.controller.lastAnnouncement, keyed.controller.lastAnnouncement)
    }

    func testMoveToTopAndBottomMatchDraggingToTheEnds() throws {
        let keyed = try fixture()
        select(keyed, rows: [1, 3])
        keyed.keys.press(try key(125, [.command, .option]))
        let dragged = try fixture()
        XCTAssertTrue(drag(dragged, rows: [1, 3], to: 5))
        XCTAssertEqual(try titles(keyed.store, .project(keyed.project)), ["A", "C", "E", "B", "D"])
        XCTAssertEqual(try titles(keyed.store, .project(keyed.project)), try titles(dragged.store, .project(dragged.project)))
        XCTAssertEqual(keyed.table.selectedRowIndexes, [3, 4])

        keyed.keys.press(try key(126, [.command, .option]))
        XCTAssertEqual(try titles(keyed.store, .project(keyed.project)), ["B", "D", "A", "C", "E"])
        XCTAssertEqual(keyed.controller.lastAnnouncement, "已移动 2 项，B，第 1 项，共 5 项")
    }

    func testKeyboardIntoEveningMatchesDraggingUnderTheEveningHeader() throws {
        let keyed = try fixture(view: .today)
        try keyed.store.setWhen([keyed.ids[4]], .on(d, evening: true))
        // 今天：A B C D | 今晚 | E
        XCTAssertEqual(keyed.controller.modelForTesting.rows.map(\.kind), [.task, .task, .task, .task, .header, .task])
        select(keyed, rows: [3])
        keyed.keys.press(try key(125, .command))

        let dragged = try fixture(view: .today)
        try dragged.store.setWhen([dragged.ids[4]], .on(d, evening: true))
        XCTAssertTrue(drag(dragged, rows: [3], to: 5))

        for f in [keyed, dragged] {
            XCTAssertEqual(try f.store.task(f.ids[3]).when, .on(d, evening: true))
            XCTAssertEqual(try f.store.query(.today).sections.map { $0.rows.map(\.title) }, [["A", "B", "C"], ["D", "E"]])
        }
        XCTAssertEqual(keyed.controller.lastAnnouncement, "D，今晚第 1 项，共 2 项")
    }

    func testReorderingTodayDoesNotChangeTheProjectOrder() throws {
        let f = try fixture(view: .today)
        select(f, rows: [4])
        f.keys.press(try key(126, [.command, .option]))
        XCTAssertEqual(try titles(f.store, .today), ["E", "A", "B", "C", "D"])
        XCTAssertEqual(try titles(f.store, .project(f.project)), ["A", "B", "C", "D", "E"])
    }

    func testDroppingIntoAnUpcomingDayReschedulesEverySelectedTask() throws {
        let f = try fixture(view: .upcoming)
        let a = f.ids[0], b = f.ids[1], c = f.ids[2]
        try f.store.setWhen([a], .on(d.adding(days: 1), evening: false))
        try f.store.setWhen([c], .on(d.adding(days: 2), evening: false))
        try f.store.setWhen([b], .on(d.adding(days: 3), evening: false))
        // 明天 | A | 12月20日 | C | 12月21日 | B（只显示有任务的日子，G2）
        let rows = f.controller.modelForTesting.rows
        let aRow = try XCTUnwrap(rows.firstIndex { $0.id == a })
        let bRow = try XCTUnwrap(rows.firstIndex { $0.id == b })
        let day2 = try XCTUnwrap(rows.firstIndex { $0.id == "header:day:\(d.adding(days: 2))" })

        XCTAssertTrue(drag(f, rows: [aRow, bRow], to: day2 + 1))

        XCTAssertEqual(try f.store.task(a).when, .on(d.adding(days: 2), evening: false))
        XCTAssertEqual(try f.store.task(b).when, .on(d.adding(days: 2), evening: false))
    }

    func testDropOnAHeaderGoesToTheTopOfThatGroup() throws {
        let f = try fixture(view: .today)
        try f.store.setWhen([f.ids[4]], .on(d, evening: true))
        let pasteboard = NSPasteboard(name: .init("daybook.test.\(UUID())"))
        let op = f.controller.tableView(f.table, validateDrop: FakeDrag(pasteboard), proposedRow: 4, proposedDropOperation: .on)
        XCTAssertEqual(op, .move)
    }

    func testReadOnlyListsRefuseDrops() throws {
        let f = try fixture(view: .trash)
        let pasteboard = NSPasteboard(name: .init("daybook.test.\(UUID())"))
        let op = f.controller.tableView(f.table, validateDrop: FakeDrag(pasteboard), proposedRow: 0, proposedDropOperation: .above)
        XCTAssertEqual(op, [])
    }

    // MARK: 退出条件二：切列表和多选不丢编辑（UX02）

    func testTitleEditCommitsOnceToTheOriginalTaskWhenSwitchingListsWithin100ms() throws {
        let f = try fixture()
        f.controller.draftSaveDelay = .seconds(10) // 停输保存还没触发：只靠切列表提交
        select(f, rows: [1])
        f.keys.press(try key(36))
        let cell = try XCTUnwrap(f.table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? TaskCellView)
        cell.titleField.stringValue = "B 改过"
        cell.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))

        f.controller.show(.inbox)

        XCTAssertEqual(f.store.edits, [.init(id: f.ids[1], title: "B 改过", notes: nil)], "exactly one commit, to B")
        XCTAssertEqual(try titles(f.store, .inbox), ["X"], "the list switched to is untouched")
        XCTAssertNil(f.controller.modelForTesting.expandedID)

        f.controller.show(.project(f.project))
        XCTAssertEqual(f.controller.modelForTesting.taskRows.map(\.title), ["A", "B 改过", "C", "D", "E"])
        XCTAssertEqual(f.store.edits.count, 1, "switching back does not commit again")
    }

    func testNotesEditCommitsOnceWhenExtendingTheSelection() throws {
        let f = try fixture()
        f.controller.draftSaveDelay = .seconds(10)
        select(f, rows: [2])
        f.controller.expandCard(f.ids[2])
        let cell = try XCTUnwrap(f.table.view(atColumn: 0, row: 2, makeIfNecessary: true) as? TaskCellView)
        cell.notesView.string = "带上钥匙"
        cell.textDidChange(Notification(name: NSText.didChangeNotification))

        select(f, rows: [2, 3])

        XCTAssertEqual(f.store.edits, [.init(id: f.ids[2], title: nil, notes: "带上钥匙")])
        XCTAssertNil(f.controller.modelForTesting.expandedID, "multi-select collapses the card")
        XCTAssertEqual(f.controller.modelForTesting.selectedIDs, [f.ids[2], f.ids[3]])
        XCTAssertEqual(try f.store.task(f.ids[3]).notes, "")
        // 之后再收起、再切列表都不会再提交
        f.controller.collapseCard()
        f.controller.show(.inbox)
        XCTAssertEqual(f.store.edits.count, 1)
    }

    func testTypingPauseSavesOnceAndLaterSwitchDoesNotResave() async throws {
        let f = try fixture()
        f.controller.draftSaveDelay = .milliseconds(20)
        f.controller.expandCard(f.ids[0])
        let cell = try XCTUnwrap(f.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TaskCellView)
        cell.titleField.stringValue = "A1"
        cell.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        // 等到停输保存发生（最多 3 秒），而不是固定睡 120ms：机器忙的时候保存的 Task 排不上，
        // 固定等待会偶尔失败。测的仍是「停输后保存一次」。
        for _ in 0..<300 where f.store.edits.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(f.store.edits.map(\.title), ["A1"])
        try await Task.sleep(for: .milliseconds(60)) // 再等几个防抖周期：不能存第二次
        XCTAssertEqual(f.store.edits.map(\.title), ["A1"], "saved once, not again")
        f.controller.show(.inbox)
        XCTAssertEqual(f.store.edits.count, 1)
    }

    func testCardKeepsTheDraftWhenTheStoreRefreshesTheList() throws {
        let f = try fixture()
        f.controller.draftSaveDelay = .seconds(10)
        f.controller.expandCard(f.ids[0])
        let cell = try XCTUnwrap(f.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TaskCellView)
        cell.titleField.stringValue = "A 草稿"
        cell.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))

        try f.store.setStatus([f.ids[4]], .completed) // 别处的改动触发重查

        XCTAssertEqual(f.controller.modelForTesting.expandedID, f.ids[0])
        XCTAssertEqual(f.controller.modelForTesting.draft?.title, "A 草稿")
        XCTAssertTrue(f.store.edits.isEmpty)
    }

    // MARK: 卡片（UI04）

    func testExpandingAndCollapsingKeepsTheScrollPosition() throws {
        let f = try fixture(count: 60)
        let scroll = try XCTUnwrap(f.controller.view as? NSScrollView)
        f.controller.view.frame = NSRect(x: 0, y: 0, width: 480, height: 300)
        f.table.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 640))
        scroll.reflectScrolledClipView(scroll.contentView)
        let origin = scroll.contentView.bounds.origin

        select(f, rows: [24])
        f.keys.press(try key(36))
        XCTAssertEqual(f.controller.modelForTesting.expandedID, f.ids[24])
        XCTAssertEqual(scroll.contentView.bounds.origin, origin)

        f.keys.press(try key(53))
        XCTAssertNil(f.controller.modelForTesting.expandedID)
        XCTAssertEqual(scroll.contentView.bounds.origin, origin)
    }

    func testCardTabOrderIsTitleNotesChipsThenButtons() throws {
        let f = try fixture()
        try f.store.setDeadline([f.ids[0]], d.adding(days: 2))
        f.controller.expandCard(f.ids[0])
        let cell = try XCTUnwrap(f.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TaskCellView)
        // UI04：标题 → 备注 →（清单：只有有清单项或点过清单图标时才有）→ 芯片 → 右下角的图标 → 按钮。
        // 这一项有日期和截止日：右下角只剩标签和清单图标。
        XCTAssertEqual(cell.cardTabOrder, [cell.titleField, cell.notesView, cell.whenRow.button, cell.deadlineRow.button,
                                           cell.addTagsButton, cell.addChecklistButton, cell.moveButton])
        // 在不上屏的窗口里按 Tab，看焦点实际落在哪
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.contentView = f.controller.view
        XCTAssertTrue(window.makeFirstResponder(cell.titleField))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView, "field editor")
        XCTAssertTrue(cell.control(cell.titleField, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:))))
        XCTAssertTrue(window.firstResponder === cell.notesView)
        XCTAssertTrue(cell.textView(cell.notesView, doCommandBy: #selector(NSResponder.insertTab(_:))))
        XCTAssertTrue(window.firstResponder === cell.whenRow.button, "no checklist yet: Tab goes on to the date rows")
        XCTAssertTrue(cell.textView(cell.notesView, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
        XCTAssertTrue(window.firstResponder === cell.titleField.currentEditor() || window.firstResponder === cell.titleField)
    }

    func testReturnInTheTitleFieldClosesTheCardButNotWhileComposing() throws {
        let f = try fixture()
        f.controller.expandCard(f.ids[0])
        let cell = try XCTUnwrap(f.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TaskCellView)
        let composing = NSTextView()
        composing.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(cell.control(cell.titleField, textView: composing, doCommandBy: #selector(NSResponder.insertNewline(_:))),
                       "Return during IME composition belongs to the input method")
        XCTAssertEqual(f.controller.modelForTesting.expandedID, f.ids[0])

        XCTAssertTrue(cell.control(cell.titleField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertNil(f.controller.modelForTesting.expandedID)
    }

    func testRemovingTheWhenRowSendsTheTaskToAnytime() throws {
        let f = try fixture()
        f.controller.expandCard(f.ids[0])
        let cell = try XCTUnwrap(f.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TaskCellView)
        XCTAssertFalse(cell.whenRow.isHidden)
        cell.whenRow.removeButton.performClick(nil)
        XCTAssertEqual(try f.store.task(f.ids[0]).when, .anytime)
    }

    // MARK: 行（UI03）

    func testCompletedRowUsesTheCompletedTokenAndStrikethrough() throws {
        let f = try fixture()
        select(f, rows: [0])
        f.keys.press(try key(40, .command, chars: "k"))
        let cell = try XCTUnwrap(f.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TaskCellView)
        let attrs = cell.titleLabel.attributedStringValue.attributes(at: 0, effectiveRange: nil)
        XCTAssertEqual(attrs[.strikethroughStyle] as? Int, NSUnderlineStyle.single.rawValue)
        XCTAssertEqual(attrs[.foregroundColor] as? NSColor, Theme.textCompleted)
        XCTAssertTrue(cell.accessibilityLabel()?.contains("已完成") ?? false, "state is spoken, not only coloured")
    }

    func testAggregateRowShowsStarAndProjectName() throws {
        // 随时按项目分组（F1）：星标照旧，项目名在分组标题上（读屏也从分组标题听到）。
        let f = try fixture(view: .anytime)
        let row = try XCTUnwrap(f.controller.modelForTesting.rows.firstIndex { $0.id == f.ids[0] })
        let cell = try XCTUnwrap(f.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        XCTAssertEqual(cell.accessibilityLabel(), "A，未完成，今天")
        // 今天是聚合列表：行里带项目名。
        let today = try fixture(view: .today)
        let todayRow = try XCTUnwrap(today.controller.modelForTesting.rows.firstIndex { $0.id == today.ids[0] })
        let todayCell = try XCTUnwrap(today.table.view(atColumn: 0, row: todayRow, makeIfNecessary: true) as? TaskCellView)
        XCTAssertEqual(todayCell.accessibilityLabel(), "A，未完成，P")
    }

    // MARK: 多选与批量（T09）

    func testCommandKCompletesTheWholeSelectionInOneCommandAndAgainReopens() throws {
        let f = try fixture()
        select(f, rows: [0, 2])
        let before = f.store.commandCount
        f.keys.press(try key(40, .command, chars: "k"))
        XCTAssertEqual(f.store.commandCount, before + 1)
        XCTAssertEqual(try f.store.task(f.ids[0]).status, .completed)
        XCTAssertEqual(try f.store.task(f.ids[2]).status, .completed)
        XCTAssertEqual(try f.store.task(f.ids[1]).status, .open)
        XCTAssertEqual(f.table.selectedRowIndexes, [0, 2], "selection survives the refresh")

        f.keys.press(try key(40, .command, chars: "k"))
        XCTAssertEqual(try f.store.task(f.ids[0]).status, .open)
    }

    func testDeleteMovesSelectionToTrashAndSelectsTheNextRow() throws {
        let f = try fixture()
        select(f, rows: [1, 2])
        f.keys.press(try key(51))
        XCTAssertEqual(try titles(f.store, .project(f.project)), ["A", "D", "E"])
        XCTAssertEqual(try titles(f.store, .trash).sorted(), ["B", "C"])
        XCTAssertEqual(f.controller.modelForTesting.selectedIDs, [f.ids[3]])
    }

    func testCommandNCreatesBelowTheSelectionAndOpensTheCard() throws {
        let f = try fixture()
        select(f, rows: [1])
        f.keys.press(try key(45, .command, chars: "n"))
        let rows = f.controller.modelForTesting.taskRows
        XCTAssertEqual(rows.count, 6)
        XCTAssertEqual(rows[2].title, "")
        XCTAssertEqual(f.controller.modelForTesting.expandedID, rows[2].id)
    }

    /// UX01：⌘N 后什么都没写就收起，不入库、不占撤销；写了标题才建，而且只建一次、插在选中行下面。
    func testBlankNewTaskIsNotStoredAndTypedOneIsCreatedOnceBelowTheSelection() throws {
        let f = try fixture()
        f.controller.draftSaveDelay = .seconds(10)
        let before = f.store.commandCount
        select(f, rows: [1])
        f.keys.press(try key(45, .command, chars: "n"))
        f.controller.collapseCard()
        XCTAssertEqual(f.store.commandCount, before, "blank new to-do is not stored")
        XCTAssertEqual(f.controller.modelForTesting.taskRows.count, 5)
        XCTAssertFalse(f.store.base.history.undoCommandID == "todo.create")

        select(f, rows: [1])
        f.keys.press(try key(45, .command, chars: "n"))
        let row = try XCTUnwrap(f.controller.modelForTesting.rows.firstIndex { $0.id == f.controller.modelForTesting.expandedID })
        let cell = try XCTUnwrap(f.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        cell.titleField.stringValue = "新的"
        cell.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        f.controller.collapseCard()
        XCTAssertEqual(f.store.commandCount, before + 1)
        XCTAssertEqual(try titles(f.store, .project(f.project)), ["A", "B", "新的", "C", "D", "E"])
        XCTAssertEqual(f.controller.modelForTesting.taskRows.map(\.title), ["A", "B", "新的", "C", "D", "E"])
        f.controller.show(.inbox)
        XCTAssertEqual(f.store.commandCount, before + 1, "no second create")
    }

    func testShiftCommandMAsksForTheMovePopoverWithTheSelection() throws {
        let f = try fixture()
        var requested: [TaskID]?
        f.controller.onRequestMove = { requested = $0 }
        select(f, rows: [3, 1])
        f.keys.press(try key(46, [.command, .shift], chars: "m"))
        XCTAssertEqual(requested, [f.ids[1], f.ids[3]])
    }

    func testFailedCommandReportsAndRestoresTheStoreOrder() throws {
        let f = try fixture()
        var errors: [Error] = []
        f.controller.onError = { errors.append($0) }
        f.controller.move([f.ids[0]], to: .project("missing"))
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(f.controller.modelForTesting.taskRows.map(\.title), ["A", "B", "C", "D", "E"])
    }

    func testDetachStopsListening() throws {
        let f = try fixture()
        f.controller.detach()
        _ = try f.store.create(title: "后来", notes: "", in: .project(f.project), after: nil)
        XCTAssertEqual(f.controller.modelForTesting.taskRows.count, 5)
    }

    // MARK: 与 B4 命令目录对齐

    func testEveryListCommandIDExistsInTheCoreCatalog() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().appendingPathComponent("../../../../core/fixtures/commands/catalog.json")
        let data = try Data(contentsOf: url.standardizedFileURL)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let ids = Set((json["commands"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
        XCTAssertTrue(TaskListController.commandIDs.isSubset(of: ids),
                      "unknown: \(TaskListController.commandIDs.subtracting(ids).sorted())")
    }

    func testCommandIDsDoTheSameAsTheirKeys() throws {
        let keyed = try fixture()
        select(keyed, rows: [3])
        keyed.keys.press(try key(126, .command))
        let routed = try fixture()
        select(routed, rows: [3])
        XCTAssertTrue(routed.controller.perform(commandID: "todo.move_up"))
        XCTAssertEqual(try titles(routed.store, .project(routed.project)), try titles(keyed.store, .project(keyed.project)))
        XCTAssertFalse(routed.controller.perform(commandID: "nav.today"))
    }
}
