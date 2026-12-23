// N6 · 侧边栏里拖动排序之后，每个打开的窗口的侧边栏马上跟着变（M2、N3 的多窗口）；⌘Z 在哪个窗口都撤回。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
final class SidebarReorderWindowTests: XCTestCase {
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
        mains.append(main)
        main.show(.today)
        return main
    }

    private func titles(_ main: MainWindowController) -> [String] {
        main.sidebar.items.filter {
            switch $0.view {
            case .area, .project: true
            default: false
            }
        }.map(\.title)
    }

    func testASecondWindowsSidebarShowsTheNewOrder() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let work = try store.createArea("工作")
        let home = try store.createArea("家")
        let report = try store.createProject("周报", area: work)
        _ = try store.createProject("装修", area: home)
        let a = window(store)
        let b = window(store)
        XCTAssertEqual(titles(b), ["工作", "周报", "家", "装修"])

        // 在 A 的侧边栏里把 家 拖到 工作 前面。
        let s = a.sidebar
        let table = s.tableForTesting
        let from = try XCTUnwrap(s.rowsForTesting.firstIndex { $0.shape == .item(.area(home)) })
        let to = try XCTUnwrap(s.rowsForTesting.firstIndex { $0.shape == .item(.area(work)) })
        let pb = NSPasteboard(name: .init("errand.test.\(UUID())"))
        pb.clearContents()
        pb.writeObjects([try XCTUnwrap(s.tableView(table, pasteboardWriterForRow: from))])
        let info = WindowDrag(pb)
        XCTAssertEqual(s.tableView(table, validateDrop: info, proposedRow: to, proposedDropOperation: .above), .move)
        XCTAssertTrue(s.tableView(table, acceptDrop: info, row: to, dropOperation: .above))
        XCTAssertEqual(titles(a), ["家", "装修", "工作", "周报"])
        XCTAssertEqual(titles(b), ["家", "装修", "工作", "周报"], "B updates live")

        // 项目拖进另一个领域：B 也跟着变。
        let p = try XCTUnwrap(s.rowsForTesting.firstIndex { $0.shape == .item(.project(report)) })
        let pb2 = NSPasteboard(name: .init("errand.test.\(UUID())"))
        pb2.clearContents()
        pb2.writeObjects([try XCTUnwrap(s.tableView(table, pasteboardWriterForRow: p))])
        let below = try XCTUnwrap(s.rowsForTesting.firstIndex { $0.shape == .item(.area(home)) }) + 1
        XCTAssertTrue(s.tableView(table, acceptDrop: WindowDrag(pb2), row: below, dropOperation: .above))
        XCTAssertEqual(titles(b), ["家", "周报", "装修", "工作"])

        try store.undo()
        XCTAssertEqual(titles(b), ["家", "装修", "工作", "周报"], "one undo step per drop, seen everywhere")
        try store.undo()
        XCTAssertEqual(titles(a), ["工作", "周报", "家", "装修"])
    }
}
