// 截图探针（不是测试）：设置 DAYBOOK_ICON_SHOTS=<目录> 才跑。I1：彩色列表图标。
// 和 Things 的 list-today.jpg / list-upcoming.jpg / list-anytime-tag-filter.jpg 对照：侧边栏一列彩色图标，
// 列表顶上是大图标 + 列表名；另外一张是移动弹窗的行。浅色、深色各一张。平时跳过。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList
@testable import DaybookSidebar

@MainActor
final class ListIconsShotProbe: XCTestCase {
    func testCaptureIcons() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_ICON_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_ICON_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 18)
        let store = try CoreTaskStore.inMemory(today: today)
        let family = try store.createArea("家庭")
        let rome = try store.createProject("罗马度假", area: family)
        let party = try store.createProject("给 Eve 办派对", area: family)
        let work = try store.createArea("工作")
        let talk = try store.createProject("准备演示", area: work)
        var after: TaskID?
        for title in ["借 Emma 的旅行指南", "订机票", "订酒店"] { after = try store.create(title: title, notes: "", in: .project(rome), after: after) }
        try store.setStatus([after!], .completed)
        after = nil
        for title in ["理发", "取干洗的衣服"] { after = try store.create(title: title, notes: "", in: .anytime, after: after) }
        after = nil
        for title in ["完成报销单", "确认周五的电话会", "组织团队午餐"] {
            after = try store.create(title: title, notes: "", in: .today, after: after)
        }
        for title in ["回复 Greg", "订餐厅"] { _ = try store.create(title: title, notes: "", in: .inbox, after: nil) }
        _ = party

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for (shot, view) in [("today", ViewID.today), ("upcoming", .upcoming), ("anytime", .anytime),
                                 ("area", .area(family)), ("project", .project(rome))] {
                let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                                dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
                let window = try XCTUnwrap(main.window)
                window.appearance = NSAppearance(named: appearance)
                window.setFrame(NSRect(x: 120, y: 120, width: 820, height: 560), display: true)
                window.orderFront(nil)
                main.show(view)
                RunLoop.main.run(until: Date().addingTimeInterval(0.8))
                try capture(window, "\(dir)/daybook-icons-\(shot)-\(name).png")
                window.close()
            }
            // 移动弹窗的行：直接把内容放进一个小窗口
            let move = QuickMoveController(snapshot: try store.sidebar(), ids: ["x"]) { _, _ in }
            let panel = NSWindow(contentRect: NSRect(x: 160, y: 160, width: 260, height: 300), styleMask: [.titled],
                                 backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.appearance = NSAppearance(named: appearance)
            panel.contentViewController = move
            panel.setContentSize(NSSize(width: 260, height: 300))
            panel.orderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            try capture(panel, "\(dir)/daybook-icons-move-\(name).png")
            panel.close()
        }
    }

    private func capture(_ window: NSWindow, _ out: String) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", out]
        try task.run()
        task.waitUntilExit()
        XCTAssertTrue(FileManager.default.fileExists(atPath: out), out)
    }
}
