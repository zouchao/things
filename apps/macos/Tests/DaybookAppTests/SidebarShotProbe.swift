// 截图探针（不是测试）：设置 DAYBOOK_SIDEBAR_SHOTS=<目录> 才跑。H2：和 Things 的
// sidebar-project-mac.png 同一份数据（家庭、工作、爱好三个领域和它们的项目；收件箱 2 项，今天 8 项、1 项今天到期），
// 选中「准备演示」；另一张是某天里的休眠项目行（饼图 + 剩余数，list-someday.jpg）。浅色、深色各一张。平时跳过。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class SidebarShotProbe: XCTestCase {
    func testCaptureSidebar() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_SIDEBAR_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_SIDEBAR_SHOTS=<dir>")
        let today = LocalDay(year: 2026, month: 12, day: 18)
        let store = try CoreTaskStore.inMemory(today: today)
        func tasks(_ n: Int, done: Int, in view: ViewID) throws {
            var after: TaskID?
            var made: [TaskID] = []
            for i in 0..<n {
                after = try store.create(title: "任务 \(i + 1)", notes: "", in: view, after: after)
                made.append(after!)
            }
            if done > 0 { try store.setStatus(Array(made.prefix(done)), .completed) }
        }
        let areas = [("家庭", [("罗马度假", 6, 2), ("买辆新车", 4, 1), ("给 Eve 办派对", 5, 3)]),
                     ("工作", [("准备演示", 8, 4), ("带新同事 James", 6, 1), ("参加会议", 3, 1), ("订团队 T 恤", 4, 2)]),
                     ("爱好", [("学意大利语", 10, 3), ("跑一次马拉松", 8, 5)])]
        var presentation: String?
        for (area, projects) in areas {
            let a = try store.createArea(area)
            for (title, n, done) in projects {
                let p = try store.createProject(title, area: a)
                try tasks(n, done: done, in: .project(p))
                if title == "准备演示" { presentation = p }
            }
            if area == "家庭" {
                let book = try store.createProject("做相册", area: a, when: .someday)
                try tasks(4, done: 1, in: .project(book))
            }
        }
        for title in ["回复 Greg", "订餐厅"] { _ = try store.create(title: title, notes: "", in: .inbox, after: nil) }
        var after: TaskID?
        for i in 0..<8 {
            after = try store.create(title: "今天 \(i + 1)", notes: "", in: .today, after: after)
            if i == 0 { try store.setDeadline([after!], today) }
        }

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for (shot, view) in [("project", ViewID.project(presentation!)), ("someday", .someday)] {
                let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                                dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
                let window = try XCTUnwrap(main.window)
                window.appearance = NSAppearance(named: appearance)
                window.setFrame(NSRect(x: 120, y: 120, width: 820, height: 600), display: true)
                window.orderFront(nil)
                main.show(view)
                RunLoop.main.run(until: Date().addingTimeInterval(0.8))
                let out = "\(dir)/daybook-sidebar-\(shot)-\(name).png"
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
}
