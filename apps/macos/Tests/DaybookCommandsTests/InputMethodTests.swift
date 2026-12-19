// 退出条件"IME 不误触"（UX21、ui-design.md §5.11）：在真实的 NSTextView 上制造拼音组字状态
// （setMarkedText，与输入法调用的是同一个 NSTextInputClient 方法），按回车只用于选字。

import AppKit
import XCTest
@testable import DaybookCommands

@MainActor
final class InputMethodTests: XCTestCase {
    private var performed: [String] = []
    private var typed: [String] = []

    private func makeRouter(editor: NSTextView, popover: PopoverKind? = nil) -> CommandRouter {
        CommandRouter(
            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
            context: {
                FocusContext(view: .inbox, selectionCount: 1, listFocused: true,
                             isTextEditing: InputMethodState.isTextEditing(editor),
                             isComposing: InputMethodState.isComposing(editor),
                             popover: popover)
            },
            perform: { [unowned self] in performed.append($0) },
            typeTravel: { [unowned self] in typed.append($0) }
        )
    }

    private func compose(_ pinyin: String, in editor: NSTextView) {
        editor.setMarkedText(pinyin, selectedRange: NSRange(location: pinyin.utf16.count, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func testMarkedTextIsDetectedThroughNSTextInputClient() {
        let editor = NSTextView()
        XCTAssertFalse(InputMethodState.isComposing(editor))
        compose("mai", in: editor)
        XCTAssertTrue(InputMethodState.isComposing(editor))
        editor.insertText("买", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(InputMethodState.isComposing(editor), "committing the candidate ends composition")
        XCTAssertEqual(editor.string, "买")
    }

    func testReturnWhileComposingPinyinDoesNotSaveOrOpenAnything() {
        let editor = NSTextView()
        let router = makeRouter(editor: editor)
        compose("maimao", in: editor)

        XCTAssertFalse(router.route(KeyPress(key: .return)), "Return goes back to AppKit, which hands it to the IME")
        XCTAssertFalse(router.route(KeyPress(key: .return, modifiers: .command)))
        XCTAssertFalse(router.route(KeyPress(key: .character("k"), modifiers: .command)))
        XCTAssertFalse(router.route(KeyPress(key: .delete)))
        XCTAssertEqual(performed, [], "no command may run while composing")
    }

    func testAfterCompositionEndsTheSameKeysRunCommandsAgain() {
        let editor = NSTextView()
        let router = makeRouter(editor: editor)
        compose("mai", in: editor)
        _ = router.route(KeyPress(key: .return))
        editor.insertText("买", replacementRange: NSRange(location: NSNotFound, length: 0))

        XCTAssertTrue(router.route(KeyPress(key: .return, modifiers: .command)))
        XCTAssertEqual(performed, ["todo.save_close"])
        XCTAssertFalse(router.route(KeyPress(key: .return)), "plain Return in a text view stays text input")
        XCTAssertEqual(performed, ["todo.save_close"])
    }

    func testReturnWhileComposingInQuickFindDoesNotJump() {
        let editor = NSTextView()
        let router = makeRouter(editor: editor, popover: .quickFind)
        compose("zhong", in: editor)
        XCTAssertFalse(router.route(KeyPress(key: .return)))
        XCTAssertFalse(router.route(KeyPress(key: .down)))
        XCTAssertEqual(performed, [])
        XCTAssertEqual(typed, [])
    }

    func testMainMenuRoutesKeyEquivalentsThroughTheDispatcher() throws {
        let editor = NSTextView()
        let router = makeRouter(editor: editor)
        let menu = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: .init(languages: ["en"]))
            .buildMainMenu(appName: "Daybook", router: router)
        compose("ke", in: editor)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
            context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40
        ))
        XCTAssertFalse(menu.performKeyEquivalent(with: event), "the ⌘K menu item must not fire during composition")
        XCTAssertEqual(performed, [])

        editor.unmarkText()
        XCTAssertTrue(menu.performKeyEquivalent(with: event))
        XCTAssertEqual(performed, ["todo.complete"], "fired once, by the dispatcher, not again by NSMenu")
    }

    func testKeyPressFromEventRestoresUnshiftedPunctuation() throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .shift], timestamp: 0, windowNumber: 0,
            context: nil, characters: "}", charactersIgnoringModifiers: "}", isARepeat: false, keyCode: 30
        ))
        let press = try XCTUnwrap(KeyPress(event))
        XCTAssertEqual(press.chord, KeyChord(.character("]"), [.control, .shift]))
    }
}
