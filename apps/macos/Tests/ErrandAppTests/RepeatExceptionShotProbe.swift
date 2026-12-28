// 截图探针（不是测试）：设置 ERRAND_REPEATEXCEPTION_SHOTS=<目录> 才跑。N27：把重复任务挪到别的日子。浅色、深色各一张：
// 1-upcoming：计划，还没挪（周会每周一）；2-hover：预测行左边的日历，点开 Jump Start；3-question：询问框；
// 4-exception：选「仅此一次」以后；5-updaterule：选「更新规则」以后。
// 在和 Errand.app 外观一样的宿主里拍（AppLookHost）。窗口放在最后面（orderBack），不抢前台。平时跳过。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class RepeatExceptionShotProbe: XCTestCase {
    func testCaptureRepeatException() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_REPEATEXCEPTION_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_REPEATEXCEPTION_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.RepeatExceptionShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        L10n.current = Localizer(languages: ["zh-Hans"])
        let tue = LocalDay(year: 2026, month: 12, day: 22)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
            let t = try store.create(title: "周会", notes: "", in: .anytime, after: nil)
            try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
            for (title, day) in [("订餐厅", 21), ("买礼物", 22), ("寄包裹", 23)] {
                let id = try store.create(title: title, notes: "", in: .anytime, after: nil)
                try store.setWhen([id], .on(LocalDay(year: 2026, month: 12, day: day), evening: false))
            }
            let main = MainWindowController(store: store, localizer: L10n.current,
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 820, height: 620), display: true)
            window.orderBack(nil)
            main.show(.upcoming)
            let forecast = "\(t)@2026-12-21"
            try shoot(window, "\(dir)/errand-repeatexception-1-upcoming-\(name).png")

            let row = try XCTUnwrap(main.list.modelForTesting.rows.firstIndex { $0.id == forecast })
            let cell = try XCTUnwrap(main.list.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
            cell.setHovered(true)
            try shoot(window, "\(dir)/errand-repeatexception-2-hover-\(name).png")

            main.rescheduleOverride = { question in
                let alert = OrganizeAlerts.reschedule(question, localizer: L10n.current)
                alert.window.appearance = NSAppearance(named: appearance)
                alert.layout()
                do { try self.draw(alert.window, "\(dir)/errand-repeatexception-3-question-\(name).png") } catch { XCTFail("\(error)") }
                return .exception
            }
            main.list.selectIDs([forecast])
            main.handler.perform("when.next_day")
            try shoot(window, "\(dir)/errand-repeatexception-4-exception-\(name).png")

            try store.undo()
            main.rescheduleOverride = { _ in .updateRule }
            main.list.selectIDs([forecast])
            main.handler.perform("when.next_day")
            XCTAssertEqual(main.list.selection, ["\(t)@\(tue)"])
            try shoot(window, "\(dir)/errand-repeatexception-5-updaterule-\(name).png")
            window.close()
        }
    }

    /// 询问框不进模态（那样会跑到最前面），也就不会由系统显示：把它的内容画在窗口底色上。
    private func draw(_ window: NSWindow, _ out: String) throws {
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        defer { window.orderOut(nil) }
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            content.bounds.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        content.cacheDisplay(in: content.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
    }

    private func shoot(_ window: NSWindow, _ out: String) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        try? FileManager.default.removeItem(atPath: out)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", out]
        try task.run()
        task.waitUntilExit()
        // 锁屏时拍不了屏：画进位图。
        if !FileManager.default.fileExists(atPath: out), let content = window.contentView?.superview {
            let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: out), out)
    }
}
