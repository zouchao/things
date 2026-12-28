// 截图探针（不是测试）：设置 ERRAND_QUICKENTRY2_SHOTS=<目录> 才跑。N28，浅色、深色各一张：
// checklistdrag：快速添加里拖清单项到一半，「衣服」抬起来跟着指针，「充电器」「雨伞」让开，下面空出落点；
// reminder：⇧⌘A 打开的 When，停在「添加提醒」那一步，打了「3pm」。
// 在和 Errand.app 外观一样的宿主里画（AppLookHost）。面板不上屏：快速添加和选择器各自画好再拼到一起（没有阴影）。

import AppKit
import ErrandCommands
import ErrandCoreStore
@testable import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class QuickEntry2ShotProbe: XCTestCase {
    private func bitmap(_ size: NSSize) throws -> NSBitmapImageRep {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        return rep
    }

    private func image(of window: NSWindow) throws -> NSBitmapImageRep {
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        view.display()
        let rep = try bitmap(view.bounds.size)
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private func save(_ rep: NSBitmapImageRep, _ path: String) throws {
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }

    private func into(_ rep: NSBitmapImageRep, _ draw: (CGContext) throws -> Void) throws {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        try draw(XCTUnwrap(NSGraphicsContext.current?.cgContext))
    }

    func testCapture() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_QUICKENTRY2_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_QUICKENTRY2_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.QuickEntry2ShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        L10n.current = Localizer(languages: ["zh-Hans"])
        ChecklistDrag.reducesMotion = { true }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 26))
            let quick = QuickAddCoordinator(store: store, localizer: Localizer(languages: ["zh-Hans"]), defaults: scratchDefaults())
            let panel = quick.panel, window = panel.windowForTesting
            window.appearance = NSAppearance(named: appearance)
            window.setFrameOrigin(NSPoint(x: -5000, y: -3000))
            panel.beginEditingOffscreenForTesting()
            panel.titleFieldForTesting.stringValue = "打包行李"
            panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: panel.titleFieldForTesting))
            panel.notes.string = "周五早上出发，记得带护照"
            panel.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.notes))

            // reminder
            quick.pick(.reminder, from: panel.fields.whenButton)
            (quick.picker as? DatePickerController)?.typeForTesting("3pm")
            let picker = try XCTUnwrap(window.childWindows?.first { $0.isVisible })
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            _ = try image(of: picker) // 第一次画时内容还没排好
            let base = try image(of: window), pop = try image(of: picker)
            let anchor = panel.fields.whenButton.convert(panel.fields.whenButton.bounds, to: nil)
            let margin: CGFloat = 16, a = window.frame.size, b = picker.frame.size
            let below = max(0, b.height - anchor.minY)
            let canvas = try bitmap(NSSize(width: max(a.width, anchor.minX + b.width) + 2 * margin, height: a.height + below + 2 * margin))
            try into(canvas) { _ in
                NSColor(white: appearance == .darkAqua ? 0.12 : 0.93, alpha: 1).setFill()
                NSRect(origin: .zero, size: canvas.size).fill()
                base.draw(in: NSRect(x: margin, y: margin + below, width: a.width, height: a.height))
                pop.draw(in: NSRect(x: margin + anchor.minX, y: margin + below + anchor.minY - b.height, width: b.width, height: b.height))
            }
            try save(canvas, "\(dir)/errand-quickentry2-reminder-\(name).png")
            PopupStack.shared.closeAll()

            // checklistdrag：位移在图层上，cacheDisplay 不画，清单栈另用图层画上去。
            panel.beginEditingOffscreenForTesting()
            panel.titleFieldForTesting.stringValue = "打包行李"
            for item in ["衣服", "充电器", "雨伞", "护照"] {
                panel.addChecklistItem()
                panel.fields.checklistFieldsForTesting.last?.stringValue = item
            }
            window.makeFirstResponder(nil)
            let root = try XCTUnwrap(window.contentView)
            root.layoutSubtreeIfNeeded()
            root.displayIfNeeded()
            // 行的图层先接进图层树（真实面板早就显示了）：刚接上时 AppKit 会重设位移。
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let row = try XCTUnwrap(panel.fields.checklistFieldsForTesting[0].superview as? ChecklistRowView)
            row.setHovering(true)
            let start = NSPoint(x: row.frame.maxX - 8, y: row.frame.midY)
            let stack = panel.fields.checklistStack
            row.handle?.onBegin?(start)
            row.handle?.onDrag?(NSPoint(x: start.x, y: start.y - (stack.isFlipped ? -1 : 1) * (2 * TaskListModel.checklistRowHeight + 6)))
            root.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let shot = try image(of: window)
            let rect = stack.convert(stack.bounds, to: root), layer = try XCTUnwrap(stack.layer)
            try into(shot) { context in
                context.translateBy(x: rect.minX, y: root.isFlipped ? root.bounds.height - rect.maxY : rect.minY)
                window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    Theme.bg.setFill()
                    CGRect(origin: .zero, size: rect.size).fill()
                }
                if layer.isGeometryFlipped || stack.isFlipped {
                    context.translateBy(x: 0, y: rect.height)
                    context.scaleBy(x: 1, y: -1)
                }
                window.effectiveAppearance.performAsCurrentDrawingAppearance { layer.render(in: context) }
            }
            try save(shot, "\(dir)/errand-quickentry2-checklistdrag-\(name).png")
            PopupStack.shared.closeAll()
        }
    }
}
