// 截图探针（不是测试）：设置 DAYBOOK_GROUP_SHOTS=<目录> 才跑。种一份和 Things 截图差不多的数据
// （list-anytime.jpg、list-upcoming.jpg）：散项、领域「家庭」和它的项目、超过三项的项目（折起来，
// 显示另外 N 项）、领域「工作」；计划里明天两项、后天几项、下个月一项（没有任务的日子不显示，G2）。
// 随时、计划，浅色、深色各一张，用 screencapture -l 截窗口（锁屏时改为离屏绘制）。平时跳过。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class GroupShotProbe: XCTestCase {
    func testCaptureGroupedAnytimeAndUpcoming() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_GROUP_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_GROUP_SHOTS=<dir>")
        let today = LocalDay(year: 2026, month: 12, day: 18)
        let store = try CoreTaskStore.inMemory(today: today)
        let family = try store.createArea("家庭")
        let rome = try store.createProject("罗马度假", area: family)
        let party = try store.createProject("给 Eve 办派对", area: family)
        let work = try store.createArea("工作")
        let errand = try store.createTag("跑腿")
        let phone = try store.createTag("电话")
        let office = try store.createTag("办公室")

        let haircut = try store.create(title: "理发", notes: "", in: .anytime, after: nil)
        try store.editTags([haircut], add: [errand], remove: [])
        let bag = try store.create(title: "给 Olivia 收拾郊游的书包", notes: "", in: .area(family), after: nil)
        try store.addChecklist(to: bag, titles: ["水壶", "帽子"], after: nil)
        try store.setWhen([bag], .on(today, evening: true))
        _ = try store.create(title: "叫水管工", notes: "厨房水龙头漏水", in: .area(family), after: bag)
        var last: TaskID?
        for (title, notes) in [("参观斗兽场", "提前订票"), ("借 Emma 的旅行指南", ""), ("订机票", "比较两家航司"),
                               ("订酒店", ""), ("学几句意大利语", ""), ("办国际驾照", "")] {
            last = try store.create(title: title, notes: notes, in: .project(rome), after: last)
            if title == "借 Emma 的旅行指南" { try store.setWhen([last!], .on(today, evening: false)) }
        }
        let karaoke = try store.create(title: "问 Greg 卡拉 OK 的地方", notes: "", in: .project(party), after: nil)
        try store.editTags([karaoke], add: [phone], remove: [])
        _ = try store.create(title: "整理报销单", notes: "", in: .area(work), after: nil)

        // 计划：明天两项、后天四项（一个重复）、下个月一项。
        let restaurants = try store.create(title: "看看餐厅", notes: "", in: .project(party), after: karaoke)
        let proposal = try store.create(title: "重新提交设计方案", notes: "", in: .area(work), after: nil)
        try store.setWhen([restaurants, proposal], .on(today.adding(days: 1), evening: false))
        let supplies = try store.create(title: "订办公用品", notes: "纸、笔", in: .area(work), after: proposal)
        try store.editTags([supplies], add: [office], remove: [])
        let gift = try store.create(title: "给 Eve 买礼物", notes: "", in: .project(party), after: restaurants)
        let hike = try store.create(title: "计划周末徒步", notes: "", in: .area(family), after: nil)
        try store.setWhen([supplies, gift, hike], .on(today.adding(days: 2), evening: false))
        let trip = try store.create(title: "续签护照", notes: "", in: .area(family), after: hike)
        try store.setWhen([trip], .on(LocalDay(year: 2027, month: 1, day: 12), evening: false))

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for (shot, view) in [("anytime-grouped", ViewID.anytime), ("upcoming", .upcoming)] {
                let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                                dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
                let window = try XCTUnwrap(main.window)
                window.appearance = NSAppearance(named: appearance)
                window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 760), display: true)
                window.orderFront(nil)
                main.show(view)
                RunLoop.main.run(until: Date().addingTimeInterval(1.0))
                let out = "\(dir)/daybook-\(shot)-\(name).png"
                try? FileManager.default.removeItem(atPath: out)
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                task.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", out]
                try task.run()
                task.waitUntilExit()
                // 锁屏时 screencapture 截不到窗口：退回到把窗口内容画进位图（没有窗口阴影和标题栏圆角）。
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
    }
}
