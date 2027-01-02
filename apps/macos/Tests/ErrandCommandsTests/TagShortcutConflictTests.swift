// 设标签快捷键时的冲突检测（N77）：期望值在 core/fixtures/keymap/tag_shortcut_conflicts.json，
// Windows 的 TagShortcutConflictTests.cs 跑同一份。

import XCTest
@testable import ErrandCommands

@MainActor
final class TagShortcutConflictTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Tag: Decodable { let id: String; let shortcut: String? }
        struct Standard: Decodable { let input: String; let mac: [String] }
        struct Binding: Decodable { let command: String; let combination: String; let key: String; let shift: Bool; let global: Bool? }
        struct Case: Decodable { let input: String; let expected: [String] }
        struct Rule: Decodable { let bindings: [Binding]; let cases: [Case] }
        let editing: String
        let tags: [Tag]
        let standard: [Standard]
        let rule: Rule
    }

    private let dispatcher = KeyDispatcher(catalog: .shared, keymap: .standard)
    /// 能当快捷键的可打印 ASCII（空格不行）。
    private let printable = (0x21...0x7E).map { String(UnicodeScalar($0)!) }

    private func fixture() throws -> Fixture {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let url = root.appendingPathComponent("core/fixtures/keymap/tag_shortcut_conflicts.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    private func conflicts(_ input: String, _ f: Fixture, _ dispatcher: KeyDispatcher) -> [String] {
        describe(dispatcher.tagShortcutConflicts(input, for: f.editing, tags: f.tags.map { (id: $0.id, shortcut: $0.shortcut) }))
    }

    private func describe(_ conflicts: [TagShortcutConflict]) -> [String] {
        conflicts.map {
            switch $0 {
            case .command(let id, let combination, _): "\(combination.rawValue) \(id)"
            case .tag(let id): "tag \(id)"
            }
        }
    }

    func testTheSharedCasesUnderTheMacKeymap() throws {
        let f = try fixture()
        for c in f.standard { XCTAssertEqual(conflicts(c.input, f, dispatcher), c.mac, "「\(c.input)」") }
    }

    /// 同样的绑定、同样的输入，两端的结果逐条相同（C# 那边跑同一段）。
    func testTheSharedRuleCases() throws {
        let f = try fixture()
        let bindings = try f.rule.bindings.map { b in
            var modifiers = try XCTUnwrap(TagShortcutCombination(rawValue: b.combination)).modifiers
            if b.shift { modifiers.insert(.shift) }
            return KeyBinding(b.command, KeyChord(.character(b.key), modifiers), isGlobal: b.global ?? false)
        }
        let rule = KeyDispatcher(catalog: .shared, keymap: MacKeymap(bindings: bindings))
        for c in f.rule.cases { XCTAssertEqual(conflicts(c.input, f, rule), c.expected, "「\(c.input)」") }
    }

    /// Mac 的冲突一个不多一个不少：都是 ⌃ 的日期微调，⌃⌥ 没有被任何命令占用。
    func testTheWholeMacConflictSet() {
        var found: [String: [String]] = [:]
        for c in printable {
            let hits = dispatcher.tagShortcutConflicts(c, for: "t", tags: [])
            if !hits.isEmpty { found[c] = describe(hits) }
        }
        XCTAssertEqual(found, [
            "]": ["toggle when.next_day"], "[": ["toggle when.prev_day"],
            "}": ["toggle when.next_week"], "{": ["toggle when.prev_week"],
            ".": ["toggle deadline.next_day"], ",": ["toggle deadline.prev_day"],
            ">": ["toggle deadline.next_week"], "<": ["toggle deadline.prev_week"],
        ])
    }

    /// 提示里写的是真要按的键。
    func testTheChordIsTheOneTheUserPresses() {
        func chord(_ c: String) -> String? {
            guard case .command(_, _, let chord)? = dispatcher.tagShortcutConflicts(c, for: "t", tags: []).first else { return nil }
            return chord.display
        }
        XCTAssertEqual(chord("]"), "⌃]")
        XCTAssertEqual(chord("}"), "⌃⇧]")
    }

    /// 检测和真的路由器一致：报冲突的组合到不了标签处理，没报的都到得了。
    func testItAgreesWithTheRouter() {
        for c in printable {
            let hits = dispatcher.tagShortcutConflicts(c, for: "t", tags: [])
            for combination in TagShortcutCombination.allCases {
                var reached = false
                let router = CommandRouter(dispatcher: dispatcher, context: { FocusContext(view: .anytime, selectionCount: 1) },
                                           perform: { _ in }, typeTravel: { _ in })
                router.responder = { nil }
                router.unclaimed = { _ in reached = true; return true }
                router.route(KeyPress(key: combination.chord(for: c).key, modifiers: combination.chord(for: c).modifiers))
                let reported = hits.contains { if case .command(_, combination, _) = $0 { true } else { false } }
                XCTAssertEqual(reached, !reported, "\(combination) \(c)")
            }
        }
    }
}
