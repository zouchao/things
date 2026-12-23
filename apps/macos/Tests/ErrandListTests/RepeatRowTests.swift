// I4：重复任务在列表和卡片里的样子，照 Things 3（repeating-list-mac.jpg、support 文章 2803564）。
// - 模板：标题前蓝色的循环箭头（不是标题后面的灰图标）；N13 起副本标题前是小灰箭头（Things 3.23）。
// - 「重复」列表：分组像随时，最后是灰色的「已暂停」组；每行是灰色日期块（一周内写星期，否则「9月2日」）+ 蓝箭头 + 标题。
// - 模板卡片：规则行（「每周一」）；副本卡片：「这是重复任务的一份副本」。
// - 模板里的清单不能勾（置灰，提示说明）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class RepeatRowTests: XCTestCase {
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

    private func template(_ store: CoreTaskStore, _ title: String, _ rule: String, in view: ViewID = .anytime) throws -> TaskID {
        let t = try store.create(title: title, notes: "", in: view, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: rule))
        return t
    }

    /// N13：箭头改成浅蓝圆底的徽章（Things 3.23），副本也有一个小灰箭头；细节见 RepeatLookTests。
    func testTemplatesHaveABlueCircleArrowBeforeTheTitleAndCopiesAGreyOne() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("意大利语")
        let t = try template(store, "练习", "FREQ=DAILY", in: .project(p))
        let c = controller(store, .project(p))
        let row = try cell(c, t)
        XCTAssertTrue(visible(row.repeatIcon))
        XCTAssertEqual(row.repeatMark, .badge, "the blue badge, like Things")
        XCTAssertLessThan(frame(row.repeatIcon, in: row).maxX, frame(row.titleLabel, in: row).minX, "in front of the title")
        XCTAssertFalse(visible(row.trailingIcons) && row.trailingIcons.arrangedSubviews.contains(row.repeatIcon))

        let copies = try store.repeatCopies(of: t)
        let today = controller(store, .today)
        let copyRow = try cell(today, try XCTUnwrap(copies.first).id)
        XCTAssertEqual(copyRow.repeatMark, .copy, "Things 3.23: a copy shows a little grey repeat icon")
    }

    func testTheRepeatingListHasGroupsAGreyPausedSectionAndADateChipPerRow() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let family = try store.createArea("家庭")
        let soon = try template(store, "倒垃圾", "FREQ=WEEKLY;BYDAY=TH")
        let later = try template(store, "体检", "FREQ=YEARLY;BYMONTH=9;BYMONTHDAY=2", in: .area(family))
        let paused = try template(store, "浇花", "FREQ=DAILY")
        try store.pauseRepeat([paused])
        let c = controller(store, .repeating)
        let headers = c.modelForTesting.rows.filter { $0.kind == .header }.map(\.title)
        XCTAssertEqual(headers, ["家庭", "已暂停"])
        XCTAssertEqual(c.modelForTesting.rows.filter { $0.kind == .task }.map(\.id), [soon, later, paused])

        let thursday = try cell(c, soon)
        XCTAssertTrue(visible(thursday.dateChip))
        XCTAssertEqual(thursday.dateChip.stringValue, "周四", "within a week: the weekday")
        let september = try cell(c, later)
        XCTAssertEqual(september.dateChip.stringValue, "9月2日")
        // 日期块 + 蓝箭头 + 标题，从左到右。
        XCTAssertLessThan(frame(september.dateChip, in: september).maxX, frame(september.repeatIcon, in: september).minX)
        XCTAssertLessThan(frame(september.repeatIcon, in: september).maxX, frame(september.titleLabel, in: september).minX)
        XCTAssertFalse(visible(try cell(c, paused).dateChip), "paused: no next date")
        XCTAssertFalse(visible(september.containerLabel), "grouped by area already, like Anytime")
        // 别的列表里没有日期块（模板也列在所属领域里）。
        XCTAssertFalse(visible(try cell(controller(store, .area(family)), later).dateChip))

        // 「已暂停」组标题是灰色的。
        let pausedHeader = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.kind == .header && $0.section == .paused })
        let header = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: pausedHeader, makeIfNecessary: true) as? SectionHeaderView)
        XCTAssertEqual(header.titleColorForTesting, Theme.fg2)
    }

    func testATemplateCardShowsItsRuleAndACopyCardSaysItIsACopy() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try template(store, "例会", "FREQ=MONTHLY;BYDAY=3TU")
        let c = controller(store, .repeating)
        c.selectIDs([t])
        c.expandCard(t)
        let card = try cell(c, t)
        XCTAssertTrue(visible(card.ruleButton))
        XCTAssertEqual(card.ruleButton.title, "每月第三个周二")
        XCTAssertFalse(visible(card.repeatChip))

        let copy = try store.createNextOccurrence(t)
        let up = controller(store, .upcoming)
        up.selectIDs([copy])
        up.expandCard(copy)
        let copyCard = try cell(up, copy)
        XCTAssertTrue(visible(copyCard.repeatChip))
        XCTAssertEqual(copyCard.repeatChip.title, "这是重复任务的一份副本")
        XCTAssertFalse(visible(copyCard.ruleButton))
    }

    func testChecklistItemsInATemplateCannotBeTicked() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "换滤芯", notes: "", in: .anytime, after: nil)
        try store.addChecklist(to: t, titles: ["拆旧"], after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=MONTHLY;BYMONTHDAY=1"))
        let c = controller(store, .repeating)
        c.selectIDs([t])
        c.expandCard(t)
        let card = try cell(c, t)
        let box = try XCTUnwrap(card.checklistRows.first?.box)
        XCTAssertFalse(box.isEnabled, "checklist items can't be ticked inside a template")
        XCTAssertEqual(box.toolTip, "模板里的清单不能勾选，请在副本里勾选")
        XCTAssertTrue(card.checklistRows.first?.field.isEditable == true, "titles can still be edited")

        // 副本里可以勾。
        let copy = try store.createNextOccurrence(t)
        let up = controller(store, .upcoming)
        up.selectIDs([copy])
        up.expandCard(copy)
        XCTAssertTrue(try XCTUnwrap(try cell(up, copy).checklistRows.first?.box).isEnabled)
    }
}

/// L4：重复项目（模板）用蓝色循环箭头代替进度饼（用户定的：侧边栏、列表、项目标题、移动菜单、所有项目，凡是它出现的地方）。
/// 模板项目只出现在它所在的领域、「重复」列表和它自己的标题上（Things 也不把模板放进侧边栏，副本才进）。
@MainActor
final class RepeatingProjectIconTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 21)

    private func cell(_ c: TaskListController, _ id: TaskID) throws -> TaskCellView {
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == id }, "row \(id)")
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        cell.frame.size = NSSize(width: c.view.frame.width, height: c.tableForTesting.rect(ofRow: row).height)
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    private func controller(_ store: CoreTaskStore, _ view: ViewID) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 700)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    private func visible(_ view: NSView) -> Bool { !view.isHiddenOrHasHiddenAncestor && view.alphaValue > 0 }

    func testATemplateProjectRowShowsTheRepeatArrowInPlaceOfThePie() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("家庭")
        let plain = try store.createProject("装修", area: area)
        let monthly = try store.createProject("月度复盘", area: area)
        _ = try store.create(title: "整理数据", notes: "", in: .project(monthly), after: nil)
        try store.setRepeat(monthly, RepeatSetting(mode: .schedule, rule: "FREQ=MONTHLY;BYMONTHDAY=1"))

        for view in [ViewID.area(area), .repeating] {
            let c = controller(store, view)
            let row = try cell(c, monthly)
            XCTAssertFalse(visible(row.projectPie), "\(view): no pie for a repeating project")
            XCTAssertTrue(visible(row.projectRepeatIcon), "\(view): the blue circle arrow instead")
            XCTAssertEqual(row.projectRepeatIcon.contentTintColor, Theme.repeatArrow)
            XCTAssertEqual(row.projectRepeatIcon.frame.midX, row.checkbox.frame.midX, accuracy: 0.5, "\(view): where the pie would be")
            XCTAssertFalse(visible(row.repeatIcon), "\(view): not a second arrow in front of the title")
            XCTAssertFalse(visible(row.checkbox))
        }
        let c = controller(store, .area(area))
        let normal = try cell(c, plain)
        XCTAssertTrue(visible(normal.projectPie), "an ordinary project keeps its pie")
        XCTAssertFalse(visible(normal.projectRepeatIcon))
    }

    func testARepeatingToDoTemplateKeepsItsCheckboxAndTheArrowBeforeTheTitle() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "倒垃圾", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=TH"))
        let row = try cell(controller(store, .repeating), t)
        XCTAssertTrue(visible(row.checkbox))
        XCTAssertTrue(visible(row.repeatIcon))
        XCTAssertFalse(visible(row.projectRepeatIcon))
    }
}
