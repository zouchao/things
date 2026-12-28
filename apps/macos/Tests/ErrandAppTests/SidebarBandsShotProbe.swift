// 截图探针（不是测试）：设置 ERRAND_SIDEBARBANDS_SHOTS=<目录> 才跑。N24：侧边栏从上到下一个底色。1-top：停在最上面；
// 2-middle：滚到中间，行在标题栏下沿和底栏上沿切掉；3-end：滚到底。浅色、深色各一张。
// 在和 Errand.app 外观一样的宿主里拍（AppLookHost）。窗口放在最后面（orderBack），不抢前台。平时跳过。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandSidebar

@MainActor
final class SidebarBandsShotProbe: XCTestCase {
    func testCaptureSidebarBands() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_SIDEBARBANDS_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_SIDEBARBANDS_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.SidebarBandsShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 24))
        for title in ["回复 Greg", "订餐厅"] { _ = try store.create(title: title, notes: "", in: .inbox, after: nil) }
        for (area, projects) in [("家庭", ["罗马度假", "买辆新车", "给 Eve 办派对"]), ("工作", ["准备演示", "参加会议", "写用户手册", "订团队 T 恤"]),
                                 ("爱好", ["学意大利语", "跑马拉松", "拍星空"]), ("健康", ["力量训练", "体检"])] {
            let a = try store.createArea(area)
            for title in projects { _ = try store.createProject(title, area: a) }
        }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 820, height: 460), display: true)
            window.orderBack(nil)
            main.show(.inbox)
            let table = main.sidebar.tableForTesting
            for shot in ["1-top", "2-middle", "3-end"] {
                let clip = try XCTUnwrap(table.enclosingScrollView?.contentView)
                switch shot {
                case "2-middle": clip.scroll(to: NSPoint(x: 0, y: 65))
                case "3-end": table.scrollRowToVisible(table.numberOfRows - 1)
                default: break
                }
                RunLoop.main.run(until: Date().addingTimeInterval(1.0))
                let out = "\(dir)/errand-sidebar-bands-\(shot)-\(name).png"
                try? FileManager.default.removeItem(atPath: out)
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                task.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", out]
                try task.run()
                task.waitUntilExit()
                // 锁屏时拍不了屏：画进位图。
                if !FileManager.default.fileExists(atPath: out), let content = window.contentView?.superview {
                    let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
                    content.cacheDisplay(in: content.bounds, to: rep)
                    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                XCTAssertTrue(FileManager.default.fileExists(atPath: out), out)
            }
            window.close()
        }
    }
}
