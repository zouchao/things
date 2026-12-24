// N19：快速添加面板里设的 When（带提醒）、标签（已有的和新建的）、清单、截止日，保存时经核心的 QuickEntry
// 一次写进去、一次撤销；选择器是卡片用的同一个 Jump Start、标签面板、截止日面板。真实核心（内存库），面板不上屏。

import AppKit
import ErrandCommands
import ErrandCoreStore
@testable import ErrandList
@testable import ErrandPlatform
import ErrandStore
import XCTest
@testable import ErrandApp

@MainActor
final class QuickEntryFieldsTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func coordinator(_ store: CoreTaskStore) -> QuickAddCoordinator {
        QuickAddCoordinator(store: store, localizer: Localizer(languages: ["zh-Hans"]), defaults: scratchDefaults())
    }

    func testSavingWithEveryFieldIsOneUndoableCommand() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let errand = try store.createTag("跑腿")
        let p = try store.createProject("准备节日")
        let quick = coordinator(store)
        quick.setDestination(.project(p))
        let draft = QuickAddDraft(title: "买礼物 明天", notes: "给小李", when: .on(LocalDay(year: 2026, month: 12, day: 25), evening: false),
                                  reminder: "20:00", deadline: LocalDay(year: 2026, month: 12, day: 31),
                                  tags: [QuickAddTag(id: errand, title: "跑腿"), QuickAddTag(id: nil, title: "节日")],
                                  checklist: ["选卡片", "包装"])
        try quick.create(draft)

        let id = try XCTUnwrap(store.query(.project(p)).rows.first?.id)
        let row = try store.task(id)
        XCTAssertEqual(row.title, "买礼物 明天", "an explicit When wins: the title is kept as typed")
        XCTAssertEqual(row.notes, "给小李")
        XCTAssertEqual(row.when, .on(LocalDay(year: 2026, month: 12, day: 25), evening: false))
        XCTAssertEqual(try store.reminderTime(of: id), "20:00")
        XCTAssertEqual(row.deadline, LocalDay(year: 2026, month: 12, day: 31))
        let tags = try store.tags()
        XCTAssertEqual(Set(row.tagIDs), Set([errand] + tags.filter { $0.title == "节日" }.map(\.id)))
        XCTAssertEqual(try store.checklist(of: id).map(\.title), ["选卡片", "包装"])

        try store.undo()
        XCTAssertEqual(try store.query(.project(p)).rows, [], "one undo takes the whole entry back")
        XCTAssertEqual(try store.tags().map(\.title), ["跑腿"], "and the new tag with it")
    }

    func testTonightAndSomedayAndATitleDate() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let quick = coordinator(store)
        try quick.create(QuickAddDraft(title: "看书", when: .on(d, evening: true), reminder: "21:30"))
        let tonight = try XCTUnwrap(store.query(.today).rows.first { $0.title == "看书" })
        XCTAssertEqual(tonight.when, .on(d, evening: true))
        XCTAssertEqual(try store.reminderTime(of: tonight.id), "21:30")
        try quick.create(QuickAddDraft(title: "学吉他", when: .someday))
        XCTAssertEqual(try store.query(.someday).rows.map(\.title), ["学吉他"])
        // 没有明确的 When：标题里的日期照常识别（预览说的那样）。
        try quick.create(QuickAddDraft(title: "交报告 明天 下午3点"))
        let parsed = try XCTUnwrap(store.query(.upcoming).rows.first { $0.title == "交报告" })
        XCTAssertEqual(try store.reminderTime(of: parsed.id), "15:00")
    }

    /// 图标打开卡片的选择器：Jump Start、截止日、标签面板（新建的标签保存时才建）。
    func testThePickersFillTheDraft() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let home = try store.createTag("家")
        let quick = coordinator(store)
        let panel = quick.panel

        quick.applyWhen(.text("tonight 8pm"))
        XCTAssertEqual(panel.draft.when, .on(d, evening: true))
        XCTAssertEqual(panel.draft.reminder, "20:00")
        quick.applyWhen(.when(.on(d.adding(days: 3), evening: false)))
        XCTAssertEqual(panel.draft.reminder, "20:00", "a day without a time keeps the reminder (UX05)")
        quick.applyWhen(.when(.anytime))
        XCTAssertNil(panel.draft.when, "Clear")
        XCTAssertNil(panel.draft.reminder)

        let when = quick.whenPicker()
        _ = when.view
        when.typeForTesting("someday")
        when.pickHighlightedForTesting()
        XCTAssertEqual(panel.draft.when, .someday)

        let deadline = quick.deadlinePicker()
        _ = deadline.view
        deadline.typeForTesting("2026-12-31")
        deadline.pickHighlightedForTesting()
        XCTAssertEqual(panel.draft.deadline, LocalDay(year: 2026, month: 12, day: 31))

        let tags = quick.tagPicker()
        _ = tags.view
        tags.clickRow(titled: "家")
        tags.field.stringValue = "节日"
        tags.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: tags.field))
        _ = tags.control(tags.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(panel.draft.tags, [QuickAddTag(id: home, title: "家"), QuickAddTag(id: nil, title: "节日")])
        XCTAssertEqual(try store.tags().count, 1, "the new tag is created on save, not now")
        XCTAssertTrue(tags.titles.contains("节日"), "the pending tag is listed (ticked) in the panel")
        tags.clickRow(titled: "家")
        XCTAssertEqual(panel.draft.tags.map(\.title), ["节日"], "clicking again removes it")
    }

    /// 图标打开的选择器是快速添加面板的子面板（挂在图标下面），不是主窗口的。
    func testIconOpensThePickerOverThePanel() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let quick = coordinator(store)
        let window = quick.panel.windowForTesting
        quick.pick(.when, from: quick.panel.fields.whenButton)
        defer { window.childWindows?.forEach { $0.orderOut(nil) } }
        XCTAssertTrue(quick.picker is DatePickerController)
        XCTAssertTrue(window.childWindows?.isEmpty == false, "the picker is a child of the Quick Entry panel")
    }

    /// N20：选择器开着时按 Esc，只关掉选择器（它是自己的 key 面板），快速添加和写的东西都还在
    /// （Things：「the Quick Entry window would be dismissed … if you hit the Esc key while a popover menu was still visible」是 bug）。
    func testEscapeInAnOpenPickerOnlyClosesThePicker() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let quick = coordinator(store)
        let panel = quick.panel
        panel.beginEditingOffscreenForTesting()
        panel.titleFieldForTesting.stringValue = "买礼物"
        panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: panel.titleFieldForTesting))
        quick.pick(.when, from: panel.fields.whenButton)
        defer { panel.windowForTesting.childWindows?.forEach { $0.orderOut(nil) } }
        let picker = try XCTUnwrap(panel.windowForTesting.childWindows?.first as? AnchoredPanel)
        picker.cancelOperation(nil)
        XCTAssertNil(quick.picker, "the picker closed")
        XCTAssertEqual(panel.draft.title, "买礼物", "Quick Entry keeps what was typed")
        XCTAssertEqual(panel.phaseForTesting, .editing)
    }
}
