// 侧边栏与移动弹窗的 AppKit 控制器，在真实 NSTableView / NSTextField 上测，不上屏。

import AppKit
import DaybookList
import DaybookCoreStore
import DaybookStore
import DaybookCommands
import XCTest
@testable import DaybookSidebar

@MainActor
final class SidebarControllerTests: XCTestCase {
    // 断言里的读屏和标题文案是中文：固定界面语言。
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func defaults() -> UserDefaults {
        let name = "daybook.test.\(UUID())"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func pasteboard(_ ids: [TaskID]) -> NSPasteboard {
        let pb = NSPasteboard(name: .init("daybook.test.\(UUID())"))
        pb.clearContents()
        pb.writeObjects(ids.map { id in
            let item = NSPasteboardItem()
            item.setString(id, forType: .daybookIDs)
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
        let row = try XCTUnwrap(sidebar.items.firstIndex { $0.view == .project(p) })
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
        let row = try XCTUnwrap(sidebar.items.firstIndex { $0.view == .project(p) })
        let drag = FakeDrag(pasteboard([a]))

        XCTAssertEqual(sidebar.tableView(table, validateDrop: drag, proposedRow: row, proposedDropOperation: .on), .move)
        XCTAssertEqual(sidebar.dropRowForTesting, row)
        XCTAssertTrue(sidebar.tableView(table, acceptDrop: drag, row: row, dropOperation: .on))
        XCTAssertNil(sidebar.dropRowForTesting)
        XCTAssertEqual(try store.query(.project(p)).rows.map(\.id), [a])
        XCTAssertEqual(try store.task(a).when, .anytime)
    }

    func testUpcomingAndLogbookAreNotDropTargets() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let sidebar = SidebarController(store: store, defaults: defaults())
        _ = sidebar.view
        let drag = FakeDrag(pasteboard(["x"]))
        XCTAssertEqual(sidebar.tableView(sidebar.tableForTesting, validateDrop: drag, proposedRow: 2, proposedDropOperation: .on), [])
        XCTAssertEqual(sidebar.tableView(sidebar.tableForTesting, validateDrop: drag, proposedRow: 5, proposedDropOperation: .on), [])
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
