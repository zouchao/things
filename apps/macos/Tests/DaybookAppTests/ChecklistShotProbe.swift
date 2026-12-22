// 截图探针（不是测试）：设置 DAYBOOK_CHECKLIST_SHOTS=<目录> 才跑，在真实窗口里展开一张有五项清单（前两项勾掉，
// 照 Things 的 checklist-done-mac.png）的卡片，
// 分别在浅色和深色下用 screencapture -l 截窗口，给协调者和 Things 对照。平时跳过。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class ChecklistShotProbe: XCTestCase {
    func testCaptureAnExpandedCardWithAChecklist() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_CHECKLIST_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_CHECKLIST_SHOTS=<dir>")
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        _ = try store.create(title: "读苏轼传", notes: "", in: .today, after: nil)
        let a = try store.create(title: "打包行李", notes: "周五早上出发，记得带护照", in: .today, after: nil)
        try store.addChecklist(to: a, titles: ["衣服", "充电器", "雨伞", "护照", "零钱"], after: nil)
        for i in [0, 1] { try store.toggleChecklist(try store.checklist(of: a)[i].id) }
        _ = try store.create(title: "给妈妈打电话", notes: "", in: .today, after: a)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
            window.orderFront(nil)
            main.show(.today)
            main.list.expandCard(a)
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            let out = "\(dir)/daybook-checklist-done-\(name).png"
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            task.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", out]
            try task.run()
            task.waitUntilExit()
            XCTAssertTrue(FileManager.default.fileExists(atPath: out), out)
            window.close()
        }
    }
}
