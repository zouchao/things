// 截图探针（不是测试）：设置 ERRAND_CARDSETTLE_SHOTS=<目录> 才跑。N46：卡片展开 / 收起 / 再展开的三步，
// 浅色深色各一张。对照 Things 的 list-inbox.jpg、checklist-done-mac.png：卡片就是那一行，
// 内容全在行里（标题不动、备注清单日期都在卡片内），收起后那一行回到普通行高、不留空白也不裁掉字。
// 每一步都用 RunLoopWait.rowsSettled 等行视图和单元格都到位才拍——拍的正是 N46 保证的那个状态。
// 用 cacheDisplay 画窗口内容（锁屏时也画得出来），窗口 orderBack，不抢前台。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class CardSettleShotProbe: XCTestCase {
    func testCaptureCardSettling() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_CARDSETTLE_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_CARDSETTLE_SHOTS=<dir>")
        try requireAwakeDisplay("the card's row-height animation does not run otherwise")
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
            _ = try store.create(title: "读苏轼传", notes: "", in: .today, after: nil)
            let a = try store.create(title: "打包行李", notes: "带充电器\n带护照", in: .today, after: nil)
            try store.addChecklist(to: a, titles: ["衣服", "鞋"], after: nil)
            try store.setDeadline([a], LocalDay(year: 2026, month: 12, day: 24))
            _ = try store.create(title: "订机票", notes: "", in: .today, after: a)
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
            window.orderBack(nil)
            main.show(.today)
            window.layoutIfNeeded()
            let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)

            func shot(_ step: String) throws {
                try RunLoopWait.rowsSettled(table)
                let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
                view.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let image = NSImage(size: view.bounds.size)
                image.addRepresentation(rep)
                let tiff = try XCTUnwrap(image.tiffRepresentation)
                let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: "\(dir)/errand-cardsettle-\(step)-\(name).png"))
            }

            main.list.expandCard(a)
            try shot("1-expanded")
            main.list.collapseCard()
            try shot("2-collapsed")
            main.list.expandCard(a)
            try shot("3-reopened")
            window.close()
        }
    }
}