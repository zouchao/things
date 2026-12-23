// 截图探针（不是测试）：设置 DAYBOOK_L4_SHOTS=<目录> 才跑。L4，浅色、深色各一张：
// 1-repeat：选中一行按 ⇧⌘R，重复对话框是挂在行下面、没有箭头的圆角面板（以前是带箭头的弹窗）；
// 2-tags：⇧⌘T 的标签编辑，同样的面板；
// 3-move：⇧⌘M 的深色移动菜单，同样的面板（对照 Things 的 move-mac-basics-sheet.jpg）；
// 4-completing：立即移入日志时刚勾上的一行，打勾、划线，还没离开（约 1 秒后淡出收起）；
// 5-repeating-project：领域里的重复项目，蓝色循环箭头代替进度饼；
// 6-repeating-project-header：重复项目自己的标题，同一个箭头。
// 用 cacheDisplay 画窗口内容（锁屏时也画得出来），面板是另一个窗口，按它在屏幕上的位置画上去。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class L4ShotProbe: XCTestCase {
    func testCaptureL4() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_L4_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_L4_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 21))
            try store.setLogMode(.immediate)
            let family = try store.createArea("家庭")
            _ = try store.createProject("罗马度假", area: family)
            let review = try store.createProject("每月家庭账单", area: family)
            _ = try store.create(title: "对账", notes: "", in: .project(review), after: nil)
            try store.setRepeat(review, RepeatSetting(mode: .schedule, rule: "FREQ=MONTHLY;BYMONTHDAY=1"))
            var ids: [TaskID] = []
            for title in ["借 Emma 的旅行指南", "给植物浇水", "计划夏天的公路旅行", "换走廊的灯"] {
                ids.append(try store.create(title: title, notes: "", in: .anytime, after: ids.last))
            }
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            NSApp.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 640), display: true)
            window.orderFront(nil)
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
                if let panel = main.panelForTesting, let content = panel.contentView,
                   let sub = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                    content.cacheDisplay(in: content.bounds, to: sub)
                    let image = NSImage(size: content.bounds.size)
                    image.addRepresentation(sub)
                    overlays.append((image, NSRect(x: panel.frame.minX - window.frame.minX, y: panel.frame.minY - window.frame.minY,
                                                   width: panel.frame.width, height: panel.frame.height)))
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
                try png.write(to: URL(fileURLWithPath: "\(dir)/daybook-l4-\(step)-\(name).png"))
            }

            main.list.selectIDs([ids[1]])
            main.handler.perform("repeat.set")
            try shot("1-repeat")
            main.handler.perform("tags.edit")
            try shot("2-tags")
            main.handler.perform("todo.move")
            try shot("3-move")
            main.panelForTesting?.cancelOperation(nil)

            main.list.logDelay = .seconds(60)
            main.list.selectIDs([])
            main.list.toggleStatus([ids[1]], cancel: false)
            try shot("4-completing")
            main.show(.area(family))
            try shot("5-repeating-project")
            main.show(.project(review))
            try shot("6-repeating-project-header")
            window.close()
        }
        NSApp.appearance = nil
    }
}
