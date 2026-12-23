// J1：行、卡片和分组标题上的图标用 Things 官方符号（ThingsSymbol），不再是 SF Symbols。
// - 行：今天 ★、今晚 🌙、重复箭头、截止日旗子；
// - 卡片：When / 截止日两行的图标，右下角 When 日历和截止日旗子按钮、规则行的箭头；
// - 今天列表的「今晚」标题前是月亮（list-today.jpg）；随时 / 某天的领域、项目标题前是领域立方体 / 项目饼。
// 真实核心 + 真实 NSTableView，不需要屏幕。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class ThingsSymbolWiringTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func controller(_ store: TaskStore, _ view: ViewID) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 800)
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

    private func header(_ c: TaskListController, _ section: TaskSection.Kind) throws -> SectionHeaderView {
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.kind == .header && $0.section == section },
                                "header \(section)")
        return try XCTUnwrap(c.tableView(c.tableForTesting, viewFor: nil, row: row) as? SectionHeaderView)
    }

    func testRowIconsAreThingsSymbols() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let star = try store.create(title: "借旅行指南", notes: "", in: .anytime, after: nil)
        try store.setWhen([star], .on(d, evening: false))
        let moon = try store.create(title: "收拾书包", notes: "", in: .anytime, after: nil)
        try store.setWhen([moon], .on(d, evening: true))
        let due = try store.create(title: "报销", notes: "", in: .anytime, after: nil)
        try store.setDeadline([due], d)
        let italian = try store.createProject("意大利语")
        let repeating = try store.create(title: "练习", notes: "", in: .project(italian), after: nil)
        try store.setRepeat(repeating, RepeatSetting(mode: .schedule, rule: "FREQ=DAILY"))
        let c = controller(store, .anytime)
        XCTAssertEqual(ThingsSymbol.symbol(of: try cell(c, star).starIcon.image), .today)
        XCTAssertEqual(ThingsSymbol.symbol(of: try cell(c, moon).eveningIcon.image), .evening)
        let flag = try cell(c, due).deadlineFlag
        XCTAssertEqual(ThingsSymbol.symbol(of: flag.image), .deadline)
        XCTAssertEqual(flag.contentTintColor, Theme.deadlineIcon, "the flag is tinted from the token")
        let arrow = try cell(controller(store, .project(italian)), repeating).repeatIcon
        XCTAssertEqual(ThingsSymbol.symbol(of: arrow.image), .repeat)
        // N13：模板是蓝色圆底的徽章（Things 3.23），颜色画在图里，不靠 tint。
        XCTAssertNil(arrow.contentTintColor)
    }

    func testCardDateRowsAndAddButtonsUseThingsSymbols() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let plain = try store.create(title: "学习英语", notes: "", in: .anytime, after: nil)
        let today = try store.create(title: "交报告", notes: "", in: .anytime, after: nil)
        try store.setWhen([today], .on(d, evening: false))
        try store.setDeadline([today], LocalDay(year: 2026, month: 12, day: 24))
        let later = try store.create(title: "体检", notes: "", in: .anytime, after: nil)
        try store.setWhen([later], .on(d.adding(days: 5), evening: false))
        let evening = try store.create(title: "订餐厅", notes: "", in: .anytime, after: nil)
        try store.setWhen([evening], .on(d, evening: true))
        let someday = try store.create(title: "学钢琴", notes: "", in: .anytime, after: nil)
        try store.setWhen([someday], .someday)
        let c = controller(store, .anytime)

        c.expandCard(plain)
        let empty = try cell(c, plain)
        XCTAssertEqual(ThingsSymbol.symbol(of: empty.addWhenButton.image), .when, "the When button is the Things calendar")
        XCTAssertEqual(ThingsSymbol.symbol(of: empty.addDeadlineButton.image), .deadline)
        XCTAssertEqual(empty.addWhenButton.contentTintColor, Theme.fg2, "grey like the other card icons")

        for (id, view, want) in [(today, ViewID.anytime, ThingsSymbol.today), (evening, .anytime, .evening),
                                 (later, .upcoming, .upcoming), (someday, .someday, .someday)] {
            let list = controller(store, view)
            list.expandCard(id)
            XCTAssertEqual(ThingsSymbol.symbol(of: try cell(list, id).whenRow.button.image), want, "\(view)")
        }
        c.expandCard(today)
        XCTAssertEqual(ThingsSymbol.symbol(of: try cell(c, today).deadlineRow.button.image), .deadline)
    }

    func testTheEveningHeaderInTodayHasTheMoonInFront() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "完成报销单", notes: "", in: .today, after: nil)
        let b = try store.create(title: "订餐厅", notes: "", in: .today, after: a)
        try store.setWhen([b], .on(d, evening: true))
        let c = controller(store, .today)
        let evening = try header(c, .evening)
        XCTAssertEqual(evening.style, .evening(L10n["section.evening"]))
        XCTAssertFalse(evening.icon.isHidden)
        XCTAssertEqual(ThingsSymbol.symbol(of: evening.icon.image), .evening)
        evening.frame = NSRect(x: 0, y: 0, width: 600, height: 40)
        evening.layoutSubtreeIfNeeded()
        XCTAssertLessThan(evening.icon.frame.maxX, evening.label.frame.minX, "the moon before the words")
        XCTAssertEqual(evening.label.font?.fontDescriptor.symbolicTraits.contains(.bold), true, "bold like Things")
    }

    func testAreaAndProjectGroupHeadersUseTheAreaAndProjectSymbols() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let family = try store.createArea("家庭")
        let rome = try store.createProject("罗马度假", area: family)
        _ = try store.create(title: "叫水管工", notes: "", in: .area(family), after: nil)
        _ = try store.create(title: "订机票", notes: "", in: .project(rome), after: nil)
        let c = controller(store, .anytime)
        let area = try header(c, .container(.area, id: family, title: "家庭"))
        XCTAssertEqual(ThingsSymbol.symbol(of: area.icon.image), .area)
        // K3：内容区里领域是绿色立方体；项目是蓝色的真实进度饼（不是固定的符号）。
        XCTAssertEqual(area.icon.contentTintColor, Theme.areaContent)
        let project = try header(c, .container(.project, id: rome, title: "罗马度假"))
        XCTAssertTrue(project.icon.isHidden)
        XCTAssertFalse(project.pie.isHidden)
        XCTAssertEqual(project.pie.color, Theme.projectContent)
    }
}
