// N41：Siri 短语。每个动作都要有中文和英文两套，每句都带应用名（Siri 的要求）。
// AppShortcut 没有公开读短语的接口，这里用 Mirror 读它的 phrases（构造出来的值，不是私有 API 调用）。

import AppIntents
import ErrandIntents
import XCTest

@MainActor
final class AppShortcutTests: XCTestCase {
    /// Mirror 里的 `phrases`：[(格式串, 参数名集合)]。
    private func phrases(of shortcut: AppShortcut) throws -> [String] {
        let mirror = Mirror(reflecting: shortcut)
        guard let child = mirror.children.first(where: { $0.label == "phrases" }) else {
            throw XCTSkip("AppShortcut 的内部结构变了：没有 phrases")
        }
        return (child.value as? [(String, Set<String>)])?.map(\.0) ?? []
    }

    private func hasChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    @available(macOS 14.0, *)
    private func shortcuts() -> [AppShortcut] { ErrandAppShortcuts.appShortcuts }

    func testEveryShortcutHasChineseAndEnglishPhrases() throws {
        guard #available(macOS 14.0, *) else { throw XCTSkip("需要 macOS 14") }
        let all = shortcuts()
        XCTAssertGreaterThanOrEqual(all.count, 6)
        for shortcut in all {
            let phrases = try phrases(of: shortcut)
            XCTAssertFalse(phrases.isEmpty)
            XCTAssertTrue(phrases.contains { hasChinese($0) }, "缺中文短语：\(phrases)")
            XCTAssertTrue(phrases.contains { !hasChinese($0) }, "缺英文短语：\(phrases)")
        }
    }

    func testEveryPhraseNamesTheApp() throws {
        guard #available(macOS 14.0, *) else { throw XCTSkip("需要 macOS 14") }
        for shortcut in shortcuts() {
            for phrase in try phrases(of: shortcut) {
                XCTAssertTrue(phrase.contains("${applicationName}"), "短语要带应用名：\(phrase)")
            }
        }
    }

    func testTheListPhraseInterpolatesTheListParameter() throws {
        guard #available(macOS 14.0, *) else { throw XCTSkip("需要 macOS 14") }
        let open = shortcuts().first { (try? phrases(of: $0))?.contains { $0.contains("Show ") } == true }
        let phrases = try XCTUnwrap(open).map { try phrases(of: $0) } ?? []
        XCTAssertTrue(phrases.contains { $0.contains("${list}") }, "「显示某个清单」要把清单参数插进短语：\(phrases)")
    }

    func testShortcutPhrasesStayWithinSirisLimit() throws {
        guard #available(macOS 14.0, *) else { throw XCTSkip("需要 macOS 14") }
        for shortcut in shortcuts() {
            XCTAssertLessThanOrEqual(try phrases(of: shortcut).count, 10)
        }
    }
}
