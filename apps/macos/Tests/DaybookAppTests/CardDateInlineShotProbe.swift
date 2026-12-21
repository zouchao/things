// 截图探针（不是测试）：设置 DAYBOOK_WHENINLINE_SHOTS=<目录> 才跑。I3：卡片里改日期的每一步，浅色、深色各一张，
// 对照 Things 的 natural-language-mac-sheet.jpg、move-and-dates-mac-detail.jpg、scheduling-mac-sheet.jpg：
// 1-field：点了日历图标，图标变成「计划」输入框，下面深色的 Jump Start；
// 2-typed：输入「1 week after mar 10」，换成建议行「周三 3月17日 2027  89 天后」；
// 3-several：输入「wed jul」，七月的每个星期三；
// 4-deadline：旗子变成「截止日期」输入框，输入「10w」：「10 周后  2027年2月26日 周五」；
// 5-done：（在「计划」里）回车后卡片还开着，日期行「截止：2027年2月26日  还剩 70 天」；
// 6-row：收起的行上 ⌘S，选中的行下面输入「tom 10」（Things 的「tom 10」）。
// 用 cacheDisplay 画窗口内容（锁屏时也画得出来），下拉列表是子窗口，另外画上去。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class CardDateInlineShotProbe: XCTestCase {
    func testCaptureInlineDateEditing() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_WHENINLINE_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_WHENINLINE_SHOTS=<dir>")
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let today = LocalDay(year: 2026, month: 12, day: 18)
            let store = try CoreTaskStore.inMemory(today: today)
            let a = try store.create(title: "订机票", notes: "找前一天晚上的航班\n会议一般上午 10 点开始", in: .inbox, after: nil)
            let b = try store.create(title: "做日程表", notes: "", in: .inbox, after: a)
            _ = try store.create(title: "交报销单", notes: "", in: .inbox, after: b)
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
            window.orderFront(nil)
            main.show(.inbox)
            main.list.expandCard(a)
            let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
            func settle() {
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            }
            func cell() throws -> TaskCellView {
                let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == a })
                return try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
            }
            func editor() throws -> NSTextView { try XCTUnwrap(try cell().dateInput.field.currentEditor() as? NSTextView) }
            func type(_ text: String) throws {
                let e = try editor()
                e.selectAll(nil)
                e.insertText(text, replacementRange: e.selectedRange())
            }
            func shot(_ step: String) throws {
                settle()
                let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
                view.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let image = NSImage(size: view.bounds.size)
                image.addRepresentation(rep)
                // 下拉列表、弹窗在子窗口里：按它们在屏幕上的位置画进同一张图。
                let panels = NSApp.windows.filter { $0 !== window && $0.isVisible && $0.frame.intersects(window.frame) }
                let out = NSImage(size: view.bounds.size, flipped: false) { rect in
                    image.draw(in: rect)
                    for panel in panels {
                        guard let content = panel.contentView?.superview ?? panel.contentView,
                              let sub = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { continue }
                        content.cacheDisplay(in: content.bounds, to: sub)
                        let s = NSImage(size: content.bounds.size)
                        s.addRepresentation(sub)
                        let origin = NSPoint(x: panel.frame.minX - window.frame.minX, y: panel.frame.minY - window.frame.minY)
                        s.draw(in: NSRect(origin: origin, size: content.bounds.size))
                    }
                    return true
                }
                let tiff = try XCTUnwrap(out.tiffRepresentation)
                let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: "\(dir)/daybook-when-inline-\(step)-\(name).png"))
            }
            settle()
            try cell().addWhenButton.performClick(nil)
            try shot("1-field")
            try type("1 week after mar 10")
            try shot("2-typed")
            try type("wed jul")
            try shot("3-several")
            try editor().doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            // 截止日在「计划」里改：收件箱里的项设了截止日会移到随时，卡片就不在收件箱了。
            try store.setWhen([a], .on(today.adding(days: 3), evening: false))
            main.show(.upcoming)
            main.list.expandCard(a)
            settle()
            try cell().addDeadlineButton.performClick(nil)
            try type("10w")
            try shot("4-deadline")
            try editor().doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try shot("5-done")
            main.list.collapseCard()
            main.show(.inbox)
            main.list.selectIDs([b])
            main.handler.perform("when.jump_start")
            (main.popoverControllerForTesting as? DatePickerController)?.typeForTesting("tom 10")
            try shot("6-row")
            main.handler.perform("nav.back")
            window.close()
        }
    }
}
