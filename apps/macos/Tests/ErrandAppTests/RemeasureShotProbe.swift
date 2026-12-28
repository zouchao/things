// 截图探针（不是测试）：设置 ERRAND_REMEASURE_SHOTS=<目录> 才跑。N38：在和 Errand.app 外观一样的宿主里（AppLookHost），
// 用 Things 官方截图里同样的英文数据摆出同样的页面，好拿同一把尺子量两边：
// today（list-today.jpg）、anytime（list-anytime.jpg）、upcoming（list-upcoming.jpg）、card（list-inbox.jpg、checklist-done-mac.png）、
// when（when-picker-mac.jpg）、quickfind（quickfind-mac-poster.jpg）、quickentry（quick-entry-mac-user.png）。
// 浅色、深色各一张，2x。窗口放在最后面（orderBack），不抢前台。平时跳过。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandPlatform

@MainActor
final class RemeasureShotProbe: XCTestCase {
    private let today = LocalDay(year: 2026, month: 11, day: 18)
    private let english = Localizer(languages: ["en"])

    func testCaptureThePagesThingsShows() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_REMEASURE_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_REMEASURE_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.RemeasureShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        _ = NSApplication.shared
        L10n.current = english
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            for shot in ["today", "anytime", "upcoming", "card", "checklist", "when", "quickfind"] {
                let sample = try ThingsSample(today: today)
                let main = MainWindowController(store: sample.store, localizer: english,
                                                dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                defaults: scratchDefaults(), frameAutosaveName: nil)
                main.list.reduceMotion = { true }
                let window = try XCTUnwrap(main.window)
                window.setFrame(NSRect(x: 60, y: 60, width: 868, height: 760), display: true)
                window.orderBack(nil)
                try sample.show(shot, in: main)
                RunLoop.main.run(until: Date().addingTimeInterval(0.8))
                placeRows(in: main)
                try capture([window] + (window.childWindows ?? []), to: "\(dir)/errand-remeasure-\(shot)-\(name).png")
                window.close()
            }
            let sample = try ThingsSample(today: today)
            let quick = QuickAddCoordinator(store: sample.store, localizer: english, defaults: scratchDefaults())
            quick.panel.windowForTesting.appearance = NSAppearance(named: appearance)
            quick.panel.beginEditingOffscreenForTesting()
            quick.panel.windowForTesting.makeFirstResponder(nil)
            try capture([quick.panel.windowForTesting], to: "\(dir)/errand-remeasure-quickentry-\(name).png")
        }
        NSApp.appearance = nil
    }

    /// 屏幕熄着时 AppKit 的行高动画不走，行视图停在旧的高度：摆到表格算好的位置上。
    private func placeRows(in main: MainWindowController) {
        let table = main.list.tableForTesting
        table.enumerateAvailableRowViews { view, row in view.frame = table.rect(ofRow: row) }
        table.layoutSubtreeIfNeeded()
    }

    /// 把几个窗口按各自的位置画进一张 2x 的图（锁屏、窗口被挡住时也画得出来）。
    private func capture(_ windows: [NSWindow], to path: String) throws {
        let area = windows.reduce(windows[0].frame) { $0.union($1.frame) }
        let image = try bitmap(area.size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        for window in windows {
            let view = try XCTUnwrap(window.styleMask.contains(.titled) ? window.contentView?.superview : window.contentView)
            view.layoutSubtreeIfNeeded()
            // 毛玻璃的底离屏画不出来：藏起来，换成差不多的实色。
            for material in window === windows[0] ? [] : view.subviews.filter({ $0 is NSVisualEffectView && !$0.isHidden }) {
                material.isHidden = true
                view.effectiveAppearance.performAsCurrentDrawingAppearance { view.layer?.backgroundColor = Theme.sidebar.cgColor }
            }
            let rep = try bitmap(view.bounds.size)
            view.cacheDisplay(in: view.bounds, to: rep)
            let frame = window.frame.offsetBy(dx: -area.minX, dy: -area.minY)
            NSGraphicsContext.saveGraphicsState()
            // 离屏画不剪圆角：自己剪。
            if window !== windows[0] {
                let radius = view.layer?.cornerRadius ?? 0
                NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).setClip()
            }
            rep.draw(in: frame)
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }

    private func bitmap(_ size: NSSize) throws -> NSBitmapImageRep {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        return rep
    }
}
