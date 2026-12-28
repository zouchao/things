// 截图探针（不是测试）：设置 ERRAND_CONTEXTMENU_SHOTS=<目录> 才跑。N18，浅色、深色各一张，对照 context-menu-mac-user.png：
// 项目里一个任务上 ⌃-点按：计划… ⌘S … 快捷操作 › — 重复… ⇧⌘R、显示简介…（置灰）、复制任务 ⌘D、转换为项目、删除任务 ⌫ —
// 从项目中移除 — 共享 ›。
// 菜单是真弹出来的（popUp 在自己的跟踪循环里），在跟踪期间用 screencapture -l 截窗口。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ContextMenuShotProbe: XCTestCase {
    func testCaptureContextMenu() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_CONTEXTMENU_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_CONTEXTMENU_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 23))
            let p = try store.createProject("Errand 使用说明")
            var ids: [TaskID] = []
            for title in ["区分白天/夜晚", "键盘快捷键", "随处添加任务", "为标签设置快捷键", "打开设置"] {
                ids.append(try store.create(title: title, notes: "", in: .project(p), after: ids.last))
            }
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            NSApp.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 820, height: 600), display: true)
            window.orderFront(nil)
            main.show(.project(p))
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))

            let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
            let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == ids[1] })
            let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: row))
            menu.appearance = NSAppearance(named: appearance)
            let rect = table.rect(ofRow: row)
            let at = NSPoint(x: rect.minX + 120, y: rect.maxY)

            // 截屏时菜单还开着：screencapture -l 截主窗口的矩形，浮在上面的菜单也在里面（带窗口阴影）。
            let out = "\(dir)/errand-contextmenu-\(name).png"
            let number = window.windowNumber
            let timer = Timer(timeInterval: 0.8, repeats: false) { _ in
                Self.capture(window: number, to: out)
            }
            RunLoop.main.add(timer, forMode: .common)
            let box = Box(menu)
            let closer = Timer(timeInterval: 1.2, repeats: false) { _ in MainActor.assumeIsolated { box.menu.cancelTracking() } }
            RunLoop.main.add(closer, forMode: .common)
            menu.popUp(positioning: nil, at: at, in: table)
            XCTAssertTrue(FileManager.default.fileExists(atPath: out), out)
            window.close()
        }
        NSApp.appearance = nil
    }

    /// 计时器的闭包是 @Sendable：菜单放在盒子里带进去（只在主线程上用）。
    private final class Box: @unchecked Sendable {
        let menu: NSMenu
        init(_ menu: NSMenu) { self.menu = menu }
    }

    nonisolated private static func capture(window number: Int, to path: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-l", "\(number)", path]
        try? task.run()
        task.waitUntilExit()
    }
}
