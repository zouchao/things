// 截图探针（不是测试）：设置 ERRAND_QUICKENTRY_SHOTS=<目录> 才跑。N19，浅色、深色各两张，对照 Things 的 Quick Entry
// （docs/things-reference/quick-entry-mac-user.png）：
// empty：刚打开，只有占位、四个图标和底栏；filled：标题、备注、清单两项、标签、When（带提醒）、截止日、目标项目。
// 面板不上屏：用 cacheDisplay 画它的内容视图。N20：底栏没有「丢弃」了，只有目标、取消、保存。

import AppKit
import ErrandCommands
import ErrandCoreStore
@testable import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class QuickEntryShotProbe: XCTestCase {
    private func capture(_ panel: NSWindow, to path: String) throws {
        let view = try XCTUnwrap(panel.contentView)
        view.layoutSubtreeIfNeeded()
        view.display()
        // 固定 2x（Retina）：不跟着这台机器当时的屏幕走，和 N19 的图一样大。
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2),
                                                 pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }

    func testCaptureQuickEntry() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_QUICKENTRY_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_QUICKENTRY_SHOTS=<dir>")
        let today = LocalDay(year: 2026, month: 12, day: 18)
        L10n.current = Localizer(languages: ["zh-Hans"])
        defer { L10n.current = .system }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: today)
            let errand = try store.createTag("跑腿")
            let p = try store.createProject("准备节日")
            let quick = QuickAddCoordinator(store: store, localizer: Localizer(languages: ["zh-Hans"]), defaults: scratchDefaults())
            let panel = quick.panel
            let window = panel.windowForTesting
            window.appearance = NSAppearance(named: appearance)
            panel.beginEditingOffscreenForTesting()
            try capture(window, to: "\(dir)/errand-quickentry-empty-\(name).png")

            quick.setDestination(.project(p))
            panel.titleFieldForTesting.stringValue = "买节日礼物"
            panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: panel.titleFieldForTesting))
            panel.notes.string = "给小李和小王，预算 300 以内"
            panel.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.notes))
            for item in ["选贺卡", "包装"] {
                panel.addChecklistItem()
                panel.fields.checklistFieldsForTesting.last?.stringValue = item
            }
            panel.setTags([QuickAddTag(id: errand, title: "跑腿"), QuickAddTag(id: nil, title: "节日")])
            panel.setWhen(.on(LocalDay(year: 2026, month: 12, day: 22), evening: false), reminder: "19:00")
            panel.setDeadline(LocalDay(year: 2026, month: 12, day: 24))
            window.makeFirstResponder(nil)
            try capture(window, to: "\(dir)/errand-quickentry-filled-\(name).png")
        }
    }
}
