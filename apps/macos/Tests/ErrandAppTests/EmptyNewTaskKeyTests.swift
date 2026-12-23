// 用户报告：新建后什么都没输入，按 ⌫ 或回车不会取消这条空白新建。
// 这里走整个主窗口、发真实的按键事件（窗口 → 字段编辑器 → 输入框的代理），不直接调 doCommand。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookList
import DaybookStore
import XCTest
@testable import DaybookApp

@MainActor
final class EmptyNewTaskKeyTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var main: MainWindowController?

    override func tearDown() {
        main?.window?.close()
        main = nil
        super.tearDown()
    }

    private func key(_ window: NSWindow, code: UInt16, chars: String) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, characters: chars,
                                     charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            window.sendEvent(e)
        }
    }

    private func open() throws -> (MainWindowController, NSWindow, CoreTaskStore) {
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try store.create(title: "读苏轼传", notes: "", in: .inbox, after: nil)
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: UserDefaults(suiteName: "daybook.test.\(UUID())")!, frameAutosaveName: nil)
        self.main = main
        let window = try XCTUnwrap(main.window)
        window.makeKeyAndOrderFront(nil)
        main.show(.inbox)
        window.layoutIfNeeded()
        return (main, window, store)
    }

    private func assertDropped(by name: String, code: UInt16, chars: String) throws {
        let (main, window, store) = try open()
        let before = main.list.modelForApp.rows.count
        main.handler.perform("todo.create")
        XCTAssertNotNil(main.list.modelForApp.expandedID, "a new card is open")
        XCTAssertTrue((window.firstResponder as? NSTextView)?.delegate is NSTextField, "typing goes to the title")
        key(window, code: code, chars: chars)
        XCTAssertNil(main.list.modelForApp.expandedID, "\(name) closed the empty new to-do")
        XCTAssertEqual(main.list.modelForApp.rows.count, before, "\(name): the empty new row is gone")
        let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
        XCTAssertEqual(table.numberOfRows, before, "\(name): table rows == model rows")
        XCTAssertEqual(try store.query(.inbox).sections.flatMap(\.rows).map(\.title), ["读苏轼传"], "\(name): nothing stored")
        window.close()
    }

    func testReturnDropsAnEmptyNewToDo() throws { try assertDropped(by: "Return", code: 36, chars: "\r") }
    func testEscapeDropsAnEmptyNewToDo() throws { try assertDropped(by: "Esc", code: 53, chars: "\u{1b}") }
    func testBackspaceDropsAnEmptyNewToDo() throws { try assertDropped(by: "⌫", code: 51, chars: "\u{7f}") }
}
