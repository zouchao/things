// 截图探针（不是测试）：设置 ERRAND_COPYAS_SHOTS=<目录> 才跑。N30，浅色、深色各一张：
// 1-edit：编辑 › 拷贝为；2-share：任务行 › 共享；3-area：侧边栏的领域 › 共享；4-tag：标签页标题后面的 ··· › 共享；
// errand-tagcopylink（N37）：标签窗口里右键标签 › 共享，1-window；项目的 ··· › 共享，2-project。
// 5-later：「隐藏以后的项」开着，链接只在这个项目里展开。
// 在和 Errand.app 外观一样的宿主里拍（AppLookHost）。菜单是真弹出来的，跟踪期间用 screencapture -l 截窗口；窗口放在最后面（orderBack），不抢前台。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
final class CopyAsShotProbe: XCTestCase {
    func testCaptureCopyAs() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_COPYAS_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_COPYAS_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.CopyAsShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        L10n.current = Localizer(languages: ["zh-Hans"])
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApplication.shared.appearance = NSAppearance(named: appearance)
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 23))
            let family = try store.createArea("家庭")
            let tag = try store.createTag("跑腿")
            let project = try store.createProject("罗马度假", area: family, when: .anytime)
            var ids: [TaskID] = []
            for title in ["借 Emma 的旅行指南", "订机票", "换欧元", "打包行李"] {
                ids.append(try store.create(title: title, notes: "", in: .project(project), after: ids.last))
            }
            try store.editTags([ids[0], ids[2]], add: [tag], remove: [])
            try store.setWhen([ids[3]], .someday)
            try store.setHideLater(true)
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.setFrame(NSRect(x: 120, y: 160, width: 820, height: 640), display: true)
            window.orderBack(nil)
            func out(_ step: String) -> String { "\(dir)/errand-copyas-\(step)-\(name).png" }

            main.show(.project(project))
            main.list.selectIDs([ids[1]])
            let bar = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: ["zh-Hans"]))
                .buildMainMenu(appName: "Errand", router: nil)
            let edit = try XCTUnwrap(bar.items.compactMap(\.submenu).first { $0.title == "编辑" })
            for menu in [edit] + edit.items.compactMap(\.submenu) { menu.autoenablesItems = false } // 没有路由时系统会都置灰
            try capture(edit, open: "拷贝为", at: NSPoint(x: 250, y: 630), in: window.contentView!, to: out("1-edit"))

            let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
            let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == ids[1] })
            try capture(try XCTUnwrap(main.list.contextMenuForTesting(row: row)), open: "共享",
                        at: NSPoint(x: 120, y: table.rect(ofRow: row).maxY), in: table, to: out("2-share"))

            let area = try XCTUnwrap(main.sidebar.rowsForTesting.firstIndex { $0.shape == .item(.area(family)) })
            let (sidebar, rect) = try XCTUnwrap(main.sidebar.anchorRect(of: .area(family)))
            try capture(try XCTUnwrap(main.sidebar.contextMenu(forRow: area)), open: "共享",
                        at: NSPoint(x: 60, y: rect.maxY), in: sidebar, to: out("3-area"))

            main.show(.tag(tag))
            let more = main.titleView.more
            window.contentView?.layoutSubtreeIfNeeded()
            try capture(try XCTUnwrap(main.moreMenu(from: more)), open: "共享",
                        at: NSPoint(x: 0, y: more.bounds.maxY + 4), in: more, to: out("4-tag"))

            for (title, key) in [("电话", "p"), ("办公室", "o"), ("等待", nil)] as [(String, String?)] {
                let id = try store.createTag(title)
                if let key { try store.setTagShortcut(id, key) }
            }
            let tags = main.makeTagsWindow()
            let tagWindow = try XCTUnwrap(tags.window)
            tagWindow.setFrame(NSRect(x: 980, y: 300, width: 420, height: 380), display: true)
            tagWindow.orderBack(nil)
            tagWindow.contentView?.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(tagWindow.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
            let tagTable = try XCTUnwrap(scroll.documentView as? NSTableView)
            try capture(try XCTUnwrap(tagTable.menu), open: "共享", at: NSPoint(x: 60, y: tagTable.rect(ofRow: 0).maxY),
                        in: tagTable, to: "\(dir)/errand-tagcopylink-1-window-\(name).png")
            tags.detach()
            tagWindow.close()

            main.show(.project(project))
            window.contentView?.layoutSubtreeIfNeeded()
            try capture(try XCTUnwrap(main.moreMenu(from: more)), open: "共享",
                        at: NSPoint(x: 0, y: more.bounds.maxY + 4), in: more, to: "\(dir)/errand-tagcopylink-2-project-\(name).png")

            main.show(.inbox)
            main.reveal(ids[3])
            pause(0.6)
            try Self.shoot(window: window.windowNumber, to: out("5-later"))
            XCTAssertTrue(try store.hideLater())
            window.close()
            pause(0.3)
        }
        NSApp.appearance = nil
    }

    private func pause(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// 弹出菜单，↓ 走到 `title`，→ 打开子菜单，拍，关掉。
    private func capture(_ menu: NSMenu, open title: String, at point: NSPoint, in view: NSView, to path: String) throws {
        pause(0.5)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == title })
        let box = Box(menu, down: menu.items[...index].filter { !$0.isSeparatorItem && $0.isEnabled }.count)
        let window = try XCTUnwrap(view.window).windowNumber
        let steps: [(Double, @Sendable () -> Void)] = [
            (0.25, { MainActor.assumeIsolated { Self.press(125, times: box.down); Self.press(124, times: 1) } }),
            (0.9, { box.shot = Result { try Self.shoot(window: window, to: path) } }),
            (1.8, { MainActor.assumeIsolated { box.menu.cancelTracking() } }),
        ]
        let timers = steps.map { delay, step in Timer(timeInterval: delay, repeats: false) { _ in step() } }
        timers.forEach { RunLoop.main.add($0, forMode: .common) }
        menu.popUp(positioning: nil, at: point, in: view)
        timers.forEach { $0.invalidate() }
        try XCTUnwrap(box.shot, "the menu closed too early").get()
    }

    /// 计时器的闭包是 @Sendable：菜单和结果放在盒子里（只在主线程上用）。
    private final class Box: @unchecked Sendable {
        let menu: NSMenu
        let down: Int
        var shot: Result<Void, any Error>?
        init(_ menu: NSMenu, down: Int) { self.menu = menu; self.down = down }
    }

    private static func press(_ key: UInt16, times: Int) {
        let text = String(UnicodeScalar(key == 125 ? NSDownArrowFunctionKey : NSRightArrowFunctionKey)!)
        for _ in 0..<times {
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, characters: text,
                                            charactersIgnoringModifiers: text, isARepeat: false, keyCode: key) { NSApp.postEvent(event, atStart: false) }
        }
    }

    /// 截主窗口：浮在它上面的菜单也在里面。
    private nonisolated static func shoot(window number: Int, to path: String) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-l", "\(number)", path]
        try task.run()
        task.waitUntilExit()
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), path)
    }
}
