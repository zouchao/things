// E1：列表行和展开的卡片对照 Things 3（docs/things-reference/list-*.jpg）。
// - 标题紧挨复选框；⭐ / 🌙 / 🔄 只在适用时插在复选框和标题之间（今天列表里不显示 ⭐）；
// - 标题后面 📄 ☰ 和灰色描边的标签胶囊，没有「0/1」文字；
// - 聚合列表里项目 / 领域名在标题下面一行灰字，行变高；截止日在最右边是红旗 + 相对日期；某天里复选框是虚线；
// - 卡片：清单没有常驻的空行，回车新建、空项回车 / ⌫ 删掉；拖动把手改顺序；日期各占一行；备注里的网址是链接。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class ThingsRowTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func controller(_ store: CoreTaskStore, _ view: ViewID, width: CGFloat = 600) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        c.view.frame = NSRect(x: 0, y: 0, width: width, height: 700)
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

    /// 方框图标实际画出来的右边（SF Symbol「square」在 28pt 热区里居中，约 16pt 宽）。
    private func boxRight(_ cell: TaskCellView) -> CGFloat {
        let hit = frame(cell.checkbox, in: cell)
        return hit.midX + 8
    }

    private func visible(_ view: NSView) -> Bool { !view.isHiddenOrHasHiddenAncestor && view.alphaValue > 0 }

    // MARK: 某天里的项目行（H2，list-someday.jpg）

    func testASomedayProjectRowShowsAGreyPieAndItsOpenCountInABox() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("建树屋")
        let a = try store.create(title: "a", notes: "", in: .project(p), after: nil)
        _ = try store.create(title: "b", notes: "", in: .project(p), after: a)
        _ = try store.create(title: "c", notes: "", in: .project(p), after: a)
        try store.setStatus([a], .completed)
        try store.setWhen([p], .someday)
        let plain = try store.create(title: "买墨盒", notes: "", in: .someday, after: nil)
        let c = controller(store, .someday)
        let row = try cell(c, p)
        XCTAssertTrue(visible(row.projectPie), "the project row shows a pie instead of a checkbox")
        XCTAssertNil(row.checkbox.image, "no checkbox is drawn; the pie takes clicks through it (L2)")
        XCTAssertEqual(row.projectPie.fraction, 1.0 / 3, accuracy: 0.001)
        // K3：未完成数在标题后面的描边小框里；某天里休眠的项目饼是灰色（list-someday.jpg）。
        XCTAssertTrue(visible(row.countBox))
        XCTAssertEqual(row.countBox.stringValue, "2")
        XCTAssertEqual(row.projectPie.color, Theme.pie)
        XCTAssertTrue(row.accessibilityLabel()?.contains("2 项未完成") == true, row.accessibilityLabel() ?? "")
        let task = try cell(c, plain)
        XCTAssertFalse(visible(task.projectPie))
        XCTAssertFalse(visible(task.countBox))
        XCTAssertTrue(visible(task.checkbox))
    }

    // MARK: 标题紧挨复选框

    func testTheTitleSitsAboutEightPointsAfterTheCheckboxWhenThereIsNoIcon() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "学习英语", notes: "", in: .anytime, after: nil)
        let c = controller(store, .anytime)
        let cell = try cell(c, a)
        XCTAssertFalse(visible(cell.starIcon))
        let gap = frame(cell.titleLabel, in: cell).minX + 2 - boxRight(cell)
        XCTAssertEqual(gap, 8, accuracy: 2.5, "Things: the title ~8pt after the checkbox, no slot kept for an icon")
    }

    func testAStarIsInsertedBetweenCheckboxAndTitleOnlyWhenItApplies() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let plain = try store.create(title: "学习英语", notes: "", in: .anytime, after: nil)
        let today = try store.create(title: "借旅行指南", notes: "", in: .anytime, after: plain)
        try store.setWhen([today], .on(d, evening: false))
        let c = controller(store, .anytime)
        let starred = try cell(c, today)
        XCTAssertTrue(visible(starred.starIcon), "in Today, shown outside the Today list")
        let star = frame(starred.starIcon, in: starred)
        XCTAssertGreaterThan(star.minX, boxRight(starred), "the star sits after the checkbox")
        XCTAssertGreaterThan(frame(starred.titleLabel, in: starred).minX, star.maxX, "and the title after the star")
        let plainCell = try cell(c, plain)
        XCTAssertLessThan(frame(plainCell.titleLabel, in: plainCell).minX, frame(starred.titleLabel, in: starred).minX - 10,
                          "a row without a star keeps its title next to the checkbox")
    }

    func testNoStarInsideTodayAndAMoonForThisEveningOutsideIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "订餐厅", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "收拾书包", notes: "", in: .anytime, after: a)
        try store.setWhen([a], .on(d, evening: false))
        try store.setWhen([b], .on(d, evening: true))
        let inToday = controller(store, .today)
        XCTAssertFalse(visible(try cell(inToday, a).starIcon), "never a star inside Today")
        XCTAssertFalse(visible(try cell(inToday, b).eveningIcon), "the evening group says it already")
        let inAnytime = controller(store, .anytime)
        let evening = try cell(inAnytime, b)
        XCTAssertTrue(visible(evening.eveningIcon), "🌙 outside Today")
        XCTAssertFalse(visible(evening.starIcon), "a moon instead of the star, not both")
        XCTAssertTrue(visible(try cell(inAnytime, a).starIcon))
    }

    func testRepeatingItemsShowTheRepeatIconBeforeTheTitle() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("意大利语")
        let t = try store.create(title: "练习 10 分钟", notes: "", in: .project(p), after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=DAILY"))
        let c = controller(store, .project(p))
        let template = try cell(c, t)
        XCTAssertTrue(visible(template.repeatIcon))
        XCTAssertGreaterThan(frame(template.titleLabel, in: template).minX, frame(template.repeatIcon, in: template).maxX)
    }

    // MARK: 标题后面

    func testNotesAndChecklistIconsThenTagPillsAfterTheTitleAndNoProgressText() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "订办公用品", notes: "纸、笔", in: .anytime, after: nil)
        try store.addChecklist(to: a, titles: ["纸"], after: nil)
        let tag = try store.createTag("办公室")
        try store.editTags([a], add: [tag], remove: [])
        let c = controller(store, .anytime)
        let row = try cell(c, a)
        let title = frame(row.titleLabel, in: row)
        let notes = frame(row.notesIcon, in: row)
        let list = frame(row.checklistIcon, in: row)
        XCTAssertTrue(visible(row.notesIcon) && visible(row.checklistIcon))
        XCTAssertGreaterThan(notes.minX, title.maxX)
        XCTAssertLessThan(notes.minX - title.maxX, 10, "right after the title")
        XCTAssertGreaterThan(list.minX, notes.maxX, "📄 then ☰")
        XCTAssertEqual(row.checklistIcon.contentTintColor, Theme.fg2, "small and grey")
        let pills = row.tagPills.arrangedSubviews.compactMap { $0 as? TagPillView }
        XCTAssertEqual(pills.map(\.title), ["办公室"], "tags are pills, not a comma list")
        XCTAssertGreaterThan(frame(pills[0], in: row).minX, list.maxX, "pills after the icons")
        XCTAssertLessThanOrEqual(frame(pills[0], in: row).height, 16, "small")
        // 没有「0/1」文字：整行里找不到进度
        let texts = allLabels(in: row).filter(visible).map(\.stringValue)
        XCTAssertFalse(texts.contains("0/1"), "Things shows only the ☰ icon: \(texts)")
        XCTAssertTrue(row.accessibilityLabel()?.contains("0/1") ?? false, "the count is still spoken")
    }

    private func allLabels(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { sub -> [NSTextField] in
            ((sub as? NSTextField).map { [$0] } ?? []) + allLabels(in: sub)
        }
    }

    // MARK: 项目名在下面一行

    func testAggregatedListsShowTheProjectAsAGreySecondLineAndTheRowGrows() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let a = try store.create(title: "借旅行指南", notes: "", in: .project(p), after: nil)
        let loose = try store.create(title: "理发", notes: "", in: .today, after: nil)
        try store.setWhen([a], .on(d, evening: false))
        // 随时、某天按项目分组（F1，见 GroupedListTests），项目名在分组标题上，不在行里。
        for view in [ViewID.today] {
            let c = controller(store, view)
            let row = try cell(c, a)
            XCTAssertTrue(visible(row.containerLabel), "\(view): project line")
            XCTAssertEqual(row.containerLabel.stringValue, "罗马度假")
            XCTAssertEqual(row.containerLabel.textColor, Theme.fg2)
            let title = frame(row.titleLabel, in: row)
            let sub = frame(row.containerLabel, in: row)
            XCTAssertLessThanOrEqual(sub.maxY, title.minY + 2, "\(view): under the title (unflipped: lower y)")
            // Things（list-upcoming.jpg）：第二行从复选框后面开始，标题前有图标时标题更靠右，第二行不跟着挪。
            XCTAssertEqual(sub.minX + 2 - boxRight(row), 8, accuracy: 2.5, "\(view): starts where the title would start")
            XCTAssertLessThanOrEqual(sub.minX, title.minX + 0.5)
            let index = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == a })
            XCTAssertEqual(c.tableForTesting.rect(ofRow: index).height, TaskListModel.subtitledRowHeight, "\(view): 38pt")
            XCTAssertGreaterThan(TaskListModel.subtitledRowHeight, TaskListModel.rowHeight)
            let looseRow = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == loose })
            XCTAssertEqual(c.tableForTesting.rect(ofRow: looseRow).height, TaskListModel.rowHeight, "\(view): no project, one line")
        }
        // 项目里不重复项目名
        let inProject = controller(store, .project(p))
        XCTAssertFalse(visible(try cell(inProject, a).containerLabel))
    }

    // MARK: 截止日、某天

    func testTheDeadlineIsARedFlagAndRelativeTextAtTheFarRight() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "报销", notes: "", in: .anytime, after: nil)
        try store.setDeadline([a], d)
        let c = controller(store, .anytime)
        let row = try cell(c, a)
        XCTAssertTrue(visible(row.deadlineFlag))
        XCTAssertEqual(row.deadlineFlag.contentTintColor, Theme.deadlineIcon)
        XCTAssertEqual(row.deadlineLabel.stringValue, "今天到期")
        XCTAssertEqual(row.deadlineLabel.textColor, Theme.deadlineText)
        XCTAssertEqual(frame(row.deadlineLabel, in: row).maxX, row.bounds.maxX - ListMetrics.trailing, accuracy: 5, "at the right end of the group headers' line")
    }

    func testSomedayItemsHaveADashedCheckbox() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "买墨盒", notes: "", in: .someday, after: nil)
        let b = try store.create(title: "学习英语", notes: "", in: .anytime, after: nil)
        XCTAssertTrue(try cell(controller(store, .someday), a).checkbox.image === CheckboxImage.dashed)
        XCTAssertFalse(try cell(controller(store, .anytime), b).checkbox.image === CheckboxImage.dashed)
    }

    // MARK: 卡片里的清单：回车、⌫

    private func openCard(items: [String], notes: String = "") throws -> (TaskListController, CoreTaskStore, TaskID, NSWindow) {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "打包", notes: notes, in: .anytime, after: nil)
        if !items.isEmpty { try store.addChecklist(to: a, titles: items, after: nil) }
        let c = controller(store, .anytime)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 700), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.contentView = c.view
        c.expandCard(a)
        return (c, store, a, window)
    }

    private func press(_ selector: Selector, in field: NSTextField) {
        let editor = (field.currentEditor() as? NSTextView) ?? NSTextView()
        _ = (field as? PasteAwareTextField)?.control(field, textView: editor, doCommandBy: selector)
    }

    private func editing(_ window: NSWindow) -> NSTextField? {
        (window.firstResponder as? NSTextView)?.delegate as? NSTextField
    }

    func testReturnAtTheEndOfAnItemCreatesANewItemRightAfterItAndFocusesIt() throws {
        let (c, store, a, window) = try openCard(items: ["衣服", "鞋"])
        var card = try cell(c, a)
        XCTAssertTrue(window.makeFirstResponder(card.checklistRows[0].field))
        press(#selector(NSResponder.insertNewline(_:)), in: card.checklistRows[0].field)
        card = try cell(c, a)
        let pending = try XCTUnwrap(card.pendingChecklist, "a new item")
        XCTAssertEqual(pending.after, try store.checklist(of: a)[0].id, "right after the item")
        XCTAssertEqual(card.checklistFields.map(\.stringValue), ["衣服", "", "鞋"], "shown between the two")
        XCTAssertTrue(editing(window) === pending.field, "and focused")
        // 打字回车：入库在这个位置，再开一项
        pending.field.stringValue = "袜子"
        press(#selector(NSResponder.insertNewline(_:)), in: pending.field)
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["衣服", "袜子", "鞋"])
        card = try cell(c, a)
        XCTAssertEqual(card.pendingChecklist?.after, try store.checklist(of: a)[1].id, "the next new item follows 袜子")
        XCTAssertTrue(editing(window) === card.pendingChecklist?.field)
        // 卡片高度跟着多出的那一行
        XCTAssertEqual(c.modelForTesting.expandedChecklistRows, 4, "three items and the new one")
    }

    func testReturnOnAnEmptyNewItemRemovesItAndGoesBackToTheNotes() throws {
        let (c, store, a, window) = try openCard(items: ["衣服"])
        var card = try cell(c, a)
        XCTAssertTrue(window.makeFirstResponder(card.checklistRows[0].field))
        press(#selector(NSResponder.insertNewline(_:)), in: card.checklistRows[0].field)
        card = try cell(c, a)
        let field = try XCTUnwrap(card.pendingChecklist?.field)
        press(#selector(NSResponder.insertNewline(_:)), in: field)
        card = try cell(c, a)
        XCTAssertNil(card.pendingChecklist, "the empty item is gone")
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["衣服"], "nothing written")
        XCTAssertTrue(window.firstResponder === card.notesView, "focus back in the notes")
        XCTAssertEqual(c.modelForTesting.expandedChecklistRows, 1)
    }

    func testReturnOnAnExistingItemEmptiedOutDeletesIt() throws {
        let (c, store, a, window) = try openCard(items: ["衣服", "鞋"])
        let card = try cell(c, a)
        let field = card.checklistRows[1].field
        XCTAssertTrue(window.makeFirstResponder(field))
        field.stringValue = ""
        press(#selector(NSResponder.insertNewline(_:)), in: field)
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["衣服"])
        XCTAssertTrue(window.firstResponder === (try cell(c, a)).notesView)
    }

    func testBackspaceOnAnEmptyItemDeletesItAndFocusesThePreviousOne() throws {
        let (c, store, a, window) = try openCard(items: ["衣服", "鞋", "伞"])
        var card = try cell(c, a)
        let field = card.checklistRows[2].field
        XCTAssertTrue(window.makeFirstResponder(field))
        field.stringValue = ""
        (field.currentEditor() as? NSTextView)?.string = ""
        press(#selector(NSResponder.deleteBackward(_:)), in: field)
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["衣服", "鞋"])
        card = try cell(c, a)
        XCTAssertTrue(editing(window) === card.checklistRows[1].field, "focus on the previous item")
        // ⌫ 在有字的项里照常删字
        let filled = card.checklistRows[1].field
        XCTAssertFalse(filled.control(filled, textView: try XCTUnwrap(filled.currentEditor() as? NSTextView, "editing the previous item"),
                                      doCommandBy: #selector(NSResponder.deleteBackward(_:))))
        XCTAssertEqual(try store.checklist(of: a).count, 2)
        // 空的新项按 ⌫：收起它，回到前一项
        press(#selector(NSResponder.insertNewline(_:)), in: filled)
        card = try cell(c, a)
        let pending = try XCTUnwrap(card.pendingChecklist?.field)
        press(#selector(NSResponder.deleteBackward(_:)), in: pending)
        card = try cell(c, a)
        XCTAssertNil(card.pendingChecklist)
        XCTAssertTrue(editing(window) === card.checklistRows[1].field)
    }

    func testWithNoChecklistTheIconCreatesTheFirstItemAndFocusesIt() throws {
        let (c, store, a, window) = try openCard(items: [])
        var card = try cell(c, a)
        XCTAssertTrue(card.checklistStack.isHidden)
        card.addChecklistButton.performClick(nil)
        card = try cell(c, a)
        let field = try XCTUnwrap(card.pendingChecklist?.field)
        XCTAssertTrue(editing(window) === field)
        XCTAssertEqual(c.modelForTesting.expandedChecklistRows, 1)
        field.stringValue = "护照"
        press(#selector(NSResponder.insertNewline(_:)), in: field)
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["护照"])
        // 离开新项（Tab 到别处）：空的就收起，不留一行
        card = try cell(c, a)
        let next = try XCTUnwrap(card.pendingChecklist?.field)
        next.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
        XCTAssertNil(try cell(c, a).pendingChecklist)
        XCTAssertEqual(c.modelForTesting.expandedChecklistRows, 1)
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["护照"], "blurring an empty new item writes nothing")
    }

    // MARK: 拖动排序

    func testDraggingAnItemReordersItInOneUndoStep() throws {
        let (c, store, a, _) = try openCard(items: ["衣服", "鞋", "伞"])
        var card = try cell(c, a)
        let ids = try store.checklist(of: a).map(\.id)
        let row = try XCTUnwrap(card.checklistRows[0].field.superview as? ChecklistRowView)
        XCTAssertTrue(row.handle?.isHidden ?? false, "no handle until hovered")
        row.setHovering(true)
        let handle = try XCTUnwrap(row.handle)
        XCTAssertFalse(handle.isHidden, "☰ on hover")
        XCTAssertEqual(frame(handle, in: row).maxX, row.bounds.maxX, accuracy: 0.5, "at the right end")
        // 放到最后一项下面
        let last = try XCTUnwrap(card.checklistRows[2].field.superview)
        let below = card.checklistStack.isFlipped ? last.frame.maxY - 2 : last.frame.minY + 2
        let first = try XCTUnwrap(card.checklistRows[0].field.superview)
        let reduce = ChecklistDrag.reducesMotion
        ChecklistDrag.reducesMotion = { true }
        defer { ChecklistDrag.reducesMotion = reduce }
        card.beginChecklistDrag(ids[0], at: NSPoint(x: first.frame.maxX - 8, y: first.frame.midY))
        card.endChecklistDrag(at: NSPoint(x: last.frame.maxX - 8, y: below))
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["鞋", "伞", "衣服"])
        XCTAssertEqual(store.history.undoCommandID, "checklist.reorder", "one undo step")
        try store.undo()
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["衣服", "鞋", "伞"])
        // 从最后移到中间
        card = try cell(c, a)
        card.moveChecklist(ids[2], toIndex: 1)
        XCTAssertEqual(try store.checklist(of: a).map(\.title), ["衣服", "伞", "鞋"])
        card = try cell(c, a)
        XCTAssertEqual(card.checklistFields.map(\.stringValue), ["衣服", "伞", "鞋"], "the card shows the new order")
        // 放回原位不发命令
        let before = store.history.undoCommandID
        card.moveChecklist(ids[0], toIndex: 0)
        card.moveChecklist(ids[0], toIndex: 1)
        XCTAssertEqual(store.history.undoCommandID, before)
    }

    // MARK: 卡片里的日期

    func testDatesShowAsTheirOwnRowsAndClickingOpensTheirEditors() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "通知幼儿园", notes: "", in: .anytime, after: nil)
        try store.setWhen([a], .on(LocalDay(year: 2026, month: 12, day: 22), evening: false))
        try store.setReminder([a], time: "19:00")
        try store.setDeadline([a], LocalDay(year: 2026, month: 12, day: 25))
        let c = controller(store, .upcoming)
        var requested: [String] = []
        c.onRequestCommand = { requested.append($0) }
        c.expandCard(a)
        let card = try cell(c, a)
        XCTAssertFalse(card.whenRow.isHidden)
        let when = card.whenRow.button.attributedTitle
        XCTAssertTrue(when.string.hasPrefix(" 周二 12月22日"), when.string)
        XCTAssertTrue(when.string.hasSuffix(" 19:00"), "the reminder time after the date")
        XCTAssertTrue(when.containsAttachments, "a small bell before it")
        XCTAssertEqual(card.whenRow.button.accessibilityLabel(), "更改计划日期 周二 12月22日，提醒 19:00")
        XCTAssertFalse(card.deadlineRow.isHidden)
        XCTAssertEqual(card.deadlineRow.button.title.trimmingCharacters(in: .whitespaces), "截止：2026年12月25日",
                       "I3: the deadline row is written like Things (Deadline: Jan 19, 2026)")
        XCTAssertEqual(card.deadlineRow.detailLabel.stringValue, "还剩 7 天")
        // 两行在底部、上下排列，左边和备注文字对齐；右下角只剩没设置的图标
        let whenFrame = frame(card.whenRow, in: card)
        let deadline = frame(card.deadlineRow, in: card)
        XCTAssertGreaterThan(whenFrame.minY, deadline.maxY - 0.5, "When above the deadline")
        XCTAssertEqual(deadline.midY, frame(card.addTagsButton, in: card).midY, accuracy: 1, "the deadline row is the bottom row")
        XCTAssertEqual(whenFrame.minX + 1, card.notesTextX, accuracy: 1, "aligned with the notes text")
        XCTAssertTrue(card.addWhenButton.isHidden && card.addDeadlineButton.isHidden)
        XCTAssertFalse(card.addTagsButton.isHidden)
        XCTAssertTrue(card.bounds.contains(whenFrame) && card.bounds.contains(deadline), "inside the card")
        // 卡片多一行高
        let index = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == a })
        XCTAssertEqual(c.modelForTesting.expandedDateRows, 2)
        XCTAssertEqual(c.tableForTesting.rect(ofRow: index).height,
                       TaskListModel.expandedHeight + TaskListModel.dateRowHeight + TaskListModel.dateRowSpacing, accuracy: 0.5)
        card.whenRow.button.performClick(nil)
        card.deadlineRow.button.performClick(nil)
        XCTAssertEqual(requested, ["when.jump_start", "deadline.set"])
        // × 移除
        card.deadlineRow.removeButton.performClick(nil)
        XCTAssertNil(try store.task(a).deadline)
        let after = try cell(c, a)
        XCTAssertTrue(after.deadlineRow.isHidden)
        XCTAssertFalse(after.addDeadlineButton.isHidden, "unset: back to the bottom-right icon")
        XCTAssertEqual(c.modelForTesting.expandedDateRows, 1)
        after.whenRow.removeButton.performClick(nil)
        XCTAssertEqual(try store.task(a).when, .anytime, "back to Anytime (it leaves Upcoming)")
    }

    func testDaysLeftWording() {
        XCTAssertEqual(RowFormat.daysLeft(until: d.adding(days: 17), today: d), "还剩 17 天")
        XCTAssertEqual(RowFormat.daysLeft(until: d.adding(days: 1), today: d), "还剩 1 天")
        XCTAssertEqual(RowFormat.daysLeft(until: d, today: d), "今天到期")
        XCTAssertEqual(RowFormat.daysLeft(until: d.adding(days: -2), today: d), "已过期 2 天")
        XCTAssertEqual(RowFormat.cardDate(LocalDay(year: 2026, month: 11, day: 10)), "周二 11月10日")
        L10n.current = Localizer(languages: ["en"])
        XCTAssertEqual(RowFormat.daysLeft(until: d.adding(days: 17), today: d), "17 days left")
        XCTAssertEqual(RowFormat.cardDate(LocalDay(year: 2026, month: 11, day: 10)), "Tue, 11/10")
    }

    // MARK: 备注

    func testNotesAreOneStepLighterAndURLsAndEmailsBecomeAccentLinks() throws {
        let notes = "联系 info@kindergarten.com 或看 https://example.com/path 吧"
        let (c, _, a, _) = try openCard(items: [], notes: notes)
        let card = try cell(c, a)
        XCTAssertEqual(card.notesView.textColor, Theme.fg2, "notes one step lighter than the title")
        let storage = try XCTUnwrap(card.notesView.textStorage)
        let ns = storage.string as NSString
        let mail = ns.range(of: "info@kindergarten.com")
        let web = ns.range(of: "https://example.com/path")
        XCTAssertEqual((storage.attribute(.link, at: mail.location, effectiveRange: nil) as? URL)?.absoluteString,
                       "mailto:info@kindergarten.com")
        XCTAssertEqual((storage.attribute(.link, at: web.location, effectiveRange: nil) as? URL)?.absoluteString,
                       "https://example.com/path")
        XCTAssertNil(storage.attribute(.link, at: 0, effectiveRange: nil), "plain text is not a link")
        XCTAssertEqual(storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, Theme.fg2)
        XCTAssertEqual(card.notesView.linkTextAttributes?[.foregroundColor] as? NSColor, Theme.accent, "links in the accent colour")
        // J2：链接由 Markdown 渲染识别（裸网址、邮箱和 [文字](网址)），打字时每次改字都重新识别。
        card.notesView.setSelectedRange(NSRange(location: storage.length, length: 0))
        card.notesView.insertText(" www.typed.example", replacementRange: card.notesView.selectedRange())
        let typed = (storage.string as NSString).range(of: "www.typed.example")
        XCTAssertNotNil(storage.attribute(.link, at: typed.location, effectiveRange: nil), "typed URLs are detected too")
        card.notesView.undoManager?.undo()
        XCTAssertEqual(storage.string, notes, "the text itself is unchanged")
    }
}
