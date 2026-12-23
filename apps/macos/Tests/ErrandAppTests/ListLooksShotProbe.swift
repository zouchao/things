// 截图探针（不是测试）：设置 DAYBOOK_LISTLOOKS_SHOTS=<目录> 才跑。L3：
// 1. 某天：某天的项目是虚线饼，领域标题绿色立方体，活动项目里的某天任务在「隐藏活动项目里的项」下面（someday-dashed-mac-dark.png）；
// 2. 侧边栏的项目截止日：红色「今天」、灰色「还剩 4 天」、灰色日期（sidebar-deadlines-mac.png）；
// 3. 分组的今天：立方体 / 饼 + 粗体名字，没有 ›，组与组之间的空大（today-grouped-mac.png），含今晚；
// 4. 项目：以后的项在现在的项下面，「隐藏以后的项」在它们前面，最后「隐藏已归档的项」和已归档的任务（project-completed-mac-dark.png）；
// 5. 移动菜单：领域里现在的项目都在，以后的折在「显示另外 N 个以后的项目」后面，展开后某天的项目是虚线饼；
// 6. 已完成的项目：打勾的任务直接列出，没有「显示已归档的项」（L2 + L3）。
// 浅色、深色各一张。窗口放在后面（orderBack），不抢前台。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class ListLooksShotProbe: XCTestCase {
    func testCaptureListLooks() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_LISTLOOKS_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_LISTLOOKS_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 18)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: today)
            try store.setLogMode(.immediate)
            let notion = try store.create(title: "试一下 Notion Boost 插件", notes: "", in: .anytime, after: nil)
            try store.setWhen([notion], .someday)
            let swm = try store.createArea("SWM")
            let gtd = try store.createProject("Things: GTD", area: swm)
            let gtdzh = try store.createProject("Things: 搞定", area: swm)
            let roam = try store.createProject("RoamCN", area: swm)
            let gtdBook = try store.createProject("Our understanding of GTD", area: swm)
            let logo = try store.createProject("Logo Design", area: swm)
            try store.setDeadline([gtd], today)
            try store.setDeadline([gtdzh], today.adding(days: -1))
            try store.setDeadline([roam], today.adding(days: 4))
            try store.setDeadline([gtdBook], LocalDay(year: 2027, month: 1, day: 16))
            try store.setDeadline([logo], LocalDay(year: 2027, month: 1, day: 31))
            let g1 = try store.create(title: "写大纲", notes: "", in: .project(gtdBook), after: nil)
            _ = try store.create(title: "找例子", notes: "", in: .project(gtdBook), after: g1)
            try store.setStatus([g1], .completed)
            let templates = try store.createArea("Project templates")
            let swim = try store.createProject("游泳", area: templates)
            for t in ["热身", "自由泳 400 米", "拉伸"] { _ = try store.create(title: t, notes: "", in: .project(swim), after: nil) }
            try store.setWhen([swim], .someday)
            let dev = try store.createProject("需求开发模板", area: templates)
            for t in ["写需求", "评审", "开发"] { _ = try store.create(title: t, notes: "", in: .project(dev), after: nil) }
            try store.setWhen([dev], .someday)
            let studying = try store.createArea("Studying")
            let reading = try store.createProject("reading list", area: studying)
            var books: [TaskID] = []
            for t in ["Clean Architecture", "Distributed Computing with Go"] {
                books.append(try store.create(title: t, notes: "", in: .project(reading), after: books.last))
            }
            try store.setWhen(books, .someday)
            // 今天：散项、领域、项目，今晚也有一组。
            let business = try store.createArea("Business")
            let yt = try store.createProject("YT 131: How I Use Things 3", area: business)
            _ = try store.create(title: "Call mom back", notes: "", in: .today, after: nil)
            let thumb = try store.create(title: "Take thumbnail photos in the studio", notes: "", in: .area(business), after: nil)
            let record = try store.create(title: "Record", notes: "", in: .project(yt), after: nil)
            let edit = try store.create(title: "Edit the video", notes: "", in: .project(yt), after: record)
            let done = try store.create(title: "Write the script", notes: "", in: .project(yt), after: edit)
            let later = try store.create(title: "Publish", notes: "", in: .project(yt), after: done)
            let idea = try store.create(title: "Shorts version", notes: "", in: .project(yt), after: later)
            try store.setWhen([thumb, record], .on(today, evening: false))
            try store.setWhen([edit], .on(today, evening: true))
            try store.setWhen([later], .on(today.adding(days: 5), evening: false))
            try store.setWhen([idea], .someday)
            try store.setStatus([done], .completed)
            try store.setGroupToday(true)

            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            NSApp.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 700), display: true)
            window.orderBack(nil)

            func shot(_ step: String, overlay: NSView? = nil) throws {
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
                view.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let base = NSImage(size: view.bounds.size)
                base.addRepresentation(rep)
                var overlays: [(NSImage, NSRect)] = []
                if let overlay, let w = overlay.window, let sub = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) {
                    overlay.cacheDisplay(in: overlay.bounds, to: sub)
                    let image = NSImage(size: overlay.bounds.size)
                    image.addRepresentation(sub)
                    let onScreen = w.convertToScreen(overlay.convert(overlay.bounds, to: nil))
                    overlays.append((image, NSRect(x: onScreen.minX - window.frame.minX, y: onScreen.minY - window.frame.minY,
                                                   width: onScreen.width, height: onScreen.height)))
                }
                let out = NSImage(size: view.bounds.size, flipped: false) { rect in
                    base.draw(in: rect)
                    for (image, frame) in overlays { image.draw(in: frame) }
                    return true
                }
                let tiff = try XCTUnwrap(out.tiffRepresentation)
                let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: "\(dir)/daybook-listlooks-\(step)-\(name).png"))
            }

            main.show(.someday)
            try shot("1-someday")
            main.show(.project(roam))
            try shot("2-sidebar-deadlines")
            main.show(.today)
            try shot("3-today-grouped")
            main.show(.project(yt))
            if let row = main.list.modelForTesting.rows.first(where: { $0.toggle == .logged }) { main.list.toggle(row) }
            try shot("4-project-later-logged")
            main.show(.today)
            main.list.selectIDs([thumb])
            main.handler.perform("todo.move")
            main.moveMenuForTesting?.clickRow(titled: L10n.format("list.show_later_projects", 2))
            try shot("5-move-later", overlay: main.moveMenuForTesting?.view)
            // 已完成的项目（L2 + L3，project-completed-mac-dark.png）：已归档的任务直接打勾列出，没有开关。
            try store.setStatus([later, idea, record, edit], .completed)
            try store.setStatus([yt], .completed)
            try store.archiveCompleted()
            main.show(.project(yt))
            try shot("6-project-closed")
            window.close()
        }
    }
}
