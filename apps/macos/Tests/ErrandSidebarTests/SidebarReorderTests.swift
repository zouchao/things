// N6 · 在侧边栏里拖动排序领域和项目（Things：article 2803582「Drag lists」——拖动领域时它的项目跟着走；
// Mac 1.0 RC / 1.4 发行说明——侧边栏里可以重排项目和领域，不同领域的项目也能随意重排）。
// - 领域行拖到两个领域之间：领域换位置，它的项目跟着走（area.reorder）。
// - 项目行拖到同一组的两个项目之间：组内换位置；拖到另一个领域的项目之间：移进那个领域、放在那里，一次撤销
//   （project.reorder）。拖到领域行上：照旧移进那个领域、放在最后（K4）。
// - 插入线只出现在能放的地方：领域不进别的领域的项目之间，不放在系统列表、日志、垃圾箱之间；
//   任务拖到侧边栏照旧只能放在某一项「上」。
//
// 拖放经数据源回调模拟（和 SidebarControllerTests 一样）：`.above` 的 row 是插在这一行前面。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandSidebar

@MainActor
final class SidebarReorderTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private struct Fixture {
        let store: RecordingTaskStore
        let sidebar: SidebarController
        let work: String, home: String, hobby: String
        let report: String, onboard: String, reno: String, loose1: String, loose2: String
    }

    /// 侧边栏：搬家、旅行（不属于领域）· 工作（周报、入职）· 家（装修）· 爱好。
    private func fixture() throws -> Fixture {
        let store = try RecordingTaskStore.inMemory(today: d)
        let work = try store.createArea("工作")
        let home = try store.createArea("家")
        let hobby = try store.createArea("爱好")
        let report = try store.createProject("周报", area: work)
        let onboard = try store.createProject("入职", area: work)
        let reno = try store.createProject("装修", area: home)
        let loose1 = try store.createProject("搬家")
        let loose2 = try store.createProject("旅行")
        let sidebar = SidebarController(store: store, defaults: scratchDefaults())
        _ = sidebar.view
        return Fixture(store: store, sidebar: sidebar, work: work, home: home, hobby: hobby, report: report,
                       onboard: onboard, reno: reno, loose1: loose1, loose2: loose2)
    }

    private func row(_ s: SidebarController, _ view: ViewID) throws -> Int {
        try XCTUnwrap(s.rowsForTesting.firstIndex { $0.shape == .item(view) }, "\(view)")
    }

    /// 和 AppKit 一样：从这一行要写入器，放进一块拖放板。
    private func drag(_ s: SidebarController, _ view: ViewID) throws -> FakeDrag {
        let writer = try XCTUnwrap(s.tableView(s.tableForTesting, pasteboardWriterForRow: row(s, view)), "\(view) can be dragged")
        let pb = NSPasteboard(name: .init("errand.test.\(UUID())"))
        pb.clearContents()
        pb.writeObjects([writer])
        return FakeDrag(pb)
    }

    private func todoDrag(_ ids: [TaskID]) -> FakeDrag {
        let pb = NSPasteboard(name: .init("errand.test.\(UUID())"))
        pb.clearContents()
        pb.writeObjects(ids.map { id in
            let item = NSPasteboardItem()
            item.setString(id, forType: .errandIDs)
            return item
        })
        return FakeDrag(pb)
    }

    @discardableResult
    private func drop(_ s: SidebarController, _ d: FakeDrag, above row: Int) -> (NSDragOperation, Bool) {
        let table = s.tableForTesting
        let op = s.tableView(table, validateDrop: d, proposedRow: row, proposedDropOperation: .above)
        guard op == .move else { return (op, false) }
        return (op, s.tableView(table, acceptDrop: d, row: row, dropOperation: .above))
    }

    private func areaTitles(_ s: SidebarController) -> [String] {
        s.items.filter { if case .area = $0.view { true } else { false } }.map(\.title)
    }

    /// 显示顺序里某个领域（nil：不属于领域）下面的项目标题。
    private func projects(_ store: TaskStore, in area: String?) throws -> [String] {
        try store.sidebar().projects.filter { $0.areaID == area }.map(\.title)
    }

    func testAnAreaDraggedBetweenAreasMovesWithItsProjects() throws {
        let f = try fixture()
        let s = f.sidebar
        XCTAssertNotNil(s.tableView(s.tableForTesting, pasteboardWriterForRow: try row(s, .area(f.hobby))), "area rows drag now")
        // 爱好 拖到 工作 前面（领域行本身就是那一组的开头）。
        let (op, ok) = drop(s, try drag(s, .area(f.hobby)), above: try row(s, .area(f.work)))
        XCTAssertEqual(op, .move)
        XCTAssertTrue(ok)
        XCTAssertEqual(areaTitles(s), ["爱好", "工作", "家"])
        XCTAssertEqual(try projects(f.store, in: f.work), ["周报", "入职"], "projects move with their area")
        XCTAssertEqual(f.store.base.history.undoCommandID, "area.reorder")
        // 工作 拖到最后（表格末尾）。
        XCTAssertTrue(drop(s, try drag(s, .area(f.work)), above: s.rowsForTesting.count).1)
        XCTAssertEqual(areaTitles(s), ["爱好", "家", "工作"])
        // 组之间的空行也算下一组的开头：家 拖到 爱好 和 家 之间的空行 = 家 在 爱好 前面。
        let gap = try row(s, .area(f.hobby)) - 1
        XCTAssertEqual(s.rowsForTesting[gap].shape, .gap)
        XCTAssertTrue(drop(s, try drag(s, .area(f.home)), above: gap).1)
        XCTAssertEqual(areaTitles(s), ["家", "爱好", "工作"])
        try f.store.base.undo()
        XCTAssertEqual(areaTitles(s), ["爱好", "家", "工作"], "one drop, one undo step")
    }

    func testAProjectDraggedWithinItsAreaReorders() throws {
        let f = try fixture()
        let s = f.sidebar
        // 入职 拖到 周报 前面。
        XCTAssertTrue(drop(s, try drag(s, .project(f.onboard)), above: try row(s, .project(f.report))).1)
        XCTAssertEqual(try projects(f.store, in: f.work), ["入职", "周报"])
        // 不属于领域的项目之间：旅行 拖到 搬家 前面。
        XCTAssertTrue(drop(s, try drag(s, .project(f.loose2)), above: try row(s, .project(f.loose1))).1)
        XCTAssertEqual(try projects(f.store, in: nil), ["旅行", "搬家"])
        XCTAssertEqual(f.store.base.history.undoCommandID, "project.reorder")
    }

    func testAProjectDraggedBetweenAnotherAreasProjectsMovesThereInOneUndoStep() throws {
        let f = try fixture()
        let s = f.sidebar
        // 周报 拖到 家 和 装修 之间（领域行下面第一个位置）。
        XCTAssertTrue(drop(s, try drag(s, .project(f.report)), above: try row(s, .project(f.reno))).1)
        XCTAssertEqual(try projects(f.store, in: f.home), ["周报", "装修"])
        XCTAssertEqual(try projects(f.store, in: f.work), ["入职"])
        // 入职 拖到 装修 下面（家 这一组的最后，下一行是空行）。
        let after = try row(s, .project(f.reno)) + 1
        XCTAssertTrue(drop(s, try drag(s, .project(f.onboard)), above: after).1)
        XCTAssertEqual(try projects(f.store, in: f.home), ["周报", "装修", "入职"])
        // 拖进不属于领域的那一组的末尾（旅行 下面）。
        XCTAssertTrue(drop(s, try drag(s, .project(f.reno)), above: try row(s, .project(f.loose2)) + 1).1)
        XCTAssertEqual(try projects(f.store, in: nil), ["搬家", "旅行", "装修"])
        try f.store.base.undo()
        XCTAssertEqual(try projects(f.store, in: f.home), ["周报", "装修", "入职"], "one drop, one undo step")
        XCTAssertEqual(try projects(f.store, in: nil), ["搬家", "旅行"])
    }

    func testAProjectDroppedOnAnAreaRowStillMovesItToTheEnd() throws {
        let f = try fixture()
        let s = f.sidebar
        let table = s.tableForTesting
        let d = try drag(s, .project(f.loose1))
        let target = try row(s, .area(f.work))
        XCTAssertEqual(s.tableView(table, validateDrop: d, proposedRow: target, proposedDropOperation: .on), .move)
        XCTAssertTrue(s.tableView(table, acceptDrop: d, row: target, dropOperation: .on))
        XCTAssertEqual(try projects(f.store, in: f.work), ["周报", "入职", "搬家"])
    }

    func testRefusedDropsReturnNoOperationAndShowNoLine() throws {
        let f = try fixture()
        // 垃圾箱有东西才显示（N16）：放一件进去，下面也查它周围。
        try f.store.delete([try f.store.create(title: "垃圾", notes: "", in: .inbox, after: nil)])
        let s = f.sidebar
        let rows = s.rowsForTesting
        let area = try drag(s, .area(f.hobby))
        // 领域不进别的领域的项目之间。
        XCTAssertEqual(drop(s, area, above: try row(s, .project(f.onboard))).0, [])
        XCTAssertEqual(drop(s, area, above: try row(s, .project(f.reno))).0, [])
        // 也不进不属于领域的项目之间。
        XCTAssertEqual(drop(s, area, above: try row(s, .project(f.loose2))).0, [])
        // 系统列表、日志、垃圾箱之间：领域、项目都不行。
        let project = try drag(s, .project(f.report))
        for view in [ViewID.inbox, .today, .upcoming, .someday, .logbook, .trash] {
            let r = try row(s, view)
            XCTAssertEqual(drop(s, area, above: r).0, [], "area above \(view)")
            XCTAssertEqual(drop(s, project, above: r).0, [], "project above \(view)")
            XCTAssertEqual(drop(s, area, above: r + 1).0, [], "area below \(view)")
        }
        // 项目拖到折叠领域的下面（领域行和空行之间）：不知道放哪，不放。
        s.toggle(area: f.home)
        XCTAssertEqual(drop(s, try drag(s, .project(f.report)), above: try row(s, .area(f.home)) + 1).0, [])
        XCTAssertNil(s.dropRowForTesting)
        XCTAssertEqual(try projects(f.store, in: f.work), ["周报", "入职"], "nothing changed")
        _ = rows
    }

    func testATodoDroppedOnTheSidebarStillMovesAndNeverInserts() throws {
        let f = try fixture()
        let s = f.sidebar
        let table = s.tableForTesting
        let a = try f.store.create(title: "a", notes: "", in: .inbox, after: nil)
        let d = todoDrag([a])
        let target = try row(s, .project(f.reno))
        // 「插在 装修 前面」也变成放在 装修 上（和之前一样）。
        XCTAssertEqual(s.tableView(table, validateDrop: d, proposedRow: target, proposedDropOperation: .above), .move)
        XCTAssertEqual(s.dropRowForTesting, target)
        XCTAssertTrue(s.tableView(table, acceptDrop: d, row: target, dropOperation: .on))
        XCTAssertEqual(try f.store.query(.project(f.reno)).rows.map(\.id), [a])
        XCTAssertEqual(try projects(f.store, in: f.home), ["装修"], "the sidebar order did not change")
        // 日志不接任务。
        XCTAssertEqual(s.tableView(table, validateDrop: todoDrag([a]), proposedRow: try row(s, .logbook),
                                   proposedDropOperation: .on), [])
    }

    /// 没有不属于领域的项目时，那一组的位置在日志那一组下面（垃圾箱有东西时是垃圾箱，N16 空着时是日志）：
    /// 项目放在那里就拿出领域。
    func testWithNoLooseProjectsAProjectDroppedUnderTrashLeavesItsArea() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let work = try store.createArea("工作")
        let report = try store.createProject("周报", area: work)
        let junk = try store.create(title: "垃圾", notes: "", in: .inbox, after: nil)
        try store.delete([junk])
        let s = SidebarController(store: store, defaults: scratchDefaults())
        _ = s.view
        let underTrash = try row(s, .trash) + 1
        XCTAssertTrue(drop(s, try drag(s, .project(report)), above: underTrash).1)
        XCTAssertEqual(try projects(store, in: nil), ["周报"])
        XCTAssertEqual(try projects(store, in: work), [])
        // 有了不属于领域的项目之后，垃圾箱下面（横线）是那一组的第一个（N22）。
        let other = try store.createProject("年会", area: work)
        XCTAssertTrue(drop(s, try drag(s, .project(other)), above: try row(s, .trash) + 1).1)
        XCTAssertEqual(try projects(store, in: nil), ["年会", "周报"])
    }

    /// N16：垃圾箱空着、不显示时，日志下面（横线）接过它的位置。
    func testWithAnEmptyTrashTheGapUnderLogbookTakesLooseProjects() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let work = try store.createArea("工作")
        let report = try store.createProject("周报", area: work)
        let s = SidebarController(store: store, defaults: scratchDefaults())
        _ = s.view
        XCTAssertNil(s.rowsForTesting.firstIndex { $0.shape == .item(.trash) })
        XCTAssertTrue(drop(s, try drag(s, .project(report)), above: try row(s, .logbook) + 1).1)
        XCTAssertEqual(try projects(store, in: nil), ["周报"])
        // 日志上面（系统列表之间）照旧不行。
        let other = try store.createProject("年会", area: work)
        XCTAssertEqual(drop(s, try drag(s, .project(other)), above: try row(s, .logbook)).0, [])
    }

    /// N22：横线下面第一个位置能放：插在第一项前面、放在横线上（上半、中间、下半）都算这里，插入线总在横线下面。
    func testTheFirstSlotUnderTheSeparatorTakesAreasAndProjects() throws {
        func separator(_ s: SidebarController) throws -> Int {
            try XCTUnwrap(s.rowsForTesting.firstIndex { $0.shape == .separator })
        }
        // AppKit 在这一行上可能提出的三种位置；validateDrop 之后表格记着的落点（setDropRow 改过的）就是放下的地方。
        func proposals(_ line: Int) -> [(Int, NSTableView.DropOperation)] { [(line, .above), (line, .on), (line + 1, .above)] }
        for i in 0..<3 {
            // 领域放到第一个。
            let store = try RecordingTaskStore.inMemory(today: d)
            let work = try store.createArea("工作")
            let home = try store.createArea("家")
            let report = try store.createProject("周报", area: work)
            let s = SidebarController(store: store, defaults: scratchDefaults())
            _ = s.view
            let table = SpyTable()
            var (row, op) = proposals(try separator(s))[i]
            let area = try drag(s, .area(home))
            XCTAssertEqual(s.tableView(table, validateDrop: area, proposedRow: row, proposedDropOperation: op), .move, "area \(i)")
            (row, op) = table.drop ?? (row, op)
            XCTAssertEqual(row, try separator(s) + 1, "the insertion line is under the separator")
            XCTAssertEqual(op, .above)
            XCTAssertTrue(s.tableView(table, acceptDrop: area, row: row, dropOperation: op))
            XCTAssertEqual(areaTitles(s), ["家", "工作"])

            // 没有不属于领域的项目：项目放在这里就拿出领域，成为第一项。
            table.drop = nil
            (row, op) = proposals(try separator(s))[i]
            let project = try drag(s, .project(report))
            XCTAssertEqual(s.tableView(table, validateDrop: project, proposedRow: row, proposedDropOperation: op), .move, "project \(i)")
            (row, op) = table.drop ?? (row, op)
            XCTAssertEqual(row, try separator(s) + 1)
            XCTAssertTrue(s.tableView(table, acceptDrop: project, row: row, dropOperation: op))
            XCTAssertEqual(try projects(store, in: nil), ["周报"])
            XCTAssertEqual(s.rowsForTesting[try separator(s) + 1].shape, .item(.project(report)))

            // 有了：别的项目放在这里排在它前面；领域不进项目那一组。
            let other = try store.createProject("年会", area: work)
            table.drop = nil
            (row, op) = proposals(try separator(s))[i]
            let second = try drag(s, .project(other))
            XCTAssertEqual(s.tableView(table, validateDrop: second, proposedRow: row, proposedDropOperation: op), .move)
            (row, op) = table.drop ?? (row, op)
            XCTAssertTrue(s.tableView(table, acceptDrop: second, row: row, dropOperation: op))
            XCTAssertEqual(try projects(store, in: nil), ["年会", "周报"])
            table.drop = nil
            (row, op) = proposals(try separator(s))[i]
            XCTAssertEqual(s.tableView(table, validateDrop: try drag(s, .area(home)), proposedRow: row, proposedDropOperation: op), [])
        }
    }

    func testTheValidLineUsesTheGapStyle() throws {
        let f = try fixture()
        XCTAssertEqual(f.sidebar.tableForTesting.draggingDestinationFeedbackStyle, .gap)
    }
}

/// 记下 validateDrop 改过的落点（表格自己不公开它）。
private final class SpyTable: NSTableView {
    var drop: (Int, NSTableView.DropOperation)?

    override func setDropRow(_ row: Int, dropOperation: NSTableView.DropOperation) {
        drop = (row, dropOperation)
    }
}
