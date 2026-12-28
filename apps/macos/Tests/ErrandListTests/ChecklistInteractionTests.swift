// L1 用户报告（对照 Things 的 checklist-done-mac.png）：
// 1. 拖清单项的把手会把整个任务拖走：表格的 hitTest 把卡片清单里的按下留给了自己，开始了整行拖动。
// 2. 勾掉的项照 Things：灰色的 ✓（没有圆）、灰字、没有删除线；没勾的是强调色圆环。
// 3. 点进勾掉的项编辑再离开，文字变成黑色：完成的样子要经得起编辑、输入、撤销、重新打开卡片。
// 这里走真实窗口、发真实的鼠标事件（拖动是 AppKit 自己的跟踪循环，直接调方法测不出来）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandList

@MainActor
final class ChecklistInteractionTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var window: NSWindow?

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        window?.close()
        window = nil
        super.tearDown()
    }

    /// 鼠标事件和窗口坐标要真窗口：锁屏或屏幕睡着时跳过（和 CardLayoutTests 一样）。
    private func requireAwakeDisplay() throws {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        let locked = (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
        try XCTSkipIf(locked || CGDisplayIsAsleep(CGMainDisplayID()) != 0,
                      "needs an awake, unlocked display: mouse tracking does not run otherwise")
    }

    /// 窗口里一张打开的卡片，三项清单（`done` 那一项勾掉）。
    private func openCard(done: Int? = 1) throws -> (TaskListController, CoreTaskStore, TaskID) {
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try store.create(title: "读苏轼传", notes: "", in: .anytime, after: nil)
        let a = try store.create(title: "打包", notes: "清晨出发", in: .anytime, after: nil)
        try store.addChecklist(to: a, titles: ["衣服", "鞋", "充电器"], after: nil)
        if let done { try store.toggleChecklist(try store.checklist(of: a)[done].id) }
        let c = TaskListController(store: store, view: .anytime)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 600, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = c.view
        window.orderFront(nil)
        self.window = window
        c.expandCard(a)
        try RunLoopWait.rowsSettled(c.tableForTesting)
        return (c, store, a)
    }

    private func cell(_ c: TaskListController, _ id: TaskID) throws -> TaskCellView {
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == id })
        return try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
    }

    private func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    /// 在窗口坐标 `from` 按下，拖到 `to` 松开。拖动和松开先排进队列，按下时的跟踪循环会取到它们。
    /// `escape`：松开之前先按 Esc（取消拖动）。`during`：拖到 `to` 之后、松开之前（跟踪循环里）看一眼。
    private func drag(from: NSPoint, to: NSPoint, escape: Bool = false, during: (() -> Void)? = nil) {
        let window = window!
        discardMouseEvents()
        defer { discardMouseEvents() }
        for step in 1...4 {
            let t = CGFloat(step) / 4
            window.postEvent(event(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)),
                             atStart: false)
        }
        if let during {
            // 跟踪循环取到这个事件时，前面的拖动都处理过了
            window.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil, subtype: 0, data1: 0, data2: 0)!,
                             atStart: false)
            ChecklistDragHandle.onTrackingEventForTesting = { if $0.type == .applicationDefined { during() } }
        }
        defer { ChecklistDragHandle.onTrackingEventForTesting = nil }
        if escape {
            window.postEvent(NSEvent.keyEvent(with: .keyDown, location: to, modifierFlags: [], timestamp: 0,
                                              windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                              charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!,
                             atStart: false)
        }
        window.postEvent(event(.leftMouseUp, to), atStart: false)
        window.sendEvent(event(.leftMouseDown, from))
        RunLoopWait.spin(for: 0.5)
    }

    /// 上一次拖动没被取走的事件（比如文字框的跟踪循环提前结束）不能留给下一次。
    private func discardMouseEvents() {
        while NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp], until: .distantPast,
                              inMode: .default, dequeue: true) != nil {}
    }

    private func windowPoint(_ view: NSView, _ local: NSPoint) -> NSPoint { view.convert(local, to: nil) }

    private func hit(_ point: NSPoint) -> NSView? {
        let frame = window!.contentView!.superview!
        return frame.hitTest(frame.convert(point, from: nil))
    }

    // MARK: 1. 拖动

    /// NSTableView 的 hitTest 返回表格自己，按下时再问 validateProposedFirstResponder 要不要交给点到的子视图；
    /// 不交的话表格自己处理按下（选中、拖动整行）。清单行里的东西（把手、复选框、文字、空隙）都要交出去。
    func testAMouseDownAnywhereInTheChecklistGoesToTheChecklistNotTheTable() throws {
        let (c, _, a) = try openCard()
        let table = c.tableForTesting
        let cell = try cell(c, a)
        let row = try XCTUnwrap(cell.checklistRows[0].field.superview as? ChecklistRowView)
        row.setHovering(true)
        window!.layoutIfNeeded()
        let handle = try XCTUnwrap(row.handle)
        let box = cell.checklistRows[0].box
        let field = cell.checklistRows[0].field
        let gap = NSPoint(x: row.bounds.maxX - ChecklistRowView.handleWidth - 2, y: row.bounds.midY)
        for (name, view, point) in [("handle", handle as NSView, NSPoint(x: handle.bounds.midX, y: handle.bounds.midY)),
                                    ("checkbox", box, NSPoint(x: box.bounds.midX, y: box.bounds.midY)),
                                    ("text", field, NSPoint(x: 6, y: field.bounds.midY)),
                                    ("gap", row, gap)] {
            let inWindow = windowPoint(view, point)
            let target = try XCTUnwrap(table.hitTest(table.superview!.convert(inWindow, from: nil)).flatMap { _ in
                cell.hitTest(cell.superview!.convert(inWindow, from: nil))
            }, name)
            XCTAssertTrue(target === view || target.isDescendant(of: view), "\(name): \(target)")
            XCTAssertTrue(table.validateProposedFirstResponder(target, for: event(.leftMouseDown, inWindow)), "\(name) gets the mouse down")
        }
    }

    func testDraggingTheHandleReordersTheChecklistAndNeverStartsARowDrag() throws {
        try requireAwakeDisplay()
        let (c, store, a) = try openCard(done: nil)
        let cell = try cell(c, a)
        let first = try XCTUnwrap(cell.checklistRows[0].field.superview as? ChecklistRowView)
        let last = try XCTUnwrap(cell.checklistRows[2].field.superview as? ChecklistRowView)
        first.setHovering(true)
        window!.layoutIfNeeded()
        let handle = try XCTUnwrap(first.handle)
        let from = windowPoint(handle, NSPoint(x: handle.bounds.midX, y: handle.bounds.midY))
        // 拖到最后一项的下半部分：放到最后
        let to = NSPoint(x: from.x, y: windowPoint(last, NSPoint(x: 0, y: last.isFlipped ? last.bounds.maxY - 3 : 3)).y)
        XCTAssertTrue(hit(from) === handle)
        var dropped = false
        let drop = handle.onDrop
        handle.onDrop = { p in dropped = true; drop?(p) }
        var midDrag: (alpha: CGFloat, lifted: Bool, gap: CGFloat)?
        drag(from: from, to: to) { midDrag = (first.alphaValue, first.isLifted, last.dragOffset) }
        XCTAssertTrue(dropped, "the handle tracked the drag to the mouse up")
        XCTAssertEqual(midDrag?.alpha, 1, "the dragged item does not turn grey")
        XCTAssertEqual(midDrag?.lifted, true, "it is lifted while dragging")
        XCTAssertEqual(midDrag?.gap ?? 0, -TaskListModel.checklistRowHeight, "the last item moved up to open the gap")
        try RunLoopWait.until("the reorder lands in history") { store.history.undoCommandID == "checklist.reorder" }
        XCTAssertFalse(c.draggingForTesting, "no table row drag")
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["鞋", "充电器", "衣服"])
        XCTAssertEqual(store.history.undoCommandID, "checklist.reorder", "one command")
        XCTAssertEqual(try store.query(.anytime).sections.flatMap(\.rows).map(\.title), ["读苏轼传", "打包"], "the to-do stays put")
    }

    func testEscapeDuringARealDragPutsTheItemBackWithoutACommand() throws {
        try requireAwakeDisplay()
        let (c, store, a) = try openCard(done: nil)
        let cell = try cell(c, a)
        let first = try XCTUnwrap(cell.checklistRows[0].field.superview as? ChecklistRowView)
        let last = try XCTUnwrap(cell.checklistRows[2].field.superview as? ChecklistRowView)
        first.setHovering(true)
        window!.layoutIfNeeded()
        let handle = try XCTUnwrap(first.handle)
        let from = windowPoint(handle, NSPoint(x: handle.bounds.midX, y: handle.bounds.midY))
        let to = NSPoint(x: from.x, y: windowPoint(last, NSPoint(x: 0, y: last.bounds.midY)).y)
        let before = store.history.undoCommandID
        drag(from: from, to: to, escape: true)
        try RunLoopWait.until("the cancelled drag ends", timeout: 1) { !cell.isDraggingChecklist }
        XCTAssertFalse(cell.isDraggingChecklist)
        XCTAssertEqual(store.history.undoCommandID, before, "no command")
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["衣服", "鞋", "充电器"])
        XCTAssertEqual(first.dragOffset, 0)
        XCTAssertEqual(last.dragOffset, 0)
    }

    /// 表格开始拖动行之前问 canDragRows：按在打开的卡片的清单里，不能拖行；按在卡片标题上、别的行上照常能拖。
    func testTheTableRefusesARowDragThatStartsInsideTheChecklist() throws {
        try requireAwakeDisplay()
        let (c, _, a) = try openCard()
        let table = c.tableForTesting
        let cell = try cell(c, a)
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == a })
        for item in cell.checklistRows {
            let view = try XCTUnwrap(item.field.superview)
            for x in [CGFloat(2), view.bounds.midX, view.bounds.maxX - 4] {
                let p = view.convert(NSPoint(x: x, y: view.bounds.midY), to: table)
                XCTAssertFalse(table.canDragRows(with: [row], at: p), "\(item.field.stringValue) at x=\(x)")
            }
        }
        let other = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id != a })
        let r = table.rect(ofRow: other)
        XCTAssertTrue(table.canDragRows(with: [other], at: NSPoint(x: r.midX, y: r.midY)), "other rows still drag")
    }

    func testDraggingOverAnItemsTextDoesNotStartARowDrag() throws {
        let (c, store, a) = try openCard(done: nil)
        let cell = try cell(c, a)
        let field = cell.checklistRows[0].field
        let from = windowPoint(field, NSPoint(x: 6, y: field.bounds.midY))
        drag(from: from, to: NSPoint(x: from.x + 30, y: from.y - 60))
        XCTAssertFalse(c.draggingForTesting, "no table row drag from the item text")
        XCTAssertEqual(try store.query(.anytime).sections.flatMap(\.rows).map(\.title), ["读苏轼传", "打包"])
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["衣服", "鞋", "充电器"])
    }

    // MARK: 2. 勾掉的样子

    func testADoneItemIsGreyWithoutStrikethroughAndAnOpenItemUsesTheTextColour() throws {
        let (c, _, a) = try openCard()
        let cell = try cell(c, a)
        let done = cell.checklistRows[1].field
        XCTAssertEqual(done.stringValue, "鞋")
        XCTAssertEqual(color(of: done), Theme.textCompleted)
        XCTAssertNil(done.attributedStringValue.attribute(.strikethroughStyle, at: 0, effectiveRange: nil), "no strikethrough (Things)")
        let open = cell.checklistRows[0].field
        XCTAssertEqual(color(of: open), Theme.fg)
        XCTAssertNil(open.attributedStringValue.attribute(.strikethroughStyle, at: 0, effectiveRange: nil))
    }

    // MARK: 3. 编辑之后还是灰的

    private func color(of field: NSTextField) -> NSColor? {
        field.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor ?? field.textColor
    }

    func testEditingADoneItemKeepsItGreyWhileEditingAfterLeavingAfterUndoAndAfterReopening() throws {
        let (c, store, a) = try openCard()
        var field = try cell(c, a).checklistRows[1].field
        XCTAssertTrue(window!.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertEqual(editor.textColor, Theme.textCompleted, "grey while editing")
        editor.moveToEndOfDocument(nil)
        editor.insertText("子", replacementRange: editor.selectedRange())
        XCTAssertEqual(editor.textStorage?.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor, Theme.textCompleted,
                       "typed text is grey too")
        // 离开编辑（点到表格）：改名入库，表格重载
        XCTAssertTrue(window!.makeFirstResponder(c.tableForTesting))
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["衣服", "鞋子", "充电器"])
        field = try cell(c, a).checklistRows[1].field
        XCTAssertEqual(color(of: field), Theme.textCompleted, "still grey after leaving")
        XCTAssertNil(field.attributedStringValue.attribute(.strikethroughStyle, at: 0, effectiveRange: nil))

        // 没改就离开：也是灰的
        XCTAssertTrue(window!.makeFirstResponder(field))
        XCTAssertTrue(window!.makeFirstResponder(c.tableForTesting))
        field = try cell(c, a).checklistRows[1].field
        XCTAssertEqual(color(of: field), Theme.textCompleted, "grey after an unchanged edit")

        try store.undo()
        field = try cell(c, a).checklistRows[1].field
        XCTAssertEqual(field.stringValue, "鞋")
        XCTAssertEqual(color(of: field), Theme.textCompleted, "grey after undo")

        c.collapseCard()
        c.expandCard(a)
        try RunLoopWait.rowsSettled(c.tableForTesting)
        field = try cell(c, a).checklistRows[1].field
        XCTAssertEqual(color(of: field), Theme.textCompleted, "grey after reopening the card")
        XCTAssertEqual(color(of: try cell(c, a).checklistRows[0].field), Theme.fg, "the open item is not grey")
    }

    func testTickingAnItemWhileEditingItTurnsTheEditorGreyAndUntickingTurnsItBack() throws {
        let (c, _, a) = try openCard(done: nil)
        let field = try cell(c, a).checklistRows[0].field
        XCTAssertTrue(window!.makeFirstResponder(field))
        try cell(c, a).checklistRows[0].box.performClick(nil)
        let now = try cell(c, a).checklistRows[0].field
        XCTAssertEqual((now.currentEditor() as? NSTextView)?.textColor ?? now.textColor, Theme.textCompleted)
        try cell(c, a).checklistRows[0].box.performClick(nil)
        let back = try cell(c, a).checklistRows[0].field
        XCTAssertEqual((back.currentEditor() as? NSTextView)?.textColor ?? back.textColor, Theme.fg)
    }
}
