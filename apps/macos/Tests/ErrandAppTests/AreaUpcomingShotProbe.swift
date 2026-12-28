// 截图探针（不是测试）：设置 ERRAND_AREAUPCOMING_SHOTS=<目录> 才跑。N8，照用户的 Things 截图（领域「Review」）：
// 今天的项目 weekly（★、剩余数），下面带红色日历图标、一条线的「计划」标题，标题下开始日在以后的项目 weekly
// （日期块「3月18日」、剩余数、铃铛），再下面是某天组，最后一行「隐藏以后的项」。浅色、深色各一张。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class AreaUpcomingShotProbe: XCTestCase {
    private func image(of view: NSView) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func testCaptureAreaUpcoming() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_AREAUPCOMING_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_AREAUPCOMING_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 23)
        let store = try CoreTaskStore.inMemory(today: today)
        _ = try store.createArea("Working")
        _ = try store.createArea("Living")
        let review = try store.createArea("Review")
        let weekly = try store.createProject("weekly", area: review, when: .on(today, evening: false))
        let next = try store.createProject("weekly", area: review,
                                           when: .on(LocalDay(year: 2027, month: 3, day: 18), evening: false))
        for title in ["回顾本周", "清空收件箱", "看下周日程", "整理笔记", "更新目标"] {
            _ = try store.create(title: title, notes: "", in: .project(next), after: nil)
        }
        try store.setReminder([next], time: "09:00")
        let idea = try store.create(title: "年度回顾模板", notes: "", in: .area(review), after: nil)
        try store.setWhen([idea], .someday)
        _ = weekly
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 860, height: 560), display: true)
            window.orderBack(nil)
            main.show(.area(review))
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let frame = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
            try XCTUnwrap(image(of: frame).representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: "\(dir)/errand-areaupcoming-\(name).png"))
            window.close()
        }
    }
}
