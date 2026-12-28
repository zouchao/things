// 截图探针（不是测试）：设置 ERRAND_SIDEBARREORDER_SHOTS=<目录> 才跑。N6：
// 主窗口的侧边栏里把「工作」的项目「周报」拖到「家」的「装修」和「买车」之间（拖进另一个领域、放在那个位置）。
// validateDrop 确认这里能放；NSTableView 只在真实的拖动会话里画插入线和空隙，离屏画不出来：探针照系统的 .gap 样式画——
// 线下面的行让出一行，被拖的那一行半透明地落在空隙里，空隙上沿是强调色细线、左端一个小圈（和 N3 的探针一样由探针画）。
// 浅色、深色各一张。窗口放在后面（orderBack），不抢前台。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
final class SidebarReorderShotProbe: XCTestCase {
    private func image(of window: NSWindow) throws -> NSImage {
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    func testCaptureSidebarReorder() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_SIDEBARREORDER_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_SIDEBARREORDER_SHOTS=<dir>")
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 23)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: today)
            _ = try store.createProject("搬家")
            let work = try store.createArea("工作")
            let report = try store.createProject("周报", area: work)
            _ = try store.createProject("新同事入职", area: work)
            let home = try store.createArea("家")
            let reno = try store.createProject("装修", area: home)
            let car = try store.createProject("买车", area: home)
            _ = try store.createArea("爱好")
            _ = try store.create(title: "订装修队", notes: "", in: .project(reno), after: nil)
            _ = try store.create(title: "写周报", notes: "", in: .today, after: nil)

            NSApp.appearance = NSAppearance(named: appearance)
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 80, y: 120, width: 760, height: 520), display: true)
            window.orderBack(nil)
            main.show(.project(reno))
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))

            let s = main.sidebar
            let table = s.tableForTesting
            let from = try XCTUnwrap(s.rowsForTesting.firstIndex { $0.shape == .item(.project(report)) })
            let target = try XCTUnwrap(s.rowsForTesting.firstIndex { $0.shape == .item(.project(car)) })
            let pb = NSPasteboard(name: .init("errand.shot.\(UUID())"))
            pb.clearContents()
            pb.writeObjects([try XCTUnwrap(s.tableView(table, pasteboardWriterForRow: from))])
            XCTAssertEqual(s.tableView(table, validateDrop: WindowDrag(pb), proposedRow: target, proposedDropOperation: .above),
                           .move)

            let shot = try image(of: window)
            let rect = table.rect(ofRow: target)
            let lineLeft = table.convert(NSPoint(x: rect.minX, y: rect.minY), to: nil)
            let lineRight = table.convert(NSPoint(x: rect.maxX, y: rect.minY), to: nil)
            let fromRect = table.rect(ofRow: from)
            // 被拖的那一行直接从整窗截图里裁（带着窗口的外观）。
            let fromOrigin = table.convert(NSPoint(x: fromRect.minX, y: fromRect.maxY), to: nil)
            let fromInWindow = NSRect(origin: fromOrigin, size: fromRect.size)

            // 系统的 .gap 样式：线下面的行往下让出一行高，被拖的那一行半透明地落在空隙里，线在空隙上沿。
            let size = shot.size
            let sidebarRight = table.convert(NSPoint(x: table.bounds.maxX, y: 0), to: nil).x
            let gap = fromRect.height
            let tableBottom = table.convert(NSPoint(x: 0, y: table.bounds.maxY), to: nil).y
            let out = NSImage(size: size, flipped: false) { _ in
                shot.draw(in: NSRect(origin: .zero, size: size))
                let y = lineLeft.y
                // 线下面那一截侧边栏（直到表格底边）往下挪一行。
                let below = NSRect(x: 0, y: tableBottom, width: sidebarRight, height: y - tableBottom)
                NSGraphicsContext.current?.saveGraphicsState()
                NSBezierPath(rect: NSRect(x: 0, y: tableBottom, width: sidebarRight, height: y - tableBottom)).addClip()
                // 图片的绘制块不带窗口的外观：动态颜色按窗口外观取。
                window.effectiveAppearance.performAsCurrentDrawingAppearance { Theme.sidebar.setFill() }
                below.fill()
                shot.draw(in: below.offsetBy(dx: 0, dy: -gap), from: below, operation: .sourceOver, fraction: 1)
                // 被拖的那一行落在空隙里。
                shot.draw(in: NSRect(x: lineLeft.x, y: y - gap, width: fromRect.width, height: gap),
                          from: fromInWindow, operation: .sourceOver, fraction: 0.55)
                NSGraphicsContext.current?.restoreGraphicsState()
                let x0 = lineLeft.x + 22, x1 = lineRight.x - 12
                let accent = NSColor.controlAccentColor
                accent.setStroke()
                let path = NSBezierPath()
                path.lineWidth = 2
                path.move(to: NSPoint(x: x0 + 4, y: y))
                path.line(to: NSPoint(x: x1, y: y))
                path.stroke()
                let ring = NSBezierPath(ovalIn: NSRect(x: x0 - 4, y: y - 4, width: 8, height: 8))
                ring.lineWidth = 2
                ring.stroke()
                return true
            }
            let tiff = try XCTUnwrap(out.tiffRepresentation)
            let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: "\(dir)/errand-sidebarreorder-\(name).png"))
            window.close()
        }
        NSApp.appearance = nil
    }
}
