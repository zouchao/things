// N13：重复任务在各个列表里的样子，照 Things 3.23（2026-08-21）。
// 博客「Repeating To-Dos, Refined」：「Repeating to-dos now show a regular checkbox, just like any other to-do」，
// 「All generated copies of repeating to-dos now show a little grey repeat icon」；
// Before / Now 两张图（repeat-upcoming-before-323.png / repeat-upcoming-since-323.png）：以前复选框的位置是灰色循环箭头、
// 不能勾；现在是普通复选框，标题前一个浅蓝圆底的蓝箭头。用户的截图（upcoming-repeat-mac-user.png）是 3.23 以前的样子。
// - 模板、计划里还没生成的期次：普通复选框 + 标题前的蓝色圆底箭头；
// - 生成的副本：普通复选框 + 标题前的小灰箭头；
// - 没有外框（虚线框、实线框是 Errand 自己加的，Things 没有）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class RepeatLookTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    /// 2026-12-21 周一。
    private let d = LocalDay(year: 2026, month: 12, day: 21)

    private func controller(_ store: CoreTaskStore, _ view: ViewID) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 700)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    private func cell(_ c: TaskListController, _ id: TaskID) throws -> TaskCellView {
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == id }, "row \(id)")
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        cell.frame.size = NSSize(width: c.view.frame.width, height: c.tableForTesting.rect(ofRow: row).height)
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    private func frame(_ view: NSView, in cell: NSView) -> NSRect { view.convert(view.bounds, to: cell) }
    private func visible(_ view: NSView) -> Bool { !view.isHiddenOrHasHiddenAncestor && view.alphaValue > 0 }

    private func weekly(_ store: CoreTaskStore, _ title: String, in view: ViewID = .anytime) throws -> TaskID {
        let t = try store.create(title: title, notes: "", in: view, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=TH"))
        return t
    }

    /// 行背景画出来：左边缘（原来画框的地方）和背景一样，没有线。
    private func assertNoFrame(_ c: TaskListController, _ id: TaskID, appearance: NSAppearance.Name,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let index = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == id })
        let rowView = try XCTUnwrap(c.tableView(c.tableForTesting, rowViewForRow: index))
        rowView.appearance = NSAppearance(named: appearance)
        rowView.frame = NSRect(x: 0, y: 0, width: 600, height: 44)
        let rep = try XCTUnwrap(rowView.bitmapImageRepForCachingDisplay(in: rowView.bounds))
        rep.size = rowView.bounds.size
        rowView.cacheDisplay(in: rowView.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / rowView.bounds.width
        func alpha(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
            rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? 0
        }
        // 原来的框：x = 4.5、y = 2.5 起的圆角矩形，1pt 描边。
        for x in stride(from: 3.0, through: 6.0, by: 0.5) {
            XCTAssertEqual(alpha(x, 22), 0, "nothing drawn at x=\(x): no frame", file: file, line: line)
        }
        for y in stride(from: 1.5, through: 4.0, by: 0.5) {
            XCTAssertEqual(alpha(300, y), 0, "nothing drawn at y=\(y): no frame", file: file, line: line)
        }
    }

    // MARK: 计划里的期次（还没生成）

    func testAnUpcomingOccurrenceHasARegularCheckboxAndTheBlueBadgeBeforeTheTitleAndNoFrame() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try weekly(store, "倒垃圾")
        let c = controller(store, .upcoming)
        let forecast = try XCTUnwrap(c.modelForTesting.rows.first { $0.repeatStyle == .forecast })
        let row = try cell(c, forecast.id)
        XCTAssertTrue(visible(row.checkbox), "a regular checkbox, like any other to-do (Things 3.23)")
        XCTAssertTrue(row.checkbox.isEnabled)
        XCTAssertEqual(row.checkbox.image?.accessibilityDescription, L10n["status.open"], "the ordinary open box, not dashed, not an arrow")
        XCTAssertEqual(row.repeatMark, .badge)
        XCTAssertTrue(visible(row.repeatIcon))
        XCTAssertLessThan(frame(row.checkbox, in: row).maxX, frame(row.repeatIcon, in: row).minX)
        XCTAssertLessThan(frame(row.repeatIcon, in: row).maxX, frame(row.titleLabel, in: row).minX, "in front of the title")
        XCTAssertFalse(visible(row.projectRepeatIcon), "nothing in the checkbox slot")
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            try assertNoFrame(c, forecast.id, appearance: appearance)
        }
    }

    func testClickingTheCheckboxOfAnUpcomingOccurrenceCompletesItEarly() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try weekly(store, "倒垃圾")
        let c = controller(store, .upcoming)
        let forecast = try XCTUnwrap(c.modelForTesting.rows.first { $0.repeatStyle == .forecast })
        let row = try cell(c, forecast.id)
        row.checkbox.performClick(nil)
        XCTAssertEqual(try store.repeatCopies(of: t).map(\.status), [.completed], "checked off early, like Things")
        XCTAssertEqual(c.lastAnnouncement, L10n.format("repeat.completed_early", L10n.format("date.month_day", 12, 24)))
    }

    // MARK: 生成的副本

    func testAGeneratedCopyHasACheckboxAndASmallGreyRepeatIconAndNoFrame() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "浇花", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=DAILY"))
        let copy = try XCTUnwrap(try store.repeatCopies(of: t).first).id
        for view in [ViewID.today, .anytime] {
            let c = controller(store, view)
            let row = try cell(c, copy)
            XCTAssertTrue(visible(row.checkbox), "\(view)")
            XCTAssertEqual(row.repeatMark, .copy, "\(view): the little grey repeat icon (Things 3.23)")
            XCTAssertTrue(visible(row.repeatIcon), "\(view)")
            XCTAssertEqual(row.repeatIcon.contentTintColor, Theme.repeatCopyIcon, "grey, not blue")
            XCTAssertLessThan(frame(row.repeatIcon, in: row).maxX, frame(row.titleLabel, in: row).minX)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                try assertNoFrame(c, copy, appearance: appearance)
            }
        }
        // 提前生成的下一份（Create Next Copy）在计划里也是灰箭头。
        let next = try store.createNextOccurrence(t)
        XCTAssertEqual(try cell(controller(store, .upcoming), next).repeatMark, .copy)
    }

    func testAnOrdinaryToDoHasNoRepeatIcon() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let plain = try store.create(title: "普通", notes: "", in: .anytime, after: nil)
        let row = try cell(controller(store, .anytime), plain)
        XCTAssertNil(row.repeatMark)
        XCTAssertFalse(visible(row.repeatIcon))
    }

    // MARK: 模板

    func testATemplateHasACheckboxAndTheBlueBadgeInItsListAndInTheRepeatingList() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("意大利语")
        let t = try weekly(store, "练习", in: .project(p))
        for view in [ViewID.project(p), .repeating] {
            let c = controller(store, view)
            let row = try cell(c, t)
            XCTAssertTrue(visible(row.checkbox), "\(view)")
            XCTAssertEqual(row.repeatMark, .badge, "\(view)")
            XCTAssertEqual(row.repeatIcon.contentTintColor, nil, "the badge carries its own colours")
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                try assertNoFrame(c, t, appearance: appearance)
            }
        }
    }

    /// 文章 2803564：「Templates and their copies appear in the Repeating list」。提前生成的副本：日期块 + 灰箭头 + 标题，
    /// 排在模板前面（日期更早）。
    func testAnUpcomingCopyIsListedInTheRepeatingListWithItsDateAndTheGreyArrow() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try weekly(store, "倒垃圾")
        let copy = try store.createNextOccurrence(t)
        let c = controller(store, .repeating)
        XCTAssertEqual(c.modelForTesting.rows.filter { $0.kind == .task }.map(\.id), [copy, t])
        let row = try cell(c, copy)
        XCTAssertEqual(row.dateChip.stringValue, "周四")
        XCTAssertEqual(row.repeatMark, .copy)
        XCTAssertEqual(try cell(c, t).dateChip.stringValue, "12月31日", "the template's next one after the copy")
    }

    /// 蓝色圆底箭头自己画颜色：浅色和深色下圆底的颜色不一样（跟着外观）。
    func testTheBadgeFollowsTheAppearance() throws {
        func disc(_ name: NSAppearance.Name) throws -> NSColor {
            let image = RepeatMarkImage.badge(size: 16)
            var color: NSColor?
            try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                rep.size = NSSize(width: 16, height: 16)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                image.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16))
                NSGraphicsContext.restoreGraphicsState()
                color = rep.colorAt(x: 3, y: 16) // 圆底的左边，箭头外面
            }
            return try XCTUnwrap(color)
        }
        let light = try disc(.aqua), dark = try disc(.darkAqua)
        XCTAssertGreaterThan(light.alphaComponent, 0.9, "a filled disc")
        XCTAssertGreaterThan(light.blueComponent, light.redComponent, "light blue")
        XCTAssertLessThan(dark.brightnessComponent, light.brightnessComponent, "darker disc in dark mode")
    }

    // MARK: 读屏

    func testVoiceOverSaysWhatKindOfRepeatingRowItIs() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let home = try store.createArea("家务")
        let t = try weekly(store, "倒垃圾", in: .area(home))
        func expect(_ c: TaskListController, _ id: TaskID, _ text: String, line: UInt = #line) throws {
            let label = try cell(c, id).accessibilityLabel() ?? ""
            XCTAssertTrue(label.contains(text), label, line: line)
        }
        try expect(controller(store, .repeating), t, "重复，下一次 周四")
        try expect(controller(store, .area(home)), t, "重复任务")

        let up = controller(store, .upcoming)
        let forecast = try XCTUnwrap(up.modelForTesting.rows.first { $0.repeatStyle == .forecast })
        try expect(up, forecast.id, "重复任务，12月24日这一期")

        let copy = try store.createNextOccurrence(t)
        try expect(controller(store, .upcoming), copy, "重复任务的副本")
    }

    func testVoiceOverInEnglish() throws {
        L10n.current = Localizer(languages: ["en"])
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try weekly(store, "Trash")
        let row = try cell(controller(store, .repeating), t)
        XCTAssertTrue((row.accessibilityLabel() ?? "").contains("repeats, next on Thu"), row.accessibilityLabel() ?? "")
    }
}
