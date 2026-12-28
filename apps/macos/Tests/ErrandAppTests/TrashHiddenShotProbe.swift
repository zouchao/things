// 截图探针（不是测试）：设置 ERRAND_TRASHHIDDEN_SHOTS=<目录> 才跑。N16：同一份数据（sidebar-project-mac.png 那几个领域），
// 先截垃圾箱空着（侧边栏日志下面没有垃圾箱，Things 一样），再删一件截出现了垃圾箱的那张。浅色、深色各两张。
// 窗口放在最后面（orderBack），不抢前台。平时跳过。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class TrashHiddenShotProbe: XCTestCase {
    func testCaptureTrashHidden() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_TRASHHIDDEN_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_TRASHHIDDEN_SHOTS=<dir>")
        let today = LocalDay(year: 2026, month: 12, day: 18)
        let store = try CoreTaskStore.inMemory(today: today)
        var presentation: String?
        for (area, projects) in [("家庭", ["罗马度假", "买辆新车"]), ("工作", ["准备演示", "参加会议"]), ("爱好", ["学意大利语"])] {
            let a = try store.createArea(area)
            for title in projects {
                let p = try store.createProject(title, area: a)
                var after: TaskID?
                for i in 0..<4 { after = try store.create(title: "\(title) \(i + 1)", notes: "", in: .project(p), after: after) }
                if title == "准备演示" { presentation = p }
            }
        }
        for title in ["回复 Greg", "订餐厅"] { _ = try store.create(title: title, notes: "", in: .inbox, after: nil) }
        let old = try store.create(title: "旧的待办", notes: "", in: .anytime, after: nil)

        func shoot(_ shot: String, _ name: String, _ appearance: NSAppearance.Name) throws {
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 820, height: 560), display: true)
            window.orderBack(nil)
            main.show(.project(presentation!))
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            let out = "\(dir)/errand-trashhidden-\(shot)-\(name).png"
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

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            try shoot("1-empty", name, appearance)
            try store.delete([old])
            try shoot("2-something", name, appearance)
            try store.undo()
        }
    }
}
