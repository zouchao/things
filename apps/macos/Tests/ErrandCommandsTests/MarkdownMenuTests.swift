// J2（T30）：编辑 ▸ 在文本中查找 / Markdown 子菜单，以及备注有焦点时 Markdown 键先归备注（Things 一样）。
// 这些键和命令目录里的列表命令有重叠（⌘K 完成、⌥⌘K 取消、⌘'…）：只在备注有焦点时让给备注。

import AppKit
import XCTest
@testable import DaybookCommands

@MainActor
final class MarkdownMenuTests: XCTestCase {
    private final class Editor: NSTextView, TextShortcutHandling {
        var handled: [KeyChord] = []
        func performTextShortcut(_ chord: KeyChord) -> Bool {
            guard MarkdownAction(chord: chord) != nil else { return false }
            handled.append(chord)
            return true
        }
    }

    private func items(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) }
    }

    func testEditMenuHasFindInTextAndTheMarkdownSubmenuWithThingsKeys() throws {
        let zh = Localizer(languages: ["zh-Hans"])
        let menu = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: zh).buildMainMenu(appName: "Daybook")
        let edit = try XCTUnwrap(menu.items.first { $0.title == zh["menu.edit"] }?.submenu)
        let markdown = try XCTUnwrap(edit.items.first { $0.identifier?.rawValue == "menu.markdown" }?.submenu)
        let all = markdown.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(all.map { $0.identifier?.rawValue }, MarkdownAction.allCases.map(\.resourceKey))
        for (item, action) in zip(all, MarkdownAction.allCases) {
            XCTAssertEqual(item.keyEquivalent, action.chord.menuKeyEquivalent, action.id)
            XCTAssertEqual(item.keyEquivalentModifierMask, action.chord.menuModifierMask, action.id)
            XCTAssertNil(item.target, "sent to the first responder (the note)")
            XCTAssertNotEqual(item.title, action.resourceKey, "\(action.id) is translated")
        }
        let find = try XCTUnwrap(edit.items.first { $0.identifier?.rawValue == "menu.find_in_text" })
        XCTAssertEqual(find.keyEquivalent, "f")
        XCTAssertEqual(find.keyEquivalentModifierMask, [.shift, .command])
        XCTAssertEqual(find.tag, NSTextFinder.Action.showFindInterface.rawValue)
        let replace = try XCTUnwrap(edit.items.first { $0.identifier?.rawValue == "menu.find_replace_in_text" })
        XCTAssertTrue(replace.isAlternate, "⌥ turns Find in Text into Find and Replace")
        XCTAssertEqual(replace.tag, NSTextFinder.Action.showReplaceInterface.rawValue)
        // 菜单里的命令键位和 Markdown 键位不能是同一个菜单键（会在没有焦点时抢键）：只有在备注里才让。
        let commandKeys = Set(items(menu).filter { $0.action == #selector(CommandRouter.performMenuCommand(_:)) }
            .map { "\($0.keyEquivalentModifierMask.rawValue)/\($0.keyEquivalent)" })
        XCTAssertTrue(commandKeys.contains("\(NSEvent.ModifierFlags.command.rawValue)/k"), "⌘K still completes outside notes")
    }

    func testMarkdownKeysGoToTheFocusedNoteFirstAndNotWhileComposing() throws {
        var performed: [String] = []
        var composing = false
        let editor = Editor()
        let router = CommandRouter(
            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
            context: { FocusContext(view: .inbox, selectionCount: 1, listFocused: true, isTextEditing: true, isComposing: composing) },
            perform: { performed.append($0) }, typeTravel: { _ in })
        router.responder = { editor }
        XCTAssertTrue(router.route(KeyPress(key: .character("k"), modifiers: .command)))
        XCTAssertEqual(editor.handled, [KeyChord(.character("k"), .command)])
        XCTAssertEqual(performed, [], "⌘K in a note is not todo.complete")
        composing = true
        XCTAssertFalse(router.route(KeyPress(key: .character("b"), modifiers: .command)), "while composing the key is the IME's")
        XCTAssertEqual(editor.handled.count, 1)
        composing = false
        router.responder = { NSTextView() }
        XCTAssertTrue(router.route(KeyPress(key: .character("k"), modifiers: .command)))
        XCTAssertEqual(performed, ["todo.complete"], "outside a note (the card title) ⌘K completes the to-do, as before")
    }
}
