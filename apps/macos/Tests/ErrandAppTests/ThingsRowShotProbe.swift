// 截图探针（不是测试）：设置 DAYBOOK_ROW_SHOTS=<目录> 才跑。种一份和 Things 截图差不多的数据
// （项目、领域、标签、截止日、带网址的备注、一项已勾的清单），在真实窗口里截：
// - 今天列表（项目名在第二行、今晚分组、截止日红旗）；
// - 随时列表（⭐ 🌙 标签胶囊）；
// - 展开的卡片（日期各一行、清单的圆在备注文字下面、备注里的链接）。
// 浅色、深色各一张，用 screencapture -l 截窗口。平时跳过。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class ThingsRowShotProbe: XCTestCase {
    func testCaptureListsAndCard() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_ROW_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_ROW_SHOTS=<dir>")
        let today = LocalDay(year: 2026, month: 12, day: 18)
        let store = try CoreTaskStore.inMemory(today: today)
        let family = try store.createArea("家庭")
        let rome = try store.createProject("罗马度假", area: family)
        let work = try store.createArea("工作")
        let julia = try store.createProject("带新同事 Julia", area: work)
        let errand = try store.createTag("跑腿")
        let phone = try store.createTag("电话")

        let haircut = try store.create(title: "理发", notes: "", in: .anytime, after: nil)
        try store.editTags([haircut], add: [errand], remove: [])
        let guide = try store.create(title: "借 Emma 的旅行指南", notes: "", in: .project(rome), after: nil)
        let colosseum = try store.create(title: "参观斗兽场", notes: "提前在官网订票", in: .project(rome), after: guide)
        let report = try store.create(title: "完成报销单", notes: "", in: .area(work), after: nil)
        try store.setDeadline([report], today)
        let lunch = try store.create(title: "组织团队午餐", notes: "", in: .project(julia), after: nil)
        let karaoke = try store.create(title: "问 Greg 卡拉 OK 的地方", notes: "", in: .project(julia), after: lunch)
        try store.editTags([karaoke], add: [phone], remove: [])
        let bag = try store.create(title: "给 Olivia 收拾郊游的书包", notes: "", in: .area(family), after: nil)
        try store.addChecklist(to: bag, titles: ["水壶", "帽子"], after: nil)
        let kinder = try store.create(title: "通知幼儿园假期日期", notes: "邮件 info@kindergarten.com，或看 https://kindergarten.example.com/holidays",
                                      in: .inbox, after: nil)
        try store.addChecklist(to: kinder, titles: ["确认日期", "写邮件", "抄送 Emma"], after: nil)
        try store.toggleChecklist(try store.checklist(of: kinder)[0].id)
        try store.setWhen([kinder], .on(LocalDay(year: 2026, month: 12, day: 22), evening: false))
        try store.setReminder([kinder], time: "19:00")
        try store.setDeadline([kinder], LocalDay(year: 2026, month: 12, day: 25))
        try store.setWhen([guide, report, lunch], .on(today, evening: false))
        try store.setWhen([bag], .on(today, evening: true))
        _ = colosseum

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for shot in ["list-today", "list-anytime", "card"] {
                let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                                dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
                let window = try XCTUnwrap(main.window)
                window.appearance = NSAppearance(named: appearance)
                window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 600), display: true)
                window.orderFront(nil)
                switch shot {
                case "list-today": main.show(.today)
                case "list-anytime": main.show(.anytime)
                default:
                    main.show(.upcoming)
                    main.list.expandCard(kinder)
                }
                RunLoop.main.run(until: Date().addingTimeInterval(1.0))
                let out = "\(dir)/daybook-\(shot)-\(name).png"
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
