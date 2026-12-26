// N26：拷贝链接（Things 的 Share → Copy Link，文章 2803573）：`errand://show?id=<id>`。
// 打开它要真的看到那一项：任务选中，项目打开（「Navigate into project with ID」），不管它在分组里、
// 是重复模板、在日志或垃圾箱里、被「隐藏以后的项」或标签筛选挡着。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
final class ItemLinkTests: XCTestCase {
    private var main: MainWindowController!
    private var store: CoreTaskStore!
    private var board: NSPasteboard!
    private var reported: [String] = []
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    override func setUp() async throws {
        L10n.current = Localizer(languages: ["zh-Hans"])
        store = try CoreTaskStore.inMemory(today: d)
        main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                    dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                    defaults: scratchDefaults(), frameAutosaveName: nil)
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        board = NSPasteboard(name: .init("errand.test.\(UUID())"))
        main.handler.pasteboard = board
        reported = []
    }

    override func tearDown() async throws {
        main.window?.close()
        main = nil
        board.releaseGlobally()
    }

    private func todo(_ title: String, _ view: ViewID = .anytime) throws -> TaskID {
        try store.create(title: title, notes: "", in: view, after: nil)
    }

    /// 从别的应用点开链接：和系统交来的一样，经 URLHandler。
    private func open(_ url: String) {
        URLHandler(store: store, window: { [main] in main }, report: { [self] in reported.append("\($0)") }).open(url)
    }

    private func assertOpens(_ id: TaskID, in view: ViewID, _ what: String, line: UInt = #line) {
        open(DeepLink.show(taskID: id).absoluteString)
        XCTAssertEqual(main.currentView, view, what, line: line)
        XCTAssertEqual(main.list.selection, [id], what, line: line)
        XCTAssertEqual(reported, [], what, line: line)
    }

    // MARK: 打开链接

    func testTheLinkSelectsAToDoInsideAHeading() throws {
        let p = try store.createProject("罗马度假")
        let h = try store.createHeading("准备", in: p)
        let a = try todo("订机票", .project(p))
        try store.move([a], toHeading: h)
        XCTAssertEqual(try store.task(a).headingID, h)
        assertOpens(a, in: .project(p), "in a heading")
    }

    func testTheLinkOfAProjectOpensTheProject() throws {
        let fam = try store.createArea("家庭")
        let empty = try store.createProject("装修", area: fam)
        let full = try store.createProject("罗马度假")
        _ = try todo("订机票", .project(full))
        for p in [empty, full] {
            main.show(.inbox)
            open(DeepLink.show(taskID: p).absoluteString)
            XCTAssertEqual(main.currentView, .project(p))
        }
        XCTAssertEqual(reported, [])
    }

    func testTheLinkOfARepeatTemplateSelectsItInTheRepeatingList() throws {
        let t = try todo("例会")
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
        assertOpens(t, in: .repeating, "a template without a list is only in the Repeating list")
    }

    /// Things 3.26：「revealing a repeating to-do in an area when its Later Items section was collapsed」：有归属的在归属里。
    func testTheLinkOfATemplateInAnAreaSelectsItThereEvenWithLaterItemsHidden() throws {
        let fam = try store.createArea("家庭")
        let t = try todo("浇花", .area(fam))
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
        try store.setHideLater(true)
        assertOpens(t, in: .area(fam), "a template in an area")
    }

    func testTheLinkFindsLoggedAndTrashedItems() throws {
        let p = try store.createProject("罗马度假")
        let a = try todo("a"), b = try todo("b", .project(p)), c = try todo("c", .project(p)), e = try todo("e")
        try store.setStatus([a, b], .completed)
        try store.archiveCompleted()
        try store.delete([c, e])
        assertOpens(a, in: .logbook, "logged")
        assertOpens(b, in: .logbook, "logged, in a project")
        assertOpens(c, in: .trash, "in the trash, from a project")
        assertOpens(e, in: .trash, "in the trash")
    }

    func testTheLinkShowsAnItemHiddenByLaterItemsOrATagFilter() throws {
        let p = try store.createProject("罗马度假")
        let later = try todo("以后", .project(p)), now = try todo("现在", .project(p)), tagged = try todo("有标签", .project(p))
        try store.setWhen([later], .someday)
        let tag = try store.createTag("家", on: [tagged])
        try store.setHideLater(true)
        assertOpens(later, in: .project(p), "Hide Later Items is on")
        XCTAssertNotEqual(tag, "")
        main.list.setTagFilter(tag)
        XCTAssertEqual(main.list.modelForApp.taskRows.map(\.id), [tagged])
        assertOpens(tagged, in: .project(p), "it passes the filter")
        XCTAssertEqual(main.list.header.selectedTag, tag, "the filter stays when it hides nothing")
        assertOpens(now, in: .project(p), "the list was filtered by a tag")
        XCTAssertNil(main.list.header.selectedTag)
    }

    func testTheLinkFindsToDosInsideLoggedAndTrashedProjects() throws {
        let done = try store.createProject("完成的项目"), gone = try store.createProject("删掉的项目")
        let a = try todo("a", .project(done)), b = try todo("b", .project(gone))
        try store.setStatus([a], .completed)
        try store.close([done], .completed, remaining: nil)
        try store.archiveCompleted()
        try store.delete([gone])
        assertOpens(a, in: .logbook, "logged with its project")
        open(DeepLink.show(taskID: b).absoluteString)
        XCTAssertEqual(main.currentView, .trash)
        XCTAssertEqual(main.list.selection, [gone], "it has no row of its own in the trash, its project has")
        main.show(.inbox)
        open(DeepLink.show(taskID: gone).absoluteString)
        XCTAssertEqual(main.currentView, .trash)
        XCTAssertEqual(main.list.selection, [gone], "a project in the trash is selected there")
        XCTAssertEqual(reported, [])
    }

    // MARK: 拷贝链接

    private func contextMenu(_ id: TaskID) throws -> NSMenu {
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
        return try XCTUnwrap(main.list.contextMenuForTesting(row: row))
    }

    private func item(_ menu: NSMenu?, _ title: String) throws -> NSMenuItem {
        try XCTUnwrap(menu?.items.first { $0.title == title }, "no \(title) in \((menu?.items ?? []).map(\.title))")
    }

    private func click(_ item: NSMenuItem) { _ = item.target?.perform(item.action, with: item) }

    private var pasted: String? { board.string(forType: .string) }

    func testShareHasCopyLinkRightAfterCopy() throws {
        let a = try todo("买面包")
        main.show(.anytime)
        let share = try item(try contextMenu(a), "共享").submenu
        XCTAssertEqual(share?.items.prefix(2).map(\.title), ["拷贝", "拷贝链接"])
        let copy = try item(share, "拷贝链接")
        XCTAssertTrue(copy.isEnabled)
        click(copy)
        XCTAssertEqual(pasted, "errand://show?id=\(a)")
        main.show(.inbox)
        open(try XCTUnwrap(pasted))
        XCTAssertEqual(main.list.selection, [a], "the copied link leads back to it")
    }

    /// Things 没说多选时怎样：每行一个链接，按列表的顺序。
    func testSeveralItemsGiveOneLinkPerLineInListOrder() throws {
        let p = try store.createProject("装修", area: nil, when: .someday)
        let a = try todo("a", .someday)
        let b = try store.create(title: "b", notes: "", in: .someday, after: a)
        main.show(.someday)
        main.list.selectIDs([b, a, p])
        let order = main.list.selection
        XCTAssertEqual(Set(order), [a, b, p])
        click(try item(try item(try contextMenu(a), "共享").submenu, "拷贝链接"))
        XCTAssertEqual(pasted, order.map { "errand://show?id=\($0)" }.joined(separator: "\n"))
    }

    /// 计划里的预测行还没有自己的任务：链接指向它的模板（同一个模板的几期只有一个链接）。
    func testForecastRowsLinkToTheirTemplate() throws {
        let t = try todo("例会")
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=DAILY"))
        main.show(.upcoming)
        let forecasts = main.list.modelForApp.taskRows.map(\.id).filter { CoreTaskStore.forecastKey($0)?.0 == t }
        XCTAssertGreaterThan(forecasts.count, 1)
        main.list.selectIDs(Set(forecasts))
        main.handler.perform("edit.copy_link")
        XCTAssertEqual(pasted, "errand://show?id=\(t)")
    }

    func testCopyAsLinkIsInTheEditMenuAfterCopyAndCopiesTheOpenProject() throws {
        let dispatcher = KeyDispatcher(catalog: .shared, keymap: .standard)
        let router = CommandRouter(dispatcher: dispatcher, context: { [main] in main!.focusContext },
                                   perform: { [main] in main!.handler.perform($0) }, typeTravel: { _ in })
        let bar = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: ["zh-Hans"]))
            .buildMainMenu(appName: "Errand", router: router)
        let edit = try item(bar, "编辑").submenu
        let titles = (edit?.items ?? []).map(\.title)
        let at = try XCTUnwrap(titles.firstIndex(of: "拷贝"))
        XCTAssertEqual(titles[at + 1], "拷贝为")
        let link = try item(edit?.items[at + 1].submenu, "链接")

        main.show(.inbox)
        XCTAssertFalse(router.validateMenuItem(link), "nothing selected")
        let p = try store.createProject("罗马度假")
        main.show(.project(p))
        XCTAssertTrue(router.validateMenuItem(link), "the open project")
        router.performMenuCommand(link)
        XCTAssertEqual(pasted, "errand://show?id=\(p)")
    }

    /// 「control-click on the list in the sidebar and choose Share → Copy Link」。
    func testTheSidebarsProjectRowHasShareCopyLink() throws {
        let p = try store.createProject("罗马度假")
        main.show(.today)
        let row = try XCTUnwrap(main.sidebar.rowsForTesting.firstIndex { $0.shape == .item(.project(p)) })
        let menu = try XCTUnwrap(main.sidebar.contextMenu(forRow: row))
        XCTAssertEqual(menu.items.map { $0.isSeparatorItem ? "-" : $0.title }, ["显示简介…", "-", "共享"])
        click(try item(try item(menu, "共享").submenu, "拷贝链接"))
        XCTAssertEqual(pasted, "errand://show?id=\(p)")
        XCTAssertEqual(main.currentView, .today, "copying does not open it")
    }

    /// Things 3.18.1：「Prevented the Copy Link command from erroneously showing in the Share menu when sharing a project’s heading」。
    func testAHeadingHasNoCopyLink() throws {
        let p = try store.createProject("罗马度假")
        _ = try store.createHeading("准备", in: p)
        main.show(.project(p))
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.kind == .header })
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: row))
        XCTAssertFalse(menu.items.contains { $0.title == "共享" || $0.title == "拷贝链接" })
    }
}
