// 截图探针（不是测试）：设置 DAYBOOK_CARDTAGS_SHOTS=<目录> 才跑。H1：展开一张打了「家」「跑腿」、有截止日的卡片，
// 标签胶囊一行在日期行上面，右下角没有标签图标。浅色、深色各一张，用 cacheDisplay 画窗口内容（锁屏时也画得出来），平时跳过。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class CardTagsShotProbe: XCTestCase {
    func testCaptureACardWithTags() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_CARDTAGS_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_CARDTAGS_SHOTS=<dir>")
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        _ = try store.create(title: "读苏轼传", notes: "", in: .today, after: nil)
        let a = try store.create(title: "买菜", notes: "鸡蛋、西红柿、牛奶", in: .today, after: nil)
        try store.setDeadline([a], LocalDay(year: 2026, month: 12, day: 24))
        try store.editTags([a], add: [try store.createTag("家"), try store.createTag("跑腿")], remove: [])
        _ = try store.create(title: "给妈妈打电话", notes: "", in: .today, after: a)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
            window.orderFront(nil)
            main.show(.today)
            main.list.expandCard(a)
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            // 锁屏时展开动画不跑，行高停在折叠的高度：重载一次，表格直接按模型取行高。
            (main.list.tableForFocus as? NSTableView)?.reloadData()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
            view.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let out = "\(dir)/daybook-card-tags-\(name).png"
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: out))
            window.close()
        }
    }
}
