// N45 日历事件在列表里的位置和大小，在 Errand.app 得到的外观里也跑一遍（N24、N38）。
// 灰底块的左右边和任务行、分组标题的线是同一条（ListMetrics）；行距 16、块上下各留 8、块下面到任务 28。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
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

    func testTheGreyBlockLinesUpWithTheCheckboxColumnAndTheRules() throws {
        let controller = try main()
        defer { controller.window?.close() }
        let table = controller.list.tableForTesting
        let rep = try XCTUnwrap(table.bitmapImageRepForCachingDisplay(in: table.bounds))
        table.cacheDisplay(in: table.bounds, to: rep)
        let y = 4 // 第一行的上内边距里：只有底色，没有字
        func same(_ x: Int, _ color: NSColor) -> Bool {
            guard let got = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            let want = color.usingColorSpace(.sRGB)!
            return abs(got.redComponent - want.redComponent) < 0.02
                && abs(got.greenComponent - want.greenComponent) < 0.02
                && abs(got.blueComponent - want.blueComponent) < 0.02
        }
        XCTAssertTrue(same(Int(ListMetrics.leading) + 2, Theme.eventBlock), "块从复选框那条线开始")
        XCTAssertTrue(same(Int(table.bounds.width - ListMetrics.trailing) - 3, Theme.eventBlock), "块到线的右边为止")
        XCTAssertTrue(same(Int(ListMetrics.leading) - 4, Theme.bg), "块左边外面是正文底")
        XCTAssertTrue(same(Int(table.bounds.width - ListMetrics.trailing) + 4, Theme.bg), "块右边外面是正文底")
        // 块下面到第一个任务之间是空的。
        let gapY = Int(table.rect(ofRow: 2).maxY - 4)
        let below = rep.colorAt(x: Int(ListMetrics.leading) + 2, y: gapY)?.usingColorSpace(.sRGB)
        let bg = Theme.bg.usingColorSpace(.sRGB)!
        XCTAssertEqual(below?.redComponent ?? 0, bg.redComponent, accuracy: 0.02)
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