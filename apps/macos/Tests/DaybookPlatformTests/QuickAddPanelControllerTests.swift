// 在真实的面板控制器上验证回车 / ⌘回车 / Esc / 丢弃、预览高亮与撤回，创建走真实的 Rust 核心（内存库）。
// 面板不放上屏幕，避免测试抢走用户的键盘焦点；按键按 AppKit 的路径调用
// control(_:textView:doCommandBy:)，与输入框里按下回车 / Esc 时一致。

import AppKit
import DaybookCore
import XCTest
@testable import DaybookPlatform

@MainActor
final class QuickAddPanelControllerTests: XCTestCase {
    private func press(_ selector: Selector, in controller: QuickAddPanelController) -> Bool {
        controller.control(controller.field, textView: NSTextView(), doCommandBy: selector)
    }

    /// 与应用里的接线相同：预览和创建都交给核心。
    private func controller(_ core: DaybookCore) -> QuickAddPanelController {
        QuickAddPanelController(
            create: { draft in
                _ = try core.execute(command: .quickEntry(title: draft.title, notes: draft.notes, when: nil, deadline: nil,
                                                          list: nil, parseTitle: true, ignored: draft.ignored, tags: []),
                                     expected: [])
            },
            preview: { text, ignored in
                guard let p = try? core.parseDate(text: text, ignored: ignored) else { return nil }
                return QuickAddPreview(spans: p.spans.map { NSRange(location: Int($0.start), length: Int($0.end - $0.start)) },
                                       rejected: p.rejected.map { NSRange(location: Int($0.start), length: Int($0.end - $0.start)) },
                                       summary: p.date ?? p.when ?? "inbox")
            })
    }

    private func type(_ text: String, in c: QuickAddPanelController) {
        c.field.stringValue = text
        c.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: c.field))
    }

    func testReturnCreatesTodoWithTheParsedDateAndHides() throws {
        let core = try DaybookCore.openInMemory(day: "2026-12-18", time: "09:00")
        let c = controller(core)
        c.beginEditingOffscreenForTesting()
        type("写周报 fri 8pm", in: c)

        XCTAssertTrue(press(#selector(NSResponder.insertNewline(_:)), in: c))

        let rows = try core.view(key: "upcoming").flatMap(\.rows)
        XCTAssertEqual(rows.map(\.title), ["写周报"])
        XCTAssertEqual(rows.first?.startDate, "2026-12-25")
        XCTAssertEqual(rows.first?.reminderTime, "20:00")
        XCTAssertEqual(c.phaseForTesting, .hidden)
        XCTAssertFalse(c.isVisible)
    }

    func testCommandReturnSavesAndKeepsThePanelReadyForTheNext() throws {
        let core = try DaybookCore.openInMemory(day: "2026-12-18", time: "09:00")
        let c = controller(core)
        c.beginEditingOffscreenForTesting()
        type("一", in: c)
        XCTAssertTrue(c.saveAndContinue())
        type("二", in: c)
        XCTAssertTrue(c.saveAndContinue())
        XCTAssertEqual(try core.query(view: "inbox").map(\.title), ["一", "二"])
        XCTAssertEqual(c.field.stringValue, "")
        XCTAssertEqual(c.phaseForTesting, .editing)
    }

    /// UX04：Esc 隐藏不创建；再次唤起草稿还在；明确丢弃后为空。
    func testUX04EscapeKeepsTheDraftAndDiscardClearsIt() throws {
        let core = try DaybookCore.openInMemory(day: "2026-12-18", time: "09:00")
        let c = controller(core)
        c.beginEditingOffscreenForTesting()
        type("明天 交报告", in: c)
        c.notes.string = "第三版"

        XCTAssertTrue(press(#selector(NSResponder.cancelOperation(_:)), in: c))
        XCTAssertEqual(c.phaseForTesting, .hidden)
        XCTAssertEqual(try core.query(view: "inbox"), [])
        XCTAssertEqual(try core.view(key: "upcoming").flatMap(\.rows), [])

        c.showOffscreenForTesting()
        XCTAssertEqual(c.field.stringValue, "明天 交报告")
        XCTAssertEqual(c.notes.string, "第三版")

        c.discardDraft()
        XCTAssertEqual(c.phaseForTesting, .hidden)
        c.showOffscreenForTesting()
        XCTAssertEqual(c.field.stringValue, "")
        XCTAssertEqual(c.notes.string, "")
        XCTAssertEqual(try core.query(view: "inbox"), [])
    }

    /// 识别出的片段以 accent 底色高亮；无效日期另行提示、不高亮成日期。
    func testRecognizedSpansAreHighlightedAndPreviewed() throws {
        let core = try DaybookCore.openInMemory(day: "2026-12-18", time: "09:00")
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
        let core = try DaybookCore.openInMemory(day: "2026-12-18", time: "09:00")
        let c = controller(core)
        c.beginEditingOffscreenForTesting()
        type("tom", in: c)
        XCTAssertEqual(c.highlightedRangesForTesting, [NSRange(location: 0, length: 3)])

        c.revertHighlight(at: 1)
        XCTAssertEqual(c.highlightedRangesForTesting, [])
        _ = press(#selector(NSResponder.insertNewline(_:)), in: c)

        XCTAssertEqual(try core.query(view: "inbox").map(\.title), ["tom"])
        XCTAssertEqual(try core.view(key: "upcoming").flatMap(\.rows), [])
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
}
