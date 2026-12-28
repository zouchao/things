// N19：快速添加面板里设的 When（带提醒）、标签（已有的和新建的）、清单、截止日，保存时经核心的 QuickEntry
// 一次写进去、一次撤销；选择器是卡片用的同一个 Jump Start、标签面板、截止日面板。真实核心（内存库），面板不上屏。

import AppKit
import ErrandCommands
import ErrandCoreStore
@testable import ErrandList
@testable import ErrandPlatform
import ErrandStore
import ErrandTestSupport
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

    /// N28：⇧⌘A 打开 When 的「添加提醒」那一步（主窗口的同一步），已有的日子留着，打时间就好。只开这一个选择器。
    func testTheReminderShortcutOpensWhenOnItsReminderStep() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let quick = coordinator(store)
        let panel = quick.panel, window = panel.windowForTesting
        panel.beginEditingOffscreenForTesting()
        defer { window.childWindows?.forEach { $0.orderOut(nil) } }
        quick.chooseDestination(from: panel.destinationButton)
        XCTAssertTrue(window.performKeyEquivalent(with: try shiftCommandA(in: window)))
        XCTAssertNil(quick.destinationMenu, "one popup at a time")
        let picker = try XCTUnwrap(quick.picker as? DatePickerController)
        XCTAssertTrue(picker.isAddingReminder)
        XCTAssertEqual(window.childWindows?.count, 1)
        picker.typeForTesting("3pm")
        picker.pickHighlightedForTesting()
        XCTAssertNil(quick.picker)
        XCTAssertEqual(panel.draft.when, .on(d, evening: false))
        XCTAssertEqual(panel.draft.reminder, "15:00")
        XCTAssertTrue(panel.fields.whenText?.contains("15:00") == true)

        // 已经选了 12 月 22 日：时间落在那一天。
        let day = LocalDay(year: 2026, month: 12, day: 22)
        panel.setWhen(.on(day, evening: false), reminder: nil)
        XCTAssertTrue(window.performKeyEquivalent(with: try shiftCommandA(in: window)))
        let again = try XCTUnwrap(quick.picker as? DatePickerController)
        again.typeForTesting("9am")
        again.pickHighlightedForTesting()
        XCTAssertEqual(panel.draft.when, .on(day, evening: false))
        XCTAssertEqual(panel.draft.reminder, "09:00")

        // ⌘S 照旧从头开始，不在提醒那一步。
        quick.pick(.when, from: panel.fields.whenRow)
        XCTAssertEqual((quick.picker as? DatePickerController)?.isAddingReminder, false)
    }

    /// N28：快速添加有的每个字段都从面板上设（⇧⌘A 的提醒、拖过顺序的清单也在内），一次保存是一个命令、一次撤销。
    /// 没有重复：Things 的 Quick Entry 不能设。
    func testEveryFieldSetInThePanelIsOneUndoableCreate() throws {
        let reduce = ChecklistDrag.reducesMotion
        ChecklistDrag.reducesMotion = { true }
        defer { ChecklistDrag.reducesMotion = reduce }
        let store = try CoreTaskStore.inMemory(today: d)
        let errand = try store.createTag("跑腿")
        let p = try store.createProject("准备节日")
        let before = store.history.undoCommandID
        let quick = coordinator(store)
        let panel = quick.panel, window = panel.windowForTesting
        panel.beginEditingOffscreenForTesting()
        defer { window.childWindows?.forEach { $0.orderOut(nil) } }
        quick.setDestination(.project(p))
        panel.titleFieldForTesting.stringValue = "买礼物"
        panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: panel.titleFieldForTesting))
        panel.notes.string = "给小李"
        panel.textDidChange(Notification(name: NSText.didChangeNotification, object: panel.notes))
        panel.setWhen(.on(LocalDay(year: 2026, month: 12, day: 25), evening: false), reminder: nil)
        XCTAssertTrue(window.performKeyEquivalent(with: try shiftCommandA(in: window)))
        let picker = try XCTUnwrap(quick.picker as? DatePickerController)
        picker.typeForTesting("8pm")
        picker.pickHighlightedForTesting()
        panel.setDeadline(LocalDay(year: 2026, month: 12, day: 31))
        panel.setTags([QuickAddTag(id: errand, title: "跑腿"), QuickAddTag(id: nil, title: "节日")])
        for item in ["包装", "选卡片"] {
            panel.addChecklistItem()
            panel.fields.checklistFieldsForTesting.last?.stringValue = item
        }
        window.contentView?.layoutSubtreeIfNeeded()
        let row = try XCTUnwrap(panel.fields.checklistFieldsForTesting[0].superview as? ChecklistRowView)
        let handle = try XCTUnwrap(row.handle)
        let at = { (type: NSEvent.EventType, dy: CGFloat) -> NSEvent in
            let p = row.convert(NSPoint(x: row.bounds.maxX - 8, y: row.bounds.midY), to: nil)
            return NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: p.y - dy), modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        handle.beginTracking(at(.leftMouseDown, 0))
        XCTAssertTrue(handle.track(at(.leftMouseUp, TaskListModel.checklistRowHeight)))
        XCTAssertTrue(panel.saveAndClose())

        let id = try XCTUnwrap(store.query(.project(p)).rows.first?.id)
        let saved = try store.task(id)
        XCTAssertEqual(saved.title, "买礼物")
        XCTAssertEqual(saved.notes, "给小李")
        XCTAssertEqual(saved.when, .on(LocalDay(year: 2026, month: 12, day: 25), evening: false))
        XCTAssertEqual(try store.reminderTime(of: id), "20:00")
        XCTAssertEqual(saved.deadline, LocalDay(year: 2026, month: 12, day: 31))
        XCTAssertEqual(saved.tagIDs.count, 2)
        XCTAssertEqual(try store.checklist(of: id).map(\.title), ["选卡片", "包装"], "in the dragged order")
        XCTAssertNil(saved.repeatBadge)
        try store.undo()
        XCTAssertEqual(try store.query(.project(p)).rows, [], "one undo takes it all back")
        XCTAssertEqual(try store.tags().map(\.title), ["跑腿"])
        XCTAssertEqual(store.history.undoCommandID, before)
    }

    private func shiftCommandA(in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: "a",
                                       charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
    }
}
