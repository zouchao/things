// 用户报告（对照 Things 的截图）：展开的卡片里看不到备注；没有清单时也显示「清单项」那一格；
// 没有添加日期、标签、截止日的入口。Things 的卡片：
// - 备注总在标题下面，空的时候显示灰色的「备注」提示；
// - 清单只有有清单项时才出现；没有时右下角一个清单图标，点了才出现第一格；
// - 右下角只为还没设置的属性放图标（日期、标签、清单、截止日），点图标打开对应的编辑；已设置的在左下角是芯片。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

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
        XCTAssertNotNil(after.pendingChecklist, "a new, still empty item")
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
        plain.addDeadlineButton.performClick(nil)
        XCTAssertEqual(requested, ["when.jump_start", "deadline.set"], "the same commands as the menu and keys")
        // 标签图标原地变成输入框（H3，CardTagFieldTests），不发命令、不弹窗。
        plain.addTagsButton.performClick(nil)
        XCTAssertEqual(requested, ["when.jump_start", "deadline.set"])
        XCTAssertTrue(try card(c, a).isEditingTags)

        c.expandCard(b)
        let set = try card(c, b)
        XCTAssertTrue(set.addWhenButton.isHidden, "a date is set: its own row, no icon")
        XCTAssertTrue(set.addDeadlineButton.isHidden, "a deadline is set: its own row, no icon")
        XCTAssertFalse(set.whenRow.isHidden)
        XCTAssertFalse(set.deadlineRow.isHidden)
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

/// 用户看不到备注。真实应用里的诊断日志：备注滚动框 668 宽，但里面的文本视图宽度是 0（text=(0,0,0,84)），
/// 60 个字全排在 0 宽的一列里，什么都画不出来。文本视图建的时候是零尺寸，没有跟着滚动框变宽：
/// 卡片第一次布局时滚动框还是 0 宽，之后滚动框变宽了，文本视图停在 0。
@MainActor
final class CardNotesWidthTests: XCTestCase {
    func testTheNotesTextFollowsTheWidthOfItsBoxAfterTheCardWidens() throws {
        L10n.current = Localizer(languages: ["zh-Hans"])
        let cell = TaskCellView(identifier: NSUserInterfaceItemIdentifier("TaskRow"))
        var row = TaskListModel.Row(id: "a", title: "Stephen Wolfram自述")
        row.notes = "https://www.ruanyifeng.com/blog/2011/07/stephen_wolfram.html"
        // 第一次布局时还没有宽度（真实应用里卡片刚建好时就是这样）
        cell.frame = NSRect(x: 0, y: 0, width: 0, height: 184)
        cell.configure(row, task: nil, expanded: true, draft: nil, today: LocalDay(year: 2026, month: 12, day: 18))
        cell.layoutSubtreeIfNeeded()
        // 之后得到真实宽度
        cell.frame = NSRect(x: 0, y: 0, width: 720, height: 184)
        cell.layoutSubtreeIfNeeded()
        let box = try XCTUnwrap(cell.notesView.enclosingScrollView)
        // 真实应用里的状态：滚动框已经变宽，文本视图却停在 0 宽（诊断日志 text=(0,0,0,84)）。
        // 不管是哪一步漏了，下一次布局都要把它拉回滚动框的宽度。
        cell.notesView.setFrameSize(NSSize(width: 0, height: cell.notesView.frame.height))
        box.needsLayout = true
        cell.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(box.frame.width, 580, "the notes box is wide")
        XCTAssertEqual(cell.notesView.frame.width, box.contentSize.width, accuracy: 1,
                       "the text inside it is as wide as the box, not 0")
    }
}

/// 笔记行（N31）和任务行共用一种单元格，滚动时来回复用：图标、复选框、卡片里的按钮每次都要按这一行重新摆。
@MainActor
final class NoteCellReuseTests: XCTestCase {
    func testACellGoesFromNoteToToDoAndBack() {
        L10n.current = Localizer(languages: ["zh-Hans"])
        let cell = TaskCellView(identifier: NSUserInterfaceItemIdentifier("TaskRow"))
        cell.frame = NSRect(x: 0, y: 0, width: 600, height: 184)
        var note = TaskListModel.Row(id: "n", title: "")
        note.isNote = true
        let todo = TaskListModel.Row(id: "t", title: "")
        for (row, isNote) in [(note, true), (todo, false), (note, true)] {
            cell.configure(row, task: nil, expanded: true, draft: nil, today: LocalDay(year: 2026, month: 12, day: 18))
            XCTAssertEqual(cell.noteIcon.isHidden, !isNote)
            XCTAssertEqual(cell.checkbox.isHidden, isNote)
            XCTAssertEqual(cell.addDeadlineButton.isHidden, isNote)
            XCTAssertEqual(cell.titleField.placeholderString, isNote ? "新笔记" : "新任务")
            XCTAssertEqual(cell.accessibilityLabel(), isNote ? "新笔记，笔记" : "新任务，未完成")
        }
    }
}
