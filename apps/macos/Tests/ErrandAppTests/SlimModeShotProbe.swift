// 截图探针（不是测试）：设置 DAYBOOK_SLIM_SHOTS=<目录> 才跑。K1：
// 1. Slim Mode：标题栏正中的「列表名 ⌃⌄」，标题下面没有重复的小按钮；项目备注和卡片里的代码块是一整块圆角底；
// 2. 点了列表名：没有箭头的深色导航面板挂在它正下方、左边对齐（子面板单独画，再贴到窗口图上）。
// 浅色、深色各一张。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class SlimModeShotProbe: XCTestCase {
    private func image(of view: NSView) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func testCaptureSlimMode() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_SLIM_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_SLIM_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 22))
        let p = try store.createProject("WDP 项目")
        try store.edit(p, title: nil, notes: "部署前先跑一遍：\n```\ncargo test --no-fail-fast\nswift test\n```")
        let card = "备忘：\n```\nlet greeting = 'hello' -- 直引号\nprint(greeting)\n```\n行内的 `code` 只在字后面。"
        let a = try store.create(title: "写部署脚本", notes: card, in: .project(p), after: nil)
        _ = try store.create(title: "检查日志", notes: "", in: .project(p), after: a)
        _ = try store.createProject("罗马度假")
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 820, height: 640), display: true)
            window.orderFront(nil)
            main.show(.project(p))
            main.toggleSidebar(nil)
            main.list.expandCard(a)
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            (main.list.tableForFocus as? NSTableView)?.reloadData()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let frame = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
            try XCTUnwrap(image(of: frame).representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: "\(dir)/daybook-slim-1-title-\(name).png"))

            main.list.collapseCard()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            main.slimTitle.performClick(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let panel = try XCTUnwrap(main.datePanelForTesting)
            let base = try image(of: frame)
            let overlay = try image(of: try XCTUnwrap(panel.contentView))
            let out = NSImage(size: frame.bounds.size)
            out.lockFocus()
            base.draw(in: frame.bounds)
            let origin = NSPoint(x: panel.frame.minX - window.frame.minX, y: panel.frame.minY - window.frame.minY)
            NSGraphicsContext.current?.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 12
            shadow.shadowOffset = NSSize(width: 0, height: -3)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
            shadow.set()
            // cacheDisplay 不管图层的圆角遮罩：按面板的圆角裁一下
            let rect = NSRect(origin: origin, size: panel.frame.size)
            NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9).addClip()
            overlay.draw(in: rect)
            NSGraphicsContext.current?.restoreGraphicsState()
            out.unlockFocus()
            let rep = try XCTUnwrap(out.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: "\(dir)/daybook-slim-2-navigation-\(name).png"))
            window.close()
        }
    }
}
