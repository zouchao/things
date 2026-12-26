// N5 用户报告：拖清单项没有动画，被拖的那一项还变灰。要和拖任务一样（Things 的 Gestures 文章：按住清单项右端的 ☰ 上下拖，
// 项目在卡片里原位移动，别的项让开位置）：
// - 被拖的项不变淡，跟着指针上下移动（在卡片里）；
// - 别的项滑开（0.2 秒），在要落下的地方空出一格；
// - 松手：落进空位，核心的 checklist.reorder 只发一次；Esc 或在卡片外松手：全部回原位，不发命令；
// - 拖回原来的位置不发命令；拖动中卡片高度不变。
// 这里直接驱动拖动的状态机（ChecklistDragLayout）和单元格的 begin / move / end，真实鼠标的拖动在 ChecklistInteractionTests。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class ChecklistDragTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private let h = TaskListModel.checklistRowHeight
    private var reduceMotion = ChecklistDrag.reducesMotion

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
        reduceMotion = ChecklistDrag.reducesMotion
    }

    override func tearDown() {
        ChecklistDrag.reducesMotion = reduceMotion
        super.tearDown()
    }

    // MARK: 状态机

    func testTheLayoutOpensAGapBetweenTheOriginAndTheTarget() {
        var layout = ChecklistDragLayout(count: 5, from: 1, rowHeight: 24)
        XCTAssertEqual(layout.target, 1)
        XCTAssertEqual((0..<5).map(layout.offset(of:)), [0, 0, 0, 0, 0])
        // 往下拖两格多一点：落在第 3 格，第 2、3 项各往上让一格
        layout.drag(by: 2 * 24 + 5)
        XCTAssertEqual(layout.target, 3)
        XCTAssertEqual((0..<5).map(layout.offset(of:)), [0, 53, -24, -24, 0])
        // 过了半格才换位置
        layout.drag(by: 11)
        XCTAssertEqual(layout.target, 1)
        layout.drag(by: 13)
        XCTAssertEqual(layout.target, 2)
        // 往上：第 0 项往下让一格
        layout.drag(by: -24)
        XCTAssertEqual(layout.target, 0)
        XCTAssertEqual((0..<5).map(layout.offset(of:)), [24, -24, 0, 0, 0])
        // 不出清单的两头
        layout.drag(by: -500)
        XCTAssertEqual(layout.offset(of: 1), -24)
        layout.drag(by: 500)
        XCTAssertEqual(layout.offset(of: 1), 3 * 24)
        XCTAssertEqual(layout.target, 4)
    }

    // MARK: 单元格

    private func openCard(items: [String]) throws -> (TaskListController, CoreTaskStore, TaskID, NSWindow) {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "打包", notes: "", in: .anytime, after: nil)
        try store.addChecklist(to: a, titles: items, after: nil)
        let c = TaskListController(store: store, view: .anytime)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 700), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = c.view
        c.expandCard(a)
        window.layoutIfNeeded()
        return (c, store, a, window)
    }

    private func cell(_ c: TaskListController, _ id: TaskID) throws -> TaskCellView {
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == id })
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    private func rows(_ cell: TaskCellView) -> [ChecklistRowView] {
        cell.checklistRows.compactMap { $0.field.superview as? ChecklistRowView }
    }

    /// 第 `i` 项中间在清单栈里的位置，往下挪 `dy`（往下为正）。
    private func point(_ cell: TaskCellView, row i: Int, down dy: CGFloat = 0) -> NSPoint {
        let row = rows(cell)[i]
        let stack = cell.checklistStack
        return NSPoint(x: row.frame.maxX - 8, y: row.frame.midY + (stack.isFlipped ? dy : -dy))
    }

    /// 截下发出去的 onChecklistMove（照样交给控制器）。
    private func recordMoves(_ cell: TaskCellView) -> () -> [(String, String?, String?)] {
        var moves: [(String, String?, String?)] = []
        let move = cell.onChecklistMove
        cell.onChecklistMove = { id, after, before in
            moves.append((id, after, before))
            move?(id, after, before)
        }
        return { moves }
    }

    func testDuringADragTheItemStaysOpaqueFollowsThePointerAndTheRowsBetweenOpenAGap() throws {
        let (c, _, a, window) = try openCard(items: ["衣服", "鞋", "伞", "护照"])
        defer { window.close() }
        let card = try cell(c, a)
        let views = rows(card)
        let stackFrame = card.checklistStack.frame
        let rowHeight = c.tableForTesting.rect(ofRow: try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == a })).height
        card.beginChecklistDrag(card.checklistRows[0].id, at: point(card, row: 0))
        XCTAssertTrue(card.isDraggingChecklist)
        // 拖到第 2 项上
        card.moveChecklistDrag(to: point(card, row: 0, down: 2 * h + 3))
        XCTAssertEqual(views.map(\.alphaValue), [1, 1, 1, 1], "nothing turns grey")
        XCTAssertEqual(views[0].dragOffset, 2 * h + 3, accuracy: 0.01, "the item follows the pointer")
        XCTAssertTrue(views[0].isLifted)
        XCTAssertEqual(views[1].dragOffset, -h, "rows between move up one row")
        XCTAssertEqual(views[2].dragOffset, -h)
        XCTAssertEqual(views[3].dragOffset, 0, "rows below the target stay")
        XCTAssertEqual(card.checklistStack.frame, stackFrame, "the card does not change size")
        XCTAssertEqual(c.tableForTesting.rect(ofRow: try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == a })).height, rowHeight)
        // 拖出清单的下边：项停在最后一格，不跑出卡片
        card.moveChecklistDrag(to: point(card, row: 0, down: 40 * h))
        XCTAssertEqual(views[0].dragOffset, 3 * h, accuracy: 0.01)
        XCTAssertEqual(views[3].dragOffset, -h)
        card.cancelChecklistDrag()
    }

    func testReleasingDropsTheItemIntoTheGapWithOneReorder() throws {
        ChecklistDrag.reducesMotion = { true }
        let (c, store, a, window) = try openCard(items: ["衣服", "鞋", "伞", "护照"])
        defer { window.close() }
        let card = try cell(c, a)
        let views = rows(card)
        let ids = card.checklistRows.map(\.id)
        let moves = recordMoves(card)
        card.beginChecklistDrag(ids[0], at: point(card, row: 0))
        card.moveChecklistDrag(to: point(card, row: 0, down: h))
        card.moveChecklistDrag(to: point(card, row: 0, down: 2 * h + 2))
        card.endChecklistDrag(at: point(card, row: 0, down: 2 * h + 2))
        XCTAssertEqual(moves().count, 1, "one command")
        XCTAssertEqual(moves().first?.0, ids[0])
        XCTAssertEqual(moves().first?.1, ids[2], "after 伞")
        XCTAssertEqual(moves().first?.2, ids[3], "before 护照")
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["鞋", "伞", "衣服", "护照"])
        XCTAssertEqual(store.history.undoCommandID, "checklist.reorder", "one undo step")
        XCTAssertFalse(card.isDraggingChecklist)
        XCTAssertEqual(views.map(\.dragOffset), [0, 0, 0, 0], "offsets back to 0 once the order is real")
        XCTAssertFalse(views.contains(where: \.isLifted))
        try store.undo()
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["衣服", "鞋", "伞", "护照"])
    }

    func testMovingUpSendsTheNewNeighbours() throws {
        ChecklistDrag.reducesMotion = { true }
        let (c, store, a, window) = try openCard(items: ["衣服", "鞋", "伞"])
        defer { window.close() }
        let card = try cell(c, a)
        let ids = card.checklistRows.map(\.id)
        let moves = recordMoves(card)
        card.beginChecklistDrag(ids[2], at: point(card, row: 2))
        card.endChecklistDrag(at: point(card, row: 2, down: -2 * h))
        XCTAssertEqual(moves().count, 1)
        XCTAssertNil(moves().first?.1, "first: nothing before it")
        XCTAssertEqual(moves().first?.2, ids[0])
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["伞", "衣服", "鞋"])
    }

    func testWithAnimationTheReorderRunsOnceWhenTheItemHasLanded() throws {
        ChecklistDrag.reducesMotion = { false }
        let (c, store, a, window) = try openCard(items: ["衣服", "鞋", "伞"])
        defer { window.close() }
        let card = try cell(c, a)
        let views = rows(card)
        let moves = recordMoves(card)
        card.beginChecklistDrag(card.checklistRows[0].id, at: point(card, row: 0))
        card.endChecklistDrag(at: point(card, row: 0, down: 2 * h))
        XCTAssertEqual(views[0].dragOffset, 2 * h, accuracy: 0.01, "lands in the gap first")
        XCTAssertTrue(RunLoopWait.until(timeout: 2) { moves().count == 1 }, "the reorder runs after the landing animation")
        RunLoopWait.until(timeout: 0.3) { false }
        XCTAssertEqual(moves().count, 1, "exactly once")
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["鞋", "伞", "衣服"])
        XCTAssertEqual(views.map(\.dragOffset), [0, 0, 0])
    }

    /// N28：前一项还在落下（0.2 秒）就按住下一项：前一次的移动不能丢。
    func testStartingAnotherDragWhileTheFirstIsLandingKeepsTheFirstMove() throws {
        ChecklistDrag.reducesMotion = { false }
        let (c, store, a, window) = try openCard(items: ["衣服", "鞋", "伞"])
        defer { window.close() }
        let card = try cell(c, a)
        let ids = card.checklistRows.map(\.id)
        card.beginChecklistDrag(ids[0], at: point(card, row: 0))
        card.endChecklistDrag(at: point(card, row: 0, down: h))
        card.beginChecklistDrag(ids[2], at: point(card, row: 2))
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["鞋", "衣服", "伞"])
        XCTAssertTrue(card.isDraggingChecklist, "and the second drag is under way")
        card.cancelChecklistDrag()
    }

    func testEscapeOrReleasingOutsideTheCardPutsEverythingBackWithoutACommand() throws {
        for reduce in [true, false] {
            ChecklistDrag.reducesMotion = { reduce }
            let (c, store, a, window) = try openCard(items: ["衣服", "鞋", "伞"])
            defer { window.close() }
            let card = try cell(c, a)
            let views = rows(card)
            let moves = recordMoves(card)
            let before = store.history.undoCommandID
            // Esc
            card.beginChecklistDrag(card.checklistRows[0].id, at: point(card, row: 0))
            card.moveChecklistDrag(to: point(card, row: 0, down: 2 * h))
            XCTAssertEqual(views[1].dragOffset, -h)
            card.cancelChecklistDrag()
            XCTAssertTrue(RunLoopWait.until(timeout: 2) { !card.isDraggingChecklist }, "reduce motion \(reduce)")
            XCTAssertEqual(views.map(\.dragOffset), [0, 0, 0])
            XCTAssertFalse(views.contains(where: \.isLifted))
            // 在卡片外面松手
            card.beginChecklistDrag(card.checklistRows[0].id, at: point(card, row: 0))
            card.moveChecklistDrag(to: point(card, row: 0, down: 2 * h))
            let outside = card.checklistStack.convert(NSPoint(x: card.card.frame.minX - 40, y: card.card.frame.midY), from: card)
            card.endChecklistDrag(at: outside)
            XCTAssertTrue(RunLoopWait.until(timeout: 2) { !card.isDraggingChecklist })
            XCTAssertEqual(views.map(\.dragOffset), [0, 0, 0])
            RunLoopWait.until(timeout: 0.3) { false }
            XCTAssertTrue(moves().isEmpty, "no command (reduce motion \(reduce))")
            XCTAssertEqual(store.history.undoCommandID, before)
            XCTAssertEqual(try store.checklist(of: a).map(\.title), ["衣服", "鞋", "伞"])
        }
    }

    func testDroppingOnItsOwnSlotSendsNothing() throws {
        ChecklistDrag.reducesMotion = { true }
        let (c, _, a, window) = try openCard(items: ["衣服", "鞋", "伞"])
        defer { window.close() }
        let card = try cell(c, a)
        let moves = recordMoves(card)
        card.beginChecklistDrag(card.checklistRows[1].id, at: point(card, row: 1))
        card.moveChecklistDrag(to: point(card, row: 1, down: h))
        card.endChecklistDrag(at: point(card, row: 1, down: h / 3))
        XCTAssertTrue(moves().isEmpty)
        XCTAssertEqual(rows(card).map(\.dragOffset), [0, 0, 0])
    }

    func testEditingAnItemStillWorksDuringAndAfterADrag() throws {
        ChecklistDrag.reducesMotion = { true }
        let (c, store, a, window) = try openCard(items: ["衣服", "鞋", "伞"])
        defer { window.close() }
        var card = try cell(c, a)
        let field = card.checklistRows[0].field
        XCTAssertTrue(window.makeFirstResponder(field))
        card.beginChecklistDrag(card.checklistRows[0].id, at: point(card, row: 0))
        card.moveChecklistDrag(to: point(card, row: 0, down: h))
        XCTAssertTrue((window.firstResponder as? NSTextView)?.delegate === field, "still editing while dragging")
        card.endChecklistDrag(at: point(card, row: 0, down: h))
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["鞋", "衣服", "伞"])
        card = try cell(c, a)
        XCTAssertTrue(card.checklistRows[1].field === field, "the same field, now second")
        field.stringValue = "外套"
        field.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["鞋", "外套", "伞"])
    }

    /// 把手的跟踪：按下开始、拖动跟着走、松开落下；Esc 之后再拖、再松开都不算（只取消一次）。
    /// 事件直接喂给 track（真实的跟踪循环要醒着的显示器，在 ChecklistInteractionTests）。
    func testTheHandleTurnsEscapeIntoACancelAndIgnoresTheRestOfThatDrag() throws {
        ChecklistDrag.reducesMotion = { true }
        let (c, store, a, window) = try openCard(items: ["衣服", "鞋", "伞"])
        defer { window.close() }
        let card = try cell(c, a)
        let views = rows(card)
        let handle = try XCTUnwrap(views[0].handle)
        let moves = recordMoves(card)
        func mouse(_ type: NSEvent.EventType, down dy: CGFloat) -> NSEvent {
            let p = card.checklistStack.convert(point(card, row: 0, down: dy), to: nil)
            return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false,
                                      keyCode: 53)!
        handle.beginTracking(mouse(.leftMouseDown, down: 0))
        XCTAssertTrue(card.isDraggingChecklist)
        XCTAssertFalse(handle.track(mouse(.leftMouseDragged, down: 2 * h)))
        XCTAssertEqual(views[1].dragOffset, -h)
        XCTAssertFalse(handle.track(escape))
        XCTAssertFalse(card.isDraggingChecklist)
        XCTAssertEqual(views.map(\.dragOffset), [0, 0, 0])
        XCTAssertFalse(handle.track(mouse(.leftMouseDragged, down: 2 * h)))
        XCTAssertEqual(views.map(\.dragOffset), [0, 0, 0], "dragging after Esc does nothing")
        XCTAssertTrue(handle.track(mouse(.leftMouseUp, down: 2 * h)))
        XCTAssertTrue(moves().isEmpty, "no command after Esc")
        // 下一次拖动照常
        handle.beginTracking(mouse(.leftMouseDown, down: 0))
        XCTAssertFalse(handle.track(mouse(.leftMouseDragged, down: 2 * h)))
        XCTAssertTrue(handle.track(mouse(.leftMouseUp, down: 2 * h)))
        XCTAssertEqual(moves().count, 1)
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["鞋", "伞", "衣服"])
    }
}
