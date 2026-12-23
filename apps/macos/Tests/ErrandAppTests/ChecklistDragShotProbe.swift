// 截图探针（不是测试）：设置 ERRAND_CHECKLISTDRAG_SHOTS=<目录> 才跑。N5：拖动清单项到一半 —— 第一项「衣服」抬起来
// 跟着指针往下走了两格多，「充电器」「雨伞」往上让开，「护照」上面空出落点。浅色、深色各一张。
// 位移在图层上（cacheDisplay 不画图层的位移）：窗口用 cacheDisplay，清单栈用图层的 render(in:) 叠上去（锁屏时也画得出来），平时跳过。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ChecklistDragShotProbe: XCTestCase {
    func testCaptureAChecklistDragWithTheGapOpen() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_CHECKLISTDRAG_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_CHECKLISTDRAG_SHOTS=<dir>")
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        _ = try store.create(title: "读苏轼传", notes: "", in: .today, after: nil)
        let a = try store.create(title: "打包行李", notes: "周五早上出发，记得带护照", in: .today, after: nil)
        try store.addChecklist(to: a, titles: ["衣服", "充电器", "雨伞", "护照", "零钱"], after: nil)
        try store.toggleChecklist(try store.checklist(of: a)[1].id)
        _ = try store.create(title: "给妈妈打电话", notes: "", in: .today, after: a)
        let reduce = TaskCellView.checklistReducesMotion
        TaskCellView.checklistReducesMotion = { true }
        defer { TaskCellView.checklistReducesMotion = reduce }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
            window.orderFront(nil)
            main.show(.today)
            main.list.expandCard(a)
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            // 锁屏时展开动画不跑，行高停在折叠的高度：重载一次，表格直接按模型取行高。
            main.list.tableForTesting.reloadData()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let cell = try XCTUnwrap(main.list.expandedCell)
            cell.layoutSubtreeIfNeeded()
            let first = try XCTUnwrap(cell.checklistRows[0].field.superview as? ChecklistRowView)
            first.setHovering(true)
            let stack = cell.checklistStack
            let start = NSPoint(x: first.frame.maxX - 8, y: first.frame.midY)
            let dy = 2 * TaskListModel.checklistRowHeight + 6
            cell.beginChecklistDrag(cell.checklistRows[0].id, at: start)
            cell.moveChecklistDrag(to: NSPoint(x: start.x, y: start.y + (stack.isFlipped ? dy : -dy)))
            let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            // 窗口用 cacheDisplay 画（侧边栏的毛玻璃、文字都和平时一样），清单栈另用图层画上去（带着位移）。
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let layer = try XCTUnwrap(stack.layer)
            let rect = stack.convert(stack.bounds, to: view)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            let context = try XCTUnwrap(NSGraphicsContext.current?.cgContext)
            // 栈的图层按它自己的坐标画：移到栈在窗口里的位置（窗口内容不翻转，y 朝上）。
            context.translateBy(x: rect.minX, y: view.isFlipped ? view.bounds.height - rect.maxY : rect.minY)
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                Theme.bg.setFill()
                CGRect(origin: .zero, size: rect.size).insetBy(dx: -12, dy: 0).fill()
            }
            if layer.isGeometryFlipped || stack.isFlipped {
                context.translateBy(x: 0, y: rect.height)
                context.scaleBy(x: 1, y: -1)
            }
            window.effectiveAppearance.performAsCurrentDrawingAppearance { layer.render(in: context) }
            NSGraphicsContext.restoreGraphicsState()
            let out = "\(dir)/errand-checklistdrag-\(name).png"
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: out))
            cell.cancelChecklistDrag()
            window.close()
        }
    }
}
