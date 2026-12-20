// 用户报告（对照 Things 的截图）：展开的卡片里看不到备注；没有清单时也显示「清单项」那一格；
// 没有添加日期、标签、截止日的入口。Things 的卡片：
// - 备注总在标题下面，空的时候显示灰色的「备注」提示；
// - 清单只有有清单项时才出现；没有时右下角一个清单图标，点了才出现第一格；
// - 右下角只为还没设置的属性放图标（日期、标签、清单、截止日），点图标打开对应的编辑；已设置的在左下角是芯片。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookList

@MainActor
final class CardContentsTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func controller(_ store: CoreTaskStore) -> TaskListController {
        let c = TaskListController(store: store, view: .anytime)
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    private func card(_ c: TaskListController, _ id: TaskID) throws -> TaskCellView {
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == id })
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    func testEmptyNotesShowAPlaceholder() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "学习英语", notes: "", in: .anytime, after: nil)
        let c = controller(store)
        c.expandCard(a)
        let cell = try card(c, a)
        XCTAssertEqual(cell.notesView.placeholderText, "备注", "an empty notes box says where to type")
        XCTAssertFalse(cell.notesView.isHiddenOrHasHiddenAncestor)
    }

    func testNoChecklistUntilAskedForAndAnIconToAddOne() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "学习英语", notes: "", in: .anytime, after: nil)
        let c = controller(store)
        c.expandCard(a)
        let cell = try card(c, a)
        XCTAssertTrue(cell.checklistStack.isHidden, "no checklist items: no checklist and no new-item field")
        XCTAssertFalse(cell.addChecklistButton.isHidden, "a checklist icon at the bottom right instead")
        let collapsedHeight = c.tableForTesting.rect(ofRow: c.modelForTesting.rows.firstIndex { $0.id == a }!).height

        cell.addChecklistButton.performClick(nil)

        let after = try card(c, a)
        XCTAssertFalse(after.checklistStack.isHidden, "clicking it shows the first item field")
        XCTAssertTrue(after.addChecklistButton.isHidden, "and the icon goes away")
        XCTAssertGreaterThan(c.tableForTesting.rect(ofRow: c.modelForTesting.rows.firstIndex { $0.id == a }!).height,
                             collapsedHeight, "the card grows to fit the field")
    }

    func testAnExistingChecklistShowsWithoutTheIcon() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "打包", notes: "", in: .anytime, after: nil)
        try store.addChecklist(to: a, titles: ["衣服"], after: nil)
        let c = controller(store)
        c.expandCard(a)
        let cell = try card(c, a)
        XCTAssertFalse(cell.checklistStack.isHidden)
        XCTAssertTrue(cell.addChecklistButton.isHidden)
    }

    func testIconsOnlyForWhatIsNotSetAndEachOpensItsEditor() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "学习英语", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "交报告", notes: "", in: .anytime, after: a)
        try store.setWhen([b], .on(d, evening: false))
        try store.setDeadline([b], LocalDay(year: 2026, month: 12, day: 24))
        let c = controller(store)
        var requested: [String] = []
        c.onRequestCommand = { requested.append($0) }

        c.expandCard(a)
        let plain = try card(c, a)
        XCTAssertFalse(plain.addWhenButton.isHidden, "no date: calendar icon")
        XCTAssertFalse(plain.addTagsButton.isHidden, "tags icon")
        XCTAssertFalse(plain.addDeadlineButton.isHidden, "no deadline: flag icon")
        plain.addWhenButton.performClick(nil)
        plain.addTagsButton.performClick(nil)
        plain.addDeadlineButton.performClick(nil)
        XCTAssertEqual(requested, ["when.jump_start", "tags.edit", "deadline.set"], "the same commands as the menu and keys")

        c.expandCard(b)
        let set = try card(c, b)
        XCTAssertTrue(set.addWhenButton.isHidden, "a date is set: its chip, no icon")
        XCTAssertTrue(set.addDeadlineButton.isHidden, "a deadline is set: its chip, no icon")
        XCTAssertFalse(set.whenChip.isHidden)
        XCTAssertFalse(set.deadlineChip.isHidden)
    }

    func testTheCardIsTallEnoughForItsContents() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "打包", notes: "第一行\n第二行\n第三行", in: .anytime, after: nil)
        try store.addChecklist(to: a, titles: ["衣服", "鞋", "充电器"], after: nil)
        let c = controller(store)
        c.expandCard(a)
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == a })
        let cell = try card(c, a)
        cell.frame.size.height = c.tableForTesting.rect(ofRow: row).height
        cell.layoutSubtreeIfNeeded()
        let notes = try XCTUnwrap(cell.notesView.enclosingScrollView)
        XCTAssertGreaterThanOrEqual(notes.frame.height, 3 * 15, "three lines of notes fit")
        for name in ["title", "checklist", "icons"] {
            let view: NSView = name == "title" ? cell.titleField : name == "checklist" ? cell.checklistStack : cell.addTagsButton
            XCTAssertTrue(cell.bounds.contains(view.convert(view.bounds, to: cell)), "\(name) inside the card")
        }
    }
}
