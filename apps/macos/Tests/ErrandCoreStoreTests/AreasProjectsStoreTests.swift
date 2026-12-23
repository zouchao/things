// L2：CoreTaskStore 的领域改名、删除领域、复制项目、⌘D 复制任务，侧边栏里已完成未入日志的项目。
// 业务规则在核心的 tests/areas_projects.rs，这里只验证类型转换。

import XCTest
import DaybookStore
@testable import DaybookCoreStore

@MainActor
final class AreasProjectsStoreTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    func testRenameAndDeleteAnAreaAndUndo() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.createArea("工作")
        let p = try store.createProject("周报", area: a)
        _ = try store.create(title: "写", notes: "", in: .project(p), after: nil)
        try store.renameArea(a, to: "教英语")
        XCTAssertEqual(try store.sidebar().areas.map(\.title), ["教英语"])
        XCTAssertEqual(try store.deletePreview([a]).items, 2)
        try store.deleteArea(a)
        XCTAssertTrue(try store.sidebar().areas.isEmpty)
        XCTAssertEqual(try store.query(.trash).rows.map(\.title), ["周报"])
        try store.undo()
        XCTAssertEqual(try store.sidebar().areas.map(\.title), ["教英语"])
    }

    func testDuplicateProjectAndToDo() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("入职", when: .someday)
        let t = try store.create(title: "开账号", notes: "邮箱", in: .project(p), after: nil)
        try store.addChecklist(to: t, titles: ["VPN"], after: nil)
        let copy = try store.duplicateProject(p)
        XCTAssertNotEqual(copy, p)
        XCTAssertEqual(try store.task(copy).when, .someday)
        XCTAssertEqual(try store.query(.project(copy)).rows.map(\.title), ["开账号"])
        let dup = try XCTUnwrap(try store.duplicate([t]))
        XCTAssertEqual(try store.task(dup).notes, "邮箱")
        XCTAssertEqual(try store.checklist(of: dup).map(\.title), ["VPN"])
        XCTAssertEqual(try store.query(.project(p)).rows.map(\.id), [t, dup])
    }

    func testACompletedProjectIsClosedInTheSidebarUntilLogged() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("分享会")
        XCTAssertEqual(try store.sidebar().projects.map(\.isClosed), [false])
        try store.close([p], .completed, remaining: nil)
        XCTAssertEqual(try store.sidebar().projects.map(\.isClosed), [true])
    }
}
