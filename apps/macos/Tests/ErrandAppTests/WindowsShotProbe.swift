// 截图探针（不是测试）：设置 DAYBOOK_WINDOWS_SHOTS=<目录> 才跑。M2：
// 两个窗口并排，各显示一个列表：左边带侧边栏的今天，右边是 ⌥ 点右上角按钮开的项目，收起侧边栏（Slim Mode，
// 文章 2803580 建议多窗口时收起）。两个窗口右上角都有灰色的 New Window 按钮。
// 浅色、深色各一张。窗口放在后面（orderBack），不抢前台。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class WindowsShotProbe: XCTestCase {
    private func image(of window: NSWindow) throws -> NSImage {
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    func testCaptureTwoWindows() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_WINDOWS_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_WINDOWS_SHOTS=<dir>")
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 23)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: today)
            let work = try store.createArea("工作")
            let review = try store.createProject("周回顾", area: work)
            var last: TaskID?
            for t in ["清空收件箱", "看一遍日历", "检查每个项目的下一步", "回顾某天的清单"] {
                last = try store.create(title: t, notes: "", in: .project(review), after: last)
            }
            try store.setStatus([try XCTUnwrap(try store.query(.project(review)).rows.first?.id)], .completed)
            _ = try store.createProject("罗马度假")
            var prev: TaskID?
            for t in ["回妈妈的电话", "交水电费", "准备周会材料"] {
                prev = try store.create(title: t, notes: "", in: .today, after: prev)
            }
            let call = try store.create(title: "预约牙医", notes: "", in: .project(review), after: last)
            try store.setWhen([call], .on(today, evening: false))

            NSApp.appearance = NSAppearance(named: appearance)
            var windows: [MainWindowController] = []
            let size = NSSize(width: 680, height: 520)
            for (i, view) in [ViewID.today, .project(review)].enumerated() {
                let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                                dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
                let window = try XCTUnwrap(main.window)
                window.appearance = NSAppearance(named: appearance)
                window.setFrame(NSRect(origin: NSPoint(x: 80 + CGFloat(i) * 700, y: 120), size: size), display: true)
                window.orderBack(nil)
                main.show(view)
                if i == 1 {
                    // 后面的窗口里分栏的收起动画不走：不带动画收起，再刷新标题栏的列表名。
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0
                        (window.contentViewController as? NSSplitViewController)?.splitViewItems.first?.isCollapsed = true
                    }
                    main.refreshHeader()
                }
                windows.append(main)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            let shots = try windows.map { try image(of: try XCTUnwrap($0.window)) }
            let gap: CGFloat = 24, margin: CGFloat = 28
            let canvas = NSSize(width: size.width * 2 + gap + margin * 2, height: size.height + margin * 2)
            let out = NSImage(size: canvas, flipped: false) { rect in
                (name == "dark" ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.86, alpha: 1)).setFill()
                rect.fill()
                for (i, shot) in shots.enumerated() {
                    let frame = NSRect(x: margin + CGFloat(i) * (size.width + gap), y: margin, width: size.width, height: size.height)
                    NSGraphicsContext.current?.saveGraphicsState()
                    let shadow = NSShadow()
                    shadow.shadowBlurRadius = 14
                    shadow.shadowOffset = NSSize(width: 0, height: -4)
                    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
                    shadow.set()
                    let clip = NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10)
                    NSColor.black.setFill()
                    clip.fill()
                    NSGraphicsContext.current?.restoreGraphicsState()
                    NSGraphicsContext.current?.saveGraphicsState()
                    clip.addClip()
                    shot.draw(in: frame)
                    NSGraphicsContext.current?.restoreGraphicsState()
                }
                return true
            }
            let tiff = try XCTUnwrap(out.tiffRepresentation)
            let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: "\(dir)/daybook-windows-\(name).png"))
            windows.forEach { $0.window?.close() }
        }
        NSApp.appearance = nil
    }
}
