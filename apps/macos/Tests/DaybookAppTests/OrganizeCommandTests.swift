// C3 的应用层接线：关闭项目时询问（requirements §2.3 末尾）、UX07 删除项目的影响数量、UX08 选新归属、
// 清空垃圾箱确认、Slim Mode 与导航弹窗、隐藏以后的项、标签快捷键、继续搜索结果页。
// 弹窗由测试替身回答；真实 NSAlert 的外观要人工验证（C3-REPORT §人工验证）。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookList
import DaybookStore
import XCTest
@testable import DaybookApp

/// 记录窗口层收到的询问，并按测试设定回答。
@MainActor
final class PromptingWindow: AppWindowActions {
    var view: ViewID = .anytime
    var closeAnswers: [RemainingChoice?] = []
    var closePrompts: [Int] = []
    var deletePrompts: [(Int, Int)] = []
    var deleteAnswer = false
    var restoreAnswer: RestoreTarget?
    var restorePrompts = 0
    var emptyTrashPrompts: [(Int, Int)] = []
    var emptyTrashAnswer = false
    var navigationOpened = 0
    var sidebarToggles = 0
    var tagEditorOpened: [[TaskID]] = []
    var tagsWindowOpened = 0
    var searches: [String] = []
    var errors: [Error] = []
    var shown: [ViewID] = []

    var currentView: ViewID { view }
    func show(_ view: ViewID) { self.view = view; shown.append(view) }
    func moveSidebarSelection(by delta: Int) {}
    func openQuickFind(typing: String?) {}
    func showShortcutHelp() {}
    func showSettings() {}
    func toggleToolbar() {}
    func showMove(_ ids: [TaskID]) {}
    func pickWhen(for ids: [TaskID]) {}
    func pickDeadline(for ids: [TaskID]) {}
    func confirmDelete(items: Int, headings: Int) -> Bool { deletePrompts.append((items, headings)); return deleteAnswer }
    func chooseRestoreTarget(for ids: [TaskID]) -> RestoreTarget? { restorePrompts += 1; return restoreAnswer }
    func warnDateConflict(_ conflict: DateConflict, title: String) {}
    func report(_ error: Error) { errors.append(error) }
    func askTitle(prompt: String) -> String? { nil }

    func confirmClose(remaining: Int) -> RemainingChoice?? {
        closePrompts.append(remaining)
        return closeAnswers.isEmpty ? .some(nil) : .some(closeAnswers.removeFirst())
    }

    func confirmEmptyTrash(items: Int, headings: Int) -> Bool {
        emptyTrashPrompts.append((items, headings))
        return emptyTrashAnswer
    }

    func toggleSidebar() { sidebarToggles += 1 }
    func openNavigation() { navigationOpened += 1 }
    func editTags(for ids: [TaskID]) { tagEditorOpened.append(ids) }
    func showTagsWindow() { tagsWindowOpened += 1 }
    func showSearchResults(_ query: String) { searches.append(query) }
}

@MainActor
final class OrganizeCommandTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func setup() throws -> (CoreTaskStore, TaskListController, PromptingWindow, AppCommandHandler) {
        let store = try CoreTaskStore.inMemory(today: d)
        let list = TaskListController(store: store, view: .anytime)
        let window = PromptingWindow()
        let handler = AppCommandHandler(store: store, window: window, list: { list })
        list.onConfirmClose = { [unowned handler] ids, status in handler.confirmClose(ids, status) }
        return (store, list, window, handler)
    }

    // MARK: 关闭项目时询问

    func testClosingAProjectWithOpenChildrenAsksAndCancelAbortsWithoutWriting() throws {
        let (store, list, window, handler) = try setup()
        // 随时按项目分组（F1），项目不是一行：在领域列表里选项目行。
        let area = try store.createArea("家")
        let p = try store.createProject("搬家", area: area)
        let a = try store.create(title: "装箱", notes: "", in: .project(p), after: nil)
        list.show(.area(area))
        list.selectIDs([p])
        let before = store.revision
        handler.perform("todo.complete")
        XCTAssertEqual(window.closePrompts, [1], "asks with the remaining count")
        XCTAssertEqual(store.revision, before, "cancel = nothing written")
        XCTAssertEqual(try store.task(p).status, .open)

        window.closeAnswers = [.completeAll]
        handler.perform("todo.complete")
        XCTAssertEqual(try store.task(p).status, .completed)
        XCTAssertEqual(try store.task(a).status, .completed)
        XCTAssertEqual(store.revision, before + 1, "one undo group")
        try store.undo()
        XCTAssertEqual(try store.task(a).status, .open)

        window.closeAnswers = [.cancelAll]
        handler.perform("todo.complete")
        XCTAssertEqual(try store.task(p).status, .completed)
        XCTAssertEqual(try store.task(a).status, .canceled)
    }

    func testBatchCloseAsksOnceWithTheTotal() throws {
        let (store, list, window, handler) = try setup()
        // 随时按项目分组（F1），项目不是一行：在领域列表里选项目行。
        let area = try store.createArea("家")
        let p = try store.createProject("p", area: area)
        let q = try store.createProject("q", area: area)
        _ = try store.create(title: "a", notes: "", in: .project(p), after: nil)
        _ = try store.create(title: "b", notes: "", in: .project(q), after: nil)
        _ = try store.create(title: "c", notes: "", in: .project(q), after: nil)
        list.show(.area(area))
        list.selectIDs([p, q])
        window.closeAnswers = [.completeAll]
        handler.perform("todo.cancel")
        XCTAssertEqual(window.closePrompts, [3], "one prompt with the total")
        XCTAssertEqual(try store.task(p).status, .canceled)
        XCTAssertEqual(try store.task(q).status, .canceled)
    }

    func testClosingWithoutOpenChildrenDoesNotAsk() throws {
        let (store, list, window, handler) = try setup()
        // 随时按项目分组（F1），项目不是一行：在领域列表里选项目行。
        let area = try store.createArea("家")
        let p = try store.createProject("空项目", area: area)
        let t = try store.create(title: "t", notes: "", in: .area(area), after: nil)
        list.show(.area(area))
        list.selectIDs([p, t])
        handler.perform("todo.complete")
        XCTAssertEqual(window.closePrompts, [])
        XCTAssertEqual(try store.task(p).status, .completed)
        XCTAssertEqual(try store.task(t).status, .completed)
    }

    // MARK: UX07、UX08、清空垃圾箱

    func testUX07DeletingAProjectShowsCountsAndCancelWritesNothing() throws {
        let (store, list, window, handler) = try setup()
        // 随时按项目分组（F1），项目不是一行：在领域列表里选项目行。
        let area = try store.createArea("家")
        let p = try store.createProject("搬家", area: area)
        let h = try store.createHeading("打包", in: p)
        _ = try store.create(title: "装箱", notes: "", in: .heading(h), after: nil)
        _ = try store.create(title: "退押金", notes: "", in: .project(p), after: nil)
        list.show(.area(area))
        list.selectIDs([p])
        let before = store.revision
        handler.perform("todo.delete")
        XCTAssertEqual(window.deletePrompts.map { [$0.0, $0.1] }, [[3, 1]])
        XCTAssertEqual(store.revision, before, "cancel writes nothing")
        window.deleteAnswer = true
        list.selectIDs([p])
        handler.perform("todo.delete")
        XCTAssertEqual(try store.task(p).isProject, true)
        XCTAssertEqual(try store.query(.trash).rows.map(\.id), [p])
        try store.undo()
        XCTAssertEqual(try store.headings(in: p).map(\.title), ["打包"], "undo restores the subtree")
    }

    func testUX08RestoreWithAMissingHomeAsksAndCancelKeepsItInTheTrash() throws {
        let (store, list, window, handler) = try setup()
        let p = try store.createProject("旧项目")
        let a = try store.create(title: "孤儿", notes: "", in: .project(p), after: nil)
        try store.setDeadline([a], d.adding(days: 6))
        try store.delete([a])
        try store.delete([p])
        list.show(.trash)
        window.view = .trash
        list.selectIDs([a])
        handler.perform("todo.restore")
        XCTAssertEqual(window.restorePrompts, 1)
        XCTAssertEqual(try store.query(.trash).rows.map(\.id).sorted(), [a, p].sorted(), "cancel keeps it in the Trash")
        window.restoreAnswer = .noList
        list.selectIDs([a])
        handler.perform("todo.restore")
        let row = try store.task(a)
        XCTAssertEqual(row.container, .none)
        XCTAssertEqual(row.deadline, d.adding(days: 6), "valid dates kept")
    }

    func testEmptyTrashNeedsConfirmation() throws {
        let (store, _, window, handler) = try setup()
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        try store.delete([a])
        window.view = .trash
        handler.perform("trash.empty")
        XCTAssertEqual(window.emptyTrashPrompts.map { [$0.0, $0.1] }, [[1, 0]])
        XCTAssertEqual(try store.query(.trash).rows.count, 1, "not confirmed")
        window.emptyTrashAnswer = true
        handler.perform("trash.empty")
        XCTAssertTrue(try store.query(.trash).rows.isEmpty)
    }

    // MARK: Slim Mode、导航弹窗、隐藏以后的项、标签、继续搜索

    func testSlimModeNavigationAndHideLaterCommands() throws {
        let (store, _, window, handler) = try setup()
        handler.perform("window.toggle_sidebar")
        handler.perform("nav.popover")
        XCTAssertEqual(window.sidebarToggles, 1)
        XCTAssertEqual(window.navigationOpened, 1)
        XCTAssertFalse(try store.hideLater())
        handler.perform("view.toggle_later")
        XCTAssertTrue(try store.hideLater(), "global preference")
        handler.perform("view.toggle_later")
        XCTAssertFalse(try store.hideLater())
    }

    func testTagCommandsOpenTheEditorAndToggleByShortcut() throws {
        let (store, list, window, handler) = try setup()
        let tag = try store.createTag("急")
        try store.setTagShortcut(tag, "j")
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        list.show(.anytime)
        list.selectIDs([a])
        handler.perform("tags.edit")
        handler.perform("tags.window")
        XCTAssertEqual(window.tagEditorOpened, [[a]])
        XCTAssertEqual(window.tagsWindowOpened, 1)
        XCTAssertTrue(handler.toggleTag(shortcut: "j"))
        XCTAssertEqual(try store.task(a).tagIDs, [tag])
        XCTAssertFalse(handler.toggleTag(shortcut: "q"), "no tag with this shortcut")
    }

    func testContinueSearchOpensTheResultsPage() throws {
        let (_, _, window, handler) = try setup()
        handler.continueSearch("茶")
        XCTAssertEqual(window.searches, ["茶"])
    }

    func testNewC3CommandsAreDeliveredEarlyAndHandled() throws {
        let (_, _, _, handler) = try setup()
        for id in ["tags.edit", "tags.window", "tags.toggle", "tags.filter", "tags.clear_filter", "nav.popover",
                   "window.toggle_sidebar", "view.toggle_later", "trash.empty", "checklist.add", "search.continue"] {
            XCTAssertTrue(CommandCatalog.shared[id]?.isEnabled ?? false, "\(id) is enabled early")
            XCTAssertTrue(handler.handles(id), "\(id) has a handler")
        }
    }
}
