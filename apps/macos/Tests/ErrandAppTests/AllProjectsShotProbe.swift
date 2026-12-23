// 截图探针（不是测试）：设置 DAYBOOK_ALLPROJECTS_SHOTS=<目录> 才跑。种一份和 Things 的 all-projects-mac.jpg 差不多的数据：
// 不在领域里的项目、领域「家庭」「工作」「爱好」和它们的项目（有进度、有备注、以后的、某天的）、一个已完成的项目。
// 截「所有项目」和随时（彩色分组标题），浅色、深色各一张。窗口放在最后面（orderBack），不抢前台。平时跳过。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class AllProjectsShotProbe: XCTestCase {
    func testCaptureAllProjects() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_ALLPROJECTS_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_ALLPROJECTS_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 18)
        let store = try CoreTaskStore.inMemory(today: today)
        /// 建一个项目：total 项任务，其中 done 项完成。
        func project(_ title: String, area: String?, total: Int, done: Int, notes: String = "") throws -> String {
            let p = try store.createProject(title, area: area)
            var last: TaskID?
            var ids: [TaskID] = []
            for n in 0..<total {
                last = try store.create(title: "\(title) \(n + 1)", notes: "", in: .project(p), after: last)
                ids.append(last!)
            }
            if done > 0 { try store.setStatus(Array(ids.prefix(done)), .completed) }
            if !notes.isEmpty { try store.edit(p, title: nil, notes: notes) }
            return p
        }
        _ = try project("整理书房", area: nil, total: 5, done: 1)
        let family = try store.createArea("家庭")
        let work = try store.createArea("工作")
        let hobbies = try store.createArea("爱好")
        _ = try project("罗马度假", area: family, total: 30, done: 9, notes: "六月去罗马看 Antonia 和 Paolo")
        _ = try project("买自行车", area: family, total: 5, done: 2)
        _ = try project("给 Eve 办派对", area: family, total: 16, done: 2, notes: "惊喜派对")
        for (title, area) in [("相册", family), ("建树屋", family), ("新笔记本电脑", work), ("写小说", hobbies)] {
            let p = try project(title, area: area, total: 3, done: 0)
            try store.setWhen([p], .someday)
        }
        _ = try project("准备演讲", area: work, total: 16, done: 4, notes: "三个要点")
        _ = try project("带新同事 Julia", area: work, total: 14, done: 4, notes: "第一周")
        _ = try project("写用户手册", area: work, total: 21, done: 0, notes: "先列目录")
        _ = try project("订团队 T 恤", area: work, total: 6, done: 2, notes: "尺码表")
        _ = try project("学意大利语", area: hobbies, total: 10, done: 3)
        _ = try project("跑马拉松", area: hobbies, total: 12, done: 3, notes: "训练计划")
        let old = try project("搬家", area: family, total: 4, done: 4)
        try store.setStatus([old], .completed)
        _ = try store.create(title: "叫水管工", notes: "", in: .area(family), after: nil)

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for (shot, view) in [("allprojects-list", ViewID.allProjects), ("allprojects-anytime", .anytime)] {
                let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                                dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
                let window = try XCTUnwrap(main.window)
                window.appearance = NSAppearance(named: appearance)
                window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 820), display: true)
                window.orderBack(nil)
                main.show(view)
                RunLoop.main.run(until: Date().addingTimeInterval(1.0))
                let out = "\(dir)/daybook-\(shot)-\(name).png"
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
        }
    }
}
