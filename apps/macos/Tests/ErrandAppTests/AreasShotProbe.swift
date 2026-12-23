// 截图探针（不是测试）：设置 DAYBOOK_AREAS_SHOTS=<目录> 才跑。K4：
// 1. 分组的今天（today-grouped-ios.jpg）：不属于列表的任务在最前面，每个领域、项目一个标题（立方体 / 饼 + 粗体名字 + ›、下面一条线）；
//    领域是绿色立方体、项目是蓝色的真实进度饼（K3 的内容区颜色）；
// 2. 打了标签的领域：标题旁灰色的标签名，今天按这个继承来的标签筛选。
// 浅色、深色各一张。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class AreasShotProbe: XCTestCase {
    private func image(of view: NSView) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func testCaptureAreas() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_AREAS_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_AREAS_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 22)
        let store = try CoreTaskStore.inMemory(today: today)
        let parenting = try store.createArea("育儿")
        let household = try store.createArea("家务")
        let club = try store.createArea("摄影社")
        let show = try store.createProject("学生展览", area: club)
        let tag = try store.createTag("社团")
        _ = try store.create(title: "给妈妈回电话", notes: "", in: .today, after: nil)
        var ids: [TaskID] = []
        for (title, list) in [("签春游同意书", ViewID.area(parenting)), ("准备生日聚会", .area(parenting)),
                              ("看家庭预算", .area(household)), ("报税", .area(household)),
                              ("订展厅走廊", .area(club)), ("写照片说明", .project(show)), ("借展板", .project(show))] {
            ids.append(try store.create(title: title, notes: "", in: list, after: nil))
        }
        try store.setWhen(ids, .on(today, evening: false))
        // 项目里已经完成一项：标题上是真实进度的蓝饼（K3）。
        let picked = try store.create(title: "选照片", notes: "", in: .project(show), after: nil)
        try store.setStatus([picked], .completed)
        let night = try store.create(title: "洗照片", notes: "", in: .project(show), after: nil)
        try store.setWhen([night], .on(today, evening: true))
        try store.editTags([club], add: [tag], remove: [])
        try store.setGroupToday(true)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 860, height: 720), display: true)
            window.orderBack(nil)
            main.show(.today)
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let frame = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
            try XCTUnwrap(image(of: frame).representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: "\(dir)/daybook-areas-1-today-grouped-\(name).png"))
            main.show(.area(club))
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            try XCTUnwrap(image(of: frame).representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: "\(dir)/daybook-areas-2-area-tags-\(name).png"))
            main.show(.today)
            main.list.setTagFilter(tag)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            try XCTUnwrap(image(of: frame).representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: "\(dir)/daybook-areas-3-today-filtered-\(name).png"))
            window.close()
        }
    }
}
