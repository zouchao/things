// CoreTaskStore 在 TaskStore 契约之外提供的入口：撤销、垃圾箱恢复、日期冲突、DayClock、快照与恢复、
// 回调线程。

import XCTest
import DaybookStore
@testable import DaybookCoreStore

@MainActor
final class CoreTaskStoreTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    func testUndoAndRedoRevertTheLastCommandAndReportTheirLabels() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        XCTAssertThrowsError(try store.undo()) { XCTAssertEqual(($0 as? StoreError)?.code, "nothing_to_undo") }
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        try store.setStatus([a], .completed)
        XCTAssertEqual(store.history.undoCommandID, "todo.complete")
        try store.undo()
        XCTAssertEqual(try store.task(a).status, .open)
        XCTAssertEqual(store.history.redoCommandID, "todo.complete")
        try store.redo()
        XCTAssertEqual(try store.task(a).status, .completed)
    }

    func testRestoreFromTrashAsksForANewHomeWhenTheProjectIsGone() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("旧")
        let a = try store.create(title: "A", notes: "", in: .project(p), after: nil)
        try store.delete([a])
        try store.delete([p])
        XCTAssertThrowsError(try store.restore([a], to: nil)) {
            XCTAssertEqual(($0 as? StoreError)?.code, "restore_target_missing")
        }
        try store.restore([a], to: .noList)
        XCTAssertEqual(try store.query(.anytime).rows.map(\.id), [a])
    }

    func testStartAfterDeadlineIsFlaggedForTheUIButBothValuesAreKept() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        try store.setDeadline([a], d.adding(days: 2))
        XCTAssertNil(try store.task(a).dateConflict)
        try store.setWhen([a], .on(d.adding(days: 5), evening: false))
        let row = try store.task(a)
        XCTAssertEqual(row.dateConflict, DateConflict(start: d.adding(days: 5), deadline: d.adding(days: 2)))
        XCTAssertEqual(row.deadline, d.adding(days: 2))
    }

    func testDayClockTickMovesTodayAndNotifiesOnTheMainThread() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .upcoming, after: nil)
        var changes: [StoreChange] = []
        _ = store.subscribe { changes.append($0) }
        try store.advance(to: d.adding(days: 1))
        XCTAssertEqual(store.today, d.adding(days: 1))
        XCTAssertEqual(try store.query(.today).rows.map(\.id), [a])
        XCTAssertTrue(changes.last?.views.contains(.today) ?? false)
    }

    func testChangeFromAnotherThreadIsDeliveredOnMain() async throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let delivered = expectation(description: "delivered on main")
        _ = store.subscribe { change in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(change.views, [.inbox])
            delivered.fulfill()
        }
        let core = store.coreForTesting
        try await Task.detached { _ = try core.createTodo(title: "from a worker") }.value
        await fulfillment(of: [delivered], timeout: 2)
    }

    func testListsInAChangeAreProjectAndAreaViews() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("P")
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        var changes: [StoreChange] = []
        _ = store.subscribe { changes.append($0) }
        try store.move([a], to: .project(p))
        XCTAssertTrue(changes[0].views.isSuperset(of: [.inbox, .anytime, .project(p)]))
    }

    func testDiskLibrarySnapshotsRestoresAndSurvivesReopening() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("daybook-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("daybook.sqlite")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let store = try CoreTaskStore.open(at: path, today: d)
        let kept = try store.create(title: "留着", notes: "", in: .inbox, after: nil)
        let launch = try store.notify(.launch)
        let snapshot = try XCTUnwrap(launch.snapshot)
        XCTAssertEqual(snapshot.kind, .daily)
        _ = try store.create(title: "之后", notes: "", in: .inbox, after: nil)

        var changes: [StoreChange] = []
        _ = store.subscribe { changes.append($0) }
        try store.restore(snapshot: snapshot)
        XCTAssertEqual(try store.query(.inbox).rows.map(\.id), [kept])
        // 「重复」列表跟着计划视图重查（I4）。
        XCTAssertEqual(changes.last?.views, Set(ViewID.system + [.repeating]), "every view reloads after a restore")
        XCTAssertTrue(try store.snapshots().contains { $0.kind == .preRestore })
        XCTAssertFalse(store.history.canUndo)

        let reopened = try CoreTaskStore.open(at: path, today: d)
        XCTAssertEqual(try reopened.query(.inbox).rows.map(\.title), ["留着"])
    }
}
