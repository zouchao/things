// 截图探针（不是测试）：设置 ERRAND_PROJECTHEADER_SHOTS=<目录> 才跑。N15，照用户的 Things 截图（project-header-mac-user.png）：
// 项目「Things：搞定」今天开始、今天截止、打了「视频」标签，有备注；另一个项目什么都没有，只有灰色的「备注」。浅色、深色各一张。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ProjectHeaderShotProbe: XCTestCase {
    private func image(of view: NSView) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func testCaptureProjectHeader() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_PROJECTHEADER_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_PROJECTHEADER_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 23)
        let store = try CoreTaskStore.inMemory(today: today)
        let swm = try store.createArea("SWM")
        let filled = try store.createProject("Things：搞定", area: swm, when: .on(today, evening: false))
        try store.setDeadline([filled], today)
        let video = try store.createTag("视频")
        try store.editTags([filled], add: [video], remove: [])
        let things = try store.createHeading("Things？", in: filled)
        var last: TaskID?
        for title in ["苹果生态", "贵", "没有团队功能", "没有中文版"] {
            last = try store.create(title: title, notes: "", in: .heading(things), after: last)
        }
        let empty = try store.createProject("Logo 设计", area: swm, when: .anytime)
        for title in ["收集参考", "画草图", "定稿"] { _ = try store.create(title: title, notes: "", in: .project(empty), after: nil) }
        for (shot, project) in [("filled", filled), ("empty", empty)] {
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                                dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                defaults: scratchDefaults(), frameAutosaveName: nil)
                let window = try XCTUnwrap(main.window)
                window.appearance = NSAppearance(named: appearance)
                window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
                window.orderBack(nil)
                main.show(.project(project))
                RunLoop.main.run(until: Date().addingTimeInterval(0.8))
                let frame = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
                try XCTUnwrap(image(of: frame).representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: "\(dir)/errand-projectheader-\(shot)-\(name).png"))
                window.close()
            }
        }
    }
}
