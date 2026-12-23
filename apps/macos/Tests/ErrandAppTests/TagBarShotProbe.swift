// 截图探针（不是测试）：设置 DAYBOOK_TAGBAR_SHOTS=<目录> 才跑。随时列表带几个标签，
// 一个筛选中（实心胶囊）、一个悬停（描边胶囊）、一个长名字（截断），窄窗口时剩下的收进 ···。
// 浅色、深色各一张，用 screencapture -l 截窗口。平时跳过。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class TagBarShotProbe: XCTestCase {
    func testCaptureTagBar() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_TAGBAR_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_TAGBAR_SHOTS=<dir>")
        let today = LocalDay(year: 2026, month: 12, day: 18)
        let store = try CoreTaskStore.inMemory(today: today)
        let family = try store.createArea("家庭")
        let rome = try store.createProject("罗马度假", area: family)
        let tags = try ["重要", "跑腿", "电话", "团队周会纪要与行动项", "出行"].map { try store.createTag($0) }
        var after: TaskID?
        for (title, tag) in [("申请纽约办公室的职位", 0), ("理发", 1), ("取干洗的衣服", 1), ("问 Greg 卡拉 OK 的地方", 2),
                             ("准备周会材料", 3)] {
            let t = try store.create(title: title, notes: "", in: .anytime, after: after)
            try store.editTags([t], add: [tags[tag]], remove: [])
            after = t
        }
        let guide = try store.create(title: "借 Emma 的旅行指南", notes: "", in: .project(rome), after: nil)
        try store.editTags([guide], add: [tags[4]], remove: [])
        _ = try store.create(title: "订机票", notes: "", in: .project(rome), after: guide)

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for (shot, width, filter) in [("", 900.0, nil as String?), ("-filtered", 900.0, tags[1]), ("-overflow", 560.0, nil)] {
                let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                                dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
                let window = try XCTUnwrap(main.window)
                window.appearance = NSAppearance(named: appearance)
                window.setFrame(NSRect(x: 120, y: 120, width: width, height: 560), display: true)
                window.orderFront(nil)
                main.show(.anytime)
                main.list.setTagFilter(filter)
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                // 和 Things 的截图一样，让一项处于悬停（描边胶囊）。
                if shot == "" { main.headerBar.tagBar.pills[2].mouseEntered(with: NSEvent()) }
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                let out = "\(dir)/daybook-tagbar\(shot)-\(name).png"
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
