// D2：Jump Start 弹窗照 Things 3 重做之后，经过真实的 DatePickerController 和 MainWindowController 的选择：
// 点 今天 / 今晚 / 某天 / 日历里的一天走 setWhen；输入框的文字仍交给核心解析；清除 → 随时；
// 截止日模式只有日历和清除；Esc 什么都不写；↓ 移动选择、回车确认；输入法组字时回车和 Esc 归输入法。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookList
import DaybookStore
import XCTest
@testable import DaybookApp

@MainActor
final class JumpStartPickerTests: XCTestCase {
    /// 星期五。
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private let zh = Localizer(languages: ["zh-Hans"])

    private func window(_ store: CoreTaskStore) -> MainWindowController {
        let defaults = UserDefaults(suiteName: "daybook.test.\(UUID())")!
        return MainWindowController(store: store, localizer: zh,
                                    dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard), defaults: defaults)
    }

    /// 放进一个不显示的窗口，焦点给弹窗打开时的那个视图（When 模式是输入框）。
    private func host(_ picker: DatePickerController) -> NSWindow {
        let w = NSWindow(contentViewController: picker)
        picker.focusInitialResponder()
        return w
    }

    /// 发给当前第一响应者的编辑命令：与键盘经过 interpretKeyEvents 之后的调用相同。
    private func key(_ selector: Selector, in w: NSWindow) {
        w.firstResponder?.doCommand(by: selector)
    }

    private func button(_ id: String, in view: NSView) -> PickerButton? {
        if let b = view as? PickerButton, b.accessibilityIdentifier() == id { return b }
        for sub in view.subviews { if let b = button(id, in: sub) { return b } }
        return nil
    }

    private func label(_ text: String, in view: NSView) -> Bool {
        if let t = view as? NSTextField, t.stringValue == text, !t.isHidden { return true }
        return view.subviews.contains { label(text, in: $0) }
    }

    // MARK: 版面

    func testTheColumnMatchesThings() throws {
        let picker = DatePickerController(localizer: zh, mode: .when, today: d, hasDate: false) { _ in }
        let v = picker.view
        for (id, title) in [("jumpstart.today", "今天"), ("jumpstart.evening", "今晚"), ("jumpstart.someday", "某天"),
                            ("jumpstart.reminder", "添加提醒")] {
            XCTAssertEqual(button(id, in: v)?.title, title, id)
        }
        XCTAssertNil(button("jumpstart.clear", in: v), "no date yet: no Clear")
        for gone in ["明天", "开始于随时", "选择日期", "开始于今天"] {
            XCTAssertFalse(label(gone, in: v), gone)
        }
        XCTAssertFalse(v.subviews.contains { $0 is NSDatePicker }, "the calendar is our own grid")
        // 今天画成 ★，昨天不在日历里，明天是数字。
        let todayCell = try XCTUnwrap(button("jumpstart.day.2026-12-18", in: v))
        XCTAssertEqual(todayCell.title, "")
        XCTAssertEqual(todayCell.symbol, "star.fill", "today is a star")
        XCTAssertNil(button("jumpstart.day.2026-12-17", in: v))
        XCTAssertEqual(button("jumpstart.day.2026-12-19", in: v)?.title, "19")
        XCTAssertNil(button("jumpstart.day.2026-12-19", in: v)?.symbol)
        XCTAssertNotNil(button("jumpstart.next_month", in: v))
        XCTAssertNil(button("jumpstart.previous_month", in: v), "no < in the current month")
        XCTAssertTrue(label("周一", in: v))
        XCTAssertTrue(label("周日", in: v))

        let dated = DatePickerController(localizer: zh, mode: .when, today: d, hasDate: true) { _ in }
        XCTAssertEqual(button("jumpstart.clear", in: dated.view)?.title, "清除")
    }

    func testNextMonthShowsItsNameAndABackArrow() throws {
        let picker = DatePickerController(localizer: zh, mode: .when, today: d) { _ in }
        let v = picker.view
        try XCTUnwrap(button("jumpstart.next_month", in: v)).performClick(nil)
        XCTAssertTrue(label("2027年1月", in: v))
        XCTAssertNotNil(button("jumpstart.day.2027-01-01", in: v))
        XCTAssertNil(button("jumpstart.day.2026-12-19", in: v))
        try XCTUnwrap(button("jumpstart.previous_month", in: v)).performClick(nil)
        XCTAssertFalse(label("2027年1月", in: v))
        XCTAssertNotNil(button("jumpstart.day.2026-12-19", in: v))
    }

    func testEnglishStrings() {
        let picker = DatePickerController(localizer: Localizer(languages: ["en"]), mode: .when, today: d, hasDate: true) { _ in }
        let v = picker.view
        XCTAssertEqual(button("jumpstart.today", in: v)?.title, "Today")
        XCTAssertEqual(button("jumpstart.evening", in: v)?.title, "This Evening")
        XCTAssertEqual(button("jumpstart.someday", in: v)?.title, "Someday")
        XCTAssertEqual(button("jumpstart.reminder", in: v)?.title, "Add Reminder")
        XCTAssertEqual(button("jumpstart.clear", in: v)?.title, "Clear")
        XCTAssertTrue(label("Mon", in: v))
    }

    // MARK: 经过主窗口写进库

    func testClickingEachRowWritesWhenThroughTheStore() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let cases: [(String, When)] = [
            ("jumpstart.today", .on(d, evening: false)),
            ("jumpstart.evening", .on(d, evening: true)),
            ("jumpstart.someday", .someday),
            ("jumpstart.day.2026-12-19", .on(LocalDay(year: 2026, month: 12, day: 19), evening: false)),
            ("jumpstart.clear", .anytime),
        ]
        for (id, want) in cases {
            let picker = main.makeWhenPicker(for: [a])
            try XCTUnwrap(button(id, in: picker.view), id).performClick(nil)
            XCTAssertEqual(try store.task(a).when, want, id)
        }
    }

    func testClearIsOfferedOnlyWhenTheItemHasADate() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        XCTAssertNil(button("jumpstart.clear", in: main.makeWhenPicker(for: [a]).view))
        try store.setWhen([a], .someday)
        XCTAssertNotNil(button("jumpstart.clear", in: main.makeWhenPicker(for: [a]).view))
        try store.setWhen([a], .anytime)
        XCTAssertNil(button("jumpstart.clear", in: main.makeWhenPicker(for: [a]).view))
        try store.setWhen([a], .on(d.adding(days: 3), evening: false))
        XCTAssertNotNil(button("jumpstart.clear", in: main.makeWhenPicker(for: [a]).view))
    }

    func testTypedTextStillGoesThroughTheCoreParser() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let picker = main.makeWhenPicker(for: [a])
        let w = host(picker)
        picker.typeForTesting("wed 8pm")
        // I3：D2 的预览一行换成了建议行。
        XCTAssertEqual(picker.suggestionTexts.first?.title, "周三 12月23日 2026 20:00")
        key(#selector(NSResponder.insertNewline(_:)), in: w)
        XCTAssertEqual(try store.task(a).when, .on(LocalDay(year: 2026, month: 12, day: 23), evening: false))
        XCTAssertEqual(try store.reminderTime(of: a), "20:00")
    }

    func testEscapeWritesNothing() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        var closed = false
        let picker = DatePickerController(localizer: zh, mode: .when, today: d) { closed = $0 == nil }
        let w = host(picker)
        key(#selector(NSResponder.moveDown(_:)), in: w)
        key(#selector(NSResponder.cancelOperation(_:)), in: w)
        XCTAssertTrue(closed)

        let real = main.makeWhenPicker(for: [a])
        let rw = host(real)
        key(#selector(NSResponder.cancelOperation(_:)), in: rw)
        XCTAssertEqual(try store.task(a).when, .inbox)
    }

    // MARK: 键盘

    func testFocusStartsInTheFieldAndDownArrowWalksTheColumn() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let picker = main.makeWhenPicker(for: [a])
        let w = host(picker)
        XCTAssertTrue((w.firstResponder as? NSTextView)?.delegate === picker.input, "the text field has focus on open")
        XCTAssertEqual(picker.model.selection, .today)
        XCTAssertTrue(picker.isHighlighted("jumpstart.today"))
        key(#selector(NSResponder.moveDown(_:)), in: w)
        XCTAssertEqual(picker.model.selection, .evening)
        XCTAssertTrue(picker.isHighlighted("jumpstart.evening"))
        XCTAssertFalse(picker.isHighlighted("jumpstart.today"))
        key(#selector(NSResponder.moveDown(_:)), in: w)
        XCTAssertTrue(picker.isHighlighted("jumpstart.day.2026-12-18"))
        key(#selector(NSResponder.moveRight(_:)), in: w)
        key(#selector(NSResponder.moveDown(_:)), in: w)
        XCTAssertEqual(picker.model.selection, .day(LocalDay(year: 2026, month: 12, day: 26)))
        key(#selector(NSResponder.insertNewline(_:)), in: w)
        XCTAssertEqual(try store.task(a).when, .on(LocalDay(year: 2026, month: 12, day: 26), evening: false))
    }

    func testReturnOnSomedayAndOnAddReminder() throws {
        var choice: DatePickerController.Choice?
        let picker = DatePickerController(localizer: zh, mode: .when, today: d) { choice = $0 }
        let w = host(picker)
        for _ in 0..<4 { key(#selector(NSResponder.moveDown(_:)), in: w) }
        XCTAssertEqual(picker.model.selection, .someday)
        key(#selector(NSResponder.insertNewline(_:)), in: w)
        XCTAssertEqual(choice, .when(.someday))

        let r = DatePickerController(localizer: zh, mode: .when, today: d) { choice = $0 }
        let rw = host(r)
        r.model = { var m = r.model; m.select(.addReminder); return m }()
        choice = nil
        key(#selector(NSResponder.insertNewline(_:)), in: rw)
        XCTAssertNil(choice, "Add Reminder stays in the panel")
        XCTAssertTrue(r.isAddingReminder)
        XCTAssertTrue(rw.firstResponder === r.input.currentEditor(), "focus in the field to type a time")
    }

    func testArrowsAcrossTheMonthEdgeFlipTheCalendar() throws {
        let picker = DatePickerController(localizer: zh, mode: .when, today: LocalDay(year: 2026, month: 12, day: 31)) { _ in }
        let w = host(picker)
        key(#selector(NSResponder.moveDown(_:)), in: w)
        key(#selector(NSResponder.moveDown(_:)), in: w)
        key(#selector(NSResponder.moveRight(_:)), in: w)
        XCTAssertEqual(picker.model.selection, .day(LocalDay(year: 2027, month: 1, day: 1)))
        XCTAssertNotNil(button("jumpstart.day.2027-01-01", in: picker.view), "the grid shows January")
        XCTAssertTrue(label("2027年1月", in: picker.view))
    }

    func testLeftAndRightEditTheTextWhenThereIsText() throws {
        let picker = DatePickerController(localizer: zh, mode: .when, today: d) { _ in }
        let w = host(picker)
        picker.model = { var m = picker.model; m.select(.day(d.adding(days: 2))); return m }()
        picker.typeForTesting("tom")
        key(#selector(NSResponder.moveLeft(_:)), in: w)
        XCTAssertEqual(picker.model.selection, .day(d.adding(days: 2)), "← moves the caret, not the calendar")
    }

    func testWhileComposingReturnAndEscapeBelongToTheInputMethod() throws {
        var choice: DatePickerController.Choice??
        let picker = DatePickerController(localizer: zh, mode: .when, today: d) { choice = .some($0) }
        let w = host(picker)
        let editor = try XCTUnwrap(w.firstResponder as? NSTextView)
        editor.setMarkedText("ming", selectedRange: NSRange(location: 4, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertFalse(picker.control(picker.input, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertFalse(picker.control(picker.input, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertFalse(picker.control(picker.input, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertTrue(choice == nil, "nothing chosen while the IME composes")
    }

    // MARK: 截止日

    func testDeadlineModeIsTheGridAndClear() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let picker = main.makeDeadlinePicker(for: [a])
        let v = picker.view
        for id in ["jumpstart.today", "jumpstart.evening", "jumpstart.someday", "jumpstart.reminder", "jumpstart.clear"] {
            XCTAssertNil(button(id, in: v), id)
        }
        XCTAssertEqual(button("jumpstart.day.2026-12-18", in: v)?.symbol, "star.fill", "today is a star here too")
        // I3（Things）：截止日也有输入框（打「10w」），焦点在它上面；没有字时还是月历和清除。
        try XCTUnwrap(button("jumpstart.day.2026-12-22", in: v)).performClick(nil)
        XCTAssertEqual(try store.task(a).deadline, LocalDay(year: 2026, month: 12, day: 22))

        let again = main.makeDeadlinePicker(for: [a])
        let w = host(again)
        key(#selector(NSResponder.moveRight(_:)), in: w)
        key(#selector(NSResponder.insertNewline(_:)), in: w)
        XCTAssertEqual(try store.task(a).deadline, LocalDay(year: 2026, month: 12, day: 19), "with an empty field the keys walk the grid")

        let clear = main.makeDeadlinePicker(for: [a])
        try XCTUnwrap(button("jumpstart.clear", in: clear.view)).performClick(nil)
        XCTAssertNil(try store.task(a).deadline)

        let esc = main.makeDeadlinePicker(for: [a])
        let ew = host(esc)
        key(#selector(NSResponder.moveRight(_:)), in: ew)
        key(#selector(NSResponder.cancelOperation(_:)), in: ew)
        XCTAssertNil(try store.task(a).deadline)
    }

    // MARK: 颜色

    func testSelectionColorsResolvePerAppearance() {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            var bg = NSColor.clear, fg = NSColor.clear
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                bg = Theme.pickerSelection.usingColorSpace(.sRGB)!
                fg = Theme.onAccent.usingColorSpace(.sRGB)!
            }
            let lum = { (c: NSColor) in 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent }
            XCTAssertGreaterThan(lum(fg) - lum(bg), 0.4, "\(name.rawValue): white text stays readable on the highlight")
        }
    }
}

/// 截图给 docs/things-reference 对照 Things：`DAYBOOK_SCREENSHOT_DIR=… swift test --filter JumpStartScreenshot`。
/// 平时跳过。用真实的 DatePickerController 放进真实的 NSPopover（窗口放在屏幕外），按浅色 / 深色各截一张弹窗的内容（带弹窗材质的背景）。
@MainActor
final class JumpStartScreenshot: XCTestCase {
    func testCaptureLightAndDark() throws {
        guard let dir = ProcessInfo.processInfo.environment["DAYBOOK_SCREENSHOT_DIR"] else { throw XCTSkip("set DAYBOOK_SCREENSHOT_DIR") }
        let today = LocalDay(year: 2026, month: 12, day: 18)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let host = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 400, height: 600), styleMask: [.titled],
                                backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.appearance = NSAppearance(named: appearance)
            host.orderFront(nil)
            let picker = DatePickerController(localizer: Localizer(languages: ["zh-Hans"]), mode: .when, today: today,
                                              hasDate: true) { _ in }
            _ = picker.view
            let popover = NSPopover()
            popover.contentViewController = picker
            popover.contentSize = picker.preferredContentSize
            popover.animates = false
            let anchor = try XCTUnwrap(host.contentView)
            popover.show(relativeTo: NSRect(x: 200, y: 590, width: 2, height: 2), of: anchor, preferredEdge: .minY)
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            // 弹窗的材质画在内容视图的父视图（弹窗外框）上；截外框，裁到内容那一块（去掉箭头和外发光）。
            let content = try XCTUnwrap(picker.view.window?.contentView)
            let frame = content.superview ?? content
            frame.layoutSubtreeIfNeeded()
            let full = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
            frame.cacheDisplay(in: frame.bounds, to: full)
            let box = content.convert(content.bounds, to: frame)
            let scale = CGFloat(full.pixelsWide) / frame.bounds.width
            let flipped = frame.isFlipped ? box.minY : frame.bounds.height - box.maxY
            let crop = CGRect(x: box.minX * scale, y: flipped * scale, width: box.width * scale, height: box.height * scale)
            let cropped = try XCTUnwrap(full.cgImage?.cropping(to: crop))
            // 四角按弹窗的圆角剪掉，外面透明。
            let ctx = try XCTUnwrap(CGContext(data: nil, width: cropped.width, height: cropped.height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let bounds = CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height)
            ctx.addPath(CGPath(roundedRect: bounds.insetBy(dx: 2 * scale, dy: 2 * scale), cornerWidth: 10 * scale,
                               cornerHeight: 10 * scale, transform: nil))
            ctx.clip()
            ctx.draw(cropped, in: bounds)
            let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(ctx.makeImage()))
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("daybook-when-\(name).png"))
            popover.close()
            host.close()
        }
    }
}

/// I3：打字之后 Jump Start 的选项换成建议行（Things 的 natural-language-mac-sheet.jpg）：左边识别出的结果，右边灰字；
/// 几种读法时几行（wed jul），↑↓ 选，回车写进库（经核心的 Jump Start，一次撤销）；截止日不带时间并说明；
/// 有日期时清空输入框后还有「清除」；拼音组字时不算输入。
@MainActor
final class DateSuggestionPickerTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private let zh = Localizer(languages: ["zh-Hans"])

    override func setUp() {
        super.setUp()
        L10n.current = zh
    }

    private func window(_ store: CoreTaskStore) -> MainWindowController {
        MainWindowController(store: store, localizer: zh, dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                             defaults: UserDefaults(suiteName: "daybook.test.\(UUID())")!)
    }

    private func host(_ picker: DatePickerController) -> NSWindow {
        let w = NSWindow(contentViewController: picker)
        picker.focusInitialResponder()
        return w
    }

    private func key(_ selector: Selector, in w: NSWindow) { w.firstResponder?.doCommand(by: selector) }

    private func type(_ text: String, in w: NSWindow) throws {
        let editor = try XCTUnwrap(w.firstResponder as? NSTextView)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    func testTypingReplacesTheChoicesWithSuggestionRows() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let picker = main.makeWhenPicker(for: [a])
        let w = host(picker)
        XCTAssertFalse(picker.isShowingSuggestions, "no text: the Jump Start choices")
        try type("10w", in: w)
        XCTAssertTrue(picker.isShowingSuggestions)
        XCTAssertEqual(picker.suggestionTexts.map(\.title), ["10 周后"])
        XCTAssertEqual(picker.suggestionTexts.map(\.detail), ["2027年2月26日 周五"])
        XCTAssertEqual(picker.highlightedSuggestion, 0, "the first row is highlighted")
        XCTAssertTrue(picker.isChoicesHidden, "today / evening / calendar are gone while typing")
        key(#selector(NSResponder.insertNewline(_:)), in: w)
        XCTAssertEqual(try store.task(a).when, .on(LocalDay(year: 2027, month: 2, day: 26), evening: false))
        try store.undo()
        XCTAssertEqual(try store.task(a).when, .inbox, "one undo step")
    }

    func testSeveralSuggestionsAndArrowsChoose() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let picker = main.makeWhenPicker(for: [a])
        let w = host(picker)
        try type("wed jul", in: w)
        XCTAssertEqual(picker.suggestionTexts.map(\.title),
                       ["周三 7月7日 2027", "周三 7月14日 2027", "周三 7月21日 2027", "周三 7月28日 2027"])
        key(#selector(NSResponder.moveDown(_:)), in: w)
        key(#selector(NSResponder.moveDown(_:)), in: w)
        XCTAssertEqual(picker.highlightedSuggestion, 2)
        key(#selector(NSResponder.moveUp(_:)), in: w)
        XCTAssertEqual(picker.highlightedSuggestion, 1)
        for _ in 0..<6 { key(#selector(NSResponder.moveDown(_:)), in: w) }
        XCTAssertEqual(picker.highlightedSuggestion, 3, "stops at the end")
        key(#selector(NSResponder.insertNewline(_:)), in: w)
        XCTAssertEqual(try store.task(a).when, .on(LocalDay(year: 2027, month: 7, day: 28), evening: false))
    }

    func testATimeBecomesTheReminder() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let picker = main.makeWhenPicker(for: [a])
        let w = host(picker)
        try type("明天 9点", in: w)
        XCTAssertEqual(picker.suggestionTexts.first?.title, "明天 09:00")
        key(#selector(NSResponder.insertNewline(_:)), in: w)
        XCTAssertEqual(try store.task(a).when, .on(d.adding(days: 1), evening: false))
        XCTAssertEqual(try store.reminderTime(of: a), "09:00")
    }

    func testDeadlineModeHasTheFieldAndIgnoresTimes() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let picker = main.makeDeadlinePicker(for: [a])
        let w = host(picker)
        try type("tues 8am", in: w)
        XCTAssertEqual(picker.suggestionTexts.first?.title, "周二 12月22日 2026")
        XCTAssertEqual(picker.suggestionTexts.first?.detail, "4 天后 · 截止日期不带时间")
        key(#selector(NSResponder.insertNewline(_:)), in: w)
        XCTAssertEqual(try store.task(a).deadline, LocalDay(year: 2026, month: 12, day: 22))
        XCTAssertNil(try store.reminderTime(of: a), "a deadline sets no reminder")
        if case .on = try store.task(a).when { XCTFail("a deadline sets no start date") }
    }

    func testNothingRecognizedSaysSoAndReturnDoesNothing() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let picker = main.makeWhenPicker(for: [a])
        let w = host(picker)
        try type("banana", in: w)
        XCTAssertEqual(picker.suggestionTexts.map(\.title), ["没有识别出日期"])
        XCTAssertNil(picker.highlightedSuggestion)
        key(#selector(NSResponder.insertNewline(_:)), in: w)
        XCTAssertEqual(try store.task(a).when, .inbox)
    }

    func testClearingTheTextBringsTheChoicesBackWithClear() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        try store.setWhen([a], .on(d.adding(days: 3), evening: false))
        let picker = main.makeWhenPicker(for: [a])
        let w = host(picker)
        try type("t", in: w)
        XCTAssertTrue(picker.isShowingSuggestions)
        let editor = try XCTUnwrap(w.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.deleteBackward(nil)
        XCTAssertFalse(picker.isShowingSuggestions)
        XCTAssertTrue(picker.hasClearRow)
    }

    func testPinyinBeingComposedIsNotInput() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try store.create(title: "A", notes: "", in: .inbox, after: nil)
        let picker = main.makeWhenPicker(for: [a])
        let w = host(picker)
        let editor = try XCTUnwrap(w.firstResponder as? NSTextView)
        editor.setMarkedText("mingtian", selectedRange: NSRange(location: 8, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: picker.input))
        XCTAssertFalse(picker.isShowingSuggestions, "marked pinyin is not text")
        editor.insertText("明天", replacementRange: editor.markedRange())
        XCTAssertEqual(picker.suggestionTexts.first?.title, "明天")
    }
}
