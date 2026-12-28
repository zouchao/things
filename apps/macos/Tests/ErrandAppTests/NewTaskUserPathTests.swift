// 用户报告：新建的条目收起后整行空白，只剩选中高亮（点底部 +、输入、点侧边栏或空白处）。
// 根源：收起时先动画改行高、再重载单元格。重载出的单元格已经是 32 高，行视图接着从 140 缩到 32，
// 单元格按自动缩放跟着缩 108，被压成 0 高——有单元格、没有高度，什么都不画。
// 只在真实事件、真实窗口里出现，所以这里走整个窗口、发真实的键盘和鼠标事件。

import AppKit
import CoreGraphics
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp

@MainActor
final class NewTaskUserPathTests: XCTestCase {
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

    private func click(_ window: NSWindow, at point: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            window.sendEvent(e)
        }
    }

    func testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight() throws {
        // 锁屏或显示器睡眠时 AppKit 不推进窗口动画，收起动画停在卡片高度，测不出这个问题（也会误报）。
        // 不能把动画时长设成 0 绕过：0 高只在动画改行高时出现，那样撤掉修复也测不红。
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        let locked = (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
        try XCTSkipIf(locked || CGDisplayIsAsleep(CGMainDisplayID()) != 0,
                      "needs an awake, unlocked display: window animations do not run otherwise")
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try store.create(title: "读苏轼传", notes: "", in: .inbox, after: nil)
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        self.main = main
        let window = try XCTUnwrap(main.window)
        window.makeKeyAndOrderFront(nil)
        main.show(.inbox)
        window.layoutIfNeeded()
        let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
        let sidebarPoint = main.sidebar.view.convert(NSPoint(x: 60, y: main.sidebar.view.bounds.maxY - 200), to: nil)

        for (i, title) in ["aaa", "bbb", "ccc"].enumerated() {
            main.handler.perform("todo.create")   // 底部 +
            try RunLoopWait.rowsSettled(table)     // 展开动画走完
            for ch in title { key(window, code: 0, chars: String(ch)) }
            // 停顿：等自动保存入库（不固定睡，存进去就继续）
            try RunLoopWait.until("“\(title)” is saved into the inbox") {
                (try? store.query(.inbox))?.sections.flatMap(\.rows).contains { $0.title == title } ?? false
            }
            for ch in title { key(window, code: 0, chars: String(ch)) }
            if i == 1 { key(window, code: 36, chars: "\r") } else { click(window, at: sidebarPoint) }
            try RunLoopWait.rowsSettled(table)     // 等收起动画走完

            let rows = main.list.modelForApp.rows
            for r in rows.indices where rows[r].id != main.list.modelForApp.expandedID {
                let cell = try XCTUnwrap(table.view(atColumn: 0, row: r, makeIfNecessary: false), "row \(r) has a cell")
                XCTAssertEqual(cell.frame.height, table.rect(ofRow: r).height, accuracy: 0.5,
                               "after \(title): row \(r) “\(rows[r].title)” cell fills its row")
            }
        }
    }
}
