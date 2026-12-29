// 截图探针（不是测试）：设置 ERRAND_ORDERING_SHOTS=<目录> 才跑。N48：真的下过排序命令之后的样子 ——
// 项目「搬家」里「通知物业」放到「订车」和「退押金」之间（ops::place 的邻居插值），展开的卡片里
// 「零钱」放到「衣服」和「充电器」之间（organize 的清单排序）。两条路径共用 core 的 ordering 模块，
// 这两张图就是「顺序没挪」的亮/暗证据：同一份探针在基线核心上跑出来的 PNG 应当逐字节相同。
// 窗口放在后面（orderBack），不抢前台；展开后 reloadData 一次，熄屏时行高也按模型取。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class OrderingShotProbe: XCTestCase {
    func testCaptureAListAndAChecklistAfterRealReorders() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_ORDERING_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_ORDERING_SHOTS=<dir>")
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
            let p = try store.createProject("搬家")
            let car = try store.create(title: "订车", notes: "", in: .project(p), after: nil)
            let deposit = try store.create(title: "退押金", notes: "", in: .project(p), after: nil)
            let pack = try store.create(title: "打包行李", notes: "周五早上出发，记得带护照",
                                        in: .project(p), after: nil)
            _ = try store.create(title: "买纸箱", notes: "", in: .project(p), after: nil)
            let notice = try store.create(title: "通知物业", notes: "", in: .project(p), after: nil)
            try store.move([notice], in: .project(p), to: .plain, after: car, before: deposit)
            XCTAssertEqual(try store.query(.project(p)).rows.map(\.title),
                           ["订车", "通知物业", "退押金", "打包行李", "买纸箱"])
            try store.addChecklist(to: pack, titles: ["衣服", "充电器", "雨伞", "护照", "零钱"], after: nil)
            let items = try store.checklist(of: pack)
            try store.moveChecklist(items[4].id, after: items[0].id, before: items[1].id)
            XCTAssertEqual(try store.checklist(of: pack).map(\.title),
                           ["衣服", "零钱", "充电器", "雨伞", "护照"])

            NSApp.appearance = NSAppearance(named: appearance)
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 620), display: true)
            window.orderBack(nil)
            main.show(.project(p))
            main.list.expandCard(pack)
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            // 熄屏时展开动画不跑，行高会停在折叠的高度：重载一次，表格直接按模型取行高。
            main.list.tableForTesting.reloadData()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))

            let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
            view.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let out = "\(dir)/errand-ordering-\(name).png"
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: out))
            window.close()
        }
        NSApp.appearance = nil
    }
}
