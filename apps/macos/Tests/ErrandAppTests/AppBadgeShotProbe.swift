// 截图探针（不是测试）：设置 ERRAND_BADGE_SHOTS=<目录> 才跑。N36，浅色、深色各一张：
// 1-settings：设置 › 常规的「角标数量」；2-blocked：系统不让显示时的说明；3-sidebar：收件箱、今天的红色和灰色数字。
// 4-dock：图标加数字。这一张是画出来的，不是截的 Dock：图标是真的 AppIcon.icns，数字是 AppBadgeController 给的，
// 红色圆点照着 macOS 的样子画（Dock 自动隐藏时截不到，也不该为了截图去动用户的 Dock）。
// 在和 Errand.app 外观一样的宿主里拍（AppLookHost），窗口放在最后面（orderBack），不抢前台。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class AppBadgeShotProbe: XCTestCase {
    func testCaptureBadge() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_BADGE_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_BADGE_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.AppBadgeShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        let localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
        func capture(_ window: NSWindow, _ name: String) throws {
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let view = try XCTUnwrap(window.contentView?.superview)
            view.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "\(dir)/errand-badge-\(name).png"))
        }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let today = LocalDay.today()
            let store = try CoreTaskStore.inMemory(today: today)
            for (title, view, due) in [("回信", ViewID.inbox, false), ("续签", .inbox, true), ("周会", .today, false),
                                       ("写周报", .today, false), ("交报销单", .today, true)] {
                let id = try store.create(title: title, notes: "", in: view, after: nil)
                if due { try store.setDeadline([id], today) }
            }
            _ = try store.createProject("搬家", when: .on(today, evening: false))
            let preference = AppBadgePreference(defaults: scratchDefaults())
            preference.mode = .todayAndInbox
            let settings = SettingsWindowController(store: store, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                    localizer: localizer,
                                                    statusItemPreference: StatusItemPreference(defaults: scratchDefaults()),
                                                    badgePreference: preference, secrets: InMemorySecretStore())
            let pane = try XCTUnwrap(settings.window)
            pane.appearance = NSAppearance(named: appearance)
            pane.orderBack(nil)
            try capture(pane, "1-settings-\(name)")
            settings.badgeBlocked.isHidden = false
            try capture(pane, "2-blocked-\(name)")
            pane.close()

            let main = MainWindowController(store: store, localizer: localizer,
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 820, height: 420), display: true)
            window.orderBack(nil)
            main.show(.today)
            try capture(window, "3-sidebar-\(name)")
            window.close()

            var label: String?
            let badge = AppBadgeController(store: store, preference: preference) { label = $0 }
            let icns = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../Icon/AppIcon.icns").standardizedFileURL
            let icon = try XCTUnwrap(NSImage(contentsOf: icns))
            let text = NSAttributedString(string: try XCTUnwrap(label), attributes: [
                .font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor.white])
            let tile = NSImage(size: NSSize(width: 160, height: 160), flipped: false) { rect in
                NSColor(white: name == "dark" ? 0.16 : 0.9, alpha: 1).setFill()
                rect.fill()
                icon.draw(in: NSRect(x: 16, y: 16, width: 128, height: 128))
                let dot = NSRect(x: 104, y: 104, width: 42, height: 42)
                NSColor.systemRed.setFill()
                NSBezierPath(ovalIn: dot).fill()
                text.draw(at: NSPoint(x: dot.midX - text.size().width / 2, y: dot.midY - text.size().height / 2))
                return true
            }
            let png = NSBitmapImageRep(data: try XCTUnwrap(tile.tiffRepresentation))?.representation(using: .png, properties: [:])
            try XCTUnwrap(png).write(to: URL(fileURLWithPath: "\(dir)/errand-badge-4-dock-\(name).png"))
            badge.stop()
        }
    }
}
