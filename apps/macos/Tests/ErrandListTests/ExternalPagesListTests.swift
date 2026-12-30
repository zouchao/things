// N65：搜索里的 Teams／日历两页照 .jira 的模式——核心不服务这两个键，loadPage 在碰核心之前短路，
// 标题走 RowFormat.listTitle 的本地化回退。这一批只钉「不查核心、标题、只读、别的列表不受影响」，
// 行本身的渲染／过滤／空态在 ExternalPagesRowsTests 里。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class ExternalPagesListTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 29)

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private func page(_ key: String) throws -> ViewID {
        try XCTUnwrap(ViewID(key: key), "\(key) 要是一个界面键")
    }

    private func store() throws -> CoreTaskStore {
        let store = try CoreTaskStore.inMemory(today: d)
        var last: TaskID?
        for title in ["买牛奶", "写周报"] {
            last = try store.create(title: title, notes: "", in: .inbox, after: last)
        }
        return store
    }

    /// 核心不服务这两个键：loadPage 短路，返回空的 ViewResult，库里的任务一条都不进来。
    func testTheCoreIsNeverAskedForEitherPage() throws {
        for key in ["teams", "calendar"] {
            let view = try page(key)
            let store = try store()
            let controller = TaskListController(store: store, view: view)
            defer { controller.detach() }
            let (result, tags) = try controller.loadPage(view, store: store)
            XCTAssertEqual(result.view, view)
            XCTAssertTrue(result.sections.isEmpty, "\(key) 没有核心的分组")
            XCTAssertTrue(result.rows.isEmpty, "\(key) 没有核心的行")
            XCTAssertTrue(tags.isEmpty)
            XCTAssertEqual(controller.header, ListHeader(), "\(key) 没有标签筛选条")
            XCTAssertEqual(controller.modelForTesting.taskRows.count, 0, "\(key) 里没有核心任务")
        }
    }

    /// 核心不认识这两个键（FFI 优雅报错），标题回退到本地化的列表名。
    func testTheTitleFallsBackToTheLocalizedListName() throws {
        for (key, title) in [("teams", "Teams"), ("calendar", "日历")] {
            let view = try page(key)
            let store = try store()
            XCTAssertThrowsError(try store.query(view), "核心不服务 \(key)")
            let controller = TaskListController(store: store, view: view)
            defer { controller.detach() }
            XCTAssertEqual(controller.tableForTesting.accessibilityLabel(), title)
            XCTAssertEqual(RowFormat.listTitle(view, today: d), title)
        }
        L10n.current = Localizer(languages: ["en"])
        XCTAssertEqual(RowFormat.listTitle(try page("calendar"), today: d), "Calendar")
        XCTAssertEqual(RowFormat.listTitle(try page("teams"), today: d), "Teams")
    }

    /// 只读：⌘A 什么也选不到，行不能拖，打印不带它们。
    func testBothPagesAreReadOnly() throws {
        for key in ["teams", "calendar"] {
            let view = try page(key)
            let controller = TaskListController(store: try store(), view: view)
            defer { controller.detach() }
            _ = controller.perform(commandID: "select.all")
            XCTAssertTrue(controller.selection.isEmpty, "\(key) 里没有能选的行")
            let table = controller.tableForTesting
            for row in 0..<table.numberOfRows {
                XCTAssertFalse(controller.tableView(table, shouldSelectRow: row), "\(key) 第 \(row) 行不能选")
                XCTAssertNil(controller.tableView(table, pasteboardWriterForRow: row), "\(key) 第 \(row) 行不能拖")
            }
            let document = try XCTUnwrap(controller.printDocument(title: key, listTags: []))
            XCTAssertEqual(document.blocks.count, 0, "\(key) 打印是空的")
        }
    }

    /// 别的列表一条外部行也没有，核心任务照旧。
    func testOtherListsAreUntouched() throws {
        let controller = TaskListController(store: try store(), view: .inbox)
        defer { controller.detach() }
        XCTAssertEqual(controller.modelForTesting.taskRows.map(\.title), ["买牛奶", "写周报"])
        XCTAssertTrue(controller.modelForTesting.rows.allSatisfy { $0.kind != .event && $0.kind != .jira })
    }
}