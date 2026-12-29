// 用户报告：全局快速添加的面板能弹出，但输入内容后回车、⌘回车、Esc 都不生效。
// 原因在真实路径上：按键经输入框的字段编辑器 doCommand → 字段编辑器的代理（应当是输入框本身）
// → 输入框把它转给自己的代理 control(_:textView:doCommandBy:)。刷新高亮时把字段编辑器的代理换成了控制器，
// 输入框就收不到这些命令；只调 control(...) 的单测走不到这一步。所以这里放进真实窗口、用字段编辑器打字和发命令。

import AppKit
import ErrandCore
import XCTest
@testable import ErrandPlatform

@MainActor
final class QuickAddFieldEditorTests: XCTestCase {
    private var created: [QuickAddDraft] = []
    private var hidden = 0

    private func controller() throws -> QuickAddPanelController {
        let core = try ErrandCore.openInMemory(day: "2026-12-18", time: "09:00")
        let c = QuickAddPanelController(
            create: { [unowned self] draft in self.created.append(draft) },
            preview: { text, ignored in
                guard let p = try? core.parseDate(text: text, ignored: ignored) else { return nil }
                return QuickAddPreview(spans: p.spans.map { NSRange(location: Int($0.start), length: Int($0.end - $0.start)) },
                                       rejected: p.rejected.map { NSRange(location: Int($0.start), length: Int($0.end - $0.start)) },
                                       summary: quickAddSummary(p.when))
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

    func testEscapeThroughTheFieldEditorHidesAndDiscards() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("写周报", into: editor)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(hidden, 1, "Esc hides")
        XCTAssertTrue(created.isEmpty)
        XCTAssertEqual(c.field.stringValue, "", "and discards what was typed (Things)")
        _ = try open(c)
        XCTAssertEqual(c.field.stringValue, "", "the next show starts empty")
    }

    func testTheFieldEditorStillBelongsToTheFieldAfterTyping() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("周三 20点 开会", into: editor)
        XCTAssertTrue(editor.delegate === c.field, "the field keeps its field editor, so it can forward Return / Esc")
    }

    func testCommandReturnThroughThePanelSavesAndCloses() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("买牛奶 明天", into: editor)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                                   windowNumber: c.panel.windowNumber, context: nil, characters: "\r",
                                                   charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertTrue(c.panel.performKeyEquivalent(with: event))
        XCTAssertEqual(created.map(\.title), ["买牛奶 明天"], "⌘Return saves")
        XCTAssertEqual(hidden, 1, "and closes the panel (Things)")
        XCTAssertFalse(c.panel.isVisible)
    }

    /// ⌘回车在备注里、清单项里也是保存并关闭。
    func testCommandReturnInTheNotesAndChecklistSavesAndCloses() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("写周报", into: editor)
        XCTAssertTrue(c.panel.makeFirstResponder(c.notes))
        c.notes.insertText("周五前", replacementRange: c.notes.selectedRange())
        XCTAssertTrue(c.panel.performKeyEquivalent(with: try commandReturn(in: c.panel)))
        XCTAssertEqual(created.map(\.notes), ["周五前"])
        XCTAssertEqual(hidden, 1)

        let again = try open(c)
        type("买礼物", into: again)
        c.addChecklistItem()
        let item = try XCTUnwrap(c.fields.checklistFieldsForTesting.first)
        XCTAssertTrue(c.panel.makeFirstResponder(item))
        let itemEditor = try XCTUnwrap(item.currentEditor() as? NSTextView)
        itemEditor.insertText("包装", replacementRange: itemEditor.selectedRange())
        XCTAssertTrue(c.panel.performKeyEquivalent(with: try commandReturn(in: c.panel)))
        XCTAssertEqual(created.last?.checklist, ["包装"])
        XCTAssertEqual(hidden, 2)
    }

    /// Esc 在清单项里（落到窗口的 cancelOperation）：一样关掉并丢弃。
    func testEscapeInAChecklistItemDiscards() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("买礼物", into: editor)
        c.addChecklistItem()
        c.panel.cancelOperation(nil)
        XCTAssertEqual(hidden, 1)
        XCTAssertTrue(created.isEmpty)
        XCTAssertEqual(c.draft, QuickAddDraft())
    }

    /// ⇧⌘M 和主窗口一样打开移动菜单（这里是目标按钮的菜单）。
    func testShiftCommandMOpensTheDestinationMenu() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        var opened: [NSButton] = []
        c.onChooseDestination = { opened.append($0) }
        _ = try open(c)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                                                   windowNumber: c.panel.windowNumber, context: nil, characters: "m",
                                                   charactersIgnoringModifiers: "m", isARepeat: false, keyCode: 46))
        XCTAssertTrue(c.panel.performKeyEquivalent(with: event))
        XCTAssertEqual(opened.count, 1)
        XCTAssertTrue(opened.first === c.destinationButton, "anchored on the destination button")
    }

    private func commandReturn(in panel: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                       windowNumber: panel.windowNumber, context: nil, characters: "\r",
                                       charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    }

    /// 点高亮撤回：在面板上真的点一下「明天」那几个字的位置。
    func testClickingAHighlightRevertsIt() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("买牛奶 明天", into: editor)
        let span = try XCTUnwrap(c.highlightedRangesForTesting.first, "明天 is highlighted")
        click(editor, onCharacterAt: span.location, in: c.panel)
        XCTAssertTrue(c.highlightedRangesForTesting.isEmpty, "the click reverts the highlight")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(created.first?.ignored, ["明天"], "and the text is saved as plain text")
    }

    /// 点到不是高亮的字只是普通的放光标，不撤回什么。
    func testClickingPlainTextDoesNothing() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("买牛奶 明天", into: editor)
        click(editor, onCharacterAt: 0, in: c.panel)
        XCTAssertEqual(c.highlightedRangesForTesting.count, 1, "the date stays highlighted")
    }

    private func click(_ editor: NSTextView, onCharacterAt index: Int, in panel: NSWindow) {
        let manager = editor.layoutManager!, container = editor.textContainer!
        let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
        let point = editor.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                           windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            panel.sendEvent(event)
        }
    }

    /// 用户报告过：⌘回车保存后再打开、按 Esc，面板不隐藏。
    func testEscapeAfterCommandReturnStillHides() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("买牛奶 明天", into: editor)
        XCTAssertTrue(c.panel.performKeyEquivalent(with: try commandReturn(in: c.panel)))
        let next = try open(c)
        type("x", into: next)
        next.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(hidden, 2, "Esc hides after saving one")
        XCTAssertEqual(created.count, 1)
    }

    /// 还没在编辑时点高亮（字段编辑器不在），也不能交给系统当成网址打开。
    func testHighlightsAreNotRealLinks() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("买牛奶 明天", into: editor)
        let storage = try XCTUnwrap(editor.textStorage)
        var links = 0
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { v, _, _ in if v != nil { links += 1 } }
        XCTAssertEqual(links, 0, "no .link attribute: a link the field does not handle is opened by the system")
    }

    /// 用户的诊断日志：Esc 失灵时，第一响应者是备注框而不是标题。备注框里的 Esc 没人处理。
    func testEscapeInTheNotesHidesAndDiscards() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("写周报", into: editor)
        XCTAssertTrue(c.panel.makeFirstResponder(c.notes), "move into the notes")
        c.notes.insertText("周五前", replacementRange: c.notes.selectedRange())
        c.notes.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(hidden, 1, "Esc in the notes hides the panel too")
        XCTAssertTrue(created.isEmpty)
        XCTAssertEqual(c.notes.string, "", "the notes are discarded too")
    }

    /// 备注里回车是换行，不保存（多行备注）。
    func testReturnInTheNotesIsANewLine() throws {
        let c = try controller()
        defer { c.panel.orderOut(nil) }
        let editor = try open(c)
        type("写周报", into: editor)
        XCTAssertTrue(c.panel.makeFirstResponder(c.notes))
        c.notes.insertText("第一行", replacementRange: c.notes.selectedRange())
        c.notes.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertTrue(created.isEmpty, "Return in the notes does not save")
        XCTAssertEqual(hidden, 0)
        XCTAssertEqual(c.notes.string, "第一行\n", "it inserts a line break")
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
