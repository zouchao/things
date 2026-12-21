// 截图探针（不是测试）：设置 DAYBOOK_REPEAT_SHOTS=<目录> 才跑。I4：重复任务，浅色、深色各一张，对照 Things：
// - daybook-repeat-dialog：重复对话框，每月第三个周二 + 每月最后一个工作日，添加截止日期、提前 5 天和说明行；
// - daybook-repeat-list：「重复」列表（repeating-list-mac.jpg）：不属于领域的在最前，领域、项目分组，
//   每行灰色日期块 + 蓝箭头 + 标题，最后是灰色的「已暂停」；
// - daybook-repeat-template-card：打开的模板卡片，规则行「每月第三个周二」，旁边是弹出的规则菜单。
// 用 cacheDisplay 画（锁屏时也画得出来）；对话框是弹窗，直接画它的视图；规则菜单画成同样的列表。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class RepeatShotProbe: XCTestCase {
    func testCaptureRepeating() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_REPEAT_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_REPEAT_SHOTS=<dir>")
        let saved = L10n.current
        L10n.current = Localizer(languages: ["zh-Hans"])
        defer { L10n.current = saved }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 21))
            let family = try store.createArea("家庭")
            let work = try store.createArea("工作")
            let hobbies = try store.createArea("爱好")
            func template(_ title: String, _ rule: String, _ view: ViewID, lead: Int? = nil) throws -> TaskID {
                let t = try store.create(title: title, notes: "", in: view, after: nil)
                try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: rule, leadDays: lead))
                return t
            }
            _ = try template("倒垃圾", "FREQ=WEEKLY;BYDAY=TH", .anytime)
            _ = try template("预约体检", "FREQ=YEARLY;BYMONTH=9;BYMONTHDAY=2", .area(family))
            _ = try template("续签护照", "FREQ=YEARLY;BYMONTH=9;BYMONTHDAY=9", .area(family))
            let recap = try template("写月度总结", "FREQ=MONTHLY;BYDAY=3TU", .area(work))
            _ = try template("准备一对一", "FREQ=WEEKLY;BYDAY=MO", .area(work))
            _ = try template("意大利语练习", "FREQ=MONTHLY;BYMONTHDAY=9", .area(hobbies))
            let paused = try template("看看有什么聚会", "FREQ=MONTHLY;BYDAY=1SA", .area(hobbies))
            try store.pauseRepeat([paused])
            try store.addChecklist(to: recap, titles: ["收集数据", "写初稿"], after: nil)

            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 960, height: 640), display: true)
            window.orderFront(nil)
            let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
            func settle() {
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            }
            func png(_ view: NSView, _ file: String, extra: ((NSRect) -> Void)? = nil) throws {
                view.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let base = NSImage(size: view.bounds.size)
                base.addRepresentation(rep)
                let out = NSImage(size: view.bounds.size, flipped: false) { rect in
                    base.draw(in: rect)
                    extra?(rect)
                    return true
                }
                let tiff = try XCTUnwrap(out.tiffRepresentation)
                let data = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: "\(dir)/\(file)-\(name).png"))
            }
            let content = try XCTUnwrap(window.contentView?.superview ?? window.contentView)

            // 1. 「重复」列表。
            main.show(.repeating)
            settle()
            try png(content, "daybook-repeat-list")

            // 2. 模板卡片 + 规则菜单。
            main.list.selectIDs([recap])
            main.list.expandCard(recap)
            settle()
            let cell = try XCTUnwrap(main.list.cellView(recap))
            let menuView = RuleMenuPicture(menu: cell.ruleMenu())
            menuView.appearance = NSAppearance(named: appearance)
            let anchor = cell.ruleButton.convert(cell.ruleButton.bounds, to: content)
            try png(content, "daybook-repeat-template-card") { _ in
                let rep = menuView.bitmapImageRepForCachingDisplay(in: menuView.bounds)!
                menuView.cacheDisplay(in: menuView.bounds, to: rep)
                let image = NSImage(size: menuView.bounds.size)
                image.addRepresentation(rep)
                let y = content.isFlipped ? content.bounds.height - anchor.minY : anchor.minY
                image.draw(in: NSRect(x: anchor.minX, y: y - menuView.bounds.height - 4,
                                      width: menuView.bounds.width, height: menuView.bounds.height))
            }
            main.list.collapseCard()

            // 3. 对话框：每月第三个周二 + 每月最后一个工作日，截止日提前 5 天。
            let picker = RepeatPickerController(localizer: Localizer(languages: ["zh-Hans"]), store: store,
                                                existing: try store.repeatRule(recap)) { _ in }
            _ = picker.view
            picker.addRule(after: 0)
            picker.setRule(.nth(-1, .workday), at: 1)
            picker.apply { m in
                m.addsDeadline = true
                m.leadDays = 5
                m.reminderTime = "09:00"
            }
            let host = NSWindow(contentRect: NSRect(origin: .zero, size: picker.preferredSize), styleMask: [.borderless],
                                backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.appearance = NSAppearance(named: appearance)
            let backdrop = ThemedBackgroundView(color: .windowBackgroundColor)
            backdrop.frame = NSRect(origin: .zero, size: picker.preferredSize)
            picker.view.frame = backdrop.bounds
            picker.view.autoresizingMask = [.width, .height]
            backdrop.addSubview(picker.view)
            host.contentView = backdrop
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            try png(backdrop, "daybook-repeat-dialog")
            host.close()
            window.close()
        }
    }
}

/// 把 NSMenu 画成一张图（截图里弹出的菜单）：每项一行，分隔线，不可用的灰字。
private final class RuleMenuPicture: NSView {
    let items: NSMenu
    static let row: CGFloat = 22

    init(menu: NSMenu) {
        items = menu
        let height = menu.items.reduce(CGFloat(10)) { $0 + ($1.isSeparatorItem ? 10 : Self.row) }
        super.init(frame: NSRect(x: 0, y: 0, width: 170, height: height))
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
        for item in items.items {
            if item.isSeparatorItem {
                NSColor.separatorColor.setFill()
                NSRect(x: 8, y: y + 4.5, width: bounds.width - 16, height: 1).fill()
                y += 10
                continue
            }
            let color: NSColor = item.isEnabled ? .labelColor : .tertiaryLabelColor
            (item.title as NSString).draw(at: NSPoint(x: 14, y: y + 3),
                                          withAttributes: [.font: NSFont.menuFont(ofSize: 13), .foregroundColor: color])
            y += Self.row
        }
    }
}
