// 截图探针（不是测试）：设置 DAYBOOK_TAGSINLINE_SHOTS=<目录> 才跑。H3：卡片里打标签的每一步，浅色、深色各一张，
// 对照 Things 的 tags-create-mac-frames.jpg / tags-remove-mac-frames.jpg：
// 1-field：点了标签图标，图标变成「标签」输入框，下面深色下拉列表；
// 2-newtag：输入「电话」，只有一行「新建标签“电话”」；
// 3-pill：回车后实心胶囊「电话」，光标在它后面；
// 4-filter：接着输入「跑」，下拉列表只剩「跑腿」；
// 5-selected：两个胶囊，点了第一个，变蓝；
// 6-done：Esc 结束编辑，卡片还开着，列表行是灰色描边的胶囊。
// 用 cacheDisplay 画窗口内容（锁屏时也画得出来），下拉列表是子窗口，另外画上去。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class CardTagsInlineShotProbe: XCTestCase {
    func testCaptureInlineTagEditing() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_TAGSINLINE_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_TAGSINLINE_SHOTS=<dir>")
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
            _ = try store.create(title: "读苏轼传", notes: "", in: .today, after: nil)
            let a = try store.create(title: "确认周五的电话会议", notes: "", in: .today, after: nil)
            let b = try store.create(title: "交报销单", notes: "", in: .today, after: a)
            _ = try store.seedDefaultTags(["家", "办公室", "跑腿", "重要", "待定"])
            try store.editTags([b], add: [try XCTUnwrap(store.tags().first { $0.title == "重要" }).id], remove: [])
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
            window.orderFront(nil)
            main.show(.today)
            main.list.expandCard(a)
            let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
            func settle() {
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                // 锁屏时展开动画不跑：重载一次，表格直接按模型取行高。
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            }
            func cell() throws -> TaskCellView {
                let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == a })
                return try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
            }
            func editor() throws -> NSTextView { try XCTUnwrap(try cell().tagInput.field.currentEditor() as? NSTextView) }
            func shot(_ step: String) throws {
                settle()
                try cell().updateTagSuggestions()
                let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
                view.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                // 下拉列表在子窗口里：按它在屏幕上的位置画进同一张图。
                if let panel = window.childWindows?.first(where: { $0.isVisible }), let content = panel.contentView {
                    let sub = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
                    content.cacheDisplay(in: content.bounds, to: sub)
                    let origin = NSPoint(x: panel.frame.minX - window.frame.minX, y: panel.frame.minY - window.frame.minY)
                    let image = NSImage(size: view.bounds.size)
                    image.addRepresentation(rep)
                    let out = NSImage(size: view.bounds.size, flipped: false) { rect in
                        image.draw(in: rect)
                        let s = NSImage(size: content.bounds.size)
                        s.addRepresentation(sub)
                        s.draw(in: NSRect(origin: origin, size: content.bounds.size))
                        return true
                    }
                    let tiff = try XCTUnwrap(out.tiffRepresentation)
                    let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: "\(dir)/daybook-tags-inline-\(step)-\(name).png"))
                } else {
                    try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                        .write(to: URL(fileURLWithPath: "\(dir)/daybook-tags-inline-\(step)-\(name).png"))
                }
            }
            settle()
            try cell().addTagsButton.performClick(nil)
            try shot("1-field")
            try editor().insertText("电话", replacementRange: try editor().selectedRange())
            try shot("2-newtag")
            try editor().doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try shot("3-pill")
            try editor().insertText("跑", replacementRange: try editor().selectedRange())
            try shot("4-filter")
            try editor().doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try editor().doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            try cell().cardTagRow.selectedIndex = 0
            try shot("5-selected")
            try editor().doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            try shot("6-done")
            window.close()
        }
    }
}
