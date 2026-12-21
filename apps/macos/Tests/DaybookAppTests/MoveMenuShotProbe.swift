// 截图探针（不是测试）：设置 DAYBOOK_MOVE_SHOTS=<目录> 才跑。I2：像 Things 一样移动，浅色、深色各一张，
// 对照 Things 的 move-mac-basics-sheet.jpg / move-mac-advanced-sheet.jpg / move-mac-removing-sheet.jpg：
// 1-menu：选中一行按 ⇧⌘M，深色菜单挂在行下面，收件箱打勾，家庭只显示 3 个项目和「显示另外 2 个项目」；
// 2-search：输入「far prep」，「Travel to Faroe Islands › Preparation」和「新建项目“far prep”」；
// 3-newproject：输入「Build a tre」，只有「新建项目“Build a tre”」；
// 4-movedout：移进项目后，原位置「1 项已移出收件箱 [好]」。
// 右键菜单是系统的 NSMenu，探针画不到，由 MoveMenuTests 检查它的各项。
// 用 cacheDisplay 画窗口内容（锁屏时也画得出来），弹窗是另一个窗口，按它在屏幕上的位置画上去。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class MoveMenuShotProbe: XCTestCase {
    func testCaptureMoveMenu() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_MOVE_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_MOVE_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
            let faroe = try store.createProject("Travel to Faroe Islands")
            _ = try store.createHeading("Preparation", in: faroe)
            let family = try store.createArea("家庭")
            for title in ["罗马度假", "买辆新车", "给 Eve 办派对", "修屋顶", "领养一只狗"] { _ = try store.createProject(title, area: family) }
            let work = try store.createArea("工作")
            let talk = try store.createProject("准备演示", area: work)
            _ = try store.createProject("带新同事 James", area: work)
            var ids: [TaskID] = []
            for title in ["借 Emma 的旅行指南", "看看 11 个惊人的树屋", "计划夏天的公路旅行", "换走廊的灯"] {
                ids.append(try store.create(title: title, notes: "", in: .inbox, after: ids.last))
            }
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            NSApp.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 600), display: true)
            window.orderFront(nil)
            main.show(.inbox)

            func shot(_ step: String) throws {
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
                view.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let base = NSImage(size: view.bounds.size)
                base.addRepresentation(rep)
                var overlays: [(NSImage, NSRect)] = []
                // 只画菜单自己的视图：弹窗的外框是系统私有的视图，cacheDisplay 画出来是一圈彩色的边，屏幕上没有。
                if let menu = main.moveMenuForTesting, let w = menu.view.window,
                   let sub = menu.view.bitmapImageRepForCachingDisplay(in: menu.view.bounds) {
                    menu.view.cacheDisplay(in: menu.view.bounds, to: sub)
                    let image = NSImage(size: menu.view.bounds.size)
                    image.addRepresentation(sub)
                    let onScreen = w.convertToScreen(menu.view.convert(menu.view.bounds, to: nil))
                    overlays.append((image, NSRect(x: onScreen.minX - window.frame.minX, y: onScreen.minY - window.frame.minY,
                                                   width: onScreen.width, height: onScreen.height)))
                }
                let out = NSImage(size: view.bounds.size, flipped: false) { rect in
                    base.draw(in: rect)
                    for (image, frame) in overlays { image.draw(in: frame) }
                    return true
                }
                let tiff = try XCTUnwrap(out.tiffRepresentation)
                let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: "\(dir)/daybook-move-\(step)-\(name).png"))
            }
            func type(_ text: String) throws {
                let menu = try XCTUnwrap(main.moveMenuForTesting)
                menu.field.stringValue = text
                menu.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            }

            main.list.selectIDs([ids[1]])
            main.handler.perform("todo.move")
            try shot("1-menu")
            try type("far prep")
            try shot("2-search")
            try type("Build a tre")
            try shot("3-newproject")
            try main.moveMenuForTesting.map { _ = $0.control($0.field, textView: NSTextView(),
                                                              doCommandBy: #selector(NSResponder.cancelOperation(_:))) }
            main.list.movedOutDuration = .seconds(60)
            main.list.move([ids[1]], toTarget: .project(talk))
            try shot("4-movedout")
            main.list.dismissMovedOut()
            window.close()
        }
        NSApp.appearance = nil
    }
}
