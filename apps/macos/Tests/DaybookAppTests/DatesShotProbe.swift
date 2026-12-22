// 截图探针（不是测试）：设置 DAYBOOK_DATES_SHOTS=<目录> 才跑。J3，浅色、深色各一张，对照 Things：
// 1-project：项目里以后开始的任务，标题前灰色的日期块（sidebar-project-mac.png「Nov 13」）；
// 2-logbook：日志里每行前面的完成日；
// 3-panel：收起的行上 ⌘S，行正下方没有箭头的深色面板，输入「tom」；
// 4-quickentry：快速添加的目标菜单，收件箱下面是「无项目」。
// 用 cacheDisplay 画窗口内容（锁屏时也画得出来），子窗口按屏幕位置另外画上去。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class DatesShotProbe: XCTestCase {
    private func capture(_ window: NSWindow, extra: [NSWindow] = [], to path: String) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        let panels = NSApp.windows.filter { $0 !== window && $0.isVisible && $0.frame.intersects(window.frame) } + extra
        let out = NSImage(size: view.bounds.size, flipped: false) { rect in
            image.draw(in: rect)
            for panel in panels {
                guard let content = panel.contentView?.superview ?? panel.contentView,
                      let sub = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { continue }
                content.cacheDisplay(in: content.bounds, to: sub)
                let s = NSImage(size: content.bounds.size)
                s.addRepresentation(sub)
                s.draw(in: NSRect(origin: NSPoint(x: panel.frame.minX - window.frame.minX, y: panel.frame.minY - window.frame.minY),
                                  size: content.bounds.size))
            }
            return true
        }
        let tiff = try XCTUnwrap(out.tiffRepresentation)
        let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path))
    }

    func testCaptureDates() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_DATES_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_DATES_SHOTS=<dir>")
        let today = LocalDay(year: 2026, month: 12, day: 21)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: today)
            try store.setLogMode(.immediate)
            let work = try store.createArea("工作")
            let p = try store.createProject("准备演示", area: work)
            var last: TaskID?
            var ids: [String: TaskID] = [:]
            for title in ["改开场白", "简化幻灯片", "查季度数据", "打印讲义", "彩排一遍", "确认时间"] {
                let id = try store.create(title: title, notes: "", in: .project(p), after: last)
                ids[title] = id
                last = id
            }
            try store.setWhen([ids["查季度数据"]!], .on(today, evening: false))
            try store.setWhen([ids["打印讲义"]!], .on(LocalDay(year: 2027, month: 1, day: 13), evening: false))
            try store.setWhen([ids["彩排一遍"]!], .on(today.adding(days: 3), evening: false))
            try store.setDeadline([ids["确认时间"]!], today.adding(days: 5))
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            NSApp.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
            window.orderFront(nil)
            main.show(.project(p))
            try capture(window, to: "\(dir)/daybook-dates-1-project-\(name).png")

            for title in ["订会议室", "发邀请"] {
                let id = try store.create(title: title, notes: "", in: .anytime, after: nil)
                try store.setStatus([id], .completed)
            }
            try store.setToday(today.adding(days: 2))
            let late = try store.create(title: "交报告", notes: "", in: .anytime, after: nil)
            try store.setStatus([late], .completed)
            main.show(.logbook)
            try capture(window, to: "\(dir)/daybook-dates-2-logbook-\(name).png")
            try store.setToday(today)

            main.show(.project(p))
            main.list.selectIDs([ids["简化幻灯片"]!])
            main.handler.perform("when.jump_start")
            (main.popoverControllerForTesting as? DatePickerController)?.typeForTesting("tom")
            try capture(window, to: "\(dir)/daybook-dates-3-panel-\(name).png")
            if let picker = main.popoverControllerForTesting as? DatePickerController {
                _ = picker.perform(#selector(NSResponder.cancelOperation(_:)))
            }

            window.close()
            // 快速添加的目标菜单：只画菜单本身（深色，和主窗口的移动菜单同一个）。
            let suite = "shot.quick.\(UUID())"
            let quick = QuickAddCoordinator(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            defaults: UserDefaults(suiteName: suite)!)
            let host = NSWindow(contentRect: NSRect(x: 1200, y: 300, width: 200, height: 60), styleMask: [.borderless],
                                backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            let button = quick.panel.destinationButton
            host.contentView?.addSubview(button)
            host.orderFront(nil)
            quick.chooseDestination(from: button)
            let menu = try XCTUnwrap(quick.destinationMenu?.contentViewController)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let v = menu.view
            if v.bounds.isEmpty { v.setFrameSize(menu.preferredContentSize) }
            v.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(v.bitmapImageRepForCachingDisplay(in: v.bounds))
            v.cacheDisplay(in: v.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: "\(dir)/daybook-dates-4-quickentry-\(name).png"))
            quick.destinationMenu?.close()
            host.close()
            UserDefaults().removePersistentDomain(forName: suite)
        }
        NSApp.appearance = nil
    }
}
