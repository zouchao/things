// ⌃ + 标签快捷键（ui-design §7 标签分组）：标签的快捷键是用户自己定的，不在键位表里。
// 路由器没认领的 ⌃ 组合交给 `unclaimed`，由应用层按标签查；组字和文本编辑期间不交出去。

import AppKit
import XCTest
@testable import DaybookCommands

@MainActor
final class TagShortcutRoutingTests: XCTestCase {
    private func router(text: Bool = false, composing: Bool = false, claim: Bool = true,
                        seen: @escaping (KeyPress) -> Void) -> CommandRouter {
        let r = CommandRouter(
            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
            context: { FocusContext(view: .anytime, selectionCount: 1, isTextEditing: text, isComposing: composing) },
            perform: { _ in }, typeTravel: { _ in })
        r.unclaimed = { press in seen(press); return claim }
        return r
    }

    func testUnclaimedControlChordGoesToTheTagShortcutHandler() {
        var seen: [KeyPress] = []
        let r = router { seen.append($0) }
        XCTAssertTrue(r.route(KeyPress(key: .character("j"), modifiers: .control)))
        XCTAssertTrue(r.route(KeyPress(key: .character("j"), modifiers: [.control, .option])))
        XCTAssertEqual(seen.map(\.modifiers), [.control, [.control, .option]])
    }

    func testBoundChordsAndPlainKeysNeverReachIt() {
        var seen: [KeyPress] = []
        let r = router { seen.append($0) }
        r.route(KeyPress(key: .character("]"), modifiers: .control)) // when.next_day
        r.route(KeyPress(key: .character("k"), modifiers: .command))
        r.route(KeyPress(key: .character("j")))
        XCTAssertTrue(seen.isEmpty)
    }

    func testNotWhileComposingOrEditingText() {
        var seen: [KeyPress] = []
        router(text: true) { seen.append($0) }.route(KeyPress(key: .character("j"), modifiers: .control))
        router(composing: true) { seen.append($0) }.route(KeyPress(key: .character("j"), modifiers: .control))
        XCTAssertTrue(seen.isEmpty)
    }

    func testANoMatchFallsThrough() {
        let r = router(claim: false) { _ in }
        XCTAssertFalse(r.route(KeyPress(key: .character("q"), modifiers: .control)))
    }
}
