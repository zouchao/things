// N59：两条视图扇出规则从 deliver() 搬进核心（ChangeSet::derived），FfiChange 的
// views/lists/derived 也类型化了。这里钉住**产品行为零变化**：把类型化前的 deliver 算法
// 原样拷进 legacyViews（字符串键 → ViewID.init(key:) ＋两个 if），逐元素对照新 deliver
// 产出的 StoreChange.views。规则搬错、映射漏变体、扇出少一个视图，这里就红。

import ErrandCore
import ErrandStore
import XCTest
@testable import ErrandCoreStore

/// 收集核心的原始通知（类型化后的 FfiChange）。
private final class RawRecorder: ChangeListener, @unchecked Sendable {
    private let lock = NSLock()
    private var changes: [FfiChange] = []

    func onChange(change: FfiChange) { lock.withLock { changes.append(change) } }
    var all: [FfiChange] { lock.withLock { changes } }
}

@MainActor
final class ChangeFanoutTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    // MARK: 旧算法（revert-check）

    /// 类型化前 CoreTaskStore.deliver 的扇出，一个字都没改。
    private func legacyViews(views: [String], lists: [String]) -> Set<ViewID> {
        var views = Set(views.compactMap(ViewID.init(key:)))
        views.formUnion(lists.compactMap(ViewID.init(key:)))
        if views.contains(.upcoming) { views.formUnion([.repeating, .tomorrow]) }
        if views.contains(where: { if case .project = $0 { true } else if case .area = $0 { true } else { false } }) {
            views.insert(.allProjects)
        }
        return views
    }

    /// 类型化枚举投影回旧的字符串键（拼写独立写一遍，不复用适配器，映射错了才对得出来）。
    private func key(_ v: FfiView) -> String {
        switch v {
        case .inbox: return "inbox"
        case .today: return "today"
        case .upcoming: return "upcoming"
        case .anytime: return "anytime"
        case .someday: return "someday"
        case .logbook: return "logbook"
        case .trash: return "trash"
        }
    }

    private func key(_ l: FfiListKey) -> String {
        switch l {
        case .area(let id): return "area:\(id)"
        case .project(let id): return "project:\(id)"
        case .heading(let id): return "heading:\(id)"
        }
    }

    private func key(_ v: FfiDerivedView) -> String {
        switch v {
        case .repeating: return "repeating"
        case .tomorrow: return "tomorrow"
        case .allProjects: return "all_projects"
        }
    }

    /// 每条通知：新 deliver 的 ViewID 集合与旧算法逐元素相同，且 derived 正是旧算法多出来的那几个。
    private func assertSameAsLegacy(_ raw: [FfiChange], _ delivered: [StoreChange], _ at: String) {
        XCTAssertEqual(raw.count, delivered.count, "\(at): notification count")
        for (i, (change, store)) in zip(raw, delivered).enumerated() {
            let legacy = legacyViews(views: change.views.map(key), lists: change.lists.map(key))
            XCTAssertEqual(store.views, legacy, "\(at) notify \(i): views")
            XCTAssertEqual(store.ids, Set(change.ids), "\(at) notify \(i): ids")
            XCTAssertEqual(store.revision, change.revision, "\(at) notify \(i): revision")
            // derived 是核心新给的信息通道：恰好是旧算法在 views/lists 之外补上的那几个视图。
            let base = Set(change.views.map { ViewID(key: key($0))! })
                .union(change.lists.map { ViewID(key: key($0))! })
            XCTAssertEqual(Set(change.derived.map { ViewID(key: key($0))! }), legacy.subtracting(base),
                           "\(at) notify \(i): derived")
            XCTAssertTrue(store.views.isSuperset(of: change.derived.map { ViewID(key: key($0))! }),
                          "\(at) notify \(i): derived views are delivered")
        }
    }

    /// 跑一段命令，收集原始通知与投递结果。
    private func record(_ store: CoreTaskStore, _ body: () throws -> Void) rethrows -> ([FfiChange], [StoreChange]) {
        let raw = RawRecorder()
        _ = store.coreForTesting.subscribe(listener: raw)
        var delivered: [StoreChange] = []
        _ = store.subscribe { delivered.append($0) }
        try body()
        return (raw.all, delivered)
    }

    // MARK: 案例

    func testInboxOnlyChangeFansOutNothing() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let (raw, delivered) = try record(store) {
            let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
            try store.setStatus([a], .completed)
        }
        XCTAssertEqual(raw.count, 2)
        XCTAssertTrue(raw.allSatisfy { $0.derived.isEmpty })
        assertSameAsLegacy(raw, delivered, "inbox")
        XCTAssertEqual(delivered.last?.views, [.inbox])
    }

    func testUpcomingChangeStillReachesRepeatingAndTomorrow() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        let (raw, delivered) = try record(store) {
            try store.setWhen([a], .on(d.adding(days: 5), evening: false))
        }
        XCTAssertEqual(raw.last?.derived, [.repeating, .tomorrow])
        assertSameAsLegacy(raw, delivered, "upcoming")
        XCTAssertTrue(delivered.last?.views.contains(.repeating) ?? false)
        XCTAssertTrue(delivered.last?.views.contains(.tomorrow) ?? false)
    }

    func testProjectChangeStillReachesAllProjects() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let (raw, delivered) = try record(store) {
            let p = try store.createProject("P")
            let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
            try store.move([a], to: .project(p))
        }
        XCTAssertEqual(raw.count, 3)
        // 建项目、把任务移进项目：都带项目列表；中间那条收件箱新建不带容器，所以不扇出。
        XCTAssertEqual(raw[0].derived, [.allProjects])
        XCTAssertTrue(raw[1].derived.isEmpty)
        XCTAssertEqual(raw[2].derived, [.allProjects])
        assertSameAsLegacy(raw, delivered, "project")
        XCTAssertTrue(delivered[0].views.contains(.allProjects))
        XCTAssertTrue(delivered[2].views.contains(.allProjects))
    }

    func testAreaChangeStillReachesAllProjects() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let (raw, delivered) = try record(store) {
            let a = try store.createArea("生活")
            let p = try store.createProject("P", area: a)
            try store.renameArea(a, to: "生活杂事")
            _ = p
        }
        XCTAssertEqual(raw.count, 3)
        assertSameAsLegacy(raw, delivered, "area")
        XCTAssertTrue(delivered.allSatisfy { $0.views.contains(.allProjects) })
    }

    /// 分组标题长在项目页里：改它一定连项目一起通知，所以 allProjects 是项目带出来的。
    /// 「标题本身不触发」的负例在核心的 derived_views.rs（纯规则）。
    func testHeadingChangeRidesWithItsProject() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("P")
        let h = try store.createHeading("第一步", in: p)
        let (raw, delivered) = try record(store) {
            try store.renameHeading(h, to: "第二步")
        }
        assertSameAsLegacy(raw, delivered, "heading")
        XCTAssertEqual(raw.last?.lists, [.project(id: p), .heading(id: h)])
        XCTAssertEqual(raw.last?.derived, [.allProjects])
    }

    func testRestoreStillReloadsEverySystemViewPlusRepeatingAndTomorrow() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("errand-fanout-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try CoreTaskStore.open(at: dir.appendingPathComponent("errand.sqlite"), today: d)
        _ = try store.create(title: "留着", notes: "", in: .inbox, after: nil)
        let snapshot = try XCTUnwrap(try store.notify(.launch).snapshot)
        _ = try store.create(title: "之后", notes: "", in: .inbox, after: nil)
        let (raw, delivered) = try record(store) {
            try store.restore(snapshot: snapshot)
        }
        XCTAssertEqual(raw.last?.views.map(key), ViewID.system.map(\.description))
        XCTAssertEqual(raw.last?.derived, [.repeating, .tomorrow])
        assertSameAsLegacy(raw, delivered, "restore")
        XCTAssertEqual(delivered.last?.views, Set(ViewID.system + [.repeating, .tomorrow]))
    }

    func testCrossingMidnightStillReachesRepeatingAndTomorrow() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .upcoming, after: nil)
        _ = a
        let (raw, delivered) = try record(store) {
            try store.advance(to: d.adding(days: 1))
        }
        assertSameAsLegacy(raw, delivered, "day clock")
        XCTAssertEqual(raw.last?.derived, [.repeating, .tomorrow])
        XCTAssertTrue(delivered.last?.views.contains(.today) ?? false)
    }

    func testUndoAndRedoKeepTheSameFanout() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        let (raw, delivered) = try record(store) {
            try store.setWhen([a], .on(d.adding(days: 5), evening: false))
            try store.undo()
            try store.redo()
        }
        XCTAssertEqual(raw.count, 3)
        assertSameAsLegacy(raw, delivered, "undo/redo")
        XCTAssertTrue(raw.allSatisfy { $0.derived == [.repeating, .tomorrow] })
    }
}
