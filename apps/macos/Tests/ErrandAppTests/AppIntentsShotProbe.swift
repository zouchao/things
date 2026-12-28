// 截图探针（不是测试）：设置 ERRAND_APPINTENTS_SHOTS=<目录> 才跑。N41 唯一的界面改动：
// 任务行 ⌃-点按 › 共享 ›，第一项是「问问 Siri」，下面一条分隔线，再是拷贝、拷贝为 JSON、拷贝链接…
// 浅色、深色各一张。在和 Errand.app 外观一样的宿主里拍（AppLookHost）；菜单真弹出来，跟踪期间
// 用 screencapture -l 截窗口；窗口放在最后面（orderBack），不抢前台。
// 快捷指令本身没有界面可以拍：动作在 Shortcuts.app 里，见报告里「要上手试的」。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class AppIntentsShotProbe: XCTestCase {
    func testCaptureAskSiri() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_APPINTENTS_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_APPINTENTS_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.AppIntentsShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        L10n.current = Localizer(languages: ["zh-Hans"])
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApplication.shared.appearance = NSAppearance(named: appearance)
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 28))
            let project = try store.createProject("罗马度假")
            var ids: [TaskID] = []
            for title in ["借 Emma 的旅行指南", "订机票", "换欧元", "打包行李"] {
                ids.append(try store.create(title: title, notes: "", in: .project(project), after: ids.last))
            }
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.setFrame(NSRect(x: 120, y: 160, width: 820, height: 620), display: true)
            window.orderBack(nil)
            main.show(.project(project))
            main.list.selectIDs([ids[1]])
            pause(0.6)

            let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
            let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == ids[1] })
            try capture(try XCTUnwrap(main.list.contextMenuForTesting(row: row)), open: "共享",
                        at: NSPoint(x: 120, y: table.rect(ofRow: row).maxY), in: table,
                        to: "\(dir)/errand-appintents-\(name).png")
            window.close()
            pause(0.3)
        }
        NSApp.appearance = nil
    }

    private func pause(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// 弹出菜单，↓ 走到 `title`，→ 打开子菜单，拍，关掉（和 CopyAsShotProbe 一样）。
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
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: key) {
                NSApp.postEvent(event, atStart: false)
            }
        }
    }

    private nonisolated static func shoot(window number: Int, to path: String) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-l", "\(number)", path]
        try task.run()
        task.waitUntilExit()
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), path)
    }
}
