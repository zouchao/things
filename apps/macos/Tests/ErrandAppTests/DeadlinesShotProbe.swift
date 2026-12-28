// 截图探针（不是测试）：设置 ERRAND_DEADLINES_SHOTS=<目录> 才跑。N17：「有截止日期」，对照用户的 Things 截图
// （deadlines-list-mac-user.png）：红旗标题、标签筛选条，已过期、今天、明天、星期、以后的月份，项目行（进度饼），
// 标题下灰色的所属，右边的倒数。浅色、深色各一张：errand-deadlines-{light,dark}.png。
// 窗口不上屏（不 orderFront / orderBack），直接用 cacheDisplay 画，不抢前台、锁屏也画得出来。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class DeadlinesShotProbe: XCTestCase {
    func testCaptureDeadlines() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_DEADLINES_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_DEADLINES_SHOTS=<dir>")
        let saved = L10n.current
        L10n.current = Localizer(languages: ["zh-Hans"])
        defer { L10n.current = saved }
        let today = LocalDay(year: 2026, month: 12, day: 18)
        let store = try CoreTaskStore.inMemory(today: today)
        let swm = try store.createArea("SWM")
        let research = try store.createArea("研究")
        let things = try store.createProject("Things：搞定", area: swm)
        let pwi = try store.createProject("更新 PWI", area: research)
        for n in 1...7 { _ = try store.create(title: "PWI \(n)", notes: "", in: .project(pwi), after: nil) }
        let video = try store.create(title: "Things：GTD", notes: "", in: .area(swm), after: nil)
        let zh = try store.create(title: "Things：搞定 视频", notes: "", in: .area(swm), after: video)
        let productive = try store.create(title: "截止时间才是第一生产力", notes: "", in: .project(things), after: nil)
        let tax = try store.create(title: "交税", notes: "", in: .anytime, after: nil)
        let review = try store.create(title: "年度复盘", notes: "", in: .anytime, after: tax)
        _ = try store.create(title: "没有截止日的不在这里", notes: "", in: .anytime, after: review)
        try store.addChecklist(to: video, titles: (1...13).map { "第 \($0) 段" }, after: nil)
        try store.addChecklist(to: zh, titles: (1...13).map { "第 \($0) 段" }, after: nil)
        let tag = try store.createTag("Video", on: [video, zh])
        _ = try store.createTag("Podcast", on: [review])
        _ = tag
        try store.setWhen([video, zh, productive], .on(today, evening: false))
        try store.setDeadline([tax], today.adding(days: -2))
        try store.setDeadline([video, zh], today)
        try store.setDeadline([productive], today.adding(days: 1))
        try store.setDeadline([review], today.adding(days: 4))
        try store.setDeadline([pwi], LocalDay(year: 2027, month: 4, day: 2))

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 720), display: false)
            main.jumpForTesting(.quickJump(.deadlines))
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let content = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
            var png: Data?
            NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                content.layoutSubtreeIfNeeded()
                let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                content.cacheDisplay(in: content.bounds, to: rep)
                png = rep.representation(using: .png, properties: [:])
            }
            let out = "\(dir)/errand-deadlines-\(name).png"
            try XCTUnwrap(png).write(to: URL(fileURLWithPath: out))
            window.close()
        }
    }
}
