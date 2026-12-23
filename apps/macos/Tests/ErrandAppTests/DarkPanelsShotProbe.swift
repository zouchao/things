// 截图探针（不是测试）：设置 DAYBOOK_DARKPANELS_SHOTS=<目录> 才跑。M1，系统浅色、深色外观各一张，面板两种外观下都是深色：
// 1-tags-rows：两行标签不同，右键 → 标签…：「家」打勾、「办公室」「跑腿」横线、「重要」空着（对照 tags-create-mac-*.jpg）；
// 2-tags-new：输入「电话」：一行蓝色的「新建标签“电话”」，和卡片的下拉列表同一个样子；
// （卡片里的同一个下拉列表见 H3 的 daybook-tags-inline-*.png。）
// 3-repeat：⇧⌘R 的重复对话框是深色面板，弹出菜单、步进器、日期、预览行都按深色画。
// 用 cacheDisplay 画窗口内容（锁屏时也画得出来），面板是另一个窗口，按它在屏幕上的位置画上去。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class DarkPanelsShotProbe: XCTestCase {
    func testCaptureDarkPanels() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_DARKPANELS_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_DARKPANELS_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 23))
            var tags: [String: String] = [:]
            for t in ["家", "办公室", "跑腿", "重要", "待定"] { tags[t] = try store.createTag(t) }
            var ids: [TaskID] = []
            for title in ["买菜", "打印讲义", "给植物浇水", "换走廊的灯"] {
                ids.append(try store.create(title: title, notes: "", in: .anytime, after: ids.last))
            }
            try store.editTags([ids[0]], add: [tags["家"]!, tags["跑腿"]!], remove: [])
            try store.editTags([ids[1]], add: [tags["家"]!, tags["办公室"]!], remove: [])
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            NSApp.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 600), display: true)
            window.orderFront(nil)
            main.show(.anytime)

            /// 窗口内容加上浮在上面的子窗口（标签面板、卡片的下拉列表）。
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
                        // 面板的阴影（系统画在窗口外面）：画一圈淡影，看得出它浮在列表上面。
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
                try png.write(to: URL(fileURLWithPath: "\(dir)/daybook-darkpanels-\(step)-\(name).png"))
            }

            main.list.selectIDs([ids[0], ids[1]])
            let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == ids[1] })
            let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: row))
            let item = try XCTUnwrap(menu.items.first { $0.title == "标签…" })
            _ = item.target?.perform(item.action, with: item)
            let picker = try XCTUnwrap(main.panelForTesting?.controller as? TagPickerController)
            _ = picker.control(picker.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:)))
            try shot("1-tags-rows")
            picker.field.stringValue = "电话"
            picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: picker.field))
            try shot("2-tags-new")
            main.panelForTesting?.cancelOperation(nil)

            main.list.selectIDs([ids[0]])
            main.handler.perform("repeat.set")
            if let repeatPicker = main.panelForTesting?.controller as? RepeatPickerController {
                repeatPicker.apply { m in
                    m.kind = .monthly
                    m.dayRules = [.nth(3, .weekday(.tuesday))]
                    m.end = .until(LocalDay(year: 2027, month: 6, day: 30))
                    m.addsDeadline = true
                    m.leadDays = 5
                    m.reminderTime = "09:00"
                }
            }
            try shot("3-repeat")
            main.panelForTesting?.cancelOperation(nil)
            window.close()
        }
        NSApp.appearance = nil
    }
}
