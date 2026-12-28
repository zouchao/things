// 截图探针（不是测试）：设置 ERRAND_CONVERTMANY_SHOTS=<目录> 才跑。N33，几个任务一起转换为项目，浅色、深色各一张：
// 1-menu：领域里选中三个任务和它们的右键菜单（菜单是画上去的：NSMenu 弹出时不进截图）；2-area：转换以后还在这个领域，
// 三个新项目选中；3-inbox：收件箱里的转换以后不在收件箱了，原来的位置上说一声。
// 在和 Errand.app 外观一样的宿主里画（AppLookHost）。窗口放在最后面（orderBack），不抢前台。平时跳过。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ConvertManyShotProbe: XCTestCase {
    func testCaptureConvertMany() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_CONVERTMANY_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_CONVERTMANY_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.ConvertManyShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        L10n.current = Localizer(languages: ["zh-Hans"])
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 27))
            let home = try store.createArea("家")
            _ = try store.createProject("罗马度假", area: home)
            _ = try store.createArea("工作")
            var ids: [TaskID] = []
            for (title, lines) in [("给 Olivia 收拾春游的包", []), ("换护照", ["收集材料", "预约时间", "取护照"]),
                                   ("装修书房", ["量尺寸", "买油漆"]), ("办生日会", ["订蛋糕", "发邀请"]), ("交水电费", [])] {
                ids.append(try store.create(title: title, notes: "", in: .area(home), after: ids.last))
                if !lines.isEmpty, let first = try store.addChecklist(to: ids[ids.count - 1], titles: lines, after: nil) {
                    try store.toggleChecklist(first)
                }
            }
            var inbox: [TaskID] = []
            for title in ["回复 Greg", "学做面包", "整理照片", "订餐厅"] {
                inbox.append(try store.create(title: title, notes: "", in: .inbox, after: inbox.last))
            }
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 860, height: 600), display: true)
            window.orderBack(nil)
            let content = try XCTUnwrap(window.contentView?.superview)

            func picture(_ view: NSView) throws -> NSImage {
                view.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let image = NSImage(size: view.bounds.size)
                image.addRepresentation(rep)
                return image
            }
            func shot(_ step: String, menu: NSMenu? = nil, below row: TaskID? = nil) throws {
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                let base = try picture(content)
                let overlay = menu.map { RowMenuPicture(menu: $0, highlighted: "todo.convert") }
                overlay?.appearance = NSAppearance(named: appearance)
                let menuImage = try overlay.map(picture)
                let anchor = row.flatMap { main.list.cellView($0) }.map { $0.convert($0.bounds, to: nil) } ?? .zero
                let out = NSImage(size: content.bounds.size, flipped: false) { rect in
                    base.draw(in: rect)
                    if let menuImage {
                        menuImage.draw(in: NSRect(origin: NSPoint(x: anchor.minX + 260, y: anchor.midY - menuImage.size.height),
                                                  size: menuImage.size))
                    }
                    return true
                }
                let png = NSBitmapImageRep(data: try XCTUnwrap(out.tiffRepresentation))?.representation(using: .png, properties: [:])
                try XCTUnwrap(png).write(to: URL(fileURLWithPath: "\(dir)/errand-convertmany-\(step)-\(name).png"))
            }

            main.show(.area(home))
            main.list.selectIDs(Set(ids[1...3]))
            let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == ids[1] })
            let menu = try XCTUnwrap(main.list.contextMenu(forRow: row))
            try shot("1-menu", menu: menu, below: ids[1])
            let item = try XCTUnwrap(menu.items.first { $0.representedObject as? String == "todo.convert" })
            _ = item.target?.perform(item.action, with: item)
            try shot("2-area")
            main.show(.inbox)
            main.list.selectIDs(Set(inbox[1...2]))
            main.handler.perform("todo.convert")
            try shot("3-inbox")
            window.close()
        }
    }
}
