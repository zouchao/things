// 截图探针（不是测试）：设置 ERRAND_SHORTCUTHELP_SHOTS=<目录> 才跑。
// N43：快捷键帮助面板的编辑组尾部——「删除」下面多了「彻底删除」，「清空垃圾箱…」下面多了
// 「设置完成时间」「设置创建时间」。三条都没有键位（只从快捷指令进来），菜单栏一格没动。
// 在 Errand.app 的外观里画（AppLookHost，N24/N38），窗口不上屏（不 orderFront），直接 cacheDisplay。

import AppKit
import ErrandCommands
import XCTest
@testable import ErrandApp

@MainActor
final class ShortcutHelpShotProbe: XCTestCase {
    func testCaptureShortcutHelp() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_SHORTCUTHELP_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_SHORTCUTHELP_SHOTS=<dir>")
        if !AppLookHost.isCurrent {
            let (status, output) = try AppLookHost.run("ErrandAppTests.ShortcutHelpShotProbe", in: Bundle(for: Self.self))
            FileHandle.standardError.write(Data(output.utf8))
            XCTAssertEqual(status, 0, "the app-look host failed")
            return
        }

        for (language, suffix) in [("zh-Hans", "zh"), ("en", "en")] {
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let localizer = Localizer(languages: [language])
                let panel = ShortcutHelpWindowController(
                    help: ShortcutHelp(catalog: .shared, keymap: .standard), localizer: localizer)
                let window = try XCTUnwrap(panel.window)
                window.appearance = NSAppearance(named: appearance)
                window.setFrame(NSRect(x: 80, y: 80, width: 460, height: 620), display: true)
                let scroll = try XCTUnwrap(window.contentView as? NSScrollView)
                let stack = try XCTUnwrap(scroll.documentView as? NSStackView)
                window.layoutIfNeeded()
                stack.layoutSubtreeIfNeeded()
                // 滚到「删除」那一行：三条新命令都在它下面不远。
                let deleteTitle = localizer["command.todo.delete"]
                let row = try XCTUnwrap(stack.views.first { view in
                    (view as? NSStackView)?.views.first.flatMap { ($0 as? NSTextField)?.stringValue } == deleteTitle
                }, "找不到「删除」那一行")
                // 文档视图不是翻转的：frame 从下往上算，换成从上往下的偏移。
                let y = max(0, stack.bounds.height - row.frame.maxY - 24)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                let out = "\(dir)/errand-shortcut-help-\(suffix)-\(name).png"
                try? FileManager.default.removeItem(atPath: out)
                var png: Data?
                NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                    let content = window.contentView!
                    content.layoutSubtreeIfNeeded()
                    let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                    content.cacheDisplay(in: content.bounds, to: rep)
                    png = rep.representation(using: .png, properties: [:])
                }
                try png?.write(to: URL(fileURLWithPath: out))
                XCTAssertTrue(FileManager.default.fileExists(atPath: out), out)
                window.close()
            }
        }
    }
}