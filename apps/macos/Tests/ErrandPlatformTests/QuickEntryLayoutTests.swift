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
        // N28：⇧⌘A 和主窗口一样打开 When 的「添加提醒」那一步，挂在 When 图标（设了以后是那一行）下面。
        asked = []
        XCTAssertTrue(c.panel.performKeyEquivalent(with: try key("a", [.command, .shift], 0)), "⇧⌘A opens Add Reminder")
        XCTAssertEqual(asked.map(\.0), [.reminder])
        XCTAssertTrue(asked.first?.1 === c.fields.whenButton, "no icon of its own: Things sets reminders in When")
        c.setWhen(.on(today, evening: false), reminder: nil)
        XCTAssertTrue(c.panel.performKeyEquivalent(with: try key("a", [.command, .shift], 0)))
        XCTAssertTrue(asked.last?.1 === c.fields.whenRow)
        XCTAssertFalse(c.panel.performKeyEquivalent(with: try key("k", .command, 40)), "other keys pass")
        XCTAssertFalse(c.panel.performKeyEquivalent(with: try key("r", [.command, .shift], 15)),
                       "no Repeat in Quick Entry (Things 3.1.1)")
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

    // MARK: N28：拖动清单项

    private func rows(_ c: QuickAddPanelController) -> [ChecklistRowView] {
        c.fields.checklistFieldsForTesting.compactMap { $0.superview as? ChecklistRowView }
    }

    private func withChecklist(_ items: [String], in c: QuickAddPanelController) {
        for item in items {
            c.addChecklistItem()
            c.fields.checklistFieldsForTesting.last?.stringValue = item
            (c.fields.checklistFieldsForTesting.last as? NSTextFieldDelegate)?
                .controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: c.fields.checklistFieldsForTesting.last))
        }
        c.panel.contentView?.layoutSubtreeIfNeeded()
    }

    /// 把手上的鼠标事件：第 `i` 项中间往下 `dy`。
    private func mouse(_ type: NSEvent.EventType, _ c: QuickAddPanelController, row i: Int, down dy: CGFloat = 0) -> NSEvent {
        let row = rows(c)[i]
        let p = row.superview!.convert(NSPoint(x: row.frame.maxX - 8, y: row.frame.midY), to: nil)
        return NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: p.y - dy), modifierFlags: [], timestamp: 0,
                                  windowNumber: c.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func escape(_ c: QuickAddPanelController) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: c.panel.windowNumber,
                         context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
    }

    private func reduceMotion(_ reduce: Bool) {
        let before = ChecklistDrag.reducesMotion
        ChecklistDrag.reducesMotion = { reduce }
        addTeardownBlock { @MainActor in ChecklistDrag.reducesMotion = before }
    }

    /// 和卡片一样：悬停出现 ☰，被拖的项跟着指针，别的项让开；松手换好顺序，焦点还在原来那一项。
    func testDraggingTheHandleReordersTheChecklist() throws {
        reduceMotion(true)
        let h = TaskListModel.checklistRowHeight
        var created: [QuickAddDraft] = []
        let c = panel { created.append($0) }
        c.field.stringValue = "打包"
        withChecklist(["衣服", "鞋", "伞", "护照"], in: c)
        let views = rows(c), first = c.fields.checklistFieldsForTesting[0]
        let handle = try XCTUnwrap(views[0].handle, "the card's ☰")
        XCTAssertTrue(handle.isHidden, "only on hover")
        views[0].mouseEntered(with: mouse(.leftMouseDown, c, row: 0))
        XCTAssertFalse(handle.isHidden)
        views[0].updateTrackingAreas()
        XCTAssertTrue(views[0].trackingAreas.contains { $0.options.contains(.activeAlways) },
                      "Errand is usually not the active app while Quick Entry is open")
        c.panel.makeFirstResponder(first)
        let height = c.panel.frame.height

        handle.beginTracking(mouse(.leftMouseDown, c, row: 0))
        XCTAssertFalse(handle.track(mouse(.leftMouseDragged, c, row: 0, down: 2 * h + 3)))
        XCTAssertTrue(views[0].isLifted)
        XCTAssertEqual(views.map(\.dragOffset), [2 * h + 3, -h, -h, 0], "the item follows, the rows between open the gap")
        XCTAssertEqual(c.panel.frame.height, height, "the panel does not change size")
        XCTAssertTrue(handle.track(mouse(.leftMouseUp, c, row: 0, down: 2 * h + 3)))

        XCTAssertEqual(c.fields.checklist, ["鞋", "伞", "衣服", "护照"])
        XCTAssertEqual(c.draft.checklist, ["鞋", "伞", "衣服", "护照"])
        XCTAssertEqual(views.map(\.dragOffset), [0, 0, 0, 0])
        XCTAssertFalse(views.contains(where: \.isLifted))
        XCTAssertTrue((c.panel.firstResponder as? NSTextView)?.delegate === first, "still editing the item that was dragged")
        c.panel.contentView?.layoutSubtreeIfNeeded()
        let y = rows(c).map { $0.convert($0.bounds, to: nil).midY }
        XCTAssertEqual(y, y.sorted(by: >), "the rows are laid out in the new order")
        XCTAssertEqual(rows(c).map(\.drawsSeparator), [true, true, true, false])
        c.saveButton.performClick(nil)
        XCTAssertEqual(created.first?.checklist, ["鞋", "伞", "衣服", "护照"])
    }

    func testEscapeDuringTheDragPutsTheItemBackAndKeepsQuickEntry() throws {
        reduceMotion(true)
        let h = TaskListModel.checklistRowHeight
        let c = panel()
        withChecklist(["衣服", "鞋", "伞"], in: c)
        let handle = try XCTUnwrap(rows(c)[2].handle)
        handle.beginTracking(mouse(.leftMouseDown, c, row: 2))
        XCTAssertFalse(handle.track(mouse(.leftMouseDragged, c, row: 2, down: -2 * h)))
        XCTAssertEqual(rows(c).map(\.dragOffset), [h, h, -2 * h])
        XCTAssertFalse(handle.track(escape(c)))
        XCTAssertTrue(handle.track(mouse(.leftMouseUp, c, row: 2, down: -2 * h)))
        XCTAssertEqual(rows(c).map(\.dragOffset), [0, 0, 0])
        XCTAssertEqual(c.draft.checklist, ["衣服", "鞋", "伞"])
        XCTAssertEqual(c.phaseForTesting, .editing, "Esc only cancels the drag")

        // 拖出卡片外松手也是取消（卡片一样）。
        handle.beginTracking(mouse(.leftMouseDown, c, row: 2))
        XCTAssertTrue(handle.track(mouse(.leftMouseUp, c, row: 2, down: 400)))
        XCTAssertEqual(c.draft.checklist, ["衣服", "鞋", "伞"])
    }

    /// 落下的动画（0.2 秒）还没走完就按回车保存：存的是新顺序。
    func testSavingWhileTheItemIsStillLandingKeepsTheNewOrder() throws {
        reduceMotion(false)
        let h = TaskListModel.checklistRowHeight
        var created: [QuickAddDraft] = []
        let c = panel { created.append($0) }
        c.field.stringValue = "打包"
        withChecklist(["衣服", "鞋"], in: c)
        let handle = try XCTUnwrap(rows(c)[0].handle)
        handle.beginTracking(mouse(.leftMouseDown, c, row: 0))
        XCTAssertTrue(handle.track(mouse(.leftMouseUp, c, row: 0, down: h)))
        c.saveButton.performClick(nil)
        XCTAssertEqual(created.first?.checklist, ["鞋", "衣服"])
        // 动画的收尾后到，不能动到已经清空的面板。
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(c.fields.checklist, [])
    }

    // MARK: N28：拖动面板

    /// Things 3.23.4：「Increased the draggable area along the top edge of the Quick Entry window」；3.26 修好了
    /// 「you couldn’t drag the Quick Entry window by its top edge」。标题上面那一条拖动整个面板；标题照常接点击；底栏不拖。
    func testTheTopEdgeIsADragStripAndTheTitleStillTakesClicks() throws {
        let c = panel()
        let root = try XCTUnwrap(c.panel.contentView)
        root.layoutSubtreeIfNeeded()
        let title = frame(of: c.field, in: c), top = root.bounds.maxY
        for p in [NSPoint(x: 6, y: top - 1), NSPoint(x: title.midX, y: top - 4), NSPoint(x: title.midX, y: title.maxY + 1),
                  NSPoint(x: root.bounds.maxX - 6, y: top - 2)] {
            let strip = try XCTUnwrap(root.hitTest(p) as? WindowDragStrip, "\(p) drags the panel")
            XCTAssertTrue(strip.acceptsFirstMouse(for: nil), "even when the panel is not key")
        }
        for p in [NSPoint(x: title.midX, y: title.maxY - 1), NSPoint(x: title.minX + 4, y: title.midY)] {
            let hit = try XCTUnwrap(root.hitTest(p))
            XCTAssertTrue(hit === c.field || hit.isDescendant(of: c.field), "the title takes the click at \(p): \(hit)")
        }
        let footer = frame(of: c.footer, in: c)
        XCTAssertFalse(root.hitTest(NSPoint(x: footer.midX, y: footer.midY)) is WindowDragStrip,
                       "nothing in Things' notes says the footer drags")
        XCTAssertGreaterThanOrEqual(top - title.maxY, 12, "a strip that is easy to hit")
    }

    /// 面板跟着指针走，停在松手的地方；上边不进菜单栏（进去就抓不到了）。
    func testDraggingTheStripMovesThePanelWithThePointer() throws {
        let c = panel()
        let visible = try XCTUnwrap(NSScreen.main?.visibleFrame)
        let start = NSPoint(x: visible.minX + 100, y: visible.minY + 100)
        c.panel.setFrameOrigin(start)
        c.panel.makeFirstResponder(c.field)
        let editor = c.panel.firstResponder
        let root = try XCTUnwrap(c.panel.contentView), size = c.panel.frame.size
        let strip = try XCTUnwrap(root.hitTest(NSPoint(x: 100, y: root.bounds.maxY - 3)) as? WindowDragStrip)
        let grab = NSPoint(x: start.x + 100, y: start.y + size.height - 3)
        strip.beginDrag(at: grab)
        strip.drag(to: NSPoint(x: grab.x + 40, y: grab.y + 25))
        XCTAssertEqual(c.panel.frame, NSRect(origin: NSPoint(x: start.x + 40, y: start.y + 25), size: size))
        strip.drag(to: NSPoint(x: grab.x - 30, y: grab.y + 10))
        XCTAssertEqual(c.panel.frame.origin, NSPoint(x: start.x - 30, y: start.y + 10), "measured from where it was grabbed")
        strip.drag(to: NSPoint(x: grab.x, y: visible.maxY + 20))
        XCTAssertEqual(c.panel.frame.maxY, visible.maxY, "the top edge stays under the menu bar")
        XCTAssertTrue(c.panel.firstResponder === editor, "typing goes on where it was")
    }

    /// 真的按下：跟踪到松开为止。按下、松开之间没有拖动，面板不动。
    func testPressingTheStripTracksUntilTheMouseIsReleased() throws {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        try XCTSkipIf((session["CGSSessionScreenIsLocked"] as? Bool) ?? false || CGDisplayIsAsleep(CGMainDisplayID()) != 0,
                      "needs an awake, unlocked display: mouse tracking does not run otherwise")
        let c = panel()
        let root = try XCTUnwrap(c.panel.contentView), at = NSPoint(x: 100, y: root.bounds.maxY - 3)
        let strip = try XCTUnwrap(root.hitTest(at) as? WindowDragStrip)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: c.panel.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let pointer = WindowDragStrip.pointer
        defer { WindowDragStrip.pointer = pointer }
        var positions = [NSPoint(x: 500, y: 500), NSPoint(x: 520, y: 490), NSPoint(x: 530, y: 480)]
        WindowDragStrip.pointer = { positions.count > 1 ? positions.removeFirst() : positions[0] }
        c.panel.setFrameOrigin(NSPoint(x: 100, y: 100))
        c.panel.postEvent(try event(.leftMouseDragged), atStart: false)
        c.panel.postEvent(try event(.leftMouseUp), atStart: false)
        strip.mouseDown(with: try event(.leftMouseDown))
        XCTAssertEqual(c.panel.frame.origin, NSPoint(x: 130, y: 80))
        XCTAssertNil(NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true), "the release was taken")
    }
}
