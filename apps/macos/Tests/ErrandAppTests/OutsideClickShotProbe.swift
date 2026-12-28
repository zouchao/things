// 截图探针（不是测试）：设置 ERRAND_OUTSIDECLICK_SHOTS=<目录> 才跑。N21，浅色、深色各一张，对照用户的截图
// （docs/things-reference/n21-user-two-pickers.png：快速添加上同时开着移动菜单和 When）：先开目标菜单、再开 When，
// 图里只剩 When 一个深色面板。面板不上屏：快速添加和打开的选择器各自 cacheDisplay，选择器画在 When 图标下面，拼成一张。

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
final class OutsideClickShotProbe: XCTestCase {
    private func image(of window: NSWindow) throws -> NSBitmapImageRep {
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        view.display()
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2),
                                                 pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func testCaptureOnePickerAtATime() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_OUTSIDECLICK_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_OUTSIDECLICK_SHOTS=<dir>")
        let today = LocalDay(year: 2026, month: 12, day: 24)
        L10n.current = Localizer(languages: ["zh-Hans"])
        defer { L10n.current = .system }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: today)
            _ = try store.createProject("爱齐 WDP")
            let quick = QuickAddCoordinator(store: store, localizer: Localizer(languages: ["zh-Hans"]), defaults: scratchDefaults())
            let panel = quick.panel
            let window = panel.windowForTesting
            window.appearance = NSAppearance(named: appearance)
            window.setFrameOrigin(NSPoint(x: -5000, y: -3000))
            panel.beginEditingOffscreenForTesting()
            panel.titleFieldForTesting.stringValue = "新待办"
            panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: panel.titleFieldForTesting))
            window.contentView?.layoutSubtreeIfNeeded()
            quick.chooseDestination(from: panel.destinationButton)
            quick.pick(.when, from: panel.fields.whenButton)
            XCTAssertNil(quick.destinationMenu, "opening When closed the Move menu")
            let picker = try XCTUnwrap(window.childWindows?.first { $0.isVisible })
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))

            // 面板不在真的屏幕上，选择器被夹到屏幕边上：按它在快速添加里该在的位置（When 图标下面、左边对齐）画。
            _ = try image(of: picker) // 第一次画时内容还没排好
            let base = try image(of: window), pop = try image(of: picker)
            let button = panel.fields.whenButton
            let anchor = button.convert(button.bounds, to: nil)
            let margin: CGFloat = 16
            let panelSize = window.frame.size, popSize = picker.frame.size
            let popX = anchor.minX, popTop = anchor.minY
            let below = max(0, popSize.height - popTop)
            let size = NSSize(width: max(panelSize.width, popX + popSize.width) + 2 * margin, height: panelSize.height + below + 2 * margin)
            let canvas = NSImage(size: size)
            canvas.lockFocus()
            (appearance == .darkAqua ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
            NSRect(origin: .zero, size: size).fill()
            base.draw(in: NSRect(x: margin, y: margin + below, width: panelSize.width, height: panelSize.height))
            pop.draw(in: NSRect(x: margin + popX, y: margin + below + popTop - popSize.height, width: popSize.width, height: popSize.height))
            canvas.unlockFocus()
            let tiff = try XCTUnwrap(canvas.tiffRepresentation)
            let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: "\(dir)/errand-outsideclick-one-picker-\(name).png"))
            PopupStack.shared.closeAll()
            window.childWindows?.forEach { $0.orderOut(nil) }
        }
    }
}
