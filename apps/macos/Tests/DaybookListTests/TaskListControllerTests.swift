// 在真实的 NSTableView 上验证控制器：数据源、拖放回调、展开。不需要屏幕，可以进 CI。
// 拖放按 AppKit 的调用顺序直接调用数据源方法（写剪贴板 → 校验放置 → 接受放置）。

import AppKit
import XCTest
@testable import DaybookList

@MainActor
final class TaskListControllerTests: XCTestCase {
    private func makeController(_ count: Int, onMove: @escaping (MoveResult) -> Void = { _ in })
        -> (TaskListController, NSTableView, () -> TaskListModel)
    {
        var latest = TaskListModel(rows: (0..<count).map { .init(id: "t\($0)", title: "任务 \($0)") })
        let controller = TaskListController(model: latest, onModelChange: { latest = $0 }, onMove: onMove)
        controller.view.frame = NSRect(x: 0, y: 0, width: 400, height: 600)
        let table = (controller.view as! NSScrollView).documentView as! NSTableView
        table.layoutSubtreeIfNeeded()
        return (controller, table, { latest })
    }

    func testTenThousandRowsLoadWithoutBuildingEveryCell() {
        let (controller, table, _) = makeController(10_000)
        XCTAssertEqual(controller.numberOfRows(in: table), 10_000)
        // NSTableView 只为可见行创建视图；如果这里接近 1 万，说明虚拟化失效
        XCTAssertLessThan(table.rows(in: table.visibleRect).length, 40)
    }

    func testDroppingSelectedRowsReordersAndReportsNeighbours() throws {
        var reported: MoveResult?
        let (controller, table, latest) = makeController(5) { reported = $0 }
        let pasteboard = NSPasteboard(name: .init("daybook.test.\(UUID())"))
        pasteboard.clearContents()
        pasteboard.writeObjects([0, 3].compactMap { controller.tableView(table, pasteboardWriterForRow: $0) })

        let accepted = controller.tableView(table, acceptDrop: FakeDrag(pasteboard), row: 2, dropOperation: .above)

        XCTAssertTrue(accepted)
        XCTAssertEqual(latest().rows.map(\.id), ["t1", "t0", "t3", "t2", "t4"])
        XCTAssertEqual(reported, MoveResult(ids: ["t0", "t3"], before: "t2", after: "t1"))
        XCTAssertEqual(table.selectedRowIndexes, IndexSet([1, 2]), "moved rows stay selected")
    }

    func testDropOnARowIsRetargetedToAboveIt() {
        let (controller, table, _) = makeController(3)
        let pasteboard = NSPasteboard(name: .init("daybook.test.\(UUID())"))
        let op = controller.tableView(table, validateDrop: FakeDrag(pasteboard), proposedRow: 1, proposedDropOperation: .on)
        XCTAssertEqual(op, .move)
    }

    func testReturnExpandsSelectedRowAndEscCollapsesIt() throws {
        let (controller, table, latest) = makeController(3)
        table.selectRowIndexes([1], byExtendingSelection: false)

        controller.keyDown(with: try key(36))
        XCTAssertEqual(latest().expandedID, "t1")
        XCTAssertEqual(controller.tableView(table, heightOfRow: 1), TaskListModel.expandedHeight)

        controller.keyDown(with: try key(53))
        XCTAssertNil(latest().expandedID)
        XCTAssertEqual(controller.tableView(table, heightOfRow: 1), TaskListModel.rowHeight)
    }

    private func key(_ code: UInt16) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                       isARepeat: false, keyCode: code))
    }
}

/// 只提供拖放回调会读的那部分 NSDraggingInfo。
@MainActor
private final class FakeDrag: NSObject, @MainActor NSDraggingInfo {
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
