// 截图探针（不是测试）：设置 ERRAND_SIDEBARSEPARATOR_SHOTS=<目录> 才跑。N22：收件箱离红绿灯的距离，以及固定列表和自己的列表
// 之间的横线。1-none：一个项目、领域都没有（没有线）；2-lists：有不属于领域的项目和几个领域；3-trash：垃圾箱有东西、
// 第一项是领域。浅色、深色各一张。窗口放在最后面（orderBack），不抢前台。平时跳过。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class SidebarSeparatorShotProbe: XCTestCase {
    func testCaptureSidebarSeparator() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_SIDEBARSEPARATOR_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_SIDEBARSEPARATOR_SHOTS=<dir>")
        let today = LocalDay(year: 2026, month: 12, day: 24)

        func shoot(_ store: CoreTaskStore, _ shot: String) throws {
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                                dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                defaults: scratchDefaults(), frameAutosaveName: nil)
                let window = try XCTUnwrap(main.window)
                window.appearance = NSAppearance(named: appearance)
                window.setFrame(NSRect(x: 120, y: 120, width: 820, height: 560), display: true)
                window.orderBack(nil)
                main.show(.inbox)
                RunLoop.main.run(until: Date().addingTimeInterval(1.0))
                let out = "\(dir)/errand-sidebar-separator-\(shot)-\(name).png"
                try? FileManager.default.removeItem(atPath: out)
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                task.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", out]
                try task.run()
                task.waitUntilExit()
                if !FileManager.default.fileExists(atPath: out), let content = window.contentView?.superview ?? window.contentView {
                    var png: Data?
                    NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                        content.layoutSubtreeIfNeeded()
                        let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                        content.cacheDisplay(in: content.bounds, to: rep)
                        png = rep.representation(using: .png, properties: [:])
                    }
                    try png?.write(to: URL(fileURLWithPath: out))
                }
                XCTAssertTrue(FileManager.default.fileExists(atPath: out), out)
                window.close()
            }
        }

        let store = try CoreTaskStore.inMemory(today: today)
        for title in ["回复 Greg", "订餐厅"] { _ = try store.create(title: title, notes: "", in: .inbox, after: nil) }
        try shoot(store, "1-none")
        for (area, projects) in [("家庭", ["罗马度假", "买辆新车"]), ("工作", ["准备演示", "参加会议"]), ("爱好", ["学意大利语"])] {
            let a = try store.createArea(area)
            for title in projects { _ = try store.createProject(title, area: a) }
        }
        let loose = try store.createProject("读书")
        try shoot(store, "2-lists")
        try store.delete([loose])
        try shoot(store, "3-trash")
    }
}
