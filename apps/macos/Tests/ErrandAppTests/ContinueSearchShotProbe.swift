// 截图探针（不是测试）：设置 ERRAND_CONTINUESEARCH_SHOTS=<目录> 才跑。N9，对照 Things 的继续搜索
// （continuesearch-mac-checklist-hit.png、continuesearch-mac-logbook-hit.png）：
// 1-quickfind：快速查找里打「菲总」，标题都不含它，只剩「继续搜索」一行，已选中；
// 2-results：回车后的结果页：「搜索」、查找框、标签筛选条，清单命中的任务下面是那一行「获取秘钥，从菲总那里」，
//   「菲总」高亮；日志里的那条前面是「日志 ·」和完成日；
// 3-opened：双击第一条，回到随时，卡片打开，清单行就在眼前。
// 浅色、深色各一组。用 cacheDisplay 画窗口内容（锁屏时也画得出来），面板是子窗口，按它的位置画上去。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ContinueSearchShotProbe: XCTestCase {
    func testCaptureContinueSearch() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_CONTINUESEARCH_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_CONTINUESEARCH_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 23)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: today)
            try store.setLogMode(.immediate)
            let work = try store.createTag("工作")
            let pay = try store.create(title: "对接支付网关", notes: "https://jira.example.com/browse/PAY-6800", in: .anytime, after: nil)
            try store.addChecklist(to: pay, titles: ["获取秘钥，从菲总那里", "确定有哪些项目", "替换秘钥，并发布到 stg 环境"], after: nil)
            try store.editTags([pay], add: [work], remove: [])
            let call = try store.create(title: "周会", notes: "会后找菲总确认上线时间", in: .today, after: nil)
            _ = call
            let old = try store.create(title: "申请测试账号", notes: "", in: .anytime, after: nil)
            try store.addChecklist(to: old, titles: ["发邮件给菲总"], after: nil)
            try store.setStatus([old], .completed)
            for title in ["买菜", "给植物浇水", "订周末的火车票"] { _ = try store.create(title: title, notes: "", in: .anytime, after: nil) }

            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            NSApp.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 600), display: true)
            window.orderBack(nil)
            main.show(.anytime)

            func shot(_ step: String) throws {
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
                view.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let base = NSImage(size: view.bounds.size)
                base.addRepresentation(rep)
                var overlays: [(NSImage, NSRect)] = []
                for child in window.childWindows ?? [] where child.isVisible {
                    guard let content = child.contentView,
                          let sub = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { continue }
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
                        // 浅色面板是半透明材质，cacheDisplay 画不出它的底：先铺一层窗口底色。
                        (appearance == .darkAqua ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.97, alpha: 1)).setFill()
                        NSBezierPath(roundedRect: frame, xRadius: AnchoredPanel.cornerRadius, yRadius: AnchoredPanel.cornerRadius).fill()
                        NSGraphicsContext.restoreGraphicsState()
                        image.draw(in: frame)
                    }
                    return true
                }
                let tiff = try XCTUnwrap(out.tiffRepresentation)
                let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: "\(dir)/errand-continuesearch-\(step)-\(name).png"))
            }

            main.openQuickFind(typing: nil)
            let panel = try XCTUnwrap(main.popoverControllerForTesting as? QuickFindPanelController)
            let editor = try XCTUnwrap(panel.fieldForTesting.currentEditor() as? NSTextView)
            editor.insertText("菲总", replacementRange: editor.selectedRange())
            try RunLoopWait.until("quick find finishes its pending search") { panel.controller.model.pendingSearch == nil }
            try shot("1-quickfind")
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            let page = try XCTUnwrap(main.popoverControllerForTesting as? SearchResultsController)
            try shot("2-results")
            page.openForTesting(row: try XCTUnwrap(page.model.rows.firstIndex { $0.result.id == pay }))
            try shot("3-opened")
            window.close()
        }
        NSApp.appearance = nil
    }
}
