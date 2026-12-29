// 在真实的面板控制器上验证回车 / ⌘回车 / Esc / 再按快捷键（N20，照 Things 的 Quick Entry）、预览高亮与撤回，创建走真实的 Rust 核心（内存库）。
// 面板不放上屏幕，避免测试抢走用户的键盘焦点；按键按 AppKit 的路径调用
// control(_:textView:doCommandBy:)，与输入框里按下回车 / Esc 时一致。

import AppKit
import ErrandCore
import ErrandStore
import XCTest
@testable import ErrandPlatform

@MainActor
final class QuickAddPanelControllerTests: XCTestCase {
    private func press(_ selector: Selector, in controller: QuickAddPanelController) -> Bool {
        controller.control(controller.field, textView: NSTextView(), doCommandBy: selector)
    }

    /// 与应用里的接线相同：预览和创建都交给核心。
    private func controller(_ core: ErrandCore) -> QuickAddPanelController {
        QuickAddPanelController(
            create: { draft in
                _ = try core.execute(command: .quickEntry(title: draft.title, notes: draft.notes, when: nil, deadline: nil,
                                                          list: nil, parseTitle: true, ignored: draft.ignored, tags: [], newTags: [], checklist: []),
                                     expected: [])
            },
            preview: { text, ignored in
                guard let p = try? core.parseDate(text: text, ignored: ignored) else { return nil }
                return QuickAddPreview(spans: p.spans.map { NSRange(location: Int($0.start), length: Int($0.end - $0.start)) },
                                       rejected: p.rejected.map { NSRange(location: Int($0.start), length: Int($0.end - $0.start)) },
                                       summary: quickAddSummary(p.when))
            })
    }

    private func type(_ text: String, in c: QuickAddPanelController) {
        c.field.stringValue = text
        c.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: c.field))
    }

    func testReturnCreatesTodoWithTheParsedDateAndHides() throws {
        let core = try ErrandCore.openInMemory(day: "2026-12-18", time: "09:00")
        let c = controller(core)
        c.beginEditingOffscreenForTesting()
        type("写周报 fri 8pm", in: c)

        XCTAssertTrue(press(#selector(NSResponder.insertNewline(_:)), in: c))

        let rows = try core.view(key: .system(view: .upcoming)).flatMap(\.rows)
        XCTAssertEqual(rows.map(\.title), ["写周报"])
        XCTAssertEqual(rows.first?.startDate, "2026-12-25")
        XCTAssertEqual(rows.first?.reminderTime, "20:00")
        XCTAssertEqual(c.phaseForTesting, .hidden)
        XCTAssertFalse(c.isVisible)
    }

    /// N20：⌘回车和 Things 一样保存并关闭（不再留着写下一条）。
    func testCommandReturnSavesAndCloses() throws {
        let core = try ErrandCore.openInMemory(day: "2026-12-18", time: "09:00")
        let c = controller(core)
        c.beginEditingOffscreenForTesting()
        type("一", in: c)
        XCTAssertTrue(c.saveAndClose())
        XCTAssertEqual(try core.query(view: .inbox).map(\.title), ["一"])
        XCTAssertEqual(c.phaseForTesting, .hidden)
        c.showOffscreenForTesting()
        XCTAssertEqual(c.field.stringValue, "", "the next one starts empty")
    }

    /// UX04（N20 照 Things 改）：Esc 关掉、不创建、不问，写的东西丢掉；再次唤起是空的。
    func testUX04EscapeClosesAndDiscards() throws {
        let core = try ErrandCore.openInMemory(day: "2026-12-18", time: "09:00")
        let c = controller(core)
        c.beginEditingOffscreenForTesting()
        type("明天 交报告", in: c)
        c.notes.string = "第三版"
        c.textDidChange(Notification(name: NSText.didChangeNotification, object: c.notes))
        c.setDeadline(LocalDay(year: 2026, month: 12, day: 31))

        XCTAssertTrue(press(#selector(NSResponder.cancelOperation(_:)), in: c))
        XCTAssertEqual(c.phaseForTesting, .hidden)
        XCTAssertEqual(try core.query(view: .inbox), [])
        XCTAssertEqual(try core.view(key: .system(view: .upcoming)).flatMap(\.rows), [])

        c.showOffscreenForTesting()
        XCTAssertEqual(c.field.stringValue, "")
        XCTAssertEqual(c.notes.string, "")
        XCTAssertEqual(c.draft, QuickAddDraft())
        XCTAssertEqual(c.fields.visibleIcons.count, 4, "the deadline row went with it")
    }

    /// 开着时再按快捷键：保存这一条并关掉（Things 的发布说明「Quick Entry dialog was not saving an entered to-do
    /// when invoking the Quick Entry dialog again」修的就是这个）。
    func testTheHotKeyAgainSavesAndCloses() throws {
        let core = try ErrandCore.openInMemory(day: "2026-12-18", time: "09:00")
        let c = controller(core)
        c.beginEditingOffscreenForTesting()
        type("买牛奶", in: c)
        c.requestShowAgainOffscreenForTesting()
        XCTAssertEqual(try core.query(view: .inbox).map(\.title), ["买牛奶"])
        XCTAssertEqual(c.phaseForTesting, .hidden)
        XCTAssertFalse(c.isVisible)
    }

    /// 识别出的片段以 accent 底色高亮；无效日期另行提示、不高亮成日期。
    func testRecognizedSpansAreHighlightedAndPreviewed() throws {
        let core = try ErrandCore.openInMemory(day: "2026-12-18", time: "09:00")
        let c = controller(core)
        c.beginEditingOffscreenForTesting()
        type("买牛奶 明天 下午3点", in: c)
        XCTAssertEqual(c.highlightedRangesForTesting, [NSRange(location: 4, length: 2), NSRange(location: 7, length: 4)])
        XCTAssertTrue(c.previewLabel.stringValue.contains("2026-12-19"), c.previewLabel.stringValue)

        type("2月30日交报告", in: c)
        XCTAssertEqual(c.highlightedRangesForTesting, [])
        XCTAssertEqual(c.rejectedRangesForTesting, [NSRange(location: 0, length: 5)])
    }

    /// UX10 后半：撤回识别后原样保存，不加日期。
    func testUX10RevertingAHighlightSavesThePlainText() throws {
        let core = try ErrandCore.openInMemory(day: "2026-12-18", time: "09:00")
        let c = controller(core)
        c.beginEditingOffscreenForTesting()
        type("tom", in: c)
        XCTAssertEqual(c.highlightedRangesForTesting, [NSRange(location: 0, length: 3)])

        c.revertHighlight(at: 1)
        XCTAssertEqual(c.highlightedRangesForTesting, [])
        _ = press(#selector(NSResponder.insertNewline(_:)), in: c)

        XCTAssertEqual(try core.query(view: .inbox).map(\.title), ["tom"])
        XCTAssertEqual(try core.view(key: .system(view: .upcoming)).flatMap(\.rows), [])
    }

    func testCreateErrorKeepsInputAndShowsMessage() {
        struct Boom: Error {}
        let c = QuickAddPanelController(create: { _ in throw Boom() })
        c.beginEditingOffscreenForTesting()
        type("买猫粮", in: c)

        _ = press(#selector(NSResponder.insertNewline(_:)), in: c)

        XCTAssertEqual(c.phaseForTesting, .editing)
        XCTAssertEqual(c.field.stringValue, "买猫粮")
        XCTAssertFalse(c.errorLabel.isHidden)
    }

    func testOtherCommandsAreLeftToTheFieldEditor() {
        let c = QuickAddPanelController(create: { _ in })
        c.beginEditingOffscreenForTesting()
        XCTAssertFalse(press(#selector(NSResponder.moveLeft(_:)), in: c))
    }

    func testPanelIsNonActivatingFloatingAndCanTakeKeyboard() {
        let c = QuickAddPanelController(create: { _ in })
        let panel = c.panel
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.isFloatingPanel)
        XCTAssertTrue(panel.canBecomeKey, "borderless panels refuse key by default; the field would get no keys")
        XCTAssertFalse(panel.hidesOnDeactivate, "app is never active while the panel is up")
        XCTAssertEqual(panel.frame.width, QuickAddPanelController.width)
    }

    /// N20：没有「丢弃」按钮了（Esc 和「取消」就是丢弃，Things 一样），底栏只有目标、取消、保存。
    func testThereIsNoDiscardButton() {
        let c = QuickAddPanelController(create: { _ in })
        c.beginEditingOffscreenForTesting()
        type("买牛奶", in: c)
        let footer = c.footer.subviews.flatMap { [$0] + $0.subviews }.compactMap { $0 as? NSButton }
            .filter { $0 !== c.destinationButton }
        XCTAssertEqual(footer.map(\.title), [QuickAddTexts().cancel, QuickAddTexts().save])
    }

    /// C5 自动填充：面板以读到的内容打开，提示显示在底部；Esc 丢掉它，下次又是新读到的。
    func testShowingWithAPrefilledDraftAndHint() {
        let c = QuickAddPanelController(create: { _ in })
        c.showOffscreenForTesting(prefill: QuickAddDraft(title: "Errand", notes: "https://errand.app"), hint: nil)
        XCTAssertEqual(c.field.stringValue, "Errand")
        XCTAssertEqual(c.notes.string, "https://errand.app")
        XCTAssertTrue(press(#selector(NSResponder.cancelOperation(_:)), in: c))

        c.showOffscreenForTesting(prefill: QuickAddDraft(title: "别的"), hint: "没有权限")
        XCTAssertEqual(c.field.stringValue, "别的", "Esc dropped the old one")
        XCTAssertEqual(c.autofillHintForTesting, "没有权限")
        XCTAssertTrue(press(#selector(NSResponder.cancelOperation(_:)), in: c))

        c.showOffscreenForTesting()
        XCTAssertNil(c.autofillHintForTesting, "an ordinary show clears the hint")
    }
}

/// N58 3b：预览摘要仍用类型化前的扁平写法（日子，或种类名，没识别出就是 inbox）。
private func quickAddSummary(_ w: FfiParsedWhen?) -> String {
    switch w {
    case .on(let date): return date
    case .evening: return "evening"
    case .someday: return "someday"
    case .anytime: return "anytime"
    case nil: return "inbox"
    }
}
