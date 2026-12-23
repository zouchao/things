// K2：Things 的列表行在鼠标移上去时，复选框左边出现一个灰色的小日历（用户的「今天」截图）。
// 点它打开这一行的 Jump Start（和选中这一行按 ⌘S 一样，面板挂在这一行下面）。
// 拖动时、分组标题、日志和垃圾箱里没有；读屏：这一行多一个「计划…」操作。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookList

@MainActor
final class HoverDateIconTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func controller(_ store: CoreTaskStore, _ view: ViewID) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 500)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    private func cell(_ c: TaskListController, _ id: TaskID) throws -> TaskCellView {
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == id }, "row \(id)")
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        cell.frame.size = NSSize(width: c.view.frame.width, height: c.tableForTesting.rect(ofRow: row).height)
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    private func visible(_ view: NSView) -> Bool { !view.isHiddenOrHasHiddenAncestor && view.alphaValue > 0 }

    func testTheIconAppearsOnHoverLeftOfTheCheckboxAndHidesOnExit() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "借旅行指南", notes: "", in: .today, after: nil)
        let c = controller(store, .today)
        let row = try cell(c, a)
        XCTAssertFalse(visible(row.hoverDateButton), "hidden until the mouse is over the row")
        row.setHovered(true)
        XCTAssertTrue(visible(row.hoverDateButton))
        let icon = row.hoverDateButton.convert(row.hoverDateButton.bounds, to: row)
        let box = row.checkbox.convert(row.checkbox.bounds, to: row)
        XCTAssertLessThanOrEqual(icon.maxX, box.minX + 7, "left of the checkbox's box")
        XCTAssertEqual(icon.midY, box.midY, accuracy: 1, "on the checkbox's line")
        // 伸到单元格左边外面，落在列表和内容区之间留的空里（HoverDateMarginTests 在主窗口里检查）。
        XCTAssertGreaterThanOrEqual(icon.minX, -10, "just left of the cell")
        XCTAssertEqual(ThingsSymbol.symbol(of: row.hoverDateButton.image), .when, "the official When symbol")
        XCTAssertEqual(row.hoverDateButton.contentTintColor, Theme.fg2, "tinted grey")
        row.setHovered(false)
        XCTAssertFalse(visible(row.hoverDateButton))
    }

    func testMouseEnteredAndExitedDriveTheIcon() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .today, after: nil)
        let c = controller(store, .today)
        let row = try cell(c, a)
        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                          windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0,
                                                          userData: nil))
        row.mouseEntered(with: event)
        XCTAssertTrue(visible(row.hoverDateButton))
        row.mouseExited(with: event)
        XCTAssertFalse(visible(row.hoverDateButton))
    }

    func testClickingItSelectsTheRowAndOpensJumpStartForIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .today, after: nil)
        let b = try store.create(title: "b", notes: "", in: .today, after: a)
        let c = controller(store, .today)
        c.selectIDs([a])
        var requested: [(String, Set<TaskID>, NSRect?)] = []
        c.onRequestCommand = { [weak c] command in
            requested.append((command, c?.modelForTesting.selectedIDs ?? [], c?.anchorRect(for: command)?.1))
        }
        let row = try cell(c, b)
        row.setHovered(true)
        row.hoverDateButton.performClick(nil)
        XCTAssertEqual(requested.map(\.0), ["when.jump_start"])
        XCTAssertEqual(requested.first?.1, [b], "the hovered row, not the selected one")
        let rowIndex = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == b })
        XCTAssertEqual(requested.first?.2, c.tableForTesting.rect(ofRow: rowIndex), "the panel hangs below that row")
    }

    func testNotForHeadingsLogbookTrashOrWhileDragging() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.immediate)
        let p = try store.createProject("项目")
        let h = try store.createHeading("标题", in: p)
        let a = try store.create(title: "a", notes: "", in: .project(p), after: nil)
        try store.move([a], toHeading: h)
        let c = controller(store, .project(p))
        let headingRow = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.kind == .header })
        XCTAssertNil(c.tableForTesting.view(atColumn: 0, row: headingRow, makeIfNecessary: true) as? TaskCellView,
                     "headings are not task rows")
        let row = try cell(c, a)
        row.setHovered(true)
        XCTAssertTrue(visible(row.hoverDateButton))
        c.draggingForTesting = true
        row.setHovered(true)
        XCTAssertFalse(visible(row.hoverDateButton), "not while dragging")
        c.draggingForTesting = false

        try store.setStatus([a], .completed)
        let log = controller(store, .logbook)
        let done = try cell(log, a)
        done.setHovered(true)
        XCTAssertFalse(visible(done.hoverDateButton), "not in the Logbook")

        let t = try store.create(title: "t", notes: "", in: .anytime, after: nil)
        try store.delete([t])
        let trash = controller(store, .trash)
        let gone = try cell(trash, t)
        gone.setHovered(true)
        XCTAssertFalse(visible(gone.hoverDateButton), "not in the Trash")
    }

    func testAnOpenCardHasNoHoverIcon() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .today, after: nil)
        let c = controller(store, .today)
        c.expandCard(a)
        let row = try cell(c, a)
        row.setHovered(true)
        XCTAssertFalse(visible(row.hoverDateButton))
    }

    func testVoiceOverHasAWhenAction() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.immediate)
        let a = try store.create(title: "a", notes: "", in: .today, after: nil)
        let c = controller(store, .today)
        var requested: [String] = []
        c.onRequestCommand = { requested.append($0) }
        let row = try cell(c, a)
        let action = try XCTUnwrap(row.accessibilityCustomActions()?.first { $0.name == "计划…" })
        XCTAssertTrue(action.handler?() ?? false)
        XCTAssertEqual(requested, ["when.jump_start"])
        XCTAssertEqual(c.modelForTesting.selectedIDs, [a])

        try store.setStatus([a], .completed)
        let log = controller(store, .logbook)
        XCTAssertNil(try cell(log, a).accessibilityCustomActions()?.first { $0.name == "计划…" }, "not in the Logbook")
    }
}
