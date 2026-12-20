// 用户报告：快速添加里按 Esc 不隐藏；主窗口里 ⌘W、⌘Q 都没反应。
// 根源在应用层的按键路由，单元测试里都不装主菜单和按键监视器（installsMenu = false），所以测不到：
// - 按键监视器拦截应用里每一个按键，却按主窗口的焦点上下文分派：快速添加面板里的 Esc 被当成列表里的
//   tags.clear_filter 吞掉，到不了面板；
// - DaybookMainMenu 的 performKeyEquivalent 只交给路由器、不回落到 NSMenu：菜单里的「退出 ⌘Q」永远匹配不到；
//   也没有「关闭窗口 ⌘W」。
// 这里装上真实的主菜单和监视器，按键经 NSApp.sendEvent 走完整的 AppKit 路径。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookPlatform
import XCTest
@testable import DaybookApp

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
        let name = "daybook.keys.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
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
        XCTAssertEqual(field.stringValue, "写周报", "and keeps the draft")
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
        let observer = NotificationCenter.default.addObserver(forName: Notification.Name("DaybookTestTerminate"), object: nil, queue: nil) { _ in quit += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        DaybookTestTerminateHook.install()
        defer { DaybookTestTerminateHook.uninstall() }

        press(key(12, "q", .command, in: main))

        XCTAssertEqual(quit, 1, "⌘Q reaches the Quit menu item")
    }
}

/// ⌘Q 的菜单项发 terminate: 给 NSApp；测试里不能真退出，换成发一个通知。
@MainActor
enum DaybookTestTerminateHook {
    private static var original: IMP?
    static func install() {
        guard original == nil, let method = class_getInstanceMethod(NSApplication.self, #selector(NSApplication.terminate(_:))) else { return }
        let block: @convention(block) (NSApplication, Any?) -> Void = { _, _ in
            NotificationCenter.default.post(name: Notification.Name("DaybookTestTerminate"), object: nil)
        }
        original = method_setImplementation(method, imp_implementationWithBlock(block))
    }
    static func uninstall() {
        guard let original, let method = class_getInstanceMethod(NSApplication.self, #selector(NSApplication.terminate(_:))) else { return }
        method_setImplementation(method, original)
        self.original = nil
    }
}
