// 截图探针（不是测试）：设置 ERRAND_N7_SHOTS=<目录> 才跑。N7，浅色、深色各一张：
// errand-eveningleave-*：立即移入日志时勾上今晚的最后一项，等的这一会儿「今晚」标题还在它上面（以前标题先没了）。
// 用 cacheDisplay 画窗口内容，不把窗口放到前面。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class EveningLeaveShotProbe: XCTestCase {
    func testCaptureEveningLeave() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_N7_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_N7_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 21)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: today)
            try store.setLogMode(.immediate)
            var last: TaskID?
            for title in ["买菜", "给植物浇水", "回复 Emma 的邮件"] {
                last = try store.create(title: title, notes: "", in: .today, after: last)
            }
            let night = try store.create(title: "给妈妈打电话", notes: "", in: .today, after: last)
            try store.setWhen([night], .on(today, evening: true))
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            NSApp.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
            main.show(.today)
            main.list.logDelay = .seconds(60)
            main.list.toggleStatus([night], cancel: false)
            let ids = main.list.rowIDsForTesting
            XCTAssertEqual(ids.suffix(2), ["header:evening", night], "the header is still above the ticked to-do")

            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
            view.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: "\(dir)/errand-eveningleave-\(name).png"))
            window.close()
        }
        NSApp.appearance = nil
    }
}
