// C2 的应用接线：⌘V 粘贴到当前列表、Jump Start 输入框、`daybook://` 打开、快速添加面板接核心、
// 设置里的「允许外部添加」与快捷键。

import AppKit
import DaybookCommands
import DaybookCore
import DaybookCoreStore
import DaybookList
import DaybookPlatform
import DaybookStore
import XCTest
@testable import DaybookApp

@MainActor
final class EntryWiringTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func window(_ store: CoreTaskStore) -> MainWindowController {
        let defaults = UserDefaults(suiteName: "daybook.test.\(UUID())")!
        return MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                    dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard), defaults: defaults)
    }

    func testEntryCommandsAreDeliveredAndHandled() throws {
        for id in ["edit.paste", "quick_add.show"] {
            XCTAssertTrue(CommandCatalog.shared[id]?.isEnabled == true, "\(id) is delivered early")
        }
        let handler = AppCommandHandler(store: try CoreTaskStore.inMemory(today: d), window: nil, list: { nil })
        XCTAssertTrue(handler.handles("edit.paste"))
        XCTAssertTrue(handler.handles("quick_add.show"))
    }

    /// ⌘V：剪贴板每行一个任务，放在选中行下面；一次撤销全部撤回。
    func testPasteCommandCreatesOneTaskPerLineBelowTheSelection() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let board = NSPasteboard(name: .init("daybook.test.\(UUID())"))
        main.handler.pasteboard = board
        main.show(.inbox)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let z = try store.create(title: "Z", notes: "", in: .inbox, after: a)
        main.list.selectIDs([a])
        board.clearContents()
        board.setString("- 买牛奶\n- 取快递\n", forType: .string)

        main.handler.perform("edit.paste")

        XCTAssertEqual(try store.query(.inbox).rows.map(\.title), ["A", "买牛奶", "取快递", "Z"])
        XCTAssertEqual(main.list.selection.count, 2, "pasted rows are selected")
        main.handler.perform("edit.undo")
        XCTAssertEqual(try store.query(.inbox).rows.map(\.id), [a, z])
    }

    func testPasteInAViewThatTakesNoNewTasksDoesNothing() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let board = NSPasteboard(name: .init("daybook.test.\(UUID())"))
        main.handler.pasteboard = board
        board.clearContents()
        board.setString("x", forType: .string)
        main.show(.logbook)
        main.handler.perform("edit.paste")
        XCTAssertFalse(store.history.undoCommandID == "edit.paste")
    }

    /// `daybook://show?id=` 定位任务；`add` 在设置打开前被拒绝并提示。
    func testOpeningURLsRevealsTasksAndRespectsTheSetting() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let p = try store.createProject("P")
        let a = try store.create(title: "A", notes: "", in: .project(p), after: nil)
        var reported: [String] = []
        let urls = URLHandler(store: store, window: { main }, report: { reported.append(($0 as? StoreError)?.code ?? "?") })

        urls.open("daybook://show?id=\(a)")
        XCTAssertEqual(main.list.currentView, .project(p))
        XCTAssertEqual(main.list.selection, [a])

        urls.open("daybook://show?view=someday")
        XCTAssertEqual(main.list.currentView, .someday)

        urls.open("daybook://add?title=x")
        XCTAssertEqual(reported, ["external_add_disabled"])
        XCTAssertEqual(try store.query(.inbox).rows, [])

        try store.setExternalAddAllowed(true)
        urls.open("daybook://add?title=%E5%86%99%E5%91%A8%E6%8A%A5&when=fri")
        XCTAssertEqual(main.list.currentView, .upcoming, "a created task is revealed")
        XCTAssertEqual(try store.task(main.list.selection[0]).title, "写周报")

        urls.open("daybook://add?title=x&when=banana")
        XCTAssertEqual(reported.last, "invalid_argument")
    }

    /// Jump Start 输入框：边输入边预览，回车按核心解析排期（带时间即设置提醒）。
    func testJumpStartTextFieldPreviewsAndApplies() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        var chosen: DatePickerController.Choice??
        let picker = DatePickerController(localizer: Localizer(languages: ["zh-Hans"]), mode: .when, today: d,
                                          preview: { try? store.parseDate($0) }) { chosen = $0 }
        _ = picker.view
        picker.typeForTesting("wed 8pm")
        XCTAssertTrue(picker.previewText.contains("2026-12-23"), picker.previewText)
        XCTAssertTrue(picker.previewText.contains("20:00"), picker.previewText)
        picker.typeForTesting("banana")
        XCTAssertEqual(picker.previewText, "没有识别出日期")
        XCTAssertFalse(picker.confirmText(), "nothing recognized: Return does nothing")
        XCTAssertTrue(chosen == nil)

        picker.typeForTesting("tom")
        XCTAssertTrue(picker.confirmText())
        guard case .text(let text)?? = chosen else { return XCTFail("\(String(describing: chosen))") }
        XCTAssertEqual(text, "tom")

        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let main = window(store)
        main.apply(.text("wed 8pm"), toWhenOf: [a])
        XCTAssertEqual(try store.task(a).when, .on(LocalDay(year: 2026, month: 12, day: 23), evening: false))
        XCTAssertEqual(try store.reminderTime(of: a), "20:00")
    }

    /// 应用里的快速添加：预览用核心的 parse_date，回车用 QuickEntry。
    func testQuickAddCoordinatorCreatesThroughTheCore() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let name = "daybook.test.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let quick = QuickAddCoordinator(store: store, localizer: Localizer(languages: ["zh-Hans"]), defaults: defaults)
        XCTAssertTrue(quick.binding.shouldOfferFirstRecording)
        let preview = try XCTUnwrap(quick.preview("明天 下午3点 取快递", []))
        XCTAssertEqual(preview.spans.count, 2)
        XCTAssertTrue(preview.summary.contains("提醒 15:00"), preview.summary)
        XCTAssertTrue(try XCTUnwrap(quick.preview("取快递", [])).summary.contains("收件箱"))
        try quick.create(QuickAddDraft(title: "明天 下午3点 取快递"))
        let row = try XCTUnwrap(store.query(.upcoming).rows.first)
        XCTAssertEqual(row.title, "取快递")
    }

    func testSettingsToggleExternalAdd() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("db-\(UUID())")
        let name = "daybook.test.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let quick = QuickAddCoordinator(store: store, localizer: Localizer(languages: ["zh-Hans"]), defaults: defaults)
        let settings = SettingsWindowController(store: store, paths: AppPaths(directory: dir),
                                                localizer: Localizer(languages: ["zh-Hans"]), quickAdd: quick)
        XCTAssertEqual(settings.externalAddToggle.state, .off)
        settings.externalAddToggle.state = .on
        settings.externalAddToggle.sendAction(settings.externalAddToggle.action, to: settings.externalAddToggle.target)
        XCTAssertTrue(try store.externalAddAllowed())
    }

    /// ⌘V 在列表有焦点时经 CommandRouter 分派到 edit.paste；在文本输入里仍是普通粘贴（不建任务）。
    func testCommandVInTheListRoutesToPaste() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let board = NSPasteboard(name: .init("daybook.test.\(UUID())"))
        main.handler.pasteboard = board
        board.clearContents()
        board.setString("一\n二", forType: .string)
        main.show(.inbox)
        var routed: [String] = []
        let dispatcher = KeyDispatcher(catalog: .shared, keymap: .standard)
        let router = CommandRouter(
            dispatcher: dispatcher,
            context: { FocusContext(view: .inbox, listFocused: true) },
            perform: { routed.append($0); main.handler.perform($0) }, typeTravel: { _ in })
        let v = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
            characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
        XCTAssertTrue(router.route(v))
        XCTAssertEqual(routed, ["edit.paste"])
        XCTAssertEqual(try store.query(.inbox).rows.map(\.title), ["一", "二"])

        let editing = CommandRouter(
            dispatcher: dispatcher,
            context: { FocusContext(view: .inbox, listFocused: true, isTextEditing: true) },
            perform: { routed.append($0) }, typeTravel: { _ in })
        _ = editing.route(v)
        XCTAssertEqual(routed, ["edit.paste"], "text editing keeps ⌘V for the field")
    }
}
