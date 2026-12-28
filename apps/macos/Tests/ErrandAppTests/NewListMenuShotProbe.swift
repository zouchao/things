// 截图探针（不是测试）：设置 ERRAND_NEWLISTMENU_SHOTS=<目录> 才跑。N14：侧边栏「+ 新建列表」的弹窗
// （对照 newlist-menu-mac-user.png）。errand-newlistmenu-<light|dark>.png：按钮上面的深色面板，第一行「新建项目」高亮。
// 面板是另一个窗口，按它在屏幕上的位置画到窗口内容上（带一圈淡影）。窗口放在后面（orderBack），不抢前台。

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
final class NewListMenuShotProbe: XCTestCase {
    func testCaptureNewListMenu() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_NEWLISTMENU_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_NEWLISTMENU_SHOTS=<dir>")
        _ = NSApplication.shared
        let localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 23))
            let family = try store.createArea("家庭")
            _ = try store.createProject("罗马度假", area: family)
            _ = try store.createProject("买新自行车", area: family)
            let work = try store.createArea("工作")
            _ = try store.createProject("准备演讲", area: work)
            for t in ["借 Emma 的旅行指南", "写完报销单", "确认周五的电话会"] { _ = try store.create(title: t, notes: "", in: .today, after: nil) }

            NSApp.appearance = NSAppearance(named: appearance)
            let main = MainWindowController(store: store, localizer: localizer,
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 80, y: 120, width: 860, height: 560), display: true)
            window.orderBack(nil)
            main.show(.today)
            main.window?.contentView?.layoutSubtreeIfNeeded()
            main.sidebar.newListButton.performClick(nil)
            try shoot(window, "\(dir)/errand-newlistmenu-\(name).png")
            main.sidebar.newListPanel.hide()
            window.close()
        }
    }

    private func shoot(_ window: NSWindow, _ path: String) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let base = NSImage(size: view.bounds.size)
        base.addRepresentation(rep)
        var overlays: [(NSImage, NSRect)] = []
        for child in window.childWindows ?? [] where child.isVisible {
            guard let content = child.contentView, let sub = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { continue }
            content.cacheDisplay(in: content.bounds, to: sub)
            let image = NSImage(size: content.bounds.size)
            image.addRepresentation(sub)
            overlays.append((image, NSRect(x: child.frame.minX - window.frame.minX, y: child.frame.minY - window.frame.minY,
                                           width: child.frame.width, height: child.frame.height)))
        }
        let out = NSImage(size: view.bounds.size, flipped: false) { rect in
            base.draw(in: rect)
            for (image, frame) in overlays {
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowBlurRadius = 12
                shadow.shadowOffset = NSSize(width: 0, height: -3)
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
                shadow.set()
                NSBezierPath(roundedRect: frame, xRadius: AnchoredPanel.cornerRadius, yRadius: AnchoredPanel.cornerRadius).fill()
                NSGraphicsContext.restoreGraphicsState()
                image.draw(in: frame)
            }
            return true
        }
        let tiff = try XCTUnwrap(out.tiffRepresentation)
        let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path))
    }
}
