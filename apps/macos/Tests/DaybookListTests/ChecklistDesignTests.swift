// 用户报告（对照 Things 的截图）：卡片里的清单没对齐；复选框是系统的方形蓝框，Things 是圆的。
// Things 的清单：蓝色描边的圆形复选框在备注文字下面（圆的左边和备注文字对齐，在卡片里缩进，不在任务复选框那一栏），
// 文字跟在圆后面，每项下面一条很淡的分隔线（从文字起点画起）。没有常驻的「清单项」空行（E1）。
// 位置按实际画出来的字形量（渲染成位图找第一列有墨的像素），不按控件的 frame 猜。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookList

@MainActor
final class ChecklistDesignTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func expandedCard(notes: String = "清晨出发", items: [String] = ["清点衣服", "清点鞋", "清点充电器"],
                              done: Int? = 1) throws -> (TaskListController, CoreTaskStore, TaskCellView) {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "打包", notes: notes, in: .anytime, after: nil)
        try store.addChecklist(to: a, titles: items, after: nil)
        if let done { try store.toggleChecklist(try store.checklist(of: a)[done].id) }
        let c = TaskListController(store: store, view: .anytime)
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
        c.tableForTesting.layoutSubtreeIfNeeded()
        c.expandCard(a)
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == a })
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        cell.frame.size = NSSize(width: 600, height: c.tableForTesting.rect(ofRow: row).height)
        cell.layoutSubtreeIfNeeded()
        return (c, store, cell)
    }

    /// 渲染 `view`，返回第一列有墨的像素在 `space` 坐标里的 x。
    private func inkX(_ view: NSView, in space: NSView, file: StaticString = #filePath, line: UInt = #line) -> CGFloat? {
        let scale: CGFloat = 2
        guard view.bounds.width > 0, view.bounds.height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale),
                                         pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 {
                return view.convert(NSPoint(x: CGFloat(x) / scale, y: 0), to: space).x
            }
        }
        return nil
    }

    func testTheRoundCheckboxesSitUnderTheNotesTextAndTheItemTextFollowsThem() throws {
        let (_, _, cell) = try expandedCard()
        let notesX = try XCTUnwrap(inkX(cell.notesView, in: cell), "notes text drawn")
        XCTAssertEqual(cell.checklistRows.count, 3)
        let checkboxColumn = cell.checkbox.convert(cell.checkbox.bounds, to: cell)
        for (i, row) in cell.checklistRows.enumerated() {
            let circle = row.box.convert(row.box.circleRect, to: cell)
            XCTAssertEqual(circle.minX, cell.notesTextX, accuracy: 0.5, "item \(i): the circle starts under the notes text")
            XCTAssertGreaterThan(circle.minX, checkboxColumn.maxX, "item \(i): indented in the card, not in the task-checkbox gutter")
            let box = row.box.convert(row.box.bounds, to: cell)
            XCTAssertGreaterThanOrEqual(box.width, 24, "hit area at least 24×24 (WCAG 2.5.8)")
            XCTAssertGreaterThanOrEqual(box.height, 24)
            let field = row.field.convert(row.field.bounds, to: cell)
            XCTAssertEqual(box.midY, field.midY, accuracy: 1, "checkbox centred on its text line")
            if i == 1 { continue }  // 划掉的项：删除线比字形的墨早一点
            let x = try XCTUnwrap(inkX(row.field, in: cell), "item \(i) drawn")
            XCTAssertGreaterThan(x, circle.maxX + 4, "item \(i): text right after the circle")
            XCTAssertLessThan(x, circle.maxX + 12, "item \(i): and not far from it")
        }
        XCTAssertGreaterThan(try XCTUnwrap(cell.checklistTextX), notesX + 14, "the item text is further right than the notes text")
        // 备注文字和标题文字也对齐（标题输入框的 frame + 单元格内边距）。
        let title = cell.titleField.convert(cell.titleField.bounds, to: cell)
        XCTAssertEqual(title.minX + ChecklistRowView.fieldTextInset, cell.notesTextX, accuracy: 0.5, "notes under the title text")
    }

    func testNoStandingEmptyItemRowOnceAChecklistExists() throws {
        let (_, _, cell) = try expandedCard()
        XCTAssertNil(cell.pendingChecklist, "no trailing empty 清单项 field")
        XCTAssertEqual(cell.checklistStack.arrangedSubviews.count, 3, "just the three items")
        XCTAssertEqual(cell.checklistFields.count, 3)
    }

    func testTheCheckboxIsACheckboxToAccessibilityWithTheItemTitle() throws {
        let (_, _, cell) = try expandedCard()
        let open = cell.checklistRows[0].box
        let done = cell.checklistRows[1].box
        XCTAssertTrue(open.isKind(of: ChecklistCheckbox.self), "own round checkbox, not the system square one")
        XCTAssertEqual(open.accessibilityRole(), .checkBox)
        XCTAssertEqual(open.accessibilityLabel(), "清点衣服")
        XCTAssertEqual(open.accessibilityValue() as? Int, 0)
        XCTAssertEqual(done.accessibilityValue() as? Int, 1)
        XCTAssertFalse(open.isOn)
        XCTAssertTrue(done.isOn)
    }

    func testDoneItemsAreStruckThroughInTheCompletedColour() throws {
        let (_, _, cell) = try expandedCard()
        let done = cell.checklistRows[1].field.attributedStringValue
        XCTAssertEqual(done.string, "清点鞋")
        XCTAssertEqual(done.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) as? Int, NSUnderlineStyle.single.rawValue)
        XCTAssertEqual(done.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, Theme.textCompleted)
        let open = cell.checklistRows[0].field.attributedStringValue
        XCTAssertNil(open.attribute(.strikethroughStyle, at: 0, effectiveRange: nil))
        XCTAssertEqual(open.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, Theme.fg)
    }

    // MARK: 画出来的样子

    private func render(_ view: NSView, _ appearance: NSAppearance.Name) -> NSBitmapImageRep {
        view.appearance = NSAppearance(named: appearance)
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private func resolved(_ color: NSColor, _ appearance: NSAppearance.Name) -> NSColor {
        var out = color
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            out = color.usingColorSpace(.deviceRGB)!
        }
        return out
    }

    private func pixel(_ rep: NSBitmapImageRep, _ point: NSPoint, in view: NSView) -> NSColor {
        let sx = CGFloat(rep.pixelsWide) / view.bounds.width
        // 位图的 y 从上往下
        let y = view.isFlipped ? point.y : view.bounds.height - point.y
        return rep.colorAt(x: Int(point.x * sx), y: Int(y * sx))!.usingColorSpace(.deviceRGB)!
    }

    private func assertClose(_ a: NSColor, _ b: NSColor, _ note: String, file: StaticString = #filePath, line: UInt = #line) {
        let d = abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent)
        XCTAssertLessThan(d, 0.12, "\(note): \(a) vs \(b)", file: file, line: line)
    }

    func testOpenIsAnAccentRingAndDoneIsAFilledAccentCircleWithAWhiteCheckInLightAndDark() {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let box = ChecklistCheckbox()
            box.frame = NSRect(x: 0, y: 0, width: 24, height: 24)
            let circle = box.circleRect
            XCTAssertEqual(circle.width, 14, accuracy: 0.5, "a 14pt circle")
            let accent = resolved(Theme.accent, appearance)

            box.isOn = false
            var rep = render(box, appearance)
            // 圆环上（左边缘往里 0.75pt）是强调色，圆心是透明的
            assertClose(pixel(rep, NSPoint(x: circle.minX + 0.75, y: circle.midY), in: box), accent, "\(appearance) ring")
            XCTAssertLessThan(pixel(rep, NSPoint(x: circle.midX, y: circle.midY + 4), in: box).alphaComponent, 0.1,
                              "\(appearance) open circle is hollow")

            box.isOn = true
            rep = render(box, appearance)
            // 圆内、勾的左上方（离圆环和勾都远）
            let inside = NSPoint(x: circle.midX - 2.5, y: circle.midY + 3)
            let fill = pixel(rep, inside, in: box)
            XCTAssertGreaterThan(fill.alphaComponent, 0.9, "\(appearance) filled, not a ring")
            assertClose(fill, accent, "\(appearance) filled")
            // 勾里有白色像素
            var white = false
            for x in stride(from: circle.minX + 3, to: circle.maxX - 3, by: 0.5) {
                for y in stride(from: circle.minY + 3, to: circle.maxY - 3, by: 0.5) {
                    let c = pixel(rep, NSPoint(x: x, y: y), in: box)
                    if c.alphaComponent > 0.9, c.redComponent > 0.9, c.greenComponent > 0.9, c.blueComponent > 0.9 { white = true }
                }
            }
            XCTAssertTrue(white, "\(appearance) white check mark")
        }
    }

    func testTheCheckboxFollowsAnAppearanceChange() {
        let box = ChecklistCheckbox()
        box.frame = NSRect(x: 0, y: 0, width: 24, height: 24)
        box.isOn = true
        let point = NSPoint(x: box.circleRect.midX - 2.5, y: box.circleRect.midY + 3)
        let light = pixel(render(box, .aqua), point, in: box)
        let dark = pixel(render(box, .darkAqua), point, in: box)
        assertClose(light, resolved(Theme.accent, .aqua), "light")
        assertClose(dark, resolved(Theme.accent, .darkAqua), "dark")
    }

    /// 截图发现：系统是深色、窗口是浅色时，卡片背景还是深色 —— 背景在配置时按当时的外观解析成了固定的 cgColor。
    func testTheCardBackgroundFollowsTheAppearance() throws {
        let (_, _, cell) = try expandedCard()
        for appearance in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
            cell.appearance = NSAppearance(named: appearance)
            cell.card.displayIfNeeded()
            var expected = Theme.bg.cgColor
            NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance { expected = Theme.bg.cgColor }
            XCTAssertEqual(cell.card.layer?.backgroundColor, expected, "\(appearance)")
        }
    }

    func testAFaintSeparatorUnderEachItemFromTheTextToTheTrailingEdge() throws {
        let (_, _, cell) = try expandedCard()
        for row in cell.checklistRows {
            let view = try XCTUnwrap(row.field.superview as? ChecklistRowView)
            XCTAssertTrue(view.drawsSeparator)
            let line = view.convert(view.separatorRect, to: cell)
            XCTAssertEqual(line.height * (cell.window?.backingScaleFactor ?? 1), 1, accuracy: 0.01, "1px")
            XCTAssertEqual(line.minX, try XCTUnwrap(cell.checklistTextX), accuracy: 0.5, "starts at the item text")
            XCTAssertEqual(view.convert(view.bounds, to: cell).maxX, line.maxX, accuracy: 0.5, "runs to the trailing edge")
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let drawn = resolved(view.separatorColor, appearance)
                let line = resolved(Theme.line, appearance)
                assertClose(drawn, line, "\(appearance): the line token")
                XCTAssertLessThanOrEqual(drawn.alphaComponent, 0.8, "\(appearance): faint")
                XCTAssertGreaterThan(drawn.alphaComponent, 0.2, "\(appearance): still visible")
            }
        }
        // 真的画出来了：底边一像素有颜色，线的左边（复选框那一栏）没有
        let first = try XCTUnwrap(cell.checklistRows[0].field.superview as? ChecklistRowView)
        let rep = render(first, .aqua)
        let bottom = first.isFlipped ? first.bounds.height - 0.25 : 0.25
        XCTAssertGreaterThan(pixel(rep, NSPoint(x: ChecklistRowView.textInset + 200, y: bottom), in: first).alphaComponent, 0.2,
                             "the separator is drawn")
        XCTAssertLessThan(pixel(rep, NSPoint(x: ChecklistRowView.textInset - 6, y: bottom), in: first).alphaComponent, 0.1,
                          "and starts at the text, not under the checkbox")
    }

    func testRowsAreAsTallAsTheModelSaysAndTheCardFitsThem() throws {
        let (c, _, cell) = try expandedCard()
        XCTAssertGreaterThanOrEqual(TaskListModel.checklistRowHeight, 24)
        XCTAssertLessThanOrEqual(TaskListModel.checklistRowHeight, 26)
        for row in cell.checklistRows {
            XCTAssertEqual(row.field.superview!.frame.height, TaskListModel.checklistRowHeight, accuracy: 0.5)
        }
        XCTAssertEqual(cell.checklistStack.frame.height, 3 * TaskListModel.checklistRowHeight, accuracy: 0.5,
                       "one row per item, no extra new-item row")
        XCTAssertEqual(c.modelForTesting.expandedChecklistRows, 3)
    }

    // MARK: 行为

    func testTabGoesTitleNotesEachItemThenTheIcons() throws {
        let (c, _, cell) = try expandedCard()
        let fields = cell.checklistRows.map { $0.field as NSView }
        XCTAssertEqual(Array(cell.cardTabOrder.prefix(5)), [cell.titleField, cell.notesView] + fields)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.contentView = c.view
        XCTAssertTrue(cell.textView(cell.notesView, doCommandBy: #selector(NSResponder.insertTab(_:))))
        let after = cell.cardTabOrder[5]
        for (i, field) in fields.enumerated() {
            let current = try XCTUnwrap(field as? PasteAwareTextField)
            XCTAssertNotNil(current.currentEditor(), "step \(i): editing \(current.stringValue)")
            let editor = try XCTUnwrap(current.currentEditor() as? NSTextView)
            XCTAssertTrue(current.control(current, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:))))
        }
        XCTAssertTrue(window.firstResponder === after, "after the last item: \(after)")
        // ⇧Tab 从最后一项回到上一项
        XCTAssertTrue(window.makeFirstResponder(cell.checklistRows[2].field))
        let editor = try XCTUnwrap(cell.checklistRows[2].field.currentEditor() as? NSTextView)
        XCTAssertTrue(cell.checklistRows[2].field.control(cell.checklistRows[2].field, textView: editor,
                                                          doCommandBy: #selector(NSResponder.insertBacktab(_:))))
        XCTAssertNotNil(cell.checklistRows[1].field.currentEditor())
    }

    func testReturnRenamesBlurWithoutAChangeWritesNothingAndAnEmptyTitleDeletes() throws {
        let (c, store, cell) = try expandedCard(done: nil)
        let id = cell.rowID
        let field = cell.checklistRows[0].field
        field.stringValue = "清点外套"
        XCTAssertTrue(field.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(try store.checklist(of: id).map(\.title), ["清点外套", "清点鞋", "清点充电器"])
        XCTAssertEqual(store.history.undoCommandID, "checklist.edit")

        // Tab 经过一项（失焦）但没改：不写库，撤销栈顶还是上面的改名
        let again = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TaskCellView)
        try store.toggleChecklist(try store.checklist(of: id)[2].id)
        let top = store.history.undoCommandID
        again.checklistRows[1].field.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
        XCTAssertEqual(store.history.undoCommandID, top, "an unchanged item is not written on blur")

        let second = again.checklistRows[1].field
        second.stringValue = "  "
        second.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
        XCTAssertEqual(try store.checklist(of: id).map(\.title), ["清点外套", "清点充电器"], "an empty title deletes the item")
    }

    func testClickingTheRoundCheckboxTicksTheItem() throws {
        let (c, store, cell) = try expandedCard(done: nil)
        let id = cell.rowID
        cell.checklistRows[0].box.performClick(nil)
        XCTAssertEqual(try store.checklist(of: id).map(\.isDone), [true, false, false])
        let after = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TaskCellView)
        XCTAssertTrue(after.checklistRows[0].box.isOn)
        XCTAssertEqual(after.checklistRows[0].box.accessibilityValue() as? Int, 1)
    }

    /// I4 起照 Things：模板里的清单复选框置灰（只能在副本里勾），点了什么都不发生；核心照旧拒绝。
    func testATemplatesChecklistCannotBeTicked() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("P")
        let t = try store.create(title: "例会", notes: "", in: .project(p), after: nil)
        try store.addChecklist(to: t, titles: ["议程"], after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
        let c = TaskListController(store: store, view: .project(p))
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
        var errors: [Error] = []
        c.onError = { errors.append($0) }
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == t }, "the template shows in its project")
        c.expandCard(t)
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        XCTAssertFalse(cell.checklistRows[0].box.isEnabled)
        cell.checklistRows[0].box.performClick(nil)
        XCTAssertEqual(errors.count, 0, "disabled: nothing is sent")
        XCTAssertEqual(try store.checklist(of: t).map(\.isDone), [false])
        XCTAssertThrowsError(try store.toggleChecklist(try store.checklist(of: t)[0].id), "the core still refuses")
    }
}
