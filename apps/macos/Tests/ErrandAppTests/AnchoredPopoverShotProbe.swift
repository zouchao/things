// 截图探针（不是测试）：设置 DAYBOOK_ANCHOR_SHOTS=<目录> 才跑。真实窗口里：
// 1. 选中一行按 ⌘S（when.jump_start），Jump Start 挂在那一行下面；
// 2. 展开一张收件箱的卡片，点右下角的日历图标，Jump Start 挂在图标下面。
// 浅色、深色各一张。弹窗是另一个窗口，所以截屏幕上主窗口加弹窗的区域（screencapture -R），平时跳过。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class AnchoredPopoverShotProbe: XCTestCase {
    func testCaptureAnchoredJumpStart() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_ANCHOR_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_ANCHOR_SHOTS=<dir>")
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        var ids: [TaskID] = []
        for title in ["读苏轼传", "打包行李", "给妈妈打电话", "交房租", "订周末的火车票"] {
            ids.append(try store.create(title: title, notes: "", in: .inbox, after: ids.last))
        }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for shot in ["row", "card"] {
                let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                                dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
                let window = try XCTUnwrap(main.window)
                window.appearance = NSAppearance(named: appearance)
                NSApp.appearance = NSAppearance(named: appearance)
                window.setFrame(NSRect(x: 120, y: 200, width: 900, height: 620), display: true)
                window.orderFront(nil)
                main.show(.inbox)
                if shot == "row" {
                    main.list.selectIDs([ids[1]])
                    main.handler.perform("when.jump_start")
                } else {
                    main.list.expandCard(ids[1])
                    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                    let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
                    let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == ids[1] })
                    let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TaskCellView)
                    cell.addWhenButton.performClick(nil)
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.8))
                var area = window.frame
                for w in NSApp.windows where w.isVisible && w.className.contains("Popover") { area = area.union(w.frame) }
                // screencapture -R 用左上角为原点的全局坐标。
                let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
                let r = area.insetBy(dx: -8, dy: -8)
                let out = "\(dir)/daybook-when-anchored-\(shot)-\(name).png"
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                task.arguments = ["-x", "-R", "\(Int(r.minX)),\(Int(screenTop - r.maxY)),\(Int(r.width)),\(Int(r.height))", out]
                try task.run()
                task.waitUntilExit()
                XCTAssertTrue(FileManager.default.fileExists(atPath: out), out)
                window.close()
            }
        }
        NSApp.appearance = nil
    }
}
