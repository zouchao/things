// N15：项目页顶部照 Things（docs/things-reference/project-header-mac-user.png）：标题一行（饼、标题、···）下面，
// 每样东西各占一行、行间一条细线：When（★ 今天 / 日期 / 某天）、截止日（红旗「截止：周五 12月18日」+ 灰色的「今天」「还剩 N 天」）、
// 标签胶囊、备注（空的时候是灰色的「备注」）。没有值的行不出现（随时的项目没有 When 行）；备注一直在。
// 点 When、截止日打开同样的日期面板，点标签打开标签面板，都挂在那一行下面。别的窗口改了项目，这几行马上跟着变。
// 领域只有标题和标签行（Things 的领域没有日期和备注）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ProjectHeaderTests: XCTestCase {
    /// 2026-12-18 周五。
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var mains: [MainWindowController] = []

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        mains.forEach { $0.window?.orderOut(nil) }
        mains = []
        L10n.current = Localizer(languages: ["zh-Hans"])
        super.tearDown()
    }

    private func window(_ store: CoreTaskStore, languages: [String] = ["zh-Hans"]) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: languages),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        mains.append(main)
        return main
    }

    private func spin(until done: () throws -> Bool) rethrows {
        let deadline = Date().addingTimeInterval(3)
        while try !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    }

    private func frame(_ view: NSView, in root: NSView) -> NSRect { view.convert(view.bounds, to: root) }

    /// 「拍视频」项目：今天开始、今天截止、打了「视频」标签。
    private func filled() throws -> (CoreTaskStore, String) {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("拍视频")
        try store.setWhen([p], .on(d, evening: false))
        try store.setDeadline([p], d)
        let tag = try store.createTag("视频")
        try store.editTags([p], add: [tag], remove: [])
        return (store, p)
    }

    func testAFilledProjectShowsWhenDeadlineTagsAndNotesInThingsOrder() throws {
        let (store, p) = try filled()
        let main = window(store)
        main.show(.project(p))
        let root = try XCTUnwrap(main.window?.contentView)
        root.layoutSubtreeIfNeeded()
        let fields = main.headerFields
        XCTAssertFalse(fields.whenRow.isHidden)
        XCTAssertEqual(fields.whenRow.text, "今天")
        XCTAssertFalse(fields.deadlineRow.isHidden)
        XCTAssertEqual(fields.deadlineRow.text, "截止：周五 12月18日")
        XCTAssertEqual(fields.deadlineRow.detail, "今天", "grey relative part like Things' 'today'")
        XCTAssertEqual(fields.deadlineRow.textColor, Theme.deadlineText, "due today: red like Things")
        XCTAssertFalse(fields.tagRow.isHidden)
        XCTAssertEqual(fields.tagRow.titles, ["视频"])
        XCTAssertFalse(main.projectNotes.isHidden)
        XCTAssertEqual(main.projectNotes.editor.placeholderText, "备注")
        let title = frame(main.titleView, in: root), when = frame(fields.whenRow, in: root)
        let deadline = frame(fields.deadlineRow, in: root), tags = frame(fields.tagRow, in: root)
        let notes = frame(main.projectNotes, in: root), bar = frame(main.headerBar, in: root)
        XCTAssertLessThanOrEqual(when.maxY, title.minY + 1, "When right under the title")
        XCTAssertLessThanOrEqual(deadline.maxY, when.minY + 1)
        XCTAssertLessThanOrEqual(tags.maxY, deadline.minY + 1)
        XCTAssertLessThanOrEqual(notes.maxY, tags.minY + 1, "notes last")
        XCTAssertGreaterThanOrEqual(notes.minY, bar.maxY - 1, "then the tag bar and the list")
        XCTAssertEqual(when.minX, frame(main.titleView.pie, in: root).minX, accuracy: 2, "rows start where the pie starts")
        XCTAssertEqual(fields.ruleCount, 4, "a thin line above each row and above the notes")
        XCTAssertEqual(main.titleView.accessibilityLabel(), "拍视频", "the tags moved from the title line to their own row")
    }

    func testAnEmptyProjectHasNoRowsOnlyTheNotesPlaceholder() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("空项目")
        try store.setWhen([p], .anytime)
        let main = window(store)
        main.show(.project(p))
        let root = try XCTUnwrap(main.window?.contentView)
        root.layoutSubtreeIfNeeded()
        let fields = main.headerFields
        XCTAssertTrue(fields.whenRow.isHidden, "Anytime: no When row")
        XCTAssertTrue(fields.deadlineRow.isHidden)
        XCTAssertTrue(fields.tagRow.isHidden)
        XCTAssertEqual(fields.fittingHeight, 0)
        XCTAssertEqual(fields.ruleCount, 0, "no lines either (Things' poster: notes right under the title)")
        XCTAssertFalse(main.projectNotes.isHidden, "Notes placeholder still there")
        XCTAssertEqual(frame(main.projectNotes, in: root).maxY, frame(main.titleView, in: root).minY, accuracy: 1)
    }

    func testTheWhenRowSaysTodayEveningTheDateOrSomeday() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let main = window(store)
        main.show(.project(p))
        let row = main.headerFields.whenRow
        try store.setWhen([p], .on(d, evening: true))
        main.refreshHeader()
        XCTAssertEqual(row.text, "今晚")
        try store.setWhen([p], .on(LocalDay(year: 2026, month: 12, day: 22), evening: false))
        main.refreshHeader()
        XCTAssertEqual(row.text, "周二 12月22日")
        try store.setWhen([p], .on(LocalDay(year: 2027, month: 1, day: 5), evening: false))
        main.refreshHeader()
        XCTAssertEqual(row.text, "周二 1月5日 2027", "another year shows the year")
        try store.setWhen([p], .someday)
        main.refreshHeader()
        XCTAssertEqual(row.text, "某天")
        XCTAssertFalse(row.isHidden)
    }

    func testTheDeadlineDetailCountsDaysLeftOrAgo() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("报税")
        let main = window(store)
        main.show(.project(p))
        let row = main.headerFields.deadlineRow
        try store.setDeadline([p], d.adding(days: 3))
        main.refreshHeader()
        XCTAssertEqual(row.text, "截止：周一 12月21日")
        XCTAssertEqual(row.detail, "还剩 3 天")
        XCTAssertEqual(row.textColor, Theme.fg, "not due yet: plain text")
        try store.setDeadline([p], d.adding(days: 1))
        main.refreshHeader()
        XCTAssertEqual(row.detail, "还剩 1 天")
        try store.setDeadline([p], d.adding(days: -2))
        main.refreshHeader()
        XCTAssertEqual(row.detail, "已过 2 天")
        XCTAssertEqual(row.textColor, Theme.deadlineText)
        try store.setDeadline([p], LocalDay(year: 2027, month: 3, day: 10))
        main.refreshHeader()
        XCTAssertEqual(row.text, "截止：2027年3月10日", "Things: 'Deadline: Mar 10, 2026' for another year")
    }

    func testEnglishMatchesThingsWording() throws {
        L10n.current = Localizer(languages: ["en"])
        let (store, p) = try filled()
        let main = window(store, languages: ["en"])
        main.show(.project(p))
        let fields = main.headerFields
        XCTAssertEqual(fields.whenRow.text, "Today")
        XCTAssertEqual(fields.deadlineRow.text, "Deadline: Fri, Dec 18")
        XCTAssertEqual(fields.deadlineRow.detail, "today")
        try store.setDeadline([p], d.adding(days: 4))
        main.refreshHeader()
        XCTAssertEqual(fields.deadlineRow.detail, "4 days left")
        try store.setDeadline([p], d.adding(days: -1))
        main.refreshHeader()
        XCTAssertEqual(fields.deadlineRow.detail, "1 day ago")
    }

    func testClickingARowOpensItsPickerUnderThatRow() throws {
        let (store, p) = try filled()
        let main = window(store)
        main.window?.orderBack(nil)
        main.show(.project(p))
        main.window?.layoutIfNeeded()
        let fields = main.headerFields
        fields.whenRow.performClick(nil)
        XCTAssertEqual(main.isPopoverOpenForTesting, .jumpStart)
        XCTAssertTrue(main.lastPopoverAnchorForTesting?.view === fields.whenRow, "hangs under the When row")
        fields.deadlineRow.performClick(nil)
        XCTAssertEqual(main.isPopoverOpenForTesting, .deadline)
        XCTAssertTrue(main.lastPopoverAnchorForTesting?.view === fields.deadlineRow)
        fields.tagRow.performClick(nil)
        XCTAssertEqual(main.isPopoverOpenForTesting, .tags)
        XCTAssertTrue(main.lastPopoverAnchorForTesting?.view === fields.tagRow)
        XCTAssertEqual(fields.whenRow.accessibilityLabel(), "更改计划日期 今天")
        XCTAssertEqual(fields.tagRow.accessibilityLabel(), "标签：视频")
    }

    func testClearingInThePickersRemovesTheRows() throws {
        let (store, p) = try filled()
        let main = window(store)
        main.show(.project(p))
        let fields = main.headerFields
        fields.deadlineRow.performClick(nil)
        let deadlinePicker = try XCTUnwrap(main.popoverControllerForTesting as? DatePickerController)
        XCTAssertTrue(deadlinePicker.hasClearRow)
        deadlinePicker.pickClearForTesting()
        XCTAssertNil(try store.task(p).deadline, "Clear in the picker removes the deadline (Things)")
        spin(until: { fields.deadlineRow.isHidden })
        XCTAssertTrue(fields.deadlineRow.isHidden)
        fields.whenRow.performClick(nil)
        let whenPicker = try XCTUnwrap(main.popoverControllerForTesting as? DatePickerController)
        whenPicker.pickClearForTesting()
        XCTAssertEqual(try store.task(p).when, .anytime)
        spin(until: { fields.whenRow.isHidden })
        XCTAssertTrue(fields.whenRow.isHidden, "Clear moves it to Anytime: the row goes")
        try store.undo()
        spin(until: { !fields.whenRow.isHidden })
        XCTAssertFalse(fields.whenRow.isHidden, "undo brings it back")
    }

    func testAnotherWindowsChangeShowsUpAtOnce() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("拍视频")
        try store.setWhen([p], .anytime)
        let main = window(store), other = window(store)
        main.show(.project(p))
        other.show(.project(p))
        XCTAssertTrue(main.headerFields.deadlineRow.isHidden)
        try store.setDeadline([p], d.adding(days: 3))
        spin(until: { !main.headerFields.deadlineRow.isHidden })
        XCTAssertEqual(main.headerFields.deadlineRow.detail, "还剩 3 天", "the other window's deadline shows here")
        let tag = try store.createTag("视频")
        try store.editTags([p], add: [tag], remove: [])
        spin(until: { main.headerFields.tagRow.titles == ["视频"] })
        XCTAssertEqual(main.headerFields.tagRow.titles, ["视频"])
        try store.setWhen([p], .someday)
        spin(until: { main.headerFields.whenRow.text == "某天" })
        XCTAssertEqual(main.headerFields.whenRow.text, "某天")
    }

    func testAnAreaGetsOnlyTheTagsRow() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.createArea("家")
        let main = window(store)
        main.show(.area(a))
        XCTAssertTrue(main.headerFields.tagRow.isHidden, "no tags, no row")
        let tag = try store.createTag("家务")
        try store.editTags([a], add: [tag], remove: [])
        main.refreshHeader()
        let fields = main.headerFields
        XCTAssertEqual(fields.tagRow.titles, ["家务"])
        XCTAssertFalse(fields.tagRow.isHidden)
        XCTAssertTrue(fields.whenRow.isHidden)
        XCTAssertTrue(fields.deadlineRow.isHidden)
        XCTAssertTrue(main.projectNotes.isHidden, "areas have no notes in Things")
        XCTAssertEqual(fields.ruleCount, 1, "a line above the tags only")
        fields.tagRow.performClick(nil)
        XCTAssertEqual(main.isPopoverOpenForTesting, .tags)
    }

    func testOtherListsHaveNoRows() throws {
        let (store, _) = try filled()
        let main = window(store)
        for view: ViewID in [.today, .inbox, .upcoming, .anytime, .logbook] {
            main.show(view)
            XCTAssertEqual(main.headerFields.fittingHeight, 0, "\(view)")
            XCTAssertTrue(main.headerFields.whenRow.isHidden && main.headerFields.tagRow.isHidden, "\(view)")
        }
    }
}
