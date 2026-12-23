// J2（T30）：备注里的列表和 Markdown 快捷键（Things 的「Writing Notes」「Markdown Guide」）。纯函数：
// 输入全文和选区，返回一次替换（范围、新文字、之后的选区），编辑器照着改，撤销是一步。

import DaybookCommands
import Foundation
import XCTest
@testable import DaybookList

final class MarkdownEditingTests: XCTestCase {
    /// 应用一次编辑，返回新文字和光标（`|` 标光标，`[…]` 标选区）。
    private func run(_ marked: String, _ edit: (String, NSRange) -> MarkdownEdit?) -> String? {
        let (text, selection) = parse(marked)
        guard let e = edit(text, selection) else { return nil }
        let out = (text as NSString).replacingCharacters(in: e.range, with: e.replacement)
        return render(out, e.selection)
    }

    private func parse(_ marked: String) -> (String, NSRange) {
        var s = marked as NSString
        if s.range(of: "[").location != NSNotFound, marked.contains("]") && !marked.contains("|") {
            let a = s.range(of: "[").location
            s = s.replacingCharacters(in: NSRange(location: a, length: 1), with: "") as NSString
            let b = s.range(of: "]", options: .backwards).location
            s = s.replacingCharacters(in: NSRange(location: b, length: 1), with: "") as NSString
            return (s as String, NSRange(location: a, length: b - a))
        }
        let at = s.range(of: "|").location
        return (s.replacingCharacters(in: NSRange(location: at, length: 1), with: ""), NSRange(location: at, length: 0))
    }

    private func render(_ text: String, _ selection: NSRange) -> String {
        let s = text as NSString
        if selection.length == 0 { return s.replacingCharacters(in: selection, with: "|") }
        let closed = s.replacingCharacters(in: NSRange(location: selection.upperBound, length: 0), with: "]") as NSString
        return closed.replacingCharacters(in: NSRange(location: selection.location, length: 0), with: "[")
    }

    private func newline(_ marked: String) -> String? { run(marked, MarkdownEditing.newline) }
    private func action(_ a: MarkdownAction, _ marked: String) -> String? {
        run(marked) { MarkdownEditing.apply(a, to: $0, selection: $1) }
    }

    // MARK: 列表

    func testReturnContinuesBulletsWithTheSameMarkerAndIndent() {
        XCTAssertEqual(newline("- 牛奶|"), "- 牛奶\n- |")
        XCTAssertEqual(newline("* 牛奶|"), "* 牛奶\n* |")
        XCTAssertEqual(newline("+ 牛奶|"), "+ 牛奶\n+ |")
        XCTAssertEqual(newline("• 牛奶|"), "• 牛奶\n• |")
        XCTAssertEqual(newline("  - 鸡蛋|"), "  - 鸡蛋\n  - |")
        XCTAssertEqual(newline("> 引用|"), "> 引用\n> |")
    }

    func testReturnNumbersTheNextItemAndUnchecksTheNextTask() {
        XCTAssertEqual(newline("1. 一|"), "1. 一\n2. |")
        XCTAssertEqual(newline("9) 九|"), "9) 九\n10) |")
        XCTAssertEqual(newline("- [x] 做完|"), "- [x] 做完\n- [ ] |")
        XCTAssertEqual(newline("- [ ] 订票|"), "- [ ] 订票\n- [ ] |")
    }

    func testReturnInTheMiddleSplitsTheItem() {
        XCTAssertEqual(newline("- 牛|奶"), "- 牛\n- |奶")
    }

    func testReturnOnAnEmptyItemEndsTheList() {
        XCTAssertEqual(newline("- 牛奶\n- |"), "- 牛奶\n|")
        XCTAssertEqual(newline("- 牛奶\n  - |"), "- 牛奶\n- |", "an empty nested item outdents first")
        XCTAssertEqual(newline("1. 一\n2. |"), "1. 一\n|")
        XCTAssertEqual(newline("- [ ] |"), "|")
    }

    func testReturnOnPlainTextOrInCodeIsAPlainNewline() {
        XCTAssertNil(newline("普通|"))
        XCTAssertNil(newline("```\n- 不是列表|\n```"), "no list continuation inside a fence")
        XCTAssertNil(newline("-没有空格|"))
    }

    func testIndentAndOutdentByTwoSpaces() {
        XCTAssertEqual(action(.indent, "- 一|"), "  - 一|")
        XCTAssertEqual(action(.indent, "[- 一\n- 二]"), "[  - 一\n  - 二]")
        XCTAssertEqual(action(.outdent, "    - 一|"), "  - 一|")
        XCTAssertEqual(action(.outdent, " - 一|"), "- 一|")
        XCTAssertNil(action(.outdent, "- 一|"), "nothing to outdent")
    }

    func testSpaceInFrontOfTheBulletIndents() {
        XCTAssertEqual(run("|- 一", MarkdownEditing.space), "  |- 一")
        XCTAssertEqual(run("  |1. 一", MarkdownEditing.space), "    |1. 一")
        XCTAssertNil(run("- |一", MarkdownEditing.space), "after the bullet it is a normal space")
        XCTAssertNil(run("|普通", MarkdownEditing.space))
    }

    // MARK: 行级样式

    func testHeadingsReplaceOrToggleTheLevel() {
        XCTAssertEqual(action(.heading(1), "行|程"), "# 行|程")
        XCTAssertEqual(action(.heading(2), "# 行程|"), "## 行程|")
        XCTAssertEqual(action(.heading(2), "## 行程|"), "行程|", "same level again removes it")
        XCTAssertEqual(action(.heading(6), "|x"), "###### |x")
    }

    func testQuoteAndListsConvertEverySelectedLine() {
        XCTAssertEqual(action(.quote, "[一\n二]"), "[> 一\n> 二]")
        XCTAssertEqual(action(.quote, "[> 一\n> 二]"), "[一\n二]")
        XCTAssertEqual(action(.bulletList, "[一\n二]"), "[- 一\n- 二]")
        XCTAssertEqual(action(.bulletList, "[- 一\n- 二]"), "[一\n二]")
        XCTAssertEqual(action(.numberedList, "[一\n- 二]"), "[1. 一\n2. 二]")
        XCTAssertEqual(action(.taskList, "[一\n- 二]"), "[- [ ] 一\n- [ ] 二]")
    }

    func testCompleteAndCancelTasks() {
        XCTAssertEqual(action(.completeTask, "- [ ] 订|票"), "- [x] 订|票")
        XCTAssertEqual(action(.completeTask, "- [x] 订|票"), "- [ ] 订|票")
        XCTAssertEqual(action(.cancelTask, "- [ ] 订|票"), "- [~] 订|票")
        XCTAssertEqual(action(.cancelTask, "- [~] 订|票"), "- [ ] 订|票")
        XCTAssertEqual(action(.completeTask, "订|票"), "- [x] 订|票", "a plain line becomes a done task")
    }

    // MARK: 行内样式

    func testInlineStylesWrapTheSelectionAndToggleOff() {
        XCTAssertEqual(action(.bold, "买 [牛奶] 吧"), "买 **[牛奶]** 吧")
        XCTAssertEqual(action(.bold, "买 **[牛奶]** 吧"), "买 [牛奶] 吧")
        XCTAssertEqual(action(.italic, "[斜]"), "*[斜]*")
        XCTAssertEqual(action(.highlight, "[亮]"), "::[亮]::")
        XCTAssertEqual(action(.strike, "[划]"), "~~[划]~~")
        XCTAssertEqual(action(.code, "[x]"), "`[x]`")
    }

    func testInlineStylesWithNoSelectionInsertAPairAroundTheCaret() {
        XCTAssertEqual(action(.bold, "a |b"), "a **|**b")
        XCTAssertEqual(action(.highlight, "|"), "::|::")
    }

    func testCodeBlockFencesTheSelectedLines() {
        XCTAssertEqual(action(.codeBlock, "[let a = 1]"), "```\n[let a = 1]\n```")
        XCTAssertEqual(action(.codeBlock, "|"), "```\n|\n```")
    }

    func testLinkWrapsTextOrAURL() {
        XCTAssertEqual(action(.link, "看 [地图] 吧"), "看 [地图](|) 吧")
        XCTAssertEqual(action(.link, "[https://a.example]"), "[|](https://a.example)")
        XCTAssertEqual(action(.link, "|"), "[|]()")
    }

    func testEveryActionHasAThingsShortcutAndAName() {
        let chords = MarkdownAction.allCases.map(\.chord)
        XCTAssertEqual(Set(chords).count, chords.count, "no chord twice")
        XCTAssertEqual(MarkdownAction.allCases.count, 21)
        XCTAssertEqual(MarkdownAction.bold.chord.display, "⌘B")
        XCTAssertEqual(MarkdownAction.heading(3).chord.display, "⌃⌘3")
        XCTAssertEqual(MarkdownAction.highlight.chord.display, "⇧⌘U")
        XCTAssertEqual(MarkdownAction.strike.chord.display, "⌥⌘U")
        XCTAssertEqual(MarkdownAction.quote.chord.display, "⌘'")
        XCTAssertEqual(MarkdownAction.taskList.chord.display, "⌃⌘L")
        XCTAssertEqual(MarkdownAction.completeTask.chord.display, "⌘K")
        XCTAssertEqual(MarkdownAction.cancelTask.chord.display, "⌥⌘K")
        XCTAssertEqual(MarkdownAction.link.chord.display, "⇧⌘K")
        XCTAssertEqual(MarkdownAction.codeBlock.chord.display, "⌥⇧⌘J")
        XCTAssertEqual(MarkdownAction.indent.chord.display, "⌘]")
        XCTAssertEqual(MarkdownAction.outdent.chord.display, "⌘[")
        for a in MarkdownAction.allCases { XCTAssertEqual(MarkdownAction(id: a.id), a) }
    }
}
