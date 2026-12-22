// 截图探针（不是测试）：设置 DAYBOOK_SYMBOL_SHOTS=<目录> 才跑。J1：Things 官方符号。
// 今天（侧边栏一列符号、「🌙 今晚」标题）、随时（领域 / 项目分组标题，行上的 ★ 🌙 旗子）、
// 卡片（When / 截止日行和右下角的日历、旗子）、重复列表。浅色、深色各一张，和 list-today.jpg 对照。平时跳过。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class ThingsSymbolShotProbe: XCTestCase {
    func testCaptureSymbols() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_SYMBOL_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_SYMBOL_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 18)
        let store = try CoreTaskStore.inMemory(today: today)
        let family = try store.createArea("家庭")
        let rome = try store.createProject("罗马度假", area: family)
        let work = try store.createArea("工作")
        let talk = try store.createProject("准备演示", area: work)
        let guide = try store.create(title: "借 Emma 的旅行指南", notes: "", in: .project(rome), after: nil)
        let flights = try store.create(title: "订机票", notes: "", in: .project(rome), after: guide)
        let report = try store.create(title: "完成报销单", notes: "", in: .area(work), after: nil)
        try store.setDeadline([report], today)
        let slides = try store.create(title: "做幻灯片", notes: "", in: .project(talk), after: nil)
        let dinner = try store.create(title: "订晚餐的餐厅", notes: "", in: .area(family), after: nil)
        let bag = try store.create(title: "给 Olivia 收拾郊游的书包", notes: "", in: .area(family), after: dinner)
        try store.setWhen([guide, report, slides], .on(today, evening: false))
        try store.setWhen([dinner, bag], .on(today, evening: true))
        let card = try store.create(title: "通知幼儿园假期日期", notes: "", in: .anytime, after: nil)
        try store.setWhen([card], .on(today, evening: true))
        try store.setDeadline([card], LocalDay(year: 2026, month: 12, day: 25))
        let empty = try store.create(title: "学钢琴", notes: "", in: .anytime, after: nil)
        let italian = try store.create(title: "练习意大利语", notes: "", in: .project(rome), after: flights)
        try store.setRepeat(italian, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for shot in ["today", "anytime", "card", "card-empty", "repeating"] {
                let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                                dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
                let window = try XCTUnwrap(main.window)
                window.appearance = NSAppearance(named: appearance)
                window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 620), display: true)
                window.orderFront(nil)
                switch shot {
                case "today": main.show(.today)
                case "anytime": main.show(.anytime)
                case "card":
                    main.show(.anytime)
                    main.list.expandCard(card)
                case "card-empty":
                    main.show(.anytime)
                    main.list.expandCard(empty)
                default: main.show(.repeating)
                }
                RunLoop.main.run(until: Date().addingTimeInterval(1.0))
                // 离屏画：屏幕锁着或熄屏时 screencapture 截不到窗口，视图层级自己画进位图（没有标题栏）。
                let out = "\(dir)/daybook-symbols-\(shot)-\(name).png"
                var root = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
                if shot.hasPrefix("card") {
                    // 屏幕锁着时表格的行高动画不推进：展开的卡片按模型的高度单独画（放在列表宽的白底上）
                    let id = shot == "card" ? card : empty
                    let model = main.list.modelForTesting
                    let row = try XCTUnwrap(model.rows.firstIndex { $0.id == id })
                    let table = main.list.tableForTesting
                    let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true))
                    let host = ThemedBackgroundView(color: Theme.bg)
                    host.appearance = NSAppearance(named: appearance)
                    host.frame = NSRect(x: 0, y: 0, width: table.bounds.width, height: model.height(ofRowAt: row) + 24)
                    cell.removeFromSuperview()
                    cell.frame = NSRect(x: 0, y: 12, width: host.bounds.width, height: model.height(ofRowAt: row))
                    host.addSubview(cell)
                    root = host
                }
                root.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
                root.cacheDisplay(in: root.bounds, to: rep)
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: out))
                window.close()
            }
        }
    }
}
