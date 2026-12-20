// 用户报告：全局快速添加的面板能弹出，但输入内容后回车、⌘回车、Esc 都不生效。
// 原因在真实路径上：按键经输入框的字段编辑器 doCommand → 字段编辑器的代理（应当是输入框本身）
// → 输入框把它转给自己的代理 control(_:textView:doCommandBy:)。刷新高亮时把字段编辑器的代理换成了控制器，
// 输入框就收不到这些命令；只调 control(...) 的单测走不到这一步。所以这里放进真实窗口、用字段编辑器打字和发命令。

import AppKit
import DaybookCore
import XCTest
@testable import DaybookPlatform

@MainActor
final class QuickAddFieldEditorTests: XCTestCase {
    private var created: [QuickAddDraft] = []
    private var hidden = 0

    private func controller() throws -> QuickAddPanelController {
        let core = try DaybookCore.openInMemory(day: "2026-12-18", time: "09:00")
        let c = QuickAddPanelController(
            create: { [unowned self] draft in self.created.append(draft) },
            preview: { text, ignored in
                guard let p = try? core.parseDate(text: text, ignored: ignored) else { return nil }
                return QuickAddPreview(spans: p.spans.map { NSRange(location: Int($0.start), length: Int($0.end - $0.start)) },
                                       rejected: p.rejected.map { NSRange(location: Int($0.start), length: Int($0.end - $0.start)) },
                                       summary: p.date ?? p.when ?? "inbox")
            })
        c.onHide = { [unowned self] in self.hidden += 1 }
        return c
    }

    /// 和真实使用一样：面板显示、输入框成为第一响应者，再经字段编辑器打字。
    /// 先确认焦点真的在这个面板的输入框上：别的测试留下的窗口抢了焦点时直接说明，不误报成按键问题。
    private func open(_ c: QuickAddPanelController) throws -> NSTextView {
        c.requestShow(at: 0)
        XCTAssertTrue(c.panel.makeFirstResponder(c.field), "the title field can take focus")
        let editor = try XCTUnwrap(c.field.currentEditor() as? NSTextView, "the title field is being edited")
        XCTAssertTrue(c.panel.firstResponder === editor, "the panel's first responder is the title's field editor")
        return editor
    }

    private func type(_ text: String, into editor: NSTextView) {
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    override func tearDown() {
        created = []
        hidden = 0
        super.tearDown()
    }

    func testReturnThroughTheFieldEditorSavesAndHides() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("买牛奶 明天", into: editor)   // 含日期：会刷新高亮
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(created.map(\.title), ["买牛奶 明天"], "Return saves")
        XCTAssertEqual(hidden, 1, "and hides the panel")
    }

    func testEscapeThroughTheFieldEditorHidesAndKeepsTheDraft() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("写周报", into: editor)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(hidden, 1, "Esc hides")
        XCTAssertTrue(created.isEmpty)
        XCTAssertEqual(c.field.stringValue, "写周报", "the draft is kept")
    }

    func testTheFieldEditorStillBelongsToTheFieldAfterTyping() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("周三 20点 开会", into: editor)
        XCTAssertTrue(editor.delegate === c.field, "the field keeps its field editor, so it can forward Return / Esc")
    }

    func testCommandReturnThroughThePanelSavesAndKeepsItOpen() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("买牛奶 明天", into: editor)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                                   windowNumber: c.panel.windowNumber, context: nil, characters: "\r",
                                                   charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertTrue(c.panel.performKeyEquivalent(with: event))
        XCTAssertEqual(created.map(\.title), ["买牛奶 明天"], "⌘Return saves")
        XCTAssertEqual(hidden, 0, "and keeps the panel open")
        XCTAssertEqual(c.field.stringValue, "", "ready for the next one")
    }

    /// 点高亮撤回：字段编辑器把链接点击交给输入框，输入框再交给控制器（不需要抢字段编辑器的代理）。
    func testClickingAHighlightThroughTheFieldEditorRevertsIt() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("买牛奶 明天", into: editor)
        let span = try XCTUnwrap(c.highlightedRangesForTesting.first, "明天 is highlighted")
        editor.clicked(onLink: "daybook-revert:\(span.location)", at: span.location)
        XCTAssertTrue(c.highlightedRangesForTesting.isEmpty, "the click reverts the highlight")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(created.first?.ignored, ["明天"], "and the text is saved as plain text")
    }

    // MARK: C5 丢弃按钮，经真实面板

    /// 经字段编辑器打字后按钮出现；点它清空并收起，字段编辑器仍归输入框，下次唤起是空的。
    func testTypingShowsDiscardAndClickingItClearsAndHides() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        XCTAssertTrue(c.discardButton.isHidden, "an empty draft has nothing to discard")
        type("交报告 明天", into: editor)
        XCTAssertFalse(c.discardButton.isHidden, "typed text shows the button")
        XCTAssertTrue(editor.delegate === c.field, "showing the button leaves the field editor alone")
        XCTAssertTrue(c.discardButton.superview?.isDescendant(of: c.panel.contentView!) ?? false, "the button is in the panel")

        c.discardButton.performClick(nil)

        XCTAssertEqual(hidden, 1, "discarding hides the panel")
        XCTAssertFalse(c.panel.isVisible)
        XCTAssertTrue(created.isEmpty, "nothing is created")
        let again = try open(c)
        XCTAssertEqual(c.field.stringValue, "", "the next show starts empty")
        XCTAssertTrue(c.discardButton.isHidden)
        // 丢弃后回车、Esc 照常经字段编辑器生效。
        type("下一条", into: again)
        again.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(created.map(\.title), ["下一条"])
    }

    /// 删光文字后按钮消失（经字段编辑器删除）。
    func testDeletingEverythingHidesDiscard() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("x", into: editor)
        XCTAssertFalse(c.discardButton.isHidden)
        editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(c.field.stringValue, "")
        XCTAssertTrue(c.discardButton.isHidden)
    }
}
