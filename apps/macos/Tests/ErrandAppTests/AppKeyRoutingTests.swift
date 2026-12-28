// 用户报告：快速添加里按 Esc 不隐藏；主窗口里 ⌘W、⌘Q 都没反应。
// 根源在应用层的按键路由，单元测试里都不装主菜单和按键监视器（installsMenu = false），所以测不到：
// - 按键监视器拦截应用里每一个按键，却按主窗口的焦点上下文分派：快速添加面板里的 Esc 被当成列表里的
//   tags.clear_filter 吞掉，到不了面板；
// - ErrandMainMenu 的 performKeyEquivalent 只交给路由器、不回落到 NSMenu：菜单里的「退出 ⌘Q」永远匹配不到；
//   也没有「关闭窗口 ⌘W」。
// 这里装上真实的主菜单和监视器，按键经 NSApp.sendEvent 走完整的 AppKit 路径。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandTestSupport
import XCTest
@testable import ErrandApp

@MainActor
final class AppKeyRoutingTests: XCTestCase {
    private var test: TestApp?
    private var dir: URL?
    private var savedMenu: NSMenu?

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        savedMenu = NSApp.mainMenu
    }

    override func tearDown() {
        test?.app.shutdown()
        test = nil
        NSApp.mainMenu = savedMenu
        if let dir { try? FileManager.default.removeItem(at: dir) }
        super.tearDown()
    }

    private func launch() throws -> TestApp {
        let dir = URL(fileURLWithPath: "/tmp/dbk-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.dir = dir
        let defaults = scratchDefaults()
        let t = TestApp(directory: dir, defaults: defaults, installsMenu: true)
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

    /// 和 AppKit 的真实路径一样：先过本地监视器，再按菜单键位（performKeyEquivalent），最后交给窗口。
    private func press(_ event: NSEvent) {
        NSApp.sendEvent(event)
    }

    func testEscapeInTheQuickAddPanelHidesIt() throws {
        let t = try launch()
        let main = try XCTUnwrap(t.app.main?.window)
        main.makeKeyAndOrderFront(nil)
        main.makeFirstResponder(t.app.main?.list.tableForFocus)  // 主窗口的焦点在列表上（用户的情况）
        let quickAdd = try XCTUnwrap(t.app.quickAdd)
        quickAdd.show()
        let panel = quickAdd.panel
        let window = panel.windowForTesting, field = panel.titleFieldForTesting
        defer { window.orderOut(nil) }
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("写周报", replacementRange: editor.selectedRange())
        XCTAssertTrue(panel.isVisible)

        press(key(53, "\u{1b}", in: window))

        XCTAssertFalse(panel.isVisible, "Esc in the panel hides it; the list's tag filter must not swallow it")
        XCTAssertEqual(field.stringValue, "", "and discards what was typed (Things)")
    }

    /// N28：Things 的 Quick Entry 不能设重复（发布说明 3.1.1「Disabled the Items → Make Repeating command in Quick Entry
    /// pane」）。面板里按 ⇧⌘R 什么都不发生，更不能落到主窗口的选中项上；菜单「重复…」在面板开着时置灰。
    func testShiftCommandRInQuickEntryDoesNothingAndNeverReachesTheMainWindow() throws {
        let t = try launch()
        let main = try XCTUnwrap(t.app.main), store = try XCTUnwrap(t.app.store)
        let window = try XCTUnwrap(main.window)
        main.show(.anytime)
        let a = try store.create(title: "浇花", notes: "", in: .anytime, after: nil)
        main.list.selectIDs([a])
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(main.list.tableForFocus)
        let item = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items)
            .first { $0.identifier?.rawValue == "repeat.set" })
        let router = try XCTUnwrap(item.target as? CommandRouter)
        XCTAssertTrue(router.validateMenuItem(item), "one open to-do is selected in the main window")

        let quickAdd = try XCTUnwrap(t.app.quickAdd)
        quickAdd.show()
        let panel = quickAdd.panel, quick = panel.windowForTesting, field = panel.titleFieldForTesting
        defer { quick.orderOut(nil) }
        XCTAssertTrue(quick.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("买牛奶", replacementRange: editor.selectedRange())
        let draft = panel.draft

        press(key(15, "r", [.command, .shift], in: quick))

        XCTAssertNil(main.panelForTesting, "no Repeat dialog on the main window's selection")
        XCTAssertNil(quickAdd.picker, "and none on Quick Entry")
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.draft, draft, "what was typed stays")
        XCTAssertEqual(main.list.selection, [a])
        XCTAssertNil(try store.task(a).repeatBadge)
        XCTAssertFalse(router.validateMenuItem(item), "Items › Repeat… is disabled while Quick Entry is open (Things 3.1.1)")

        panel.cancel()
        XCTAssertTrue(router.validateMenuItem(item), "and back once it is closed")
        press(key(15, "r", [.command, .shift], in: window))
        XCTAssertNotNil(main.panelForTesting, "the same key in the main window opens it")
    }

    func testCommandWClosesTheMainWindowWithoutQuitting() throws {
        let t = try launch()
        let main = try XCTUnwrap(t.app.main?.window)
        main.makeKeyAndOrderFront(nil)
        main.makeFirstResponder(t.app.main?.list.tableForFocus)
        XCTAssertTrue(main.isVisible)

        press(key(13, "w", .command, in: main))

        XCTAssertFalse(main.isVisible, "⌘W closes (hides) the main window")
        XCTAssertEqual(t.terminations, 0, "closing the window does not quit")
    }

    func testCommandQQuits() throws {
        let t = try launch()
        let main = try XCTUnwrap(t.app.main?.window)
        main.makeKeyAndOrderFront(nil)
        main.makeFirstResponder(t.app.main?.list.tableForFocus)
        var quit = 0
        let observer = NotificationCenter.default.addObserver(forName: Notification.Name("ErrandTestTerminate"), object: nil, queue: nil) { _ in quit += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        ErrandTestTerminateHook.install()
        defer { ErrandTestTerminateHook.uninstall() }

        press(key(12, "q", .command, in: main))

        XCTAssertEqual(quit, 1, "⌘Q reaches the Quit menu item")
    }
}

/// ⌘Q 的菜单项发 terminate: 给 NSApp；测试里不能真退出，换成发一个通知。
@MainActor
enum ErrandTestTerminateHook {
    private static var original: IMP?
    static func install() {
        guard original == nil, let method = class_getInstanceMethod(NSApplication.self, #selector(NSApplication.terminate(_:))) else { return }
        let block: @convention(block) (NSApplication, Any?) -> Void = { _, _ in
            NotificationCenter.default.post(name: Notification.Name("ErrandTestTerminate"), object: nil)
        }
        original = method_setImplementation(method, imp_implementationWithBlock(block))
    }
    static func uninstall() {
        guard let original, let method = class_getInstanceMethod(NSApplication.self, #selector(NSApplication.terminate(_:))) else { return }
        method_setImplementation(method, original)
        self.original = nil
    }
}
