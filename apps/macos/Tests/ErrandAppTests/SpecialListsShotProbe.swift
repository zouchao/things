// 截图探针（不是测试）：设置 ERRAND_SPECIAL_SHOTS=<目录> 才跑。N34，浅色、深色各一张：
// tomorrow：「明天」页；datepage-1-quickfind、2-page：输入日期，打开那一天；notespage：「笔记」页；
// loggedprojects：「已归档项目」按月分组；logbook-months：日志的今天、昨天、各月（N34c）；
// logbook-project：项目页最后已归档的项；
// specialicons-1-quickfind、2-goto：Quick Find 和 显示 › 前往 里的图标；3-titles：每个列表标题里的图标。
// 在和 Errand.app 外观一样的宿主里拍（AppLookHost）；窗口放在最后面（orderBack），不抢前台。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class SpecialListsShotProbe: XCTestCase {
    private let zh = Localizer(languages: ["zh-Hans"])
    private let d = LocalDay(year: 2026, month: 12, day: 28)

    func testCaptureSpecialLists() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_SPECIAL_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_SPECIAL_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.SpecialListsShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        L10n.current = zh
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApplication.shared.appearance = NSAppearance(named: appearance)
            func out(_ step: String) -> String { "\(dir)/errand-\(step)-\(name).png" }
            let store = try library()
            let main = MainWindowController(store: store, localizer: zh,
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.setFrame(NSRect(x: 120, y: 160, width: 860, height: 620), display: true)
            window.orderBack(nil)

            for (view, step) in [(ViewID.tomorrow, "tomorrow"), (.day(LocalDay(year: 2027, month: 1, day: 1)), "datepage-2-page"),
                                 (.notes, "notespage"), (.loggedProjects, "loggedprojects"), (.logbook, "logbook-months")] {
                main.show(view)
                pause(0.6)
                try shoot(window.windowNumber, to: out(step))
            }

            main.show(.project(try XCTUnwrap(try store.sidebar().projects.first { $0.title == "罗马度假" }?.id)))
            if let toggle = main.list.modelForApp.rows.first(where: { $0.toggle == .logged }) { main.list.toggle(toggle) }
            pause(0.6)
            try shoot(window.windowNumber, to: out("logbook-project"))

            main.show(.today)
            for (text, step) in [("周五", "datepage-1-quickfind"), (nil, "specialicons-1-quickfind")] as [(String?, String)] {
                let before = Set(NSApp.windows.map(ObjectIdentifier.init))
                main.openQuickFind(typing: text)
                pause(0.5)
                let panel = try XCTUnwrap(NSApp.windows.first { $0.isVisible && !before.contains(ObjectIdentifier($0)) }
                    ?? window.childWindows?.last)
                if text == nil { main.quickFind.moveSelection(by: 13); pause(0.3) } // 滚到平时不在侧边栏里的那几个
                try shoot(panel.windowNumber, to: out(step))
                main.quickFind.close()
                panel.orderOut(nil)
            }

            try captureGoTo(in: window, to: out("specialicons-2-goto"))
            try titles(appearance, to: out("specialicons-3-titles"))
            window.close()
            pause(0.3)
        }
        NSApp.appearance = nil
    }

    private func library() throws -> CoreTaskStore {
        let store = try CoreTaskStore.inMemory(today: d)
        let family = try store.createArea("家庭")
        let work = try store.createArea("工作")
        // 已归档的项目：今年几个月各有几个，还有去年的。
        for (title, area, day) in [("整理相册", family, LocalDay(year: 2025, month: 11, day: 8)), ("年终总结", work, LocalDay(year: 2025, month: 12, day: 31)),
                                   ("辅导代数", family, LocalDay(year: 2026, month: 4, day: 1)), ("改版注册页", work, LocalDay(year: 2026, month: 6, day: 16)),
                                   ("教程视频", work, LocalDay(year: 2026, month: 8, day: 13)), ("挪威之旅", family, LocalDay(year: 2026, month: 8, day: 20))] {
            try store.setToday(day)
            let id = try store.createProject(title, area: area)
            try store.setStatus([id], .completed)
            if title == "辅导代数" { _ = try store.createTag("小山", on: [id]) }
        }
        // 日志里的任务：昨天、这个月、十月、去年的，有标签、备注、取消的。
        try store.setToday(LocalDay(year: 2026, month: 4, day: 2))
        let rome = try store.createProject("罗马度假", area: family)
        for (title, notes, place, status, day) in [
            ("续签护照", "", ViewID.project(rome), TaskStatus.completed, LocalDay(year: 2026, month: 10, day: 9)),
            ("比较旅行保险", "三家的报价", .project(rome), .completed, LocalDay(year: 2026, month: 12, day: 3)),
            ("报名意大利语课", "", .area(family), .canceled, LocalDay(year: 2026, month: 12, day: 5)),
            ("交物业费", "", .area(family), .completed, d.adding(days: -1)), ("修自行车", "", .anytime, .completed, d.adding(days: -1)),
        ] {
            try store.setToday(day)
            let id = try store.create(title: title, notes: notes, in: place, after: nil)
            try store.setStatus([id], status)
        }
        try store.setToday(d)
        try store.notify(.launch)
        try store.setLogMode(.immediate)
        let milk = try store.create(title: "买牛奶", notes: "", in: .anytime, after: nil)
        _ = try store.createTag("超市", on: [milk])
        try store.setStatus([milk], .completed)
        let launch = try store.createProject("发布 2.0", area: work)
        let tomorrow = ViewID.tomorrow, day = ViewID.day(LocalDay(year: 2027, month: 1, day: 1))
        func todo(_ title: String, _ place: ViewID, on view: ViewID) throws -> TaskID {
            let id = try store.create(title: title, notes: "", in: place, after: nil)
            try store.setWhen([id], .on(view.day(today: d)!, evening: false))
            return id
        }
        let tickets = try todo("取火车票", .project(rome), on: tomorrow)
        let review = try todo("过一遍发布清单", .project(launch), on: tomorrow)
        let call = try todo("给爸妈打电话", .area(family), on: tomorrow)
        _ = try todo("买打印纸", .anytime, on: tomorrow)
        try store.setDeadline([review], d.adding(days: 3))
        let packing = try store.createNote(title: "护照号码和订单号", notes: "", in: .project(rome), after: nil)
        try store.setWhen([packing], .on(d.adding(days: 1), evening: false))
        let water = try store.create(title: "浇花", notes: "", in: .area(family), after: nil)
        try store.setRepeat(water, RepeatSetting(mode: .schedule, rule: "FREQ=DAILY"))
        _ = try store.createTag("跑腿", on: [tickets])
        _ = try store.createTag("家里", on: [call])
        _ = try todo("新年早餐", .area(family), on: day)
        _ = try todo("写新年计划", .anytime, on: day)
        _ = try todo("飞罗马", .project(rome), on: day)
        _ = try store.createNote(title: "读书笔记的模板", notes: "", in: .anytime, after: nil)
        _ = try store.createNote(title: "Wi-Fi 密码", notes: "", in: .area(family), after: nil)
        let food = try store.createNote(title: "想吃的餐馆", notes: "", in: .project(rome), after: nil)
        try store.setWhen([food], .someday)
        _ = try store.createNote(title: "会议记录：定价", notes: "", in: .project(launch), after: nil)
        return store
    }

    private func pause(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// 「前往」子菜单直接弹出来拍（它在菜单栏里的样子要激活应用才看得到）。
    private func captureGoTo(in window: NSWindow, to path: String) throws {
        let bar = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: zh)
            .buildMainMenu(appName: "Errand", listIcon: AppCommandHandler.icon(for:))
        let view = try XCTUnwrap(bar.items.compactMap(\.submenu).first { $0.title == "显示" })
        let menu = try XCTUnwrap(view.items.first { $0.title == "前往" }?.submenu)
        menu.autoenablesItems = false // 没有路由时系统会都置灰
        let number = window.windowNumber
        nonisolated(unsafe) let box = Box(menu)
        let shot = Timer(timeInterval: 0.6, repeats: false) { _ in
            box.shot = Result { try Self.capture(number, to: path) }
            MainActor.assumeIsolated { box.menu.cancelTracking() }
        }
        RunLoop.main.add(shot, forMode: .common)
        menu.popUp(positioning: nil, at: NSPoint(x: 260, y: 560), in: window.contentView!)
        try XCTUnwrap(box.shot, "the menu closed too early").get()
    }

    private final class Box: @unchecked Sendable {
        let menu: NSMenu
        var shot: Result<Void, any Error>?
        init(_ menu: NSMenu) { self.menu = menu }
    }

    /// 真的标题视图叠成一张图：每个列表的图标和名字。
    private func titles(_ appearance: NSAppearance.Name, to path: String) throws {
        let views: [ViewID] = [.upcoming, .tomorrow, .day(LocalDay(year: 2027, month: 1, day: 1)), .deadlines, .repeating,
                               .allProjects, .loggedProjects, .notes]
        let stack = NSStackView(views: views.map { view in
            let title = ListTitleView()
            title.update(view: view, title: RowFormat.listTitle(view, today: d, in: zh), progress: nil)
            title.widthAnchor.constraint(equalToConstant: 320).isActive = true
            title.heightAnchor.constraint(equalToConstant: 48).isActive = true
            return title
        })
        stack.orientation = .vertical
        stack.spacing = 0
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 320, height: 48 * CGFloat(views.count)),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = Theme.bg
        window.contentView = stack
        window.orderBack(nil)
        pause(0.3)
        try shoot(window.windowNumber, to: path)
        window.close()
    }

    private func shoot(_ number: Int, to path: String) throws { try Self.capture(number, to: path) }

    private nonisolated static func capture(_ number: Int, to path: String) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-l", "\(number)", path]
        try task.run()
        task.waitUntilExit()
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), path)
    }
}
