// 截图探针（不是测试）：设置 DAYBOOK_NOTES_SHOTS=<目录> 才跑。J2：项目标题下的备注，和展开的卡片里边写边渲染的 Markdown
// （标题、粗体、高亮、任务、代码、链接，语法字符变淡但留着）。浅色、深色各一张，用 cacheDisplay 画窗口内容。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class NotesMarkdownShotProbe: XCTestCase {
    func testCaptureNotes() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_NOTES_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_NOTES_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        let p = try store.createProject("罗马度假")
        try store.edit(p, title: nil, notes: "我们 6 月 14–22 日去，看望 Antonia 和 Paolo。**别忘了**带护照，::晚上去 Trastevere::。")
        let card = """
        ## 行李
        - [x] 护照、*签证*
        - [ ] 充电器
        - [~] ~~雨伞~~
        > 罗马六月很热
        `ROMA-2026` 是订单号，见 [行程单](https://example.com/trip)
        ---
        ```
        "直引号" -- 不变
        ```
        """
        let a = try store.create(title: "收拾行李", notes: card, in: .project(p), after: nil)
        _ = try store.create(title: "订机票", notes: "", in: .project(p), after: a)
        _ = try store.create(title: "订酒店", notes: "https://hotel.example", in: .project(p), after: nil)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 960, height: 720), display: true)
            window.orderFront(nil)
            main.show(.project(p))
            main.list.expandCard(a)
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            (main.list.tableForFocus as? NSTableView)?.reloadData()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
            view.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let out = "\(dir)/daybook-notes-markdown-\(name).png"
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: out))
            window.close()
        }
    }
}
