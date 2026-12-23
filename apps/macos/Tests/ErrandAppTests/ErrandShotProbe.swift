// 截图探针（不是测试）：设置 ERRAND_MAIN_SHOTS=<目录> 才跑。N1：改名后的主窗口，标题栏写 Errand，
// 今天列表里有带默认标签「跑腿」的任务（Things 的默认标签 Errand，和应用名无关）。浅色、深色各一张，
// 文件名 errand-main-<light|dark>.png。窗口放在后面（orderBack），不抢前台。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ErrandShotProbe: XCTestCase {
    func testCaptureTheMainWindow() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_MAIN_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_MAIN_SHOTS=<dir>")
        _ = NSApplication.shared
        let localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
        let today = LocalDay(year: 2026, month: 12, day: 23)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: today)
            try store.seedDefaultTags(localizer["tags.default_names"].split(separator: ",").map(String.init))
            let work = try store.createArea("工作")
            let review = try store.createProject("周回顾", area: work)
            _ = try store.createProject("罗马度假")
            var prev: TaskID?
            for t in ["回妈妈的电话", "交水电费", "取干洗的衣服", "准备周会材料"] {
                prev = try store.create(title: t, notes: "", in: .today, after: prev)
            }
            let laundry = try XCTUnwrap(try store.query(.today).rows.first { $0.title == "取干洗的衣服" }?.id)
            let errand = try XCTUnwrap(try store.tags().first { $0.title == "跑腿" }?.id)
            try store.editTags([laundry], add: [errand], remove: [])
            let weekly = try store.create(title: "检查每个项目的下一步", notes: "", in: .project(review), after: nil)
            try store.setWhen([weekly], .on(today, evening: false))

            NSApp.appearance = NSAppearance(named: appearance)
            let main = MainWindowController(store: store, localizer: localizer,
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 80, y: 120, width: 860, height: 560), display: true)
            window.orderBack(nil)
            main.show(.today)
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            XCTAssertEqual(window.title, "Errand")

            let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
            view.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: "\(dir)/errand-main-\(name).png"))
            window.close()
        }
    }
}
