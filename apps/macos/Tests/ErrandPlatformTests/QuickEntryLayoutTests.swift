// N19：快速添加面板照 Things 的 Quick Entry（docs/things-reference/quick-entry-mac-user.png）：
// 卡片里复选框 + 标题 + 备注，右下角日历、标签、清单、旗子；底栏左边目标按钮，右边「取消」「保存」，没有提示行。
// 设了的值在卡片里显示成卡片同样的行；「取消」和 Esc 一样丢弃（N20，Things），「保存」和回车一样保存。面板不上屏。

import AppKit
@testable import ErrandList
import ErrandStore
import XCTest
@testable import ErrandPlatform

@MainActor
final class QuickEntryLayoutTests: XCTestCase {
    private let today = LocalDay(year: 2026, month: 12, day: 18)

    private func panel(_ created: @escaping (QuickAddDraft) -> Void = { _ in }) -> QuickAddPanelController {
        let c = QuickAddPanelController(create: { created($0) })
        c.today = { [today] in today }
        c.onChooseDestination = { _ in }
        c.beginEditingOffscreenForTesting()
        return c
    }

    private func frame(of view: NSView, in c: QuickAddPanelController) -> NSRect {
        c.panel.contentView!.layoutSubtreeIfNeeded()
        return view.convert(view.bounds, to: c.panel.contentView)
    }

    func testTheLayoutFollowsThingsQuickEntry() {
        let c = panel()
        XCTAssertEqual(c.field.placeholderString, QuickAddTexts().placeholder)
        XCTAssertEqual(c.notes.placeholderText, QuickAddTexts().notes)
        XCTAssertEqual(c.fields.visibleIcons, ["when.jump_start", "tags.edit", "checklist.add", "deadline.set"],
                       "calendar, tag, checklist, flag at the bottom right of the card")
        XCTAssertEqual(c.cancelButton.title, "取消")
        XCTAssertEqual(c.saveButton.title, "保存")
        XCTAssertEqual(c.saveButton.keyEquivalent, "\r", "Save is the blue default button")
        XCTAssertFalse(c.destinationButton.isHidden)
        XCTAssertTrue(c.previewLabel.isHidden, "nothing typed, nothing previewed")
        XCTAssertTrue(c.hintLabel.isHidden, "Things has no hint line")

        let card = frame(of: c.card, in: c), footer = frame(of: c.footer, in: c)
        XCTAssertGreaterThan(card.minY, footer.minY, "the footer bar is below the card")
        XCTAssertEqual(footer.height, QuickAddPanelController.footerHeight)
        let checkbox = frame(of: c.checkbox, in: c), title = frame(of: c.field, in: c), notes = frame(of: c.notes, in: c)
        XCTAssertLessThan(checkbox.maxX, title.minX, "checkbox before the title")
        XCTAssertGreaterThan(title.minY, notes.minY, "notes under the title")
        let icons = frame(of: c.fields.whenButton, in: c)
        XCTAssertGreaterThan(icons.minX, card.midX, "icons on the right")
        XCTAssertTrue(card.contains(icons), "icons inside the card")
        let destination = frame(of: c.destinationButton, in: c), save = frame(of: c.saveButton, in: c),
            cancel = frame(of: c.cancelButton, in: c)
        XCTAssertTrue(footer.contains(NSPoint(x: destination.midX, y: destination.midY)))
        XCTAssertLessThan(destination.maxX, cancel.minX)
        XCTAssertLessThan(cancel.maxX, save.minX, "Cancel, then Save at the right")
        XCTAssertEqual(c.panel.frame.width, QuickAddPanelController.width)
    }

    /// 设了的值出现在卡片里、对应的图标收起；× 去掉后图标回来。面板跟着变高。
    func testSetValuesShowAsChipsAndHideTheirIcons() {
        let c = panel()
        let empty = c.panel.frame.height
        c.setWhen(.on(LocalDay(year: 2026, month: 12, day: 25), evening: false), reminder: "20:00")
        c.setDeadline(LocalDay(year: 2026, month: 12, day: 31))
        c.setTags([QuickAddTag(id: "t", title: "跑腿"), QuickAddTag(id: nil, title: "节日")])
        XCTAssertEqual(c.fields.visibleIcons, ["checklist.add"])
        XCTAssertTrue(c.fields.whenText?.contains("20:00") == true, c.fields.whenText ?? "")
        XCTAssertNotNil(c.fields.deadlineText)
        XCTAssertEqual(c.fields.tagTitles, ["跑腿", "节日"])
        XCTAssertGreaterThan(c.panel.frame.height, empty, "the panel grows with the rows")
        XCTAssertTrue(c.hasDraft, "set fields are a draft")

        c.fields.whenRow.removeButton.performClick(nil)
        XCTAssertNil(c.draft.when)
        XCTAssertNil(c.draft.reminder, "the reminder goes with the date")
        XCTAssertTrue(c.fields.visibleIcons.contains("when.jump_start"))

        c.setWhen(.anytime, reminder: nil)
        XCTAssertNil(c.draft.when, "Anytime is no date in Quick Entry")
    }

    /// 清单图标：在备注下面加一项并聚焦；回车在下面再加一项，空的一项回车结束；内容随时进草稿。
    func testChecklistRowsAreEditableUnderTheNotes() {
        let c = panel()
        c.fields.checklistButton.performClick(nil)
        XCTAssertEqual(c.fields.checklistFieldsForTesting.count, 1)
        XCTAssertFalse(c.fields.visibleIcons.contains("checklist.add"))
        let first = c.fields.checklistFieldsForTesting[0]
        first.stringValue = "选卡片"
        (first as? NSTextFieldDelegate)?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: first))
        XCTAssertEqual(c.draft.checklist, ["选卡片"])
        _ = (first as? NSTextFieldDelegate)?.control?(first, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(c.fields.checklistFieldsForTesting.count, 2)
        let second = c.fields.checklistFieldsForTesting[1]
        _ = (second as? NSTextFieldDelegate)?.control?(second, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(c.fields.checklistFieldsForTesting.count, 1, "Return on an empty item ends the checklist")
        XCTAssertEqual(c.draft.checklist, ["选卡片"])
        let checklist = frame(of: c.fields.checklistStack, in: c), notes = frame(of: c.notes, in: c)
        XCTAssertLessThan(checklist.maxY, notes.minY + 1, "checklist rows under the notes")
    }

    /// 「保存」和回车一样：所有字段一起交出去，面板收起；「取消」和 Esc 一样：丢弃（N20）。
    func testSaveHandsOverEveryFieldAndCancelDiscards() {
        var created: [QuickAddDraft] = []
        let c = panel { created.append($0) }
        c.field.stringValue = "买礼物"
        c.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: c.field))
        c.setWhen(.someday, reminder: nil)
        c.cancelButton.performClick(nil)
        XCTAssertEqual(c.phaseForTesting, .hidden)
        XCTAssertEqual(created, [])
        c.showOffscreenForTesting()
        XCTAssertEqual(c.field.stringValue, "", "Cancel discards the title")
        XCTAssertEqual(c.draft, QuickAddDraft(), "and the fields")
        XCTAssertEqual(c.fields.visibleIcons.count, 4)

        c.field.stringValue = "买礼物"
        c.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: c.field))
        c.setWhen(.someday, reminder: nil)
        c.addChecklistItem()
        c.fields.checklistFieldsForTesting[0].stringValue = "包装"
        c.setTags([QuickAddTag(id: nil, title: "节日")])
        c.saveButton.performClick(nil)
        XCTAssertEqual(created.count, 1)
        XCTAssertEqual(created.first?.title, "买礼物")
        XCTAssertEqual(created.first?.when, .someday)
        XCTAssertEqual(created.first?.checklist, ["包装"])
        XCTAssertEqual(created.first?.tags, [QuickAddTag(id: nil, title: "节日")])
        XCTAssertEqual(c.phaseForTesting, .hidden)
        c.showOffscreenForTesting()
        XCTAssertEqual(c.draft, QuickAddDraft(), "saved: the next one starts empty")
        XCTAssertEqual(c.fields.visibleIcons.count, 4)
    }

    /// 只设了字段、没写标题：不建，说明一句，面板留着。
    func testFieldsWithoutATitleAskForOne() {
        var created = 0
        let c = panel { _ in created += 1 }
        c.setDeadline(today)
        c.saveButton.performClick(nil)
        XCTAssertEqual(created, 0)
        XCTAssertEqual(c.phaseForTesting, .editing)
        XCTAssertFalse(c.errorLabel.isHidden)
        XCTAssertEqual(c.errorLabel.stringValue, QuickAddTexts().needsTitle)
    }

    /// 图标、快捷键交给调用方打开选择器，挂在图标（设了以后是那一行）下面。
    func testIconsAndShortcutsAskForThePickers() throws {
        let c = panel()
        var asked: [(QuickAddPick, NSView)] = []
        c.onPick = { asked.append(($0, $1)) }
        c.fields.whenButton.performClick(nil)
        c.fields.tagsButton.performClick(nil)
        c.fields.deadlineButton.performClick(nil)
        XCTAssertEqual(asked.map(\.0), [.when, .tags, .deadline])
        XCTAssertTrue(asked[0].1 === c.fields.whenButton)

        c.setDeadline(today)
        asked = []
        func key(_ chars: String, _ flags: NSEvent.ModifierFlags, _ code: UInt16) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                           windowNumber: c.panel.windowNumber, context: nil, characters: chars,
                                           charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
        }
        XCTAssertTrue(c.panel.performKeyEquivalent(with: try key("s", .command, 1)), "⌘S opens When")
        XCTAssertTrue(c.panel.performKeyEquivalent(with: try key("t", [.command, .shift], 17)), "⇧⌘T opens Tags")
        XCTAssertTrue(c.panel.performKeyEquivalent(with: try key("d", [.command, .shift], 2)), "⇧⌘D opens Deadline")
        XCTAssertEqual(asked.map(\.0), [.when, .tags, .deadline])
        XCTAssertTrue(asked[2].1 === c.fields.deadlineRow, "a set deadline anchors on its row")
        XCTAssertTrue(c.panel.performKeyEquivalent(with: try key("c", [.command, .shift], 8)), "⇧⌘C adds a checklist item")
        XCTAssertEqual(c.fields.checklistFieldsForTesting.count, 1)
        var moved = 0
        c.onChooseDestination = { _ in moved += 1 }
        XCTAssertTrue(c.panel.performKeyEquivalent(with: try key("m", [.command, .shift], 46)), "⇧⌘M opens Move")
        XCTAssertEqual(moved, 1)
        XCTAssertFalse(c.panel.performKeyEquivalent(with: try key("k", .command, 40)), "other keys pass")
    }

    /// 明确选的 When 赢：标题里的日期不再高亮、按原文交出去，预览行写明。
    func testAnExplicitWhenWinsOverTheTitle() {
        var created: [QuickAddDraft] = []
        let c = QuickAddPanelController(create: { created.append($0) }, preview: { text, _ in
            let r = (text as NSString).range(of: "明天")
            return r.location == NSNotFound ? nil : QuickAddPreview(spans: [r], rejected: [], summary: "→ 明天")
        })
        c.beginEditingOffscreenForTesting()
        c.field.stringValue = "交报告 明天"
        c.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: c.field))
        XCTAssertEqual(c.highlightedRangesForTesting.count, 1)
        c.setWhen(.someday, reminder: nil)
        XCTAssertEqual(c.highlightedRangesForTesting, [], "no highlight once When is picked")
        XCTAssertEqual(c.previewLabel.stringValue, QuickAddTexts().whenWins)
        c.saveButton.performClick(nil)
        XCTAssertEqual(created.first?.title, "交报告 明天")
        XCTAssertEqual(created.first?.when, .someday)
    }
}
