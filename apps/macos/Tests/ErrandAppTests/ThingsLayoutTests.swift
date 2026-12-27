// N38：主窗口各处的位置和 Things 的官方截图一样。数字是在参考图上量的像素，按正文字号换算到 Errand 的 14pt（侧边栏 13pt）；
// 每一处的图和算法写在 docs/things-reference/README.md「Sizes (N38)」。
// 平常的宿主跑一遍，和 Errand.app 外观一样的宿主（AppLookHost）再跑一遍：两边标题栏、红绿灯的位置不同。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandPlatform
@testable import ErrandSidebar

@MainActor
final class ThingsLayoutTests: XCTestCase {
    private let today = LocalDay(year: 2026, month: 11, day: 18)
    private var sample: ThingsSample!
    private var main: MainWindowController!
    private var window: NSWindow { main.window! }
    private let localizer = L10n.current

    override func setUp() async throws {
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["en"])
        sample = try ThingsSample(today: today)
        main = MainWindowController(store: sample.store, localizer: Localizer(languages: ["en"]),
                                    dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                    defaults: scratchDefaults(), frameAutosaveName: nil)
        // 行高的动画要靠显示器的时钟走，锁屏、熄屏时不动：不要动画，直接到位。
        main.list.reduceMotion = { true }
        window.setFrame(NSRect(x: 60, y: 60, width: 868, height: 760), display: true)
        window.orderBack(nil)
    }

    override func tearDown() async throws {
        window.close()
        main = nil
        sample = nil
        L10n.current = localizer
    }

    // MARK: 量

    private func show(_ view: ViewID) {
        main.show(view)
        settle()
    }

    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        window.layoutIfNeeded()
    }

    /// 视图在窗口里的位置，y 从窗口顶往下。
    private func frame(_ view: NSView) -> NSRect {
        let r = view.convert(view.bounds, to: nil)
        return NSRect(x: r.minX, y: window.frame.height - r.maxY, width: r.width, height: r.height)
    }

    private var lights: CGFloat { frame(window.standardWindowButton(.closeButton)!).midY }
    /// 内容区（侧边栏右边）。
    private var pane: NSRect { frame(main.list.view.superview!) }
    private var table: NSTableView { main.list.tableForTesting }

    private func cell(_ row: Int) -> NSView { table.view(atColumn: 0, row: row, makeIfNecessary: true)! }

    /// 列表里第 `index` 个任务行。
    private func task(at index: Int) throws -> TaskCellView { try task(main.list.modelForTesting.taskRows[index].title) }

    private func task(_ title: String) throws -> TaskCellView {
        let row = try XCTUnwrap(main.list.modelForTesting.rows.firstIndex { $0.kind == .task && $0.title == title }, title)
        let cell = try XCTUnwrap(cell(row) as? TaskCellView, title)
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    private func header(_ title: String) throws -> SectionHeaderView {
        let row = try XCTUnwrap(main.list.modelForTesting.rows.firstIndex { $0.kind == .header && $0.title == title }, title)
        let cell = try XCTUnwrap(cell(row) as? SectionHeaderView, title)
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    /// 复选框画出来的方框（12pt，在热区正中）的左边。
    private func boxLeft(_ cell: TaskCellView) -> CGFloat { frame(cell.checkbox).midX - 6 }

    private func check(_ value: CGFloat, _ things: CGFloat, _ what: String, accuracy: CGFloat = 1, line: UInt = #line) {
        XCTAssertEqual(value, things, accuracy: accuracy, what, line: line)
    }

    // MARK: 列表的行和分组标题

    /// list-anytime.jpg、quickfind-lists-311.png：一行 28、带项目名的一行 38。
    func testRowsAreAsTallAsInThings() throws {
        show(.inbox)
        check(frame(try task(at: 1).titleLabel).midY - frame(try task(at: 0).titleLabel).midY, 28, "one line")
        show(.today)
        let first = try task(at: 0), second = try task(at: 1)
        check(frame(second.titleLabel).midY - frame(first.titleLabel).midY, 38, "with the project's name")
        check(frame(first.containerLabel).midY - frame(first.titleLabel).midY, 15, "name to title")
        // 复选框在两行字的正中（list-today.jpg），不在标题那一行。
        check(frame(first.checkbox).midY - frame(first.titleLabel).midY, 7, "checkbox below the title's middle")
        check(frame(first.containerLabel).midY - frame(first.checkbox).midY, 8, "and above the name's")
        check(frame(first.titleLabel).minX - boxLeft(first), 21, "text after the box", accuracy: 2.5)
    }

    /// list-anytime.jpg、headings-project-mac.jpg、quickfind-lists-311.png：上一行到标题 57、标题到线 15.5、标题到下一行 38。
    func testSectionHeadersSitWhereThingsPutsThem() throws {
        show(.anytime)
        let family = try header("Family")
        let text = frame(family.label).midY
        check(text - frame(try task("Get a haircut").titleLabel).midY, 57, "row above to the title")
        check(frame(family.rule).midY - text, 15.5, "title to its line")
        check(frame(try task("Renew passport").titleLabel).midY - text, 38, "title to the row below")
        XCTAssertEqual(family.label.font, NSFont.systemFont(ofSize: 14, weight: .bold))
    }

    /// list-today.jpg、slim-mode-mac.jpg：「今晚」离上面更远（带项目名的行到标题 73），下面和别的标题一样。
    func testThisEveningHasMoreRoomAbove() throws {
        show(.today)
        let evening = try header("This Evening")
        let last = try XCTUnwrap(main.list.modelForTesting.rows.last { $0.kind == .task && $0.section != .evening }?.title)
        check(frame(evening.label).midY - frame(try task(last).checkbox).midY, 73, "row above to the title")
        let first = try XCTUnwrap(main.list.modelForTesting.rows.first { $0.kind == .task && $0.section == .evening }?.title)
        check(frame(try task(first).checkbox).midY - frame(evening.label).midY, 43, "title to the row below")
    }

    /// today-grouped-mac.png：名字和行里的字一样大；一组一行时标题到标题 95。
    func testTheGroupedTodayUsesTheSameHeaders() throws {
        let kind = { (name: String) in TaskSection.Kind.container(.area, id: name, title: name) }
        let result = ViewResult(view: .today, title: "Today", sections: ["Business", "Health"].map { name in
            TaskSection(kind: kind(name), rows: [TaskRow(id: "t-\(name)", title: name)])
        })
        let model = TaskListModel(result: result, today: today)
        XCTAssertEqual((1..<3).reduce(0) { $0 + model.height(ofRowAt: $1) }, 95)
        let header = SectionHeaderView(identifier: .init("h"))
        header.configure(.openable(.area, "Business"), spoken: "", isDropTarget: false)
        XCTAssertEqual(header.label.font, NSFont.systemFont(ofSize: 14, weight: .bold))
    }

    /// list-upcoming.jpg、repeat-upcoming-since-323.png：线在日子数字的顶上，从星期那几个字的左边开始；
    /// 上一行到线 60，线到下一行 57（带项目名的行，量复选框）。
    func testDayHeadersHaveTheLineAboveTheWeekday() throws {
        show(.upcoming)
        let rows = main.list.modelForTesting.rows
        let headers = rows.indices.filter { rows[$0].kind == .header }
        let second = try XCTUnwrap(cell(headers[1]) as? SectionHeaderView)
        second.layoutSubtreeIfNeeded()
        let line = frame(second.rule)
        check(line.minX, frame(second.label).minX + 2, "starts at the weekday")
        check(frame(second.number).midY - line.midY, 8.5, "number's middle under the line", accuracy: 2)
        check(line.midY - frame(try XCTUnwrap(cell(headers[1] - 1) as? TaskCellView).checkbox).midY, 60, "row above to the line")
        check(frame(try XCTUnwrap(cell(headers[1] + 1) as? TaskCellView).checkbox).midY - line.midY, 57, "line to the row below")
        XCTAssertEqual(second.label.font, NSFont.systemFont(ofSize: 14, weight: .bold))
    }

    /// list-anytime.jpg：「Show 18 more」比行里的字小一号、粗一点；离上一行 31。
    func testShowMore() throws {
        for title in ["Pack", "Learn a few words"] { _ = try sample.store.create(title: title, notes: "", in: .project(sample.rome), after: nil) }
        show(.anytime)
        let row = try XCTUnwrap(main.list.modelForTesting.rows.firstIndex { $0.kind == .more })
        let more = try XCTUnwrap(cell(row) as? ShowMoreView)
        check(frame(more.button).midY - frame(try XCTUnwrap(cell(row - 1) as? TaskCellView).titleLabel).midY, 31, "row above")
        XCTAssertEqual(more.button.attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
                       NSFont.systemFont(ofSize: 13, weight: .medium))
    }

    // MARK: 标题、筛选条、左右边距

    /// list-anytime.jpg、list-upcoming.jpg、list-today.jpg、all-projects-mac.jpg。
    func testTitleFilterAndFirstRow() throws {
        show(.anytime)
        let title = frame(main.titleView.label).midY
        check(title - lights, 59, "lights to the title", accuracy: 1.5)
        let filter = frame(main.headerBar.tagBar).midY
        check(filter - title, 39, "title to the filter")
        check(frame(try task("Get a haircut").titleLabel).midY - filter, 57, "filter to the first row")
        XCTAssertEqual(main.titleView.label.font, NSFont.systemFont(ofSize: 23, weight: .semibold))

        show(.upcoming)
        XCTAssertTrue(main.headerBar.isHidden, "no tags in Upcoming here")
        let day = try XCTUnwrap(cell(0) as? SectionHeaderView)
        check(frame(day.rule).midY - frame(main.titleView.label).midY, 41, "no filter: title to the first day's line")
    }

    /// 标题的图标、项目备注、筛选条、分组标题和复选框的左边是同一条线（headings-project-mac.jpg、when-picker-mac.jpg），
    /// 离内容区左边 56、右边 45（list-today.jpg）。
    func testSideMargins() throws {
        try sample.store.edit(sample.rome, title: nil, notes: "We'll go from June 14-22.")
        let tag = try sample.store.tags()[0].id
        try sample.store.editTags([sample.guide], add: [tag], remove: [])
        show(.project(sample.rome))
        let left = pane.minX + 56
        check(boxLeft(try task("Book flights")), left, "checkbox")
        check(frame(main.titleView.pie).minX, left, "title's icon", accuracy: 1.5)
        check(frame(main.projectNotes.editor).minX, left, "notes")
        check(frame(main.headerBar.tagBar).minX, left, "filter")
        show(.anytime)
        let family = try header("Family")
        check(frame(family.rule).minX, left, "a section's line")
        check(pane.maxX - frame(family.rule).maxX, 45, "right margin")
    }

    /// headings-project-mac.jpg、when-picker-mac.jpg：标题到备注第一行 35，备注最后一行到筛选条 45。
    func testProjectNotes() throws {
        try sample.store.edit(sample.rome, title: nil, notes: "One line")
        let tag = try sample.store.tags()[0].id
        try sample.store.editTags([sample.guide], add: [tag], remove: [])
        show(.project(sample.rome))
        let notes = frame(main.projectNotes.editor).minY + 8.5
        check(notes - frame(main.titleView.label).midY, 35, "title to the notes", accuracy: 1.5)
        check(frame(main.headerBar.tagBar).midY - notes, 45, "notes to the filter", accuracy: 1.5)
    }

    // MARK: 打开的卡片

    /// list-inbox.jpg、when-picker-mac.jpg：卡片里的字和正文一样大；各行的距离。
    func testTheOpenCard() throws {
        show(.upcoming)
        main.list.expandCard(sample.inboxCard)
        settle()
        let c = try XCTUnwrap(main.list.expandedCell)
        let card = frame(c.card)
        check(frame(c.titleField).midY - card.minY, 29, "card's top to the title")
        let notes = frame(c.notesView).minY + 8.5
        check(notes - frame(c.titleField).midY, 28, "title to the notes")
        check(frame(c.whenRow).midY - notes, 57, "notes to the date: one empty line between")
        check(frame(c.deadlineRow).midY - frame(c.whenRow).midY, 27, "date to date")
        check(card.maxY - frame(c.deadlineRow).midY, 26, "last date to the card's bottom")
        check(card.height, 167, "whole card", accuracy: 1.5)
        XCTAssertEqual(c.notesView.markdownStyle.font.pointSize, 14)
        XCTAssertEqual((c.whenRow.button.attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize, 14)
        // 打开时字不左右跳：和收起时同一个 x，备注也是。
        check(frame(c.titleField).minX, frame(c.titleLabel).minX, "title doesn't move sideways", accuracy: 0.5)
        check(c.notesTextX, c.titleField.frame.minX + c.card.frame.minX + 2, "notes under the title", accuracy: 0.5)
        // 卡片比行宽：两边各 16。
        check(boxLeft(c) - card.minX, 16, "left of the checkbox")
        check(pane.maxX - card.maxX, 29, "right edge")
    }

    /// 打开的卡片上下让开：上面 30，下面 45。
    func testTheOpenCardMakesRoomAroundIt() throws {
        show(.inbox)
        main.list.expandCard(try XCTUnwrap(main.list.modelForTesting.rows.first?.id))
        settle()
        let c = try XCTUnwrap(main.list.expandedCell)
        check(frame(try task(at: 1).titleLabel).midY - frame(c.card).maxY, 59, "card to the row below")
        main.list.expandCard(try XCTUnwrap(main.list.modelForTesting.rows.last?.id))
        settle()
        let last = try XCTUnwrap(main.list.expandedCell)
        check(frame(last.card).minY - frame(try task(at: main.list.modelForTesting.taskRows.count - 2).titleLabel).midY, 44, "row above to the card")
    }

    /// checklist-done-mac.png：每项 27，第一项上面也有一条线，线从圆的左边开始；字和标题一样大。
    func testTheChecklistInTheCard() throws {
        show(.area(try XCTUnwrap(sample.store.sidebar().areas.first { $0.title == "Family" }?.id)))
        main.list.expandCard(sample.passport)
        settle()
        let c = try XCTUnwrap(main.list.expandedCell)
        let rows = c.checklistStack.arrangedSubviews.compactMap { $0 as? ChecklistRowView }
        check(frame(rows[1]).midY - frame(rows[0]).midY, 27, "item to item")
        check(frame(rows[0]).minY - (frame(c.notesView).minY + 8.5), 26, "notes to the line above the first item")
        XCTAssertEqual(rows.map(\.drawsTopSeparator), [true] + Array(repeating: false, count: rows.count - 1))
        check(rows[0].separatorRect.minX, rows[0].circleRect.minX, "the line starts at the circle", accuracy: 0.5)
        check(rows[0].circleRect.width, 12, "circle", accuracy: 0.5)
        XCTAssertEqual(rows[2].field.font?.pointSize, 14)
        check(frame(c.addWhenButton).midY - frame(rows[4]).midY, 44, "last item to the icons")
        check(frame(c.card).height, 275, "whole card", accuracy: 2)
        check(frame(c.addTagsButton).midX - frame(c.addWhenButton).midX, 32, "icon to icon", accuracy: 1.5)
    }

    // MARK: 侧边栏和底栏

    /// list-today.jpg、list-inbox.jpg（按 13pt 的字换算）：一行 23，组之间多空 15。
    func testSidebarRows() throws {
        show(.today)
        let t = main.sidebar.tableForTesting
        func y(_ i: Int) -> CGFloat { frame(t.rowView(atRow: i, makeIfNecessary: true)!).midY }
        // 收件箱、空一格、今天。
        let today = 2
        check(y(today) - y(0), 38, "Inbox to Today")
        check(y(today + 1) - y(today), 23, "row to row")
        check(y(0) - lights, 47, "lights to Inbox (N22)")
    }

    /// list-today.jpg：侧边栏的底栏和列表的底栏一样高，上面的细线连成一条；按钮之间隔内容区宽度的 13.7%。
    func testBottomBars() throws {
        show(.today)
        let bar = main.toolbarForTesting
        XCTAssertEqual(bar.frame.height, SidebarController.barHeight)
        XCTAssertEqual(bar.frame.height, 40)
        let line = frame(try XCTUnwrap(bar.subviews.first { $0 is NSBox }, "a line above the buttons"))
        check(line.midY, frame(bar).minY, "at the top", accuracy: 0.5)
        XCTAssertEqual(line.width, pane.width)
        let x = try XCTUnwrap(bar.subviews.compactMap { $0 as? NSStackView }.first).arrangedSubviews.map { frame($0).midX }
        XCTAssertEqual(x.count, 4)
        for (a, b) in zip(x, x.dropFirst()) { check(b - a, pane.width * 0.137, "button to button") }
        check((x[0] + x[3]) / 2, pane.midX, "centred")
    }

    // MARK: 弹窗

    /// 弹窗里的视图，y 从弹窗的上边往下。
    private func inPanel(_ view: NSView) throws -> NSRect {
        let panel = try XCTUnwrap(view.window)
        let r = view.convert(view.bounds, to: nil)
        return NSRect(x: r.minX, y: panel.frame.height - r.maxY, width: r.width, height: r.height)
    }

    /// when-picker-mac.jpg、natural-language-mac-sheet.jpg：宽 218；选项每行 24，月历一格 29 × 21.5。
    func testTheWhenPopover() throws {
        try sample.show("when", in: main)
        settle()
        let picker = try XCTUnwrap(main.popoverControllerForTesting as? DatePickerController)
        let panel = try XCTUnwrap(picker.view.window)
        check(panel.frame.width, 218, "width")
        func button(_ id: String) throws -> PickerButton { try XCTUnwrap(picker.buttonForTesting(id), id) }
        func y(_ id: String) throws -> CGFloat { try inPanel(button(id)).midY }
        // 空的时候只有居中的「When」，没有框；第一行在它下面 27。
        check(try inPanel(picker.input).midY, 16, "the word When", accuracy: 1.5)
        XCTAssertEqual(picker.input.placeholderString, "When")
        XCTAssertFalse(picker.fieldBoxForTesting.showsBox)
        let word = ("When" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
        check(try inPanel(picker.input).minX + 2 + word / 2, 109, "centred")
        check(try y("jumpstart.today"), 43, "top to Today")
        check(try y("jumpstart.evening") - y("jumpstart.today"), 24, "choice to choice")
        let first = try button("jumpstart.day.2026-11-19"), below = try button("jumpstart.day.2026-11-26")
        check(try inPanel(first).midY - y("jumpstart.evening"), 44, "This Evening to the first week")
        check(try inPanel(below).midY - inPanel(first).midY, 21.5, "week to week", accuracy: 0.6)
        check(try inPanel(button("jumpstart.day.2026-11-20")).midX - inPanel(first).midX, 29, "day to day", accuracy: 0.6)
        check(try y("jumpstart.someday") - y("jumpstart.day.2026-11-30"), 26, "last week to Someday")
        check(try y("jumpstart.reminder") - y("jumpstart.someday"), 24, "Someday to Add Reminder")
        // 图标在同一列，字从同一个 x 开始（＋ 比 ★ 窄也一样）。
        for id in ["jumpstart.today", "jumpstart.evening", "jumpstart.someday", "jumpstart.reminder"] {
            let b = try button(id), at = try inPanel(b)
            let cell = try XCTUnwrap(b.cell as? NSButtonCell)
            check(at.minX + cell.titleRect(forBounds: b.bounds).minX, 30, "\(id): title")
            check(at.minX + cell.imageRect(forBounds: b.bounds).midX, 17, "\(id): icon")
            XCTAssertEqual(b.font, .systemFont(ofSize: 13, weight: .medium), id)
        }
        check(try inPanel(button("jumpstart.today")).minX, 5, "left of the highlight", accuracy: 0.5)
        check(try inPanel(button("jumpstart.today")).height, 24, "the highlight", accuracy: 0.5)
    }

    /// natural-language-mac-sheet.jpg：打字以后是一个带放大镜和 ✕ 的框，下面是建议行。
    func testTypingInTheWhenPopover() throws {
        try sample.show("when", in: main)
        let picker = try XCTUnwrap(main.popoverControllerForTesting as? DatePickerController)
        picker.typeForTesting("fri")
        settle()
        let box = picker.fieldBoxForTesting
        XCTAssertTrue(box.showsBox)
        check(try inPanel(box).minY, 5, "above the field", accuracy: 0.5)
        check(try inPanel(box).height, 24, "the field")
        let list = picker.suggestionListForTesting
        check(try inPanel(list).minY - inPanel(box).maxY, 7, "field to the first suggestion")
        XCTAssertEqual(SuggestionRowsView.rowHeight, 24)
        let panel = try XCTUnwrap(picker.view.window)
        check(panel.frame.height - (try inPanel(list).maxY), 5, "below the last")
        box.clear.performClick(nil)
        settle()
        XCTAssertFalse(box.showsBox, "✕ empties the field")
        XCTAssertFalse(picker.isChoicesHidden)
    }

    /// quickfind-mac-poster.jpg、mac-quickfind-continuesearch-poster.jpg：宽 278，圆的查找框，每行有图标，组之间一条细线。
    func testQuickFind() throws {
        try sample.show("quickfind", in: main)
        let find = try XCTUnwrap(main.popoverControllerForTesting as? QuickFindPanelController)
        XCTAssertTrue(RunLoopWait.until { find.controller.model.pendingSearch == nil && find.tableForTesting.numberOfRows > 3 })
        settle()
        let panel = try XCTUnwrap(find.view.window)
        check(panel.frame.width, 278, "width")
        check(window.frame.maxY - panel.frame.maxY, 38, "from the window's top", accuracy: 5)
        let box = find.fieldBoxForTesting
        check(try inPanel(box).minX, 7, "left of the field")
        check(try inPanel(box).minY, 7, "above the field")
        check(try inPanel(box).height, 24, "the field")
        let table = find.tableForTesting
        let rows = (0..<table.numberOfRows).map { table.view(atColumn: 0, row: $0, makeIfNecessary: true)! }
        XCTAssertEqual(rows.map { ($0 as? QuickFindRowView)?.title.stringValue }, ["Important", nil, "Review most important areas and projects", nil, "Continue Search"],
                       "a line between the groups, no headings")
        let tag = try XCTUnwrap(rows[0] as? QuickFindRowView), todo = try XCTUnwrap(rows[2] as? QuickFindRowView),
            more = try XCTUnwrap(rows[4] as? QuickFindRowView)
        check(try inPanel(tag).minY - inPanel(box).maxY, 7, "field to the first row")
        check(try inPanel(tag).height, 23, "one line")
        check(try inPanel(todo).height, 38, "a to-do with its project")
        check(try inPanel(todo).minY - inPanel(tag).maxY, 11, "the line and the space around it")
        XCTAssertEqual(todo.detail.stringValue, "Weekly Review")
        check(try inPanel(todo.detail).midY - inPanel(todo.title).midY, 15, "title to project")
        for row in [tag, todo, more] {
            check(try inPanel(row.icon).midX, 19, "\(row.title.stringValue): icon")
            check(try inPanel(row.title).minX + 2, 32, "\(row.title.stringValue): text")
            XCTAssertNotNil(row.icon.image, row.title.stringValue)
            XCTAssertEqual(row.title.font?.pointSize, 13)
        }
        check(panel.frame.height - (try inPanel(more).maxY), 8, "below the last row")
        XCTAssertEqual(panel.contentView?.layer?.cornerRadius, 18)
        box.clear.performClick(nil)
        settle()
        XCTAssertEqual(find.fieldForTesting.stringValue, "", "✕ empties the field")
        XCTAssertGreaterThan(table.numberOfRows, 5, "all the lists again")
        XCTAssertGreaterThan(panel.frame.height, 300, "the panel is as tall as its rows")
    }

    /// quick-entry-mac-user.png（图标间距 32 定的比例）：587 × 170。
    func testQuickEntry() throws {
        let quick = QuickAddCoordinator(store: sample.store, localizer: Localizer(languages: ["en"]), defaults: scratchDefaults())
        let c = quick.panel
        c.beginEditingOffscreenForTesting()
        let panel = c.windowForTesting
        panel.contentView?.layoutSubtreeIfNeeded()
        check(panel.frame.width, 587, "width", accuracy: 1.5)
        check(panel.frame.height, 170, "height", accuracy: 1.5)
        let title = try inPanel(c.field), notes = try inPanel(c.notes).minY + 8.5, icons = try inPanel(c.fields.whenButton)
        check(title.midY, 32, "top to the title")
        check(notes - title.midY, 27, "title to the notes")
        check(icons.midY - notes, 52, "notes to the icons", accuracy: 1.5)
        check(try inPanel(c.footer).minY - icons.midY, 25, "icons to the footer", accuracy: 1.5)
        check(try inPanel(c.footer).height, 35, "footer")
        check(try inPanel(c.checkbox).midX, 28, "checkbox")
        check(title.minX + 2, 43, "title")
        check(try inPanel(c.notes).minX, 43, "notes under the title", accuracy: 0.5)
        XCTAssertEqual(c.notes.markdownStyle.font.pointSize, 14)
        check(try inPanel(c.fields.tagsButton).midX - icons.midX, 32, "icon to icon", accuracy: 1.5)
        check(587 - (try inPanel(c.fields.deadlineButton).midX), 31, "flag to the right edge", accuracy: 1.5)
        check(try inPanel(c.saveButton).width, 78, "button")
        check(try inPanel(c.saveButton).height, 24, "button height")
        check(try inPanel(c.saveButton).minX - inPanel(c.cancelButton).maxX, 5, "between the buttons")
        check(587 - (try inPanel(c.saveButton).maxX), 6, "Save to the right edge", accuracy: 1.5)
    }

    // MARK: 和 Errand.app 一样的外观

    func testTheSameInTheLookErrandAppGets() throws {
        try XCTSkipIf(AppLookHost.isCurrent, "this is that run")
        let result = try AppLookHost.run("ErrandAppTests.ThingsLayoutTests", in: Bundle(for: Self.self))
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("testQuickFind]' passed"), result.output)
    }
}
