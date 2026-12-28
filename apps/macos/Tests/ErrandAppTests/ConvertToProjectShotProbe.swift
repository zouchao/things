// 截图探针（不是测试）：设置 ERRAND_CONVERTTOPROJECT_SHOTS=<目录> 才跑。N12，照 Things 文章 8491676 的配图
// （unstuck-checklist.jpg：领域「家」里打开的任务「换护照」带五项清单，前两项勾过；unstuck-project.jpg：项目页）：
// 1. 领域里打开的卡片，旁边是这一行的右键菜单，「转换为项目…」高亮（菜单是画上去的：NSMenu 弹出时不进截图）；
// 2. 转换以后：项目「换护照」打开，侧边栏选中它，清单项是里面的任务，勾过的两项是已完成的任务。
// 浅色、深色各一张。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ConvertToProjectShotProbe: XCTestCase {
    func testCaptureConvertToProject() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_CONVERTTOPROJECT_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_CONVERTTOPROJECT_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 23)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: today)
            let home = try store.createArea("家")
            _ = try store.createProject("罗马度假", area: home)
            _ = try store.createProject("买辆新自行车", area: home)
            let work = try store.createArea("工作")
            _ = try store.createProject("准备演示", area: work)
            let bag = try store.create(title: "给 Olivia 收拾春游的包", notes: "", in: .area(home), after: nil)
            _ = try store.addChecklist(to: bag, titles: ["水壶", "外套"], after: nil)
            let passport = try store.create(title: "换护照", notes: "", in: .area(home), after: bag)
            let first = try XCTUnwrap(try store.addChecklist(
                to: passport, titles: ["收集所需材料", "预约时间", "去办理", "跟进进度", "取护照"], after: nil))
            try store.toggleChecklist(first)
            let second = try XCTUnwrap(try store.checklist(of: passport).dropFirst().first?.id)
            try store.toggleChecklist(second)

            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 960, height: 620), display: true)
            window.orderBack(nil)
            let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
            func settle() {
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            }
            let content = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
            func png(_ file: String, extra: ((NSRect) -> Void)? = nil) throws {
                content.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
                content.cacheDisplay(in: content.bounds, to: rep)
                let base = NSImage(size: content.bounds.size)
                base.addRepresentation(rep)
                let out = NSImage(size: content.bounds.size, flipped: false) { rect in
                    base.draw(in: rect)
                    extra?(rect)
                    return true
                }
                let tiff = try XCTUnwrap(out.tiffRepresentation)
                let data = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: "\(dir)/\(file)-\(name).png"))
            }

            // 1. 打开的卡片 + 行菜单。
            main.show(.area(home))
            main.list.selectIDs([passport])
            main.list.expandCard(passport)
            settle()
            let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == passport })
            let menu = try XCTUnwrap(main.list.contextMenu(forRow: row))
            let picture = RowMenuPicture(menu: menu, highlighted: "todo.convert")
            picture.appearance = NSAppearance(named: appearance)
            let cell = try XCTUnwrap(main.list.cellView(passport))
            let anchor = cell.convert(cell.bounds, to: content)
            try png("errand-converttoproject-1-menu") { _ in
                let rep = picture.bitmapImageRepForCachingDisplay(in: picture.bounds)!
                picture.cacheDisplay(in: picture.bounds, to: rep)
                let image = NSImage(size: picture.bounds.size)
                image.addRepresentation(rep)
                let top = content.isFlipped ? content.bounds.height - anchor.minY : anchor.maxY
                image.draw(in: NSRect(x: anchor.minX + 220, y: top - picture.bounds.height - 18,
                                      width: picture.bounds.width, height: picture.bounds.height))
            }

            // 2. 转换以后。
            let item = try XCTUnwrap(menu.items.first { $0.representedObject as? String == "todo.convert" })
            _ = item.target?.perform(item.action, with: item)
            settle()
            XCTAssertEqual(main.currentView, .project(passport))
            try png("errand-converttoproject-2-project")
            window.close()
        }
    }
}

/// 把行菜单画成一张图：每项一行，分隔线，有子菜单的项右边一个 ›，`highlighted` 那一项是蓝底白字。
final class RowMenuPicture: NSView {
    let items: NSMenu
    let highlighted: String
    static let row: CGFloat = 22

    init(menu: NSMenu, highlighted: String) {
        items = menu
        self.highlighted = highlighted
        let height = menu.items.reduce(CGFloat(10)) { $0 + ($1.isSeparatorItem ? 10 : Self.row) }
        let text = menu.items.map { ($0.title as NSString).size(withAttributes: [.font: NSFont.menuFont(ofSize: 13)]).width }.max() ?? 0
        super.init(frame: NSRect(x: 0, y: 0, width: max(180, ceil(text) + 40), height: height))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        shape.fill()
        NSColor.separatorColor.setStroke()
        shape.stroke()
        var y: CGFloat = 5
        let font = NSFont.menuFont(ofSize: 13)
        for item in items.items {
            if item.isSeparatorItem {
                NSColor.separatorColor.setFill()
                NSRect(x: 8, y: y + 4.5, width: bounds.width - 16, height: 1).fill()
                y += 10
                continue
            }
            let on = item.representedObject as? String == highlighted
            if on {
                NSColor.controlAccentColor.setFill()
                NSBezierPath(roundedRect: NSRect(x: 5, y: y, width: bounds.width - 10, height: Self.row),
                             xRadius: 4, yRadius: 4).fill()
            }
            let color: NSColor = on ? .white : item.isEnabled ? .labelColor : .tertiaryLabelColor
            (item.title as NSString).draw(at: NSPoint(x: 14, y: y + 3),
                                          withAttributes: [.font: font, .foregroundColor: color])
            if item.submenu != nil {
                ("›" as NSString).draw(at: NSPoint(x: bounds.width - 20, y: y + 2),
                                       withAttributes: [.font: font, .foregroundColor: color])
            }
            y += Self.row
        }
    }
}
