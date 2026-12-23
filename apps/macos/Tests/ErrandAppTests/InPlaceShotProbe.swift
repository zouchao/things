// 截图探针（不是测试）：设置 ERRAND_INPLACE_SHOTS=<目录> 才跑。N4：原地起名。
// errand-inplace-1-project-<light|dark>.png：⌥⌘N 后侧边栏「工作」领域里新的一行，正在输入名字。
// errand-inplace-2-heading-<light|dark>.png：项目里选中「订机票」后 ⇧⌘N，下面插入的分组标题行，占位「新分组标题」。
// 窗口放在后面（orderBack），不抢前台。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
final class InPlaceShotProbe: XCTestCase {
    func testCaptureInPlaceNaming() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_INPLACE_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_INPLACE_SHOTS=<dir>")
        _ = NSApplication.shared
        let localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
        let today = LocalDay(year: 2026, month: 12, day: 23)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: today)
            let work = try store.createArea("工作")
            _ = try store.createProject("周回顾", area: work)
            let rome = try store.createProject("罗马度假")
            let flights = try store.create(title: "订机票", notes: "", in: .project(rome), after: nil)
            let hotel = try store.create(title: "订酒店", notes: "", in: .project(rome), after: flights)
            _ = try store.create(title: "换欧元", notes: "", in: .project(rome), after: hotel)
            let todo = try store.createHeading("要做的", in: rome)
            for t in ["逛古罗马广场", "吃冰淇淋"] { _ = try store.create(title: t, notes: "", in: .heading(todo), after: nil) }

            NSApp.appearance = NSAppearance(named: appearance)
            let main = MainWindowController(store: store, localizer: localizer,
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 80, y: 120, width: 860, height: 560), display: true)
            window.orderBack(nil)

            main.show(.area(work))
            main.handler.perform("project.create")
            let field = try XCTUnwrap(main.sidebar.editingFieldForTesting)
            (field.currentEditor() as? NSTextView)?.insertText("年终总结", replacementRange: NSRange(location: 0, length: 0))
            try shoot(window, "\(dir)/errand-inplace-1-project-\(name).png")
            (field.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

            main.show(.project(rome))
            main.list.selectIDs([flights])
            main.handler.perform("heading.create")
            try shoot(window, "\(dir)/errand-inplace-2-heading-\(name).png")
            window.close()
        }
    }

    private func shoot(_ window: NSWindow, _ path: String) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }
}
