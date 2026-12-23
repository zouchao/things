// 截图探针（不是测试）：设置 DAYBOOK_REMINDER_SHOTS=<目录> 才跑。K2，浅色、深色各一张，对照 Things：
// 1-hover：今天列表里鼠标停在一行上，复选框左边灰色的小日历（用户的截图）；-project、-slim：项目列表、收起侧边栏；
// 2-time：⇧⌘A 打开 Jump Start 的「添加提醒」那一步，输入「3pm」：今天、明天、后天，右边一列是日期；
// 3-footer：已有提醒的项再打开 Jump Start，最下面是「提醒 15:00」和「清除」。
// 和 DatesShotProbe 一样用 cacheDisplay 画窗口内容，子窗口按屏幕位置另外画上去。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class ReminderShotProbe: XCTestCase {
    private func capture(_ window: NSWindow, to path: String) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        let panels = NSApp.windows.filter { $0 !== window && $0.isVisible && $0.frame.intersects(window.frame) }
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

    func testCaptureReminders() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_REMINDER_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_REMINDER_SHOTS=<dir>")
        let today = LocalDay(year: 2026, month: 12, day: 18)
        L10n.current = Localizer(languages: ["zh-Hans"])
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: today)
            let home = try store.createArea("家庭")
            let trip = try store.createProject("罗马度假", area: home)
            let a = try store.create(title: "借 Emma 的旅行指南", notes: "", in: .project(trip), after: nil)
            try store.setWhen([a], .on(today, evening: false))
            let b = try store.create(title: "完成报销单", notes: "", in: .today, after: nil)
            let c = try store.create(title: "组织团队午餐", notes: "", in: .today, after: b)
            try store.setReminder([c], time: "15:00")
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            NSApp.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
            window.orderFront(nil)
            main.show(.today)
            window.layoutIfNeeded()
            main.list.cellView(b)?.setHovered(true)
            try capture(window, to: "\(dir)/daybook-reminder-1-hover-\(name).png")
            main.list.cellView(b)?.setHovered(false)
            // 项目列表和收起的侧边栏：日历同样不贴着内容区的边。
            main.show(.project(trip))
            window.layoutIfNeeded()
            main.list.cellView(a)?.setHovered(true)
            try capture(window, to: "\(dir)/daybook-reminder-1-hover-project-\(name).png")
            main.list.cellView(a)?.setHovered(false)
            main.toggleSidebar()
            main.show(.today)
            window.layoutIfNeeded()
            main.list.cellView(b)?.setHovered(true)
            try capture(window, to: "\(dir)/daybook-reminder-1-hover-slim-\(name).png")
            main.list.cellView(b)?.setHovered(false)
            main.toggleSidebar()
            main.show(.today)
            window.layoutIfNeeded()

            main.list.selectIDs([b])
            main.handler.perform("reminder.set")
            (main.popoverControllerForTesting as? DatePickerController)?.typeForTesting("3pm")
            try capture(window, to: "\(dir)/daybook-reminder-2-time-\(name).png")
            if let picker = main.popoverControllerForTesting as? DatePickerController {
                _ = picker.perform(#selector(NSResponder.cancelOperation(_:)))
            }

            main.list.selectIDs([c])
            main.handler.perform("when.jump_start")
            try capture(window, to: "\(dir)/daybook-reminder-3-footer-\(name).png")
            if let picker = main.popoverControllerForTesting as? DatePickerController {
                _ = picker.perform(#selector(NSResponder.cancelOperation(_:)))
            }
            window.close()
        }
        NSApp.appearance = nil
    }
}
