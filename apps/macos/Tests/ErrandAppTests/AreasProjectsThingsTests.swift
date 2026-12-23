// L2：领域和项目照 Things 3。
// - 领域（article 6037627）：标题可以原地改名（和项目标题一样）；··· 和侧边栏右键菜单都有「重命名」「删除领域…」，
//   删除前确认（说明多少项进垃圾箱），领域连同它的项目和任务进垃圾箱，一次撤销全部回来。
// - 完成项目（project-completed-mac-dark.png）：点项目标题前的圆环（和列表里项目行的圆环）完成项目；还有未完成的任务时
//   先问（完成全部 / 全部标为取消 / 取消）。完成后标题前是蓝色实心勾，侧边栏那一行是灰色的勾，直到入日志；再点一次重开。
// - 模板（article 2693493）：项目 ··· 的「复制项目」，副本留在某天；⌘D 复制任务带清单、备注、标签。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
final class AreasProjectsThingsTests: XCTestCase {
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
                                        defaults: UserDefaults(suiteName: "errand.test.\(UUID())")!, frameAutosaveName: nil)
        mains.append(main)
        return main
    }

    private func menuTitles(_ menu: NSMenu?) -> [String] {
        (menu?.items ?? []).filter { !$0.isSeparatorItem }.map(\.title)
    }

    private func fire(_ menu: NSMenu?, _ title: String) throws {
        let item = try XCTUnwrap(menu?.items.first { $0.title == title }, "no \(title) in \(menuTitles(menu))")
        _ = item.target?.perform(item.action, with: item)
    }

    // MARK: 领域

    func testTheAreaMenusOfferRenameAndDelete() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.createArea("工作")
        let main = window(store)
        main.show(.area(a))
        let more = menuTitles(main.areaMenu(from: main.titleView.more))
        XCTAssertEqual(more, ["标签…", "重命名", "删除领域…"])
        let row = try XCTUnwrap(main.sidebar.rowsForTesting.firstIndex { $0.shape == .item(.area(a)) })
        XCTAssertEqual(menuTitles(main.sidebar.contextMenu(forRow: row)), ["标签…", "重命名", "删除领域…"])
    }

    func testTheAreaTitleIsEditableInPlace() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.createArea("工作")
        let main = window(store)
        main.show(.area(a))
        XCTAssertTrue(main.titleView.label.isEditable, "area title edits in place like a project title")
        main.titleView.label.stringValue = "  教英语 "
        main.titleView.commitTitle()
        XCTAssertEqual(try store.sidebar().areas.map(\.title), ["教英语"])
        XCTAssertEqual(main.titleView.label.stringValue, "教英语")
        // 清空标题不改名，恢复原来的名字。
        main.titleView.label.stringValue = "   "
        main.titleView.commitTitle()
        XCTAssertEqual(try store.sidebar().areas.map(\.title), ["教英语"])
        XCTAssertEqual(main.titleView.label.stringValue, "教英语")
        // 系统列表的标题不能改。
        main.show(.today)
        XCTAssertFalse(main.titleView.label.isEditable)
    }

    /// N4：侧边栏看得见时在那一行里原地改（见 InPlaceNamingTests）；Slim Mode 里没有侧边栏，打开领域改大标题。
    func testRenameFromTheMenuEditsTheSidebarRowOrTheTitleInSlimMode() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.createArea("工作")
        let main = window(store)
        main.show(.today)
        let row = try XCTUnwrap(main.sidebar.rowsForTesting.firstIndex { $0.shape == .item(.area(a)) })
        try fire(main.sidebar.contextMenu(forRow: row), "重命名")
        XCTAssertEqual(main.sidebar.editingRowForTesting, row, "the sidebar row is edited in place")
        XCTAssertEqual(main.currentView, .today, "without leaving the list")
        _ = main.window?.makeFirstResponder(nil)

        main.toggleSidebar(nil)
        XCTAssertTrue(main.isSidebarCollapsed)
        main.renameArea(a)
        XCTAssertEqual(main.currentView, .area(a), "slim mode: rename opens the area")
        XCTAssertNotNil(main.titleView.label.currentEditor(), "and puts the cursor in its title")
    }

    func testDeletingAnAreaAsksFirstAndMovesItAllToTheTrash() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.createArea("摄影社")
        let p = try store.createProject("学生展览", area: a)
        _ = try store.create(title: "洗照片", notes: "", in: .project(p), after: nil)
        _ = try store.create(title: "订场地", notes: "", in: .area(a), after: nil)
        let main = window(store)
        main.show(.area(a))
        var asked: (Int, Int)?
        main.confirmDeleteOverride = { items, headings in asked = (items, headings); return false }
        try fire(main.areaMenu(from: main.titleView.more), "删除领域…")
        XCTAssertEqual(asked?.0, 3)
        XCTAssertEqual(try store.sidebar().areas.count, 1, "cancel keeps the area")

        main.confirmDeleteOverride = { _, _ in true }
        try fire(main.areaMenu(from: main.titleView.more), "删除领域…")
        XCTAssertTrue(try store.sidebar().areas.isEmpty)
        XCTAssertEqual(main.currentView, .anytime, "the deleted area's page closes")
        XCTAssertEqual(Set(try store.query(.trash).rows.map(\.title)), ["学生展览", "订场地"])
        try store.undo()
        XCTAssertEqual(try store.sidebar().areas.map(\.title), ["摄影社"])
    }

    // MARK: 完成项目

    func testClickingTheHeaderRingCompletesTheProjectAndClickingAgainReopensIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("分享会")
        let main = window(store)
        main.show(.project(p))
        XCTAssertFalse(main.titleView.pie.isClosed)
        main.titleView.pieButton.performClick(nil)
        XCTAssertEqual(try store.task(p).status, .completed)
        XCTAssertTrue(main.titleView.pie.isClosed, "blue check circle after completing")
        let item = try XCTUnwrap(main.sidebar.items.first { $0.view == .project(p) }, "still in the sidebar until logged")
        XCTAssertTrue(item.isClosed)
        main.titleView.pieButton.performClick(nil)
        XCTAssertEqual(try store.task(p).status, .open)
        XCTAssertFalse(main.titleView.pie.isClosed)
    }

    func testCompletingAProjectWithOpenToDosAsksAndCanBeCanceled() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("分享会")
        let t = try store.create(title: "定时间", notes: "", in: .project(p), after: nil)
        let main = window(store)
        main.show(.project(p))
        var asked: Int?
        main.confirmCloseOverride = { (n: Int) -> RemainingChoice?? in asked = n; return .none }
        main.titleView.pieButton.performClick(nil)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(try store.task(p).status, .open, "cancel writes nothing")
        main.confirmCloseOverride = { (_: Int) -> RemainingChoice?? in .some(.completeAll) }
        main.titleView.pieButton.performClick(nil)
        XCTAssertEqual(try store.task(p).status, .completed)
        XCTAssertEqual(try store.task(t).status, .completed)
        XCTAssertTrue(main.list.modelForTesting.rows.contains { $0.id == t && $0.status == .completed },
                      "its to-dos show ticked")
    }

    func testInImmediateModeTheCompletedProjectStillShowsItsTickedToDos() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.immediate)
        let p = try store.createProject("分享会")
        let t = try store.create(title: "定时间", notes: "", in: .project(p), after: nil)
        try store.setStatus([t], .completed)
        let main = window(store)
        main.show(.project(p))
        main.titleView.pieButton.performClick(nil)
        XCTAssertTrue(try store.query(.logbook).rows.contains { $0.id == p }, "logged at once")
        XCTAssertTrue(main.titleView.pie.isClosed)
        XCTAssertEqual(main.list.modelForTesting.rows.filter { $0.kind == .task }.map(\.title), ["定时间"])
        XCTAssertFalse(main.sidebar.items.contains { $0.view == .project(p) }, "logged: gone from the sidebar")
    }

    func testTheRingOnAProjectRowCompletesTheProject() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("分享会")
        let main = window(store)
        main.show(.allProjects)
        let list = main.list
        let cell = try XCTUnwrap(list.cellView(p))
        XCTAssertFalse(cell.checkbox.isHidden, "the ring is clickable")
        XCTAssertNil(cell.checkbox.image, "only the pie is drawn")
        XCTAssertFalse(cell.projectPie.isHidden)
        cell.checkbox.performClick(nil)
        XCTAssertEqual(try store.task(p).status, .completed)
        main.show(.loggedProjects)
        XCTAssertEqual(try XCTUnwrap(main.list.cellView(p)).projectPie.isClosed, true, "a filled check on the row")
    }

    // MARK: 复制项目、⌘D

    func testTheProjectMenuHasCompleteAndDuplicateAndTheCopyStaysInSomeday() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("新同事入职", when: .someday)
        _ = try store.create(title: "开账号", notes: "", in: .project(p), after: nil)
        let main = window(store)
        main.show(.project(p))
        let menu = main.projectMenu(from: main.titleView.more)
        XCTAssertTrue(menuTitles(menu).contains("完成项目"))
        try fire(menu, "复制项目")
        guard case .project(let copy) = main.currentView else { return XCTFail("shows the copy: \(main.currentView)") }
        XCTAssertNotEqual(copy, p)
        XCTAssertEqual(try store.task(copy).when, .someday)
        XCTAssertEqual(try store.query(.project(copy)).rows.map(\.title), ["开账号"])
        try store.undo()
        XCTAssertThrowsError(try store.task(copy))
    }

    func testCommandDDuplicatesChecklistNotesAndTags() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("旅行")
        let t = try store.create(title: "打包", notes: "看天气", in: .project(p), after: nil)
        try store.addChecklist(to: t, titles: ["护照", "充电器"], after: nil)
        let tag = try store.createTag("Template")
        try store.editTags([t], add: [tag], remove: [])
        let main = window(store)
        main.show(.project(p))
        main.list.selectIDs([t])
        main.handler.perform("todo.duplicate")
        let rows = try store.query(.project(p)).rows
        XCTAssertEqual(rows.map(\.title), ["打包", "打包"])
        let copy = rows[1]
        XCTAssertEqual(copy.notes, "看天气")
        XCTAssertEqual(copy.tagIDs, [tag])
        XCTAssertEqual(try store.checklist(of: copy.id).map(\.title), ["护照", "充电器"])
        try store.undo()
        XCTAssertEqual(try store.query(.project(p)).rows.count, 1, "one undo step")
    }

    // MARK: 合进 L4 以后

    /// 重复项目的模板：标题和行上是 L4 的循环箭头，没有能点的圆环（模板本身不关闭，提前完成走 ⌘K / 菜单）。
    func testARepeatingProjectShowsTheArrowAndNoClickableRing() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("月度回顾")
        try store.setRepeat(p, RepeatSetting(mode: .schedule, rule: "FREQ=MONTHLY;BYMONTHDAY=1"))
        let main = window(store)
        main.show(.project(p))
        XCTAssertFalse(main.titleView.repeatIcon.isHidden)
        XCTAssertTrue(main.titleView.pie.isHidden)
        XCTAssertTrue(main.titleView.pieButton.isHidden, "no ring to tick on a repeating template")
        main.show(.allProjects)
        if let cell = main.list.cellView(p) {
            XCTAssertFalse(cell.projectRepeatIcon.isHidden)
            XCTAssertTrue(cell.checkbox.isHidden)
        }
    }

    /// 项目、领域 ··· 菜单里打开的弹窗（移动、标签）都是 L4 的无箭头面板。
    func testTheProjectAndAreaMenusOpenTheirPopoversInTheAnchoredPanel() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.createArea("工作")
        let p = try store.createProject("周报", area: a)
        let main = window(store)
        main.show(.project(p))
        try fire(main.projectMenu(from: main.titleView.more), "移动…")
        XCTAssertNotNil(main.panelForTesting, "Move opens in the AnchoredPanel")
        main.show(.area(a))
        try fire(main.areaMenu(from: main.titleView.more), "标签…")
        XCTAssertNotNil(main.panelForTesting, "Tags opens in the AnchoredPanel")
    }
}
