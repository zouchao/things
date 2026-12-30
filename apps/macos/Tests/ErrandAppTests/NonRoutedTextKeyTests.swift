// N62：用户报告「配置面板里不能复制粘贴」。设置、快速添加、帮助、查找这些窗口不在 CommandRouter 的
// routesWindow 集合里（ErrandApplication：路由器只管主窗口），可菜单项照样带着 ⌘C／⌘V 的键位等价
// （CommandMenuBuilder.item(for:)）。这里装上真实的主菜单和按键监视器，按键经 NSApp.sendEvent 走完整的
// AppKit 路径（和 AppKeyRoutingTests 一样），看这些键到底落在文本上还是落在主窗口的列表命令上。
//
// 不量行高、不量像素、不等动画，所以不用 requireAwakeDisplay（同 AppKeyRoutingTests）：
// 按键按 windowNumber 找窗口，动作发给那个窗口的响应链，与屏幕亮不亮无关。
// 醒屏（dict_locked=0 asleep=0）和锁屏（dict_locked=1，caffeinate 热身）两种状态下都实测全绿。
//
// 剪贴板：文本框的标准 copy:／paste: 只认 NSPasteboard.general。测试不碰用户的剪贴板，
// 把 generalPasteboard 临时换成私有的板子（ScratchPasteboard）；列表命令的板子是另一个私有板子
// （handler.pasteboard），两者分得开：文本拷贝进前者，列表拷贝进后者。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class NonRoutedTextKeyTests: XCTestCase {
    private var test: TestApp?
    private var settings: SettingsWindowController?
    private var dir: URL?
    private var savedMenu: NSMenu?
    /// 文本框的标准动作读写它（顶掉 NSPasteboard.general）。
    private var text = NSPasteboard(name: .init("errand.text.\(UUID())"))
    /// 列表命令（edit.copy／edit.paste）读写它。
    private var list = NSPasteboard(name: .init("errand.list.\(UUID())"))

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        savedMenu = NSApp.mainMenu
        ScratchPasteboard.install(text)
    }

    override func tearDown() {
        ScratchPasteboard.uninstall()
        settings?.window?.orderOut(nil)
        settings = nil
        test?.app.shutdown()
        test = nil
        NSApp.mainMenu = savedMenu
        text.releaseGlobally()
        list.releaseGlobally()
        if let dir { try? FileManager.default.removeItem(at: dir) }
        super.tearDown()
    }

    private func launch() throws -> TestApp {
        let dir = URL(fileURLWithPath: "/tmp/dbk-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.dir = dir
        let t = TestApp(directory: dir, defaults: scratchDefaults(), installsMenu: true)
        t.launch()
        t.app.quickAdd?.presenter = nil // 用真实面板
        test = t
        return t
    }

    private func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: window.windowNumber, context: nil, characters: chars,
                         charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    }

    /// 和 AppKit 的真实路径一样：本地监视器 → 窗口和主菜单的键位等价 → 第一响应者的 keyDown。
    private func press(_ event: NSEvent) { NSApp.sendEvent(event) }

    /// 主窗口：任何时候都开着，列表里有一条选中的任务（⌘C／⌘V 落到它上面就会看得见）。
    @discardableResult
    private func mainWindow(_ t: TestApp, title: String = "浇花") throws -> (MainWindowController, CoreTaskStore, TaskID) {
        let main = try XCTUnwrap(t.app.main), store = try XCTUnwrap(t.app.store)
        main.show(.anytime)
        let id = try store.create(title: title, notes: "", in: .anytime, after: nil)
        main.list.selectIDs([id])
        main.handler.pasteboard = list
        list.clearContents()
        let window = try XCTUnwrap(main.window)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(main.list.tableForFocus)
        return (main, store, id)
    }

    /// 设置 › Jira 的站点文本框（SettingsWindow 里唯一一组可编辑的单行文本框），光标全选。
    /// secrets 注入内存替身：默认参是 KeychainSecretStore，会去读用户真钥匙串（ad-hoc 重签的嵌套宿主里
    /// 还会弹授权框把整趟测试拖红）。窗口是同一个 SettingsWindowController、同一组页，只是秘密存储换了。
    private func settingsField(_ t: TestApp, _ value: String) throws -> (NSWindow, NSTextField, NSTextView) {
        let settings = SettingsWindowController(store: try XCTUnwrap(t.app.store), paths: t.app.paths,
                                                localizer: Localizer(languages: ["zh-Hans"]),
                                                secrets: InMemorySecretStore())
        self.settings = settings
        settings.showWindow(nil)
        settings.select(tab: "settings.tab.jira")
        let window = try XCTUnwrap(settings.window)
        window.makeKeyAndOrderFront(nil)
        let field = settings.jiraSite
        field.stringValue = value
        XCTAssertTrue(window.makeFirstResponder(field), "the site field takes focus")
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertEqual(window.firstResponder, editor, "the window's field editor is the first responder")
        return (window, field, editor)
    }

    // MARK: 设置窗口：标准文本键归文本

    func testCommandCInSettingsCopiesTheSelectedTextNotTheSelectedToDo() throws {
        let t = try launch()
        let (main, _, _) = try mainWindow(t)
        let (window, _, editor) = try settingsField(t, "errand.atlassian.net")
        editor.setSelectedRange(NSRange(location: 0, length: 6)) // errand
        text.clearContents()

        press(key(8, "c", .command, in: window))

        XCTAssertEqual(text.string(forType: .string), "errand", "⌘C copies the selected text")
        XCTAssertNil(list.string(forType: .string), "and does not copy the main window's selected to-do")
        XCTAssertNil(main.list.lastAnnouncement, "no 「已拷贝」 from the list command")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 6), "the selection stays")
    }

    func testCommandVInSettingsPastesIntoTheFieldNotTheList() throws {
        let t = try launch()
        let (_, store, _) = try mainWindow(t)
        let (window, _, editor) = try settingsField(t, "站点：")
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        text.clearContents()
        text.setString("example.com", forType: .string)
        let before = try store.query(.anytime).rows.count

        press(key(9, "v", .command, in: window))

        XCTAssertEqual(editor.string, "站点：example.com", "⌘V pastes into the field")
        XCTAssertEqual(try store.query(.anytime).rows.count, before, "and creates no to-do in the main list")
    }

    func testCommandXInSettingsCutsTheSelectedText() throws {
        let t = try launch()
        let (_, store, _) = try mainWindow(t)
        let (window, _, editor) = try settingsField(t, "errand.atlassian.net")
        editor.setSelectedRange(NSRange(location: 0, length: 7)) // errand.
        text.clearContents()
        let before = try store.query(.anytime).rows.count

        press(key(7, "x", .command, in: window))

        XCTAssertEqual(editor.string, "atlassian.net", "⌘X cuts the selected text out of the field")
        XCTAssertEqual(text.string(forType: .string), "errand.")
        XCTAssertEqual(try store.query(.anytime).rows.count, before, "cutting text deletes no to-do")
    }

    func testCommandAInSettingsSelectsTheWholeField() throws {
        let t = try launch()
        let (main, _, id) = try mainWindow(t)
        let (window, _, editor) = try settingsField(t, "errand.atlassian.net")
        editor.setSelectedRange(NSRange(location: 3, length: 0))

        press(key(0, "a", .command, in: window))

        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: editor.string.utf16.count),
                       "⌘A selects the whole text, not every to-do in the list")
        XCTAssertEqual(main.list.selection, [id])
    }

    func testCommandZInSettingsUndoesTypingInTheField() throws {
        let t = try launch()
        let (_, store, _) = try mainWindow(t)
        let (window, _, editor) = try settingsField(t, "errand")
        XCTAssertTrue(editor.allowsUndo, "the field editor undoes typing")
        editor.insertText(".net", replacementRange: NSRange(location: 6, length: 0))
        XCTAssertEqual(editor.string, "errand.net")
        let before = store.history.undoCommandID

        press(key(6, "z", .command, in: window))

        XCTAssertEqual(editor.string, "errand", "⌘Z undoes the typing inside the field")
        XCTAssertEqual(store.history.undoCommandID, before, "and does not undo a library command")
    }

    // MARK: 主窗口对照：一个字都不能变

    func testCommandCInTheListStillCopiesTheSelectedToDos() throws {
        let t = try launch()
        let (main, _, _) = try mainWindow(t, title: "浇花")
        let window = try XCTUnwrap(main.window)
        text.clearContents()

        press(key(8, "c", .command, in: window))

        XCTAssertEqual(list.string(forType: .string), "浇花", "⌘C in the list copies the to-do")
        XCTAssertNil(text.string(forType: .string), "the text pasteboard is untouched")
    }

    func testCommandVInTheListStillPastesToDos() throws {
        let t = try launch()
        let (main, store, _) = try mainWindow(t)
        let window = try XCTUnwrap(main.window)
        list.clearContents()
        list.setString("买牛奶\n遛狗", forType: .string)

        press(key(9, "v", .command, in: window))

        XCTAssertEqual(try store.query(.anytime).rows.map(\.title), ["浇花", "买牛奶", "遛狗"])
    }

    /// 备注编辑器里的 ⌘Z 仍然是文本内撤销（UX12），不是库的撤销。
    /// 测试进程是非激活应用（activationPolicy = .prohibited，NSApp 没有 key 窗口），
    /// 主窗口那条 `sendAction(to: nil)` 在进程里找不到响应者，所以这里钉住的是分派结论和「库没被动」：
    /// 焦点上下文是文本编辑、⌘Z 分派成 .text、按下之后库的修订号和撤销历史一个都没变。
    func testCommandZInTheNotesEditorIsStillTextUndoNotALibraryUndo() throws {
        let t = try launch()
        let (main, store, id) = try mainWindow(t)
        let window = try XCTUnwrap(main.window)
        let notes = try XCTUnwrap(main.list.cellView(id)?.notesView)
        XCTAssertTrue(window.makeFirstResponder(notes))
        notes.insertText("带水壶", replacementRange: NSRange(location: 0, length: 0))
        let revision = store.revision, undo = store.history.undoCommandID
        let context = main.focusContext
        XCTAssertTrue(context.isTextEditing, "the notes editor is a text-editing context")
        let press = try XCTUnwrap(KeyPress(key(6, "z", .command, in: window)))
        XCTAssertEqual(KeyDispatcher(catalog: .shared, keymap: .standard).dispatch(press, in: context), .text,
                       "UX12: ⌘Z in the notes editor is text undo, not edit.undo")

        self.press(key(6, "z", .command, in: window))

        XCTAssertEqual(store.revision, revision, "no library command ran")
        XCTAssertEqual(store.history.undoCommandID, undo, "the library's undo history is untouched")
        XCTAssertEqual(notes.string, "带水壶", "no list command touched the notes")
    }

    /// 快速查找面板（主窗口挂出来的 AnchoredPanel，也不在 routesWindow 里）：⌘C 拷贝查找框里的文字。
    func testCommandCInTheQuickFindPanelCopiesTheQuery() throws {
        let t = try launch()
        let (main, _, _) = try mainWindow(t)
        main.openQuickFind(typing: nil)
        let panel = try XCTUnwrap(main.popoverControllerForTesting as? QuickFindPanelController)
        let field = panel.fieldForTesting
        let window = try XCTUnwrap(field.window)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "the query field is focused")
        editor.insertText("发票", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: 0, length: 2))
        text.clearContents()
        defer { window.orderOut(nil) }

        press(key(8, "c", .command, in: window))

        XCTAssertEqual(text.string(forType: .string), "发票", "⌘C copies the query text")
        XCTAssertNil(list.string(forType: .string), "not the main window's selected to-do")
    }

    /// 帮助窗口只有只读文字：⌘C 照旧什么都不做，更不会拷贝主窗口的选中项。
    func testCommandCInTheHelpWindowStillDoesNothing() throws {
        let t = try launch()
        let (main, _, _) = try mainWindow(t)
        let before = Set(NSApp.windows.map { ObjectIdentifier($0) })
        main.onShortcutHelp?()
        let window = try XCTUnwrap(NSApp.windows.first { !before.contains(ObjectIdentifier($0)) })
        defer { window.orderOut(nil) }
        text.clearContents()

        press(key(8, "c", .command, in: window))

        XCTAssertNil(text.string(forType: .string))
        XCTAssertNil(list.string(forType: .string), "the list selection is not copied either")
        XCTAssertNil(main.list.lastAnnouncement)
    }

    /// 设置窗口里不带修饰键的 ⌫：删字，不是列表的 todo.delete（其余键保持现状）。
    func testPlainDeleteInSettingsDeletesACharacterNotTheSelectedToDo() throws {
        let t = try launch()
        let (_, store, id) = try mainWindow(t)
        let (window, _, editor) = try settingsField(t, "errand")
        editor.setSelectedRange(NSRange(location: 6, length: 0))

        press(key(51, "\u{8}", [], in: window))

        XCTAssertEqual(editor.string, "erran", "⌫ deletes a character")
        XCTAssertEqual(try store.query(.anytime).rows.map(\.id), [id], "and deletes no to-do")
    }

    /// 设置窗口里 Errand 自己的命令键（⇧⌘R 重复…）仍然什么都不做，不落到主窗口的选中项上。
    func testCommandKeysOfErrandStillDoNothingInSettings() throws {
        let t = try launch()
        let (main, store, id) = try mainWindow(t)
        let (window, _, editor) = try settingsField(t, "errand")

        press(key(15, "r", [.command, .shift], in: window))

        XCTAssertNil(main.panelForTesting, "no Repeat dialog on the main window's selection")
        XCTAssertNil(try store.task(id).repeatBadge)
        XCTAssertEqual(editor.string, "errand")
    }

    /// 标准键 ⌘W 照旧关按键所在的窗口（设置窗口），不是主窗口。
    func testCommandWStillClosesTheSettingsWindowItself() throws {
        let t = try launch()
        let (main, _, _) = try mainWindow(t)
        let (window, _, _) = try settingsField(t, "errand")

        press(key(13, "w", .command, in: window))

        XCTAssertFalse(window.isVisible, "⌘W closes the settings window")
        XCTAssertTrue(main.window?.isVisible ?? false, "the main window stays")
        XCTAssertEqual(t.terminations, 0)
    }

    // MARK: 别的非路由窗口

    func testTextKeysInTheQuickAddPanelStayInThePanel() throws {
        let t = try launch()
        let (_, store, _) = try mainWindow(t)
        let quickAdd = try XCTUnwrap(t.app.quickAdd)
        quickAdd.show()
        let panel = quickAdd.panel, window = panel.windowForTesting, field = panel.titleFieldForTesting
        defer { window.orderOut(nil) }
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("买牛奶", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        text.clearContents()
        text.setString("遛狗", forType: .string)
        let before = try store.query(.anytime).rows.count

        press(key(8, "c", .command, in: window))
        XCTAssertEqual(text.string(forType: .string), "买牛奶", "⌘C copies the panel's text")

        // 上一步的 ⌘C 已经把板子换成了「买牛奶」；粘贴前放回去，两个断言各看各的。
        text.clearContents()
        text.setString("遛狗", forType: .string)
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        press(key(9, "v", .command, in: window))
        XCTAssertEqual(editor.string, "买牛奶遛狗", "⌘V pastes into the panel")
        XCTAssertEqual(try store.query(.anytime).rows.count, before, "and creates no to-do in the main list")
        XCTAssertTrue(panel.isVisible, "the panel stays open")
    }

}

/// 文本框的标准 copy:／cut:／paste: 只往 NSPasteboard.general 写、只从它读。测试期间把这个类方法换成
/// 私有的板子，用户的剪贴板一个字节都不碰（手法同 AppKeyRoutingTests 的 ErrandTestTerminateHook）。
@MainActor
enum ScratchPasteboard {
    private static var original: IMP?

    static func install(_ board: NSPasteboard) {
        guard original == nil,
              let method = class_getClassMethod(NSPasteboard.self, NSSelectorFromString("generalPasteboard"))
        else { return }
        let block: @convention(block) (AnyObject, Selector) -> NSPasteboard = { _, _ in board }
        original = method_setImplementation(method, imp_implementationWithBlock(block))
    }

    static func uninstall() {
        guard let original,
              let method = class_getClassMethod(NSPasteboard.self, NSSelectorFromString("generalPasteboard"))
        else { return }
        method_setImplementation(method, original)
        self.original = nil
    }
}