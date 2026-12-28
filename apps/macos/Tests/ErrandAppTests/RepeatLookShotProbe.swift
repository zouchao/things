// 截图探针（不是测试）：设置 ERRAND_REPEATLOOK_SHOTS=<目录> 才跑。N13：重复的行照 Things 3.23，浅色、深色各一张：
// - errand-repeatlook-upcoming：计划，一个期次（蓝徽章）、一个提前生成的副本（灰箭头）、一个普通任务；
// - errand-repeatlook-today：今天，一个副本（灰箭头）选中、一个普通任务；
// - errand-repeatlook-repeating：「重复」列表，模板（蓝徽章）和提前生成的副本（灰箭头）。
// 用 cacheDisplay 画（锁屏时也画得出来）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class RepeatLookShotProbe: XCTestCase {
    func testCaptureRepeatLook() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_REPEATLOOK_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_REPEATLOOK_SHOTS=<dir>")
        let saved = L10n.current
        L10n.current = Localizer(languages: ["zh-Hans"])
        defer { L10n.current = saved }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 21))
            let italian = try store.createProject("学意大利语")
            let family = try store.createArea("家庭")
            func template(_ title: String, _ rule: String, _ view: ViewID) throws -> TaskID {
                let t = try store.create(title: title, notes: "", in: view, after: nil)
                try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: rule))
                return t
            }
            _ = try template("练习意大利语 10 分钟", "FREQ=WEEKLY;BYDAY=TU", .project(italian))
            let water = try template("浇花", "FREQ=DAILY", .area(family))
            let bills = try template("交水电费", "FREQ=MONTHLY;BYMONTHDAY=24", .area(family))
            _ = try store.createNextOccurrence(bills)
            _ = try template("倒垃圾", "FREQ=WEEKLY;BYDAY=TH", .anytime)
            _ = try store.create(title: "订餐厅", notes: "", in: .today, after: nil)
            let gift = try store.create(title: "买礼物", notes: "", in: .anytime, after: nil)
            try store.setWhen([gift], .on(LocalDay(year: 2026, month: 12, day: 22), evening: false))
            let todayCopy = try XCTUnwrap(try store.repeatCopies(of: water).first).id

            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 620), display: true)
            window.orderFront(nil)
            defer { window.close() }
            let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
            func settle() {
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            }
            func png(_ file: String) throws {
                let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
                view.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: "\(dir)/\(file)-\(name).png"))
            }
            main.show(.upcoming)
            settle()
            try png("errand-repeatlook-upcoming")
            main.show(.today)
            main.list.selectIDs([todayCopy])
            settle()
            try png("errand-repeatlook-today")
            main.show(.repeating)
            settle()
            try png("errand-repeatlook-repeating")
        }
    }
}
