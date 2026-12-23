// 截图探针（不是测试）：设置 ERRAND_CROSSWINDOW_SHOTS=<目录> 才跑。N3：
// 两个窗口并排：左边收件箱里选中两项正在拖，右边「搬家」项目，插入线在「订车」和「退押金」之间。
// NSTableView 只在真实的拖动会话里画插入线，离屏绘制画不出来：插入线由探针画在 validateDrop 定下的行之间，
// 样子照系统的（强调色细线、左端一个小圈），拖动的两行半透明地跟在线旁边。
// 浅色、深色各一张。窗口放在后面（orderBack），不抢前台。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class CrossWindowShotProbe: XCTestCase {
    private func image(of window: NSWindow) throws -> NSImage {
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    /// 表格里第 `row` 行上沿在窗口截图里的位置（左下原点）和那一行的左右边。
    private func boundary(_ main: MainWindowController, row: Int) throws -> (y: CGFloat, minX: CGFloat, maxX: CGFloat) {
        let table = main.list.tableForTesting
        let rect = table.rect(ofRow: row)
        let top = table.convert(NSPoint(x: rect.minX, y: rect.minY), to: nil)
        let right = table.convert(NSPoint(x: rect.maxX, y: rect.minY), to: nil)
        return (top.y, top.x, right.x)
    }

    func testCaptureCrossWindowDrag() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_CROSSWINDOW_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_CROSSWINDOW_SHOTS=<dir>")
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 23)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: today)
            let home = try store.createArea("家")
            let p = try store.createProject("搬家", area: home)
            let car = try store.create(title: "订车", notes: "", in: .project(p), after: nil)
            let deposit = try store.create(title: "退押金", notes: "", in: .project(p), after: car)
            _ = try store.create(title: "改寄送地址", notes: "", in: .project(p), after: deposit)
            let h = try store.createHeading("打包", in: p)
            let box = try store.create(title: "装箱", notes: "", in: .project(p), after: nil)
            try store.move([box], toHeading: h)
            var last: TaskID?
            var inbox: [TaskID] = []
            for t in ["买胶带", "买纸箱", "回妈妈的电话", "查一下新家的网络"] {
                last = try store.create(title: t, notes: "", in: .inbox, after: last)
                inbox.append(last!)
            }

            NSApp.appearance = NSAppearance(named: appearance)
            var windows: [MainWindowController] = []
            let size = NSSize(width: 640, height: 480)
            for (i, view) in [ViewID.inbox, .project(p)].enumerated() {
                let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                                dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
                let window = try XCTUnwrap(main.window)
                window.appearance = NSAppearance(named: appearance)
                window.setFrame(NSRect(origin: NSPoint(x: 80 + CGFloat(i) * 660, y: 120), size: size), display: true)
                window.orderBack(nil)
                main.show(view)
                // 多窗口时收起侧边栏（文章 2803580）；不带动画。
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    (window.contentViewController as? NSSplitViewController)?.splitViewItems.first?.isCollapsed = true
                }
                main.refreshHeader()
                windows.append(main)
            }
            let (a, b) = (windows[0], windows[1])
            a.list.selectIDs([inbox[0], inbox[1]])
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))

            // B 的列表问能不能放：放在「退押金」那一行之上。
            let pasteboard = NSPasteboard(name: .init("errand.shot.\(UUID())"))
            pasteboard.clearContents()
            let aTable = a.list.tableForTesting
            let picked = [inbox[0], inbox[1]].compactMap { id in a.list.modelForTesting.rows.firstIndex { $0.id == id } }
            pasteboard.writeObjects(picked.compactMap { a.list.tableView(aTable, pasteboardWriterForRow: $0) })
            let target = try XCTUnwrap(b.list.modelForTesting.rows.firstIndex { $0.id == deposit })
            let op = b.list.tableView(b.list.tableForTesting, validateDrop: WindowDrag(pasteboard), proposedRow: target,
                                      proposedDropOperation: .above)
            XCTAssertEqual(op, .move)

            let shots = try windows.map { try image(of: try XCTUnwrap($0.window)) }
            let line = try boundary(b, row: target)
            let dragged = try picked.map { row -> NSImage in
                let table = aTable
                let rect = table.rect(ofRow: row)
                let rep = try XCTUnwrap(table.bitmapImageRepForCachingDisplay(in: rect))
                table.cacheDisplay(in: rect, to: rep)
                let img = NSImage(size: rect.size)
                img.addRepresentation(rep)
                return img
            }
            let gap: CGFloat = 24, margin: CGFloat = 28
            let canvas = NSSize(width: size.width * 2 + gap + margin * 2, height: size.height + margin * 2)
            let out = NSImage(size: canvas, flipped: false) { rect in
                (name == "dark" ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.86, alpha: 1)).setFill()
                rect.fill()
                for (i, shot) in shots.enumerated() {
                    let frame = NSRect(x: margin + CGFloat(i) * (size.width + gap), y: margin, width: size.width, height: size.height)
                    NSGraphicsContext.current?.saveGraphicsState()
                    let shadow = NSShadow()
                    shadow.shadowBlurRadius = 14
                    shadow.shadowOffset = NSSize(width: 0, height: -4)
                    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
                    shadow.set()
                    let clip = NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10)
                    NSColor.black.setFill()
                    clip.fill()
                    NSGraphicsContext.current?.restoreGraphicsState()
                    NSGraphicsContext.current?.saveGraphicsState()
                    clip.addClip()
                    shot.draw(in: frame)
                    NSGraphicsContext.current?.restoreGraphicsState()
                }
                // B 里的插入线：系统样式，强调色 2pt 细线，左端一个空心小圈。
                let origin = NSPoint(x: margin + size.width + gap, y: margin)
                let y = origin.y + line.y
                let x0 = origin.x + line.minX + 22, x1 = origin.x + line.maxX - 12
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
                // 拖着的两行（半透明），左上角对着鼠标的位置，在线的右下方一点。
                var top = y - 10
                for img in dragged {
                    let w = min(img.size.width, 300)
                    let r = NSRect(x: x0 + 190, y: top - img.size.height, width: w, height: img.size.height)
                    img.draw(in: r, from: NSRect(origin: .zero, size: NSSize(width: w, height: img.size.height)),
                             operation: .sourceOver, fraction: 0.55)
                    top -= img.size.height
                }
                return true
            }
            let tiff = try XCTUnwrap(out.tiffRepresentation)
            let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: "\(dir)/errand-crosswindow-\(name).png"))
            windows.forEach { $0.window?.close() }
        }
        NSApp.appearance = nil
    }
}
