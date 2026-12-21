// C5 · 目录里登记为 M2、但 C2、C3 都没有做的三条命令：
// - edit.copy（⌘C）：列表里有选中项时，按列表顺序把标题写进剪贴板（一行一个，项目用它的标题），
//   另加私有类型 app.daybook.ids 带上任务 ID。用 C2 的 ⌘V 粘贴这段文字是「新建」，不是移动。
// - todo.move_copied_here（⌥⌘V）：剪贴板里有 app.daybook.ids 时，把这些任务移到当前列表（与「移动…」
//   同一条核心路径、一次撤销），选中跟着移过来的项；已经不存在的 ID 忽略。
// - quick_add.autofill（⌃⌥Space，全局）：从最前面的应用取内容再打开快速添加。读系统的部分是替身。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookList
import DaybookPlatform
import DaybookStore
import XCTest
@testable import DaybookApp

@MainActor
final class CopyMoveAutofillTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func window(_ store: CoreTaskStore) -> (MainWindowController, NSPasteboard) {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: UserDefaults(suiteName: "daybook.test.\(UUID())")!)
        let board = NSPasteboard(name: .init("daybook.test.\(UUID())"))
        board.clearContents()
        main.handler.pasteboard = board
        return (main, board)
    }

    func testTheThreeCommandsAreEnabledAndHandled() throws {
        let handler = AppCommandHandler(store: try CoreTaskStore.inMemory(today: d), window: nil, list: { nil })
        for id in ["edit.copy", "todo.move_copied_here", "quick_add.autofill"] {
            XCTAssertEqual(CommandCatalog.shared[id]?.isEnabled, true, "\(id) is delivered early")
            XCTAssertTrue(handler.handles(id), id)
        }
        XCTAssertEqual(MacKeymap.standard.binding(for: "edit.copy")?.chords.first?.display, "⌘C")
        XCTAssertEqual(MacKeymap.standard.binding(for: "todo.move_copied_here")?.chords.first?.display, "⌥⌘V")
        XCTAssertEqual(MacKeymap.standard.binding(for: "quick_add.autofill")?.chords.first?.display, "⌃⌥Space")
        XCTAssertEqual(MacKeymap.standard.binding(for: "quick_add.autofill")?.isGlobal, true)
    }

    // MARK: ⌘C

    func testCopyWritesTitlesInListOrderAndTheIDs() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let (main, board) = window(store)
        main.show(.anytime)
        let a = try store.create(title: "A", notes: "备注不进剪贴板", in: .anytime, after: nil)
        let b = try store.create(title: "B", notes: "", in: .anytime, after: a)
        let c = try store.create(title: "C", notes: "", in: .anytime, after: b)
        let p = try store.createProject("项目 P")
        main.show(.anytime)
        // 选中顺序和列表顺序不同：剪贴板按列表顺序。
        main.list.selectIDs([c, a])

        main.handler.perform("edit.copy")

        XCTAssertEqual(board.string(forType: .string), "A\nC")
        XCTAssertEqual(AppCommandHandler.copiedIDs(on: board), [a, c])
        XCTAssertEqual(store.history.undoCommandID == "edit.copy", false, "copying writes nothing to the library")

        // 项目作为它的标题。随时里项目只是分组标题（F1）：到某天里，休眠的项目是一行。
        try store.setWhen([p, b], .someday)
        main.show(.someday)
        main.list.selectIDs([p, b])
        main.handler.perform("edit.copy")
        let lines = board.string(forType: .string)?.split(separator: "\n").map(String.init)
        XCTAssertEqual(Set(lines ?? [String]()), ["B", "项目 P"])
        XCTAssertEqual(Set(AppCommandHandler.copiedIDs(on: board)), [p, b])
    }

    func testCopyWithNoSelectionLeavesThePasteboardAlone() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let (main, board) = window(store)
        board.setString("别人的", forType: .string)
        main.show(.inbox)
        main.handler.perform("edit.copy")
        XCTAssertEqual(board.string(forType: .string), "别人的")
    }

    /// 拷贝后 ⌘V 是 C2 的多行粘贴：新建，原来的任务不动。
    func testPastingCopiedTextCreatesNewTasks() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let (main, _) = window(store)
        main.show(.inbox)
        let a = try store.create(title: "买牛奶", notes: "", in: .inbox, after: nil)
        main.list.selectIDs([a])
        main.handler.perform("edit.copy")
        main.show(.someday)
        main.handler.perform("edit.paste")
        XCTAssertEqual(try store.query(.someday).rows.map(\.title), ["买牛奶"])
        XCTAssertNotEqual(try store.query(.someday).rows.first?.id, a, "a new task, not a move")
        XCTAssertEqual(try store.query(.inbox).rows.map(\.id), [a], "the original stays")
    }

    // MARK: ⌥⌘V

    func testMoveCopiedHereMovesInOneUndoStepAndSelectsThem() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let (main, _) = window(store)
        main.show(.inbox)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "B", notes: "", in: .inbox, after: a)
        main.list.selectIDs([a, b])
        main.handler.perform("edit.copy")
        let p = try store.createProject("P")
        main.show(.project(p))
        XCTAssertTrue(main.focusContext.pasteboardHasItems)
        let before = store.revision

        main.handler.perform("todo.move_copied_here")

        XCTAssertEqual(try store.query(.project(p)).rows.map(\.id), [a, b])
        XCTAssertEqual(try store.query(.inbox).rows, [])
        XCTAssertEqual(store.revision, before + 1, "one command, one undo step")
        XCTAssertEqual(Set(main.list.selection), [a, b], "the selection follows the moved items")
        main.handler.perform("edit.undo")
        XCTAssertEqual(try store.query(.inbox).rows.map(\.id), [a, b])
    }

    func testMoveCopiedHereIntoSystemListsAndAreas() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let (main, board) = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        AppCommandHandler.writeCopied([(a, "A")], to: board)
        main.show(.today)
        main.handler.perform("todo.move_copied_here")
        XCTAssertEqual(try store.query(.today).rows.map(\.id), [a])
        main.show(.someday)
        main.handler.perform("todo.move_copied_here")
        XCTAssertEqual(try store.query(.someday).rows.map(\.id), [a])
        let area = try store.createArea("工作")
        main.show(.area(area))
        main.handler.perform("todo.move_copied_here")
        XCTAssertEqual(try store.task(a).container, .area(area))
    }

    func testIDsThatNoLongerExistAreIgnored() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let (main, board) = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let gone = try store.create(title: "删掉的", notes: "", in: .inbox, after: a)
        AppCommandHandler.writeCopied([(a, "A"), (gone, "删掉的"), ("no-such-id", "x")], to: board)
        try store.move([gone], to: .trash)
        try store.emptyTrash()
        main.show(.someday)
        main.handler.perform("todo.move_copied_here")
        XCTAssertEqual(try store.query(.someday).rows.map(\.id), [a])
        XCTAssertEqual(main.list.selection, [a])
    }

    func testNothingHappensWithoutCopiedItemsOrInAListThatCannotTakeThem() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let (main, board) = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        main.show(.someday)
        board.setString("A", forType: .string)
        XCTAssertFalse(main.focusContext.pasteboardHasItems, "plain text is not Daybook items")
        XCTAssertEqual(main.dispatcher.disabledReason(for: "todo.move_copied_here", in: main.focusContext), .nothingCopied)
        let before = store.revision
        main.handler.perform("todo.move_copied_here")
        XCTAssertEqual(store.revision, before)

        AppCommandHandler.writeCopied([(a, "A")], to: board)
        for view: ViewID in [.logbook, .trash, .upcoming] {
            main.show(view)
            XCTAssertEqual(main.dispatcher.disabledReason(for: "todo.move_copied_here", in: main.focusContext), .cannotTakeItems,
                           "\(view)")
            main.handler.perform("todo.move_copied_here")
            XCTAssertEqual(store.revision, before, "\(view) takes nothing")
        }
        XCTAssertEqual(try store.task(a).when, .inbox)
    }

    func testDisabledReasonsHaveTextInBothLanguages() {
        for reason: DisabledReason in [.nothingCopied, .cannotTakeItems] {
            for language in ["zh-Hans", "en"] {
                let l = Localizer(languages: [language])
                XCTAssertNotEqual(l[reason.resourceKey], reason.resourceKey, "\(language) \(reason)")
            }
        }
    }

    // MARK: ⌃⌥Space

    final class FakeReader: AutofillReading {
        var app: FrontmostApp?
        var page: Result<(title: String, url: String), AutofillFailure> = .failure(.notPermitted)
        func frontmostApp() -> FrontmostApp? { app }
        func browserPage(bundleID: String) -> Result<(title: String, url: String), AutofillFailure> { page }
        func selectedText() -> Result<String, AutofillFailure> { .failure(.notPermitted) }
    }

    func testAutofillHotKeyAndMenuOpenThePanelWithTheFrontmostContent() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let defaults = UserDefaults(suiteName: "daybook.test.\(UUID())")!
        let hotKeys = FakeHotKeys()
        let quick = QuickAddCoordinator(store: store, localizer: Localizer(languages: ["zh-Hans"]), defaults: defaults,
                                        registrar: hotKeys)
        let reader = FakeReader()
        reader.app = FrontmostApp(bundleID: "com.apple.Safari", name: "Safari")
        reader.page = .success(("Daybook 文档", "https://example.com/doc"))
        quick.autofillReader = reader
        var shown: [AutofillContent?] = []
        quick.presenter = { shown.append($0) }
        quick.start()

        XCTAssertEqual(quick.autofillBinding.combo?.display, "⌃⌥Space", "the keymap's default is registered")
        XCTAssertEqual(hotKeys.active.count, 1, "quick_add.show has no default; autofill does")
        hotKeys.active.values.first?(0)
        XCTAssertEqual(shown, [AutofillContent(title: "Daybook 文档", notes: "https://example.com/doc")])

        // 菜单项走同一条路径。
        let handler = AppCommandHandler(store: store, window: nil, list: { nil })
        handler.showAutofill = { quick.showAutofill() }
        reader.page = .failure(.notPermitted)
        handler.perform("quick_add.autofill")
        XCTAssertEqual(shown.last??.title, "")
        XCTAssertEqual(shown.last??.hint, "没有权限读取 Safari 的网页：在 系统设置 › 隐私与安全性 › 自动化 中允许 Daybook")

        quick.stop()
        XCTAssertTrue(hotKeys.active.isEmpty, "quitting releases both hotkeys")
    }

    func testTheAutofillHotKeyCanBeRecordedInSettings() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let defaults = UserDefaults(suiteName: "daybook.test.\(UUID())")!
        let quick = QuickAddCoordinator(store: store, localizer: Localizer(languages: ["zh-Hans"]), defaults: defaults,
                                        registrar: FakeHotKeys())
        quick.start()
        let settings = SettingsWindowController(store: store, paths: AppPaths(directory: FileManager.default.temporaryDirectory),
                                                localizer: Localizer(languages: ["zh-Hans"]), quickAdd: quick)
        _ = settings.window?.contentViewController?.view
        XCTAssertEqual(settings.autofillHotKeyLabel.stringValue, "⌃⌥Space")
        let cmdShiftK = HotKeyCombo(keyCode: 40, modifiers: [.command, .shift])
        settings.showAutofill(quick.autofillBinding.record(cmdShiftK))
        XCTAssertEqual(settings.autofillHotKeyLabel.stringValue, "⇧⌘K")
        settings.clearAutofillHotKey()
        XCTAssertEqual(settings.autofillHotKeyLabel.stringValue, "未设置")
        XCTAssertNil(quick.autofillBinding.combo)
    }
}
