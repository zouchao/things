// N45 日历事件在列表里的位置和大小，在 Errand.app 得到的外观里也跑一遍（N24、N38）。
// 灰底块的左右边和任务行、分组标题的线是同一条（ListMetrics）；行距 16、块上下各留 8、块下面到任务 28。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class CalendarLookTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 28)

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private func at(_ hour: Int) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c.date(from: DateComponents(year: d.year, month: d.month, day: d.day, hour: hour))!
    }

    private func main() throws -> MainWindowController {
        let store = try CoreTaskStore.inMemory(today: d)
        let id = try store.create(title: "买牛奶", notes: "", in: .inbox, after: nil)
        try store.setWhen([id], .on(d, evening: false))
        let fake = FakeCalendarStore()
        fake.access = .granted
        fake.items = [CalendarInfo(id: "work", title: "工作", color: .fallback, sourceTitle: "iCloud")]
        fake.stored = [
            CalendarEvent(id: "b", title: "生日", start: at(0), end: at(0).addingTimeInterval(86_400),
                          isAllDay: true, calendarID: "work", calendarTitle: "工作"),
            CalendarEvent(id: "e1", title: "晨会", start: at(9), end: at(10), calendarID: "work", calendarTitle: "工作"),
            CalendarEvent(id: "e2", title: "周会", start: at(11), end: at(12), calendarID: "work", calendarTitle: "工作"),
            CalendarEvent(id: "e3", title: "明天的会", start: at(9).addingTimeInterval(86_400),
                          end: at(10).addingTimeInterval(86_400), calendarID: "work", calendarTitle: "工作"),
        ]
        let service = CalendarService(events: fake, preferences: CalendarPreferences(defaults: scratchDefaults()))
        service.log = { _ in }
        service.setEnabled(true)
        let controller = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                              dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                              defaults: scratchDefaults(), frameAutosaveName: nil)
        controller.list.calendar = service
        let window = try XCTUnwrap(controller.window)
        window.setFrame(NSRect(x: 100, y: 100, width: 900, height: 600), display: true)
        window.orderBack(nil)
        controller.show(.today)
        controller.list.tableForTesting.layoutSubtreeIfNeeded()
        return controller
    }

    func testEventRowsAreSixteenPointsWithEightOfPaddingAndAGapBelow() throws {
        let controller = try main()
        defer { controller.window?.close() }
        let table = controller.list.tableForTesting
        XCTAssertEqual(table.rect(ofRow: 0).height, TaskListModel.eventRowHeight + TaskListModel.eventBlockPadding)
        XCTAssertEqual(table.rect(ofRow: 1).height, TaskListModel.eventRowHeight)
        XCTAssertEqual(table.rect(ofRow: 2).height, TaskListModel.eventRowHeight + TaskListModel.eventBlockPadding
                       + TaskListModel.eventBlockGap)
        XCTAssertEqual(TaskListModel.eventRowHeight, 16)
        XCTAssertEqual(TaskListModel.eventBlockPadding, 8)
        // 事件在任务上面，任务行照旧 28。
        XCTAssertEqual(table.rect(ofRow: 0).minY, 0)
        XCTAssertEqual(table.rect(ofRow: 3).height, TaskListModel.rowHeight)
        XCTAssertLessThan(table.rect(ofRow: 2).maxY, table.rect(ofRow: 3).minY + 1)
    }

    /// 灰底块的左右边和复选框、线对齐，块下面到任务是空的。**浅色、深色各测一遍**（N45d）。
    ///
    /// 这个测试原来跟着系统外观走，本机外观设成「自动」时白天绿、傍晚红。查出来两个坑，都在取色这一侧：
    /// 1. **不能跨色彩空间比**。`bitmapImageRepForCachingDisplay` 给的位图标的是
    ///    `NSCalibratedRGBColorSpace`（gamma 1.8），里面写的却是 AppKit 画进去的 sRGB 数字：
    ///    深色下块外实测原始分量 0.1176/0.1216/0.1333，和 `Theme.bg` 深色（0x1E1F22）一模一样。
    ///    再 `usingColorSpace(.sRGB)` 就把这些数字当成 gamma 1.8 的值换算了一遍，0.1176 变成 0.1568
    ///    （差 0.039，超出 0.02 容差）；浅色下 1.0 还是 1.0、0.9647 只变 0.9719（差 0.007），
    ///    所以同一个坑在浅色里藏在容差下面，只在深色里露出来。**应用两边都画对了**，比的是取色方法。
    ///    这里直接比画进去的分量，不做色彩空间换算。
    /// 2. **期望色要在窗口的外观里解析**。`Theme` 的 token 是动态颜色，直接 `usingColorSpace` 解的是
    ///    当前绘图外观——没画过东西时那是系统外观，画过之后又可能是上一次绘制留下的那个，都不等于
    ///    这一页窗口的外观。所以要放进 `performAsCurrentDrawingAppearance`：撤回这一步，深色那一遍就红。
    func testTheGreyBlockLinesUpWithTheCheckboxColumnAndTheRules() throws {
        defer { NSApp.appearance = nil }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            NSApp.appearance = appearance
            let controller = try main()
            defer { controller.window?.close() }
            let window = try XCTUnwrap(controller.window)
            window.appearance = appearance
            let table = controller.list.tableForTesting
            XCTAssertEqual(table.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), name, "外观定住了")
            table.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(table.bitmapImageRepForCachingDisplay(in: table.bounds))
            table.cacheDisplay(in: table.bounds, to: rep)
            // 期望色在这一页真正绘制用的外观里解析（见上面第 2 条）。
            var block = NSColor.black, bg = NSColor.black
            table.effectiveAppearance.performAsCurrentDrawingAppearance {
                block = Theme.eventBlock.usingColorSpace(.sRGB)!
                bg = Theme.bg.usingColorSpace(.sRGB)!
            }
            // 光比「画出来的和 token 一致」不够：改了 token，画的和期望一起变，测试照样绿
            // （撤回检查时发现的）。所以把量到的颜色本身也钉住（N38 的量的值，浅色量自 quickfind-lists-311.png）。
            let measured: [NSAppearance.Name: (block: UInt32, bg: UInt32)] =
                [.aqua: (0xF6F7F8, 0xFFFFFF), .darkAqua: (0x26272B, 0x1E1F22)]
            let want = try XCTUnwrap(measured[name])
            XCTAssertEqual(block, Theme.rgb(want.block), "块色是量到的那个（\(name.rawValue)）")
            XCTAssertEqual(bg, Theme.rgb(want.bg), "正文底是量到的那个（\(name.rawValue)）")
            let y = 4 // 第一行的上内边距里：只有底色，没有字
            /// 位图里的分量就是画进去的 sRGB 数字，不转空间（见上面第 1 条）。
            // 位图是按窗口 backingScaleFactor 放大的（Retina 上 2×），下面这些坐标都是**点**，
            // 取像素前要换算到像素，否则读的是左上角四分之一那块（N54；写法照 ChecklistDesignTests）。
            // 1× 时 sx=sy=1，换算就是恒等，锁屏/非 Retina 下行为不变。
            let sx = CGFloat(rep.pixelsWide) / table.bounds.width
            let sy = CGFloat(rep.pixelsHigh) / table.bounds.height
            func same(_ x: Int, _ y: Int, _ want: NSColor) -> Bool {
                guard let got = rep.colorAt(x: Int(CGFloat(x) * sx), y: Int(CGFloat(y) * sy)) else { return false }
                return abs(got.redComponent - want.redComponent) < 0.02
                    && abs(got.greenComponent - want.greenComponent) < 0.02
                    && abs(got.blueComponent - want.blueComponent) < 0.02
            }
            let left = Int(ListMetrics.leading), right = Int(table.bounds.width - ListMetrics.trailing)
            XCTAssertTrue(same(left + 2, y, block), "块从复选框那条线开始（\(name.rawValue)）")
            XCTAssertTrue(same(right - 3, y, block), "块到线的右边为止（\(name.rawValue)）")
            XCTAssertTrue(same(left - 4, y, bg), "块左边外面是正文底（\(name.rawValue)）")
            XCTAssertTrue(same(right + 4, y, bg), "块右边外面是正文底（\(name.rawValue)）")
            // 块下面到第一个任务之间是空的。
            let gapY = Int(table.rect(ofRow: 2).maxY - 4)
            XCTAssertTrue(same(left + 2, gapY, bg), "块下面到任务之间是正文底（\(name.rawValue)）")
        }
    }

    /// 标签筛选条出现时事件块仍然整块在它下面：事件是表格里的行，表格排在头部下面，
    /// 所以筛选条变高（N44 的多胶囊筛选条）也不会压到事件块。筛选也不把事件筛掉。
    func testTheEventBlockStaysBelowTheTagFilterBar() throws {
        let controller = try main()
        defer { controller.window?.close() }
        let store = controller.store
        let tag = try store.createTag("跑腿")
        let ids = try store.query(.today).rows.map(\.id)
        try store.editTags(ids, add: [tag], remove: [])
        controller.show(.today)
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let bar = controller.headerBar
        XCTAssertFalse(bar.isHidden, "这一页有标签：筛选条在")
        XCTAssertNotNil(bar.tagBar.superview)
        let table = controller.list.tableForTesting
        XCTAssertEqual(controller.list.modelForTesting.rows.first?.kind, .event)
        // 头部（含筛选条）整体在表格上面；事件块是表格的第一行。内容视图不是翻转的，y 往上长。
        func tableIsBelowTheBar() -> Bool {
            let b = bar.convert(bar.bounds, to: content), t = table.convert(table.bounds, to: content)
            return content.isFlipped ? t.minY >= b.maxY : t.maxY <= b.minY
        }
        XCTAssertTrue(tableIsBelowTheBar(), "事件块在筛选条下面")
        // 筛选以后事件还在，位置不变。
        controller.list.setTagFilter(tag)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.list.modelForTesting.rows.first?.kind, .event)
        XCTAssertEqual(controller.list.modelForTesting.rows.filter { $0.kind == .event }.count, 3)
        XCTAssertTrue(tableIsBelowTheBar(), "筛选以后事件块还在筛选条下面")
    }

    /// N44 的多胶囊筛选条：⌘-点按选中三个标签以后，事件块还整块在条下面。
    /// 条不换行（放不下收进 ···，选中的那几个留在条上），高度还是 24；这里量的是真的画出来的
    /// 每个胶囊和表格：谁都不许压到表格上，窄窗口里也一样。筛选是交集，事件不跟着筛掉。
    func testTheEventBlockStaysBelowSeveralSelectedPills() throws {
        let controller = try main()
        defer { controller.window?.close() }
        let store = controller.store
        let ids = try store.query(.today).rows.map(\.id)
        for name in ["跑腿", "重要", "家里"] {
            let tag = try store.createTag(name)
            try store.editTags(ids, add: [tag], remove: [])
        }
        controller.show(.today)
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let bar = controller.headerBar
        let tagBar = bar.tagBar
        let table = controller.list.tableForTesting
        func rect(_ view: NSView) -> NSRect { view.convert(view.bounds, to: content) }
        // 内容视图不是翻转的，y 往上长；两种坐标系都说得通。
        func isAbove(_ a: NSRect, _ b: NSRect) -> Bool {
            content.isFlipped ? a.maxY <= b.minY + 0.5 : a.minY >= b.maxY - 0.5
        }
        func check(_ what: String) {
            XCTAssertEqual(tagBar.bounds.height, TagFilterBar.height, "条不换行，高度不变（\(what)）")
            XCTAssertEqual(tagBar.pills.filter(\.isSelectedPill).count, 3, "三个胶囊都是实心（\(what)）")
            XCTAssertTrue(isAbove(rect(bar), rect(table)), "整个头部在表格上面（\(what)）")
            let first = table.convert(table.rect(ofRow: 0), to: content)
            XCTAssertTrue(isAbove(rect(tagBar), first), "第一行事件在条下面（\(what)）")
            for pill in tagBar.pills where !pill.isHidden {
                let r = rect(pill)
                XCTAssertFalse(r.intersects(rect(table)), "胶囊「\(pill.title)」没有压到表格（\(what)）")
                XCTAssertTrue(isAbove(r, rect(table)), "胶囊「\(pill.title)」在表格上面（\(what)）")
            }
            let rows = controller.list.modelForTesting.rows
            XCTAssertEqual(rows.first?.kind, .event, "第一行还是事件（\(what)）")
            XCTAssertEqual(rows.filter { $0.kind == .event }.count, 3, "事件不跟着标签筛掉（\(what)）")
            XCTAssertEqual(rows.filter { $0.kind == .task }.count, 1, "三个标签是交集（\(what)）")
        }
        // 普通点按选第一个，⌘-点按加选第二、第三个。
        tagBar.pills[1].click(additive: false)
        tagBar.pills[2].click(additive: true)
        tagBar.pills[3].click(additive: true)
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.list.header.selectedTags.count, 3)
        check("宽窗口")
        // 窄到放不下：选中的三个均留在条上，剩下的进 ···。
        window.setFrame(NSRect(x: 100, y: 100, width: 420, height: 600), display: true)
        content.layoutSubtreeIfNeeded()
        XCTAssertFalse(tagBar.moreButton.isHidden, "放不下了，··· 在")
        XCTAssertEqual(tagBar.pills.dropFirst().filter { !$0.isHidden }.count, 3, "选中的都留在条上")
        check("窄窗口")
    }

    func testUpcomingEventsHaveNoBlock() throws {
        let controller = try main()
        defer { controller.window?.close() }
        controller.show(.upcoming)
        let model = controller.list.modelForTesting
        let events = model.rows.filter { $0.kind == .event }
        XCTAssertFalse(events.isEmpty)
        XCTAssertTrue(events.allSatisfy { $0.eventBlock == nil })
    }
}