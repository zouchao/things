// 截图探针（不是测试）：设置 ERRAND_REMINDERGAP_SHOTS=<目录> 才跑。N25，浅色、深色各一张：
// 1-banner：今天列表上方的提示条（系统没有收下 / 权限关掉）；2-settings：「提醒设置…」打开的分页，说明原因和怎么办。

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
final class ReminderGapShotProbe: XCTestCase {
    private func capture(_ window: NSWindow, to path: String) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }

    func testCaptureReminderGaps() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_REMINDERGAP_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_REMINDERGAP_SHOTS=<dir>")
        let today = LocalDay(year: 2026, month: 12, day: 24)
        let localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
        defer { NSApp.appearance = nil }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            let store = try CoreTaskStore.inMemory(today: today)
            let a = try store.create(title: "周会", notes: "", in: .today, after: nil)
            try store.setReminder([a], time: "21:00")
            let main = MainWindowController(store: store, localizer: localizer,
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let settings = SettingsWindowController(store: store, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                    localizer: localizer, secrets: InMemorySecretStore())
            settings.select(tab: "settings.tab.reminders")
            let window = try XCTUnwrap(main.window), pane = try XCTUnwrap(settings.window)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 420), display: true)
            window.orderBack(nil)
            pane.orderBack(nil)
            main.show(.today)
            var status = ReminderStatus()
            status.desired = 52
            for (gap, permission, covered) in [(ReminderGap.rejected, NotificationPermission.authorized, 1), (.permissionOff, .denied, 0)] {
                status.gap = gap
                status.permission = permission
                status.covered = covered
                status.uncovered = 52 - covered
                status.earliestUncovered = covered == 1 ? "2027-01-07T13:00" : "2026-12-24T21:00"
                main.showReminderStatus(status)
                settings.showReminderStatus(status)
                try capture(window, to: "\(dir)/errand-remindergap-1-banner-\(gap.rawValue)-\(name).png")
                try capture(pane, to: "\(dir)/errand-remindergap-2-settings-\(gap.rawValue)-\(name).png")
            }
            window.close()
            pane.close()
        }
    }
}
