// 侧边栏（T02、UI02）与移动弹窗（T26b、UI19）的纯 Swift 规则。

import ErrandCoreStore
import ErrandStore
import ErrandCommands
import ErrandList
import ErrandTestSupport
import XCTest
@testable import ErrandSidebar

@MainActor
final class SidebarModelTests: XCTestCase {
    // 断言里的读屏和标题文案是中文：固定界面语言。
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func store() throws -> (RecordingTaskStore, work: String, p1: String, p2: String, loose: String) {
        let store = try RecordingTaskStore.inMemory(today: d)
        let loose = try store.createProject("读书")
        let work = try store.createArea("工作")
        let p1 = try store.createProject("发布 1.0", area: work)
        let p2 = try store.createProject("搬家", area: work)
        _ = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        _ = try store.create(title: "b", notes: "", in: .today, after: nil)
        _ = try store.create(title: "c", notes: "", in: .project(p1), after: nil)
        return (store, work, p1, p2, loose)
    }

    private func defaults() -> UserDefaults {
        scratchDefaults()
    }

    func testItemsFollowTheSidebarOrderWithCounts() throws {
        let (store, work, p1, p2, loose) = try store()
        let model = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults()))
        XCTAssertEqual(model.items.map(\.view), [
            .inbox, .today, .upcoming, .anytime, .someday, .logbook,
            .project(loose), .area(work), .project(p1), .project(p2),
        ], "no Trash row while the trash is empty (N16)")
        XCTAssertEqual(model.items[0].count, 1)
        XCTAssertEqual(model.items[1].count, 1)
        XCTAssertNil(model.items[2].count, "only inbox and today show a count badge")
        XCTAssertEqual(model.items.first { $0.view == .project(p1) }?.depth, 1)
        XCTAssertEqual(model.items.first { $0.view == .project(p1) }?.progress, 0)
    }

    func testCollapsingAnAreaHidesItsProjectsAndPersists() throws {
        let (store, work, p1, _, _) = try store()
        let defaults = defaults()
        var model = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults))
        model.toggle(area: work)
        XCTAssertFalse(model.items.contains { $0.view == .project(p1) })
        XCTAssertEqual(model.items.first { $0.view == .area(work) }?.isCollapsed, true)

        // 重新启动：从同一个 UserDefaults 读回
        let reloaded = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults))
        XCTAssertFalse(reloaded.items.contains { $0.view == .project(p1) })

        model.toggle(area: work)
        XCTAssertTrue(model.items.contains { $0.view == .project(p1) })
        XCTAssertFalse(SidebarCollapseState(defaults: defaults).isCollapsed(work))
    }

    /// K4，Things 的快捷键表：⌘ + 点击折叠箭头 = 全部领域一起折叠或展开（跟着被点的那个领域翻转），
    /// ⌥⌘ + 点击 = 只展开这一个，别的都折叠。
    func testCommandClickTogglesAllAreasAndOptionCommandClickExpandsOnlyOne() throws {
        let (store, work, p1, _, _) = try store()
        let home = try store.createArea("家")
        let p3 = try store.createProject("修水管", area: home)
        let defaults = defaults()
        var model = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults))
        func collapsed(_ a: String) -> Bool? { model.items.first { $0.view == .area(a) }?.isCollapsed }

        model.toggle(area: work, modifiers: .all)
        XCTAssertEqual(collapsed(work), true)
        XCTAssertEqual(collapsed(home), true, "⌘-click collapses every area")
        XCTAssertFalse(model.items.contains { $0.view == .project(p1) || $0.view == .project(p3) })

        model.toggle(area: home, modifiers: .all)
        XCTAssertEqual(collapsed(work), false, "and expands every area again")
        XCTAssertEqual(collapsed(home), false)

        model.toggle(area: home, modifiers: .only)
        XCTAssertEqual(collapsed(home), false, "⌥⌘-click keeps this one open")
        XCTAssertEqual(collapsed(work), true, "and collapses the others")
        XCTAssertTrue(SidebarCollapseState(defaults: defaults).isCollapsed(work), "persisted")

        model.toggle(area: work, modifiers: .only)
        XCTAssertEqual(collapsed(work), false)
        XCTAssertEqual(collapsed(home), true)
    }

    func testDropTargetsAreListsThatAcceptTasks() throws {
        let (store, work, p1, _, _) = try store()
        let model = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults()))
        XCTAssertEqual(model.destination(for: .today), .today)
        XCTAssertEqual(model.destination(for: .project(p1)), .project(p1))
        XCTAssertEqual(model.destination(for: .area(work)), .area(work))
        XCTAssertNil(model.destination(for: .upcoming), "dropping on Upcoming needs a date; not a list move")
        XCTAssertNil(model.destination(for: .logbook))
    }

    func testDraggingTasksOntoASidebarProjectMovesThem() throws {
        let (store, _, p1, _, _) = try store()
        let inbox = try store.query(.inbox).rows.map(\.id)
        var model = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults()))
        XCTAssertTrue(try model.drop(inbox, on: .project(p1), store: store))
        XCTAssertEqual(try store.query(.inbox).rows, [])
        XCTAssertEqual(try store.query(.project(p1)).rows.count, 2)
        model.update(try store.sidebar())
        XCTAssertEqual(model.items.first { $0.view == .inbox }?.count, 0)
        XCTAssertFalse(try model.drop(inbox, on: .upcoming, store: store))
    }

    /// H2：Things 的分组：[收件箱] · [今天…某天] · [日志、垃圾箱] · 不属于领域的项目 · 每个领域一组，组间空一行。
    func testRowsAreGroupedLikeThingsWithGapsBetweenGroups() throws {
        let (store, work, p1, p2, loose) = try store()
        let home = try store.createArea("家庭")
        let trip = try store.createProject("罗马度假", area: home)
        let model = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults()))
        XCTAssertEqual(model.rows.map(\.shape), [
            .item(.inbox), .gap,
            .item(.today), .item(.upcoming), .item(.anytime), .item(.someday), .gap,
            .item(.logbook), .separator,
            .item(.project(loose)), .gap,
            .item(.area(work)), .item(.project(p1)), .item(.project(p2)), .gap,
            .item(.area(home)), .item(.project(trip)),
        ])
        XCTAssertEqual(model.items.map(\.view).count, 12, "items stay the selectable rows, without gaps")
    }

    func testNoTrailingOrDoubleGapsWithoutProjectsOrAreas() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let work = try store.createArea("工作")
        let model = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults()))
        XCTAssertEqual(model.rows.map(\.shape).suffix(3), [.item(.logbook), .separator, .item(.area(work))])
        XCTAssertNotEqual(model.rows.last?.shape, .gap)
    }

    /// N22：固定的列表和用户自己的列表（项目、领域）之间一条横线，代替那里的空行；一项自己的都没有就没有线，也不留空。
    func testTheSeparatorIsThereOnlyWithUserLists() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        var model = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults()))
        func shapes() throws -> [SidebarModel.Row.Shape] {
            model.update(try store.sidebar())
            return model.rows.map(\.shape)
        }
        func assertNoLine(_ why: String, line: UInt = #line) throws {
            let shapes = try shapes()
            XCTAssertFalse(shapes.contains(.separator), why, line: line)
            XCTAssertEqual(shapes.last, .item(shapes.contains(.item(.trash)) ? .trash : .logbook), why + ": no leftover gap", line: line)
        }
        func assertOneLine(before first: ViewID, _ why: String, line: UInt = #line) throws {
            let shapes = try shapes()
            XCTAssertEqual(shapes.filter { $0 == .separator }.count, 1, why, line: line)
            let i = try XCTUnwrap(shapes.firstIndex(of: .separator), why, line: line)
            XCTAssertEqual(shapes[i + 1], .item(first), why, line: line)
            XCTAssertNotEqual(shapes[i - 1], .gap, why + ": the line replaces the gap", line: line)
        }
        try assertNoLine("nothing of the user's yet")

        // 第一个是不属于领域的项目；删掉、撤销、重做。
        let p = try store.createProject("读书")
        try assertOneLine(before: .project(p), "the first project")
        try store.base.undo()
        try assertNoLine("undo creating it")
        try store.base.redo()
        try assertOneLine(before: .project(p), "redo creating it")
        try store.delete([p])
        try assertNoLine("a trashed project does not count (Trash is last)")
        try store.base.undo()
        try assertOneLine(before: .project(p), "undo the delete")

        // 完成并入日志的项目也不算。
        try store.setStatus([p], .completed)
        try store.base.archiveCompleted()
        try assertNoLine("a logged project does not count")

        // 第一个是领域。
        let work = try store.createArea("工作")
        try assertOneLine(before: .area(work), "the first area")
        model.toggle(area: work)
        try assertOneLine(before: .area(work), "a collapsed area")
        try store.base.deleteArea(work)
        try assertNoLine("the last area is gone")
    }

    /// N22：第一个项目、领域正在起名（N4 的占位行）时线已经在；放弃起名线也收起。线不是可选中的项。
    func testTheSeparatorComesWithTheDraftRowAndIsNotAnItem() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        var model = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults()))
        let fixed = model.items.map(\.view)
        for draft in [SidebarModel.Draft.project(area: nil), .area] {
            model.draft = draft
            XCTAssertEqual(model.rows.map(\.shape).filter { $0 == .separator }.count, 1)
            XCTAssertEqual(model.items.count, fixed.count + 1, "only the draft is an item")
            XCTAssertNil(model.rows.first { $0.shape == .separator }?.item)
            model.draft = nil
            XCTAssertFalse(model.rows.contains { $0.shape == .separator })
        }
    }

    /// Things 今天旁边：红色小块是今天到期或已过期的数，后面灰色的是其余的（N36，list-today.jpg：8 行，红 1 灰 7）。
    func testTodayCarriesTheDueCountAndTheRest() throws {
        let (store, _, _, _, _) = try store()
        let due = try store.create(title: "交税", notes: "", in: .today, after: nil)
        try store.setDeadline([due], d)
        let model = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults()))
        let today = try XCTUnwrap(model.items.first { $0.view == .today })
        XCTAssertEqual(today.count, 1, "the grey number leaves out the red ones")
        XCTAssertEqual(today.dueCount, 1)
        XCTAssertEqual(model.items.first { $0.view == .inbox }?.dueCount, 0, "nothing in the Inbox is due")
        XCTAssertNil(model.items.first { $0.view == .anytime }?.dueCount, "only Inbox and Today have numbers")
    }

    /// N36：收件箱也有红色数字（3.15.9：「the Inbox could erroneously display a red badge when it contained
    /// no items with deadlines」）；没到期的截止日不算。
    func testTheInboxCarriesItsOwnDueCount() throws {
        let store = try RecordingTaskStore.inMemory(today: d)
        let due = try store.create(title: "交税", notes: "", in: .inbox, after: nil)
        let later = try store.create(title: "续签", notes: "", in: .inbox, after: nil)
        _ = try store.create(title: "买牛奶", notes: "", in: .inbox, after: nil)
        try store.setDeadline([due], d)
        try store.setDeadline([later], d.adding(days: 1))
        func inbox() throws -> SidebarModel.Item {
            let model = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults()))
            return try XCTUnwrap(model.items.first { $0.view == .inbox })
        }
        XCTAssertEqual(try inbox().dueCount, 1)
        XCTAssertEqual(try inbox().count, 2)
        try store.setStatus([due], .completed)
        XCTAssertEqual(try inbox().dueCount, 0)
        XCTAssertEqual(try inbox().count, 2)
    }

    func testProjectProgressIsTheDoneShareForThePie() throws {
        let (store, _, p1, _, _) = try store()
        let a = try store.create(title: "x", notes: "", in: .project(p1), after: nil)
        _ = try store.create(title: "y", notes: "", in: .project(p1), after: nil)
        _ = try store.create(title: "z", notes: "", in: .project(p1), after: nil)
        try store.setStatus([a], .completed)
        let model = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults()))
        XCTAssertEqual(model.items.first { $0.view == .project(p1) }?.progress, 0.25)
        XCTAssertEqual(ProgressPie.fraction(open: 3, done: 1), 0.25)
        XCTAssertEqual(ProgressPie.fraction(open: 0, done: 0), 0)
    }

    /// N16：垃圾箱空着时侧边栏不显示它（Things：sidebar-project-mac.png 日志下面没有垃圾箱，
    /// sidebar-deadlines-mac.png 有）。有东西就出现；清空、恢复最后一项、撤销重做到 0 又消失。
    func testTrashRowOnlyShowsWhenTheTrashHoldsSomething() throws {
        let (store, _, p1, _, _) = try store()
        var model = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults()))
        func shown() throws -> Bool {
            model.update(try store.sidebar())
            return model.items.contains { $0.view == .trash }
        }
        XCTAssertFalse(try shown(), "nothing trashed yet")
        XCTAssertEqual(model.rows.map(\.shape).prefix(9), [
            .item(.inbox), .gap,
            .item(.today), .item(.upcoming), .item(.anytime), .item(.someday), .gap,
            .item(.logbook), .separator,
        ], "the Logbook group closes without it")

        let done = try store.create(title: "旧事", notes: "", in: .anytime, after: nil)
        try store.setStatus([done], .completed)
        try store.delete([done])
        XCTAssertTrue(try shown(), "a completed to-do in the trash counts")
        try store.base.undo()
        XCTAssertFalse(try shown(), "undo the delete")
        try store.base.redo()
        XCTAssertTrue(try shown(), "redo the delete")
        try store.base.restore([done], to: nil)
        XCTAssertFalse(try shown(), "restoring the last item")

        try store.delete([p1])
        XCTAssertTrue(try shown(), "a trashed project counts")
        try store.base.emptyTrash()
        XCTAssertFalse(try shown(), "empty trash")
        try store.base.undo()
        XCTAssertTrue(try shown(), "undo empty trash")
    }

    /// N16：垃圾箱正打开着时变空，那一行留着（选中不跳），切到别处才收起。
    func testAnEmptyTrashStaysWhileItIsTheOpenList() throws {
        let (store, _, _, _, _) = try store()
        let a = try store.create(title: "x", notes: "", in: .inbox, after: nil)
        try store.delete([a])
        var model = SidebarModel(snapshot: try store.sidebar(), collapse: SidebarCollapseState(defaults: defaults()))
        model.showing = .trash
        try store.base.emptyTrash()
        model.update(try store.sidebar())
        XCTAssertTrue(model.items.contains { $0.view == .trash }, "still the open list")
        model.showing = .inbox
        XCTAssertFalse(model.items.contains { $0.view == .trash }, "gone after navigating away")
        // ⌘7 打开空的垃圾箱：这一行跟着出现，选中有地方落。
        model.showing = .trash
        XCTAssertTrue(model.items.contains { $0.view == .trash })
    }

    func testCommandNumberShortcutsGoToTheSevenViews() {
        XCTAssertEqual(SidebarModel.view(forShortcut: "1"), .inbox)
        XCTAssertEqual(SidebarModel.view(forShortcut: "7"), .trash)
        XCTAssertNil(SidebarModel.view(forShortcut: "8"))
    }
}

final class QuickMoveModelTests: XCTestCase {
    // 断言里的读屏和标题文案是中文：固定界面语言。
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let targets: [QuickMoveModel.Target] = [
        .init(destination: .inbox, title: "收件箱", depth: 0),
        .init(destination: .project("r"), title: "读书", depth: 0),
        .init(destination: .area("w"), title: "工作", depth: 0),
        .init(destination: .project("m"), title: "搬家", depth: 1),
        .init(destination: .project("s"), title: "Ship 1.0", depth: 1),
    ]

    func testEmptyQueryListsEverythingAndHighlightsTheFirst() {
        let m = QuickMoveModel(targets: targets, count: 2)
        XCTAssertEqual(m.visible.map(\.title), ["收件箱", "读书", "工作", "搬家", "Ship 1.0"])
        XCTAssertEqual(m.highlighted?.title, "收件箱")
        XCTAssertEqual(m.heading, "移动 2 项到…")
    }

    func testTypingFiltersBySubstringCaseInsensitively() {
        var m = QuickMoveModel(targets: targets, count: 1)
        m.setQuery("搬", composing: false)
        XCTAssertEqual(m.visible.map(\.title), ["搬家"])
        m.setQuery("SHIP", composing: false)
        XCTAssertEqual(m.visible.map(\.title), ["Ship 1.0"])
        XCTAssertEqual(m.heading, "移动到…")
    }

    func testCompositionDoesNotFilterOrConfirm() {
        var m = QuickMoveModel(targets: targets, count: 1)
        m.setQuery("ban", composing: true)
        XCTAssertEqual(m.visible.count, 5, "no filtering while the IME is composing (ui-design §5.11)")
        XCTAssertNil(m.confirm(composing: true), "Return while composing picks the candidate, not the list")
        m.setQuery("搬", composing: false)
        XCTAssertEqual(m.confirm(composing: false), .project("m"))
    }

    func testArrowsMoveTheHighlightAndClamp() {
        var m = QuickMoveModel(targets: targets, count: 1)
        m.moveHighlight(by: -1)
        XCTAssertEqual(m.highlighted?.title, "收件箱")
        m.moveHighlight(by: 1)
        m.moveHighlight(by: 1)
        XCTAssertEqual(m.highlighted?.title, "工作")
        for _ in 0..<10 { m.moveHighlight(by: 1) }
        XCTAssertEqual(m.highlighted?.title, "Ship 1.0")
        XCTAssertEqual(m.confirm(composing: false), .project("s"))
    }

    func testFilterResetsTheHighlightAndNoMatchConfirmsNothing() {
        var m = QuickMoveModel(targets: targets, count: 1)
        m.moveHighlight(by: 3)
        m.setQuery("读", composing: false)
        XCTAssertEqual(m.highlighted?.title, "读书")
        m.setQuery("zzz", composing: false)
        XCTAssertNil(m.highlighted)
        XCTAssertNil(m.confirm(composing: false))
    }

    @MainActor
    func testTargetsComeFromTheSidebarInTheSameOrder() throws {
        let store = try RecordingTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        let loose = try store.createProject("读书")
        let work = try store.createArea("工作")
        let p = try store.createProject("搬家", area: work)
        let m = QuickMoveModel(snapshot: try store.sidebar(), count: 1)
        XCTAssertEqual(m.visible.map(\.destination), [.inbox, .project(loose), .area(work), .project(p)])
        XCTAssertEqual(m.visible.map(\.depth), [0, 0, 0, 1])
    }
}
