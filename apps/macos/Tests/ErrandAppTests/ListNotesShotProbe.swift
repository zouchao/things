// 截图探针（不是测试）：设置 ERRAND_NOTES_SHOTS=<目录> 才跑。N31，列表里的笔记，浅色、深色各一张：
// 1-list：项目里任务之间的笔记（有正文、有标签、有日期、在分组里）；2-menu：任务的右键菜单，「转换为笔记」高亮
// （菜单是画上去的：NSMenu 弹出时不进截图）；3-card：转换以后打开的笔记，清单在备注里，右下角没有清单和截止日期；
// 4-notemenu：笔记自己的右键菜单。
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
final class ListNotesShotProbe: XCTestCase {
    func testCaptureListNotes() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_NOTES_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_NOTES_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.ListNotesShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 27)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: today)
            let p = try store.createProject("罗马度假")
            let flight = try store.create(title: "订机票", notes: "", in: .project(p), after: nil)
            let hotel = try store.createNote(title: "酒店在特米尼车站旁边，步行 5 分钟", notes: "前台 24 小时有人", in: .project(p), after: flight)
            let euros = try store.create(title: "换欧元", notes: "", in: .project(p), after: hotel)
            let packing = try store.create(title: "要带的证件", notes: "", in: .project(p), after: euros)
            let first = try XCTUnwrap(try store.addChecklist(to: packing, titles: ["护照", "签证", "驾照"], after: nil))
            try store.toggleChecklist(first)
            try store.setDeadline([packing], today.adding(days: 6))
            let tag = try store.createTag("参考")
            try store.editTags([hotel], add: [tag], remove: [])
            let sights = try store.createHeading("景点", in: p, before: nil, moving: [])
            let vatican = try store.create(title: "梵蒂冈博物馆订票", notes: "", in: .heading(sights), after: nil)
            let closed = try store.createNote(title: "周日上午多数教堂不开放参观", notes: "", in: .heading(sights), after: vatican)
            try store.setWhen([closed], .on(today.adding(days: 3), evening: false))

            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 860, height: 600), display: true)
            window.orderBack(nil)
            let content = try XCTUnwrap(window.contentView?.superview)
            let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)

            func picture(_ view: NSView) throws -> NSImage {
                view.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let image = NSImage(size: view.bounds.size)
                image.addRepresentation(rep)
                return image
            }
            func menu(_ id: TaskID) throws -> NSMenu {
                let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
                return try XCTUnwrap(main.list.contextMenu(forRow: row))
            }
            func shot(_ step: String, menu: NSMenu? = nil, highlighted: String = "", below row: TaskID? = nil) throws {
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                let base = try picture(content)
                let overlay = menu.map { RowMenuPicture(menu: $0, highlighted: highlighted) }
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
                try XCTUnwrap(png).write(to: URL(fileURLWithPath: "\(dir)/errand-notes-\(step)-\(name).png"))
            }

            main.show(.project(p))
            try shot("1-list")
            main.list.selectIDs([packing])
            let toNote = try menu(packing)
            try shot("2-menu", menu: toNote, highlighted: "todo.convert_to_note", below: packing)
            let item = try XCTUnwrap(toNote.items.first { $0.representedObject as? String == "todo.convert_to_note" })
            _ = item.target?.perform(item.action, with: item)
            XCTAssertTrue(try store.task(packing).isNote)
            main.list.expandCard(packing)
            try shot("3-card")
            main.list.collapseCard()
            main.list.selectIDs([hotel])
            try shot("4-notemenu", menu: try menu(hotel), highlighted: "note.convert_to_todo", below: hotel)
            window.close()
        }
    }
}
