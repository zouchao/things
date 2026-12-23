// J2（T30）：备注边写边渲染 Markdown（Things 的 Markdown Guide）。语法字符一直留着（不隐藏），只按语法设文字属性；
// 存的还是纯文本。这里测纯函数：每种语法认出来的范围（UTF-16，和 NSTextStorage 一致），以及排出来的属性。

import AppKit
import XCTest
@testable import DaybookList

final class MarkdownStylerTests: XCTestCase {
    /// 某种样式认出来的原文片段（按出现顺序）。
    private func texts(_ text: String, _ kind: MarkdownStyler.Kind) -> [String] {
        let ns = text as NSString
        return MarkdownStyler.runs(in: text).filter { $0.kind == kind }.map { ns.substring(with: $0.range) }
    }

    func testHeadingsOneToSixNeedTheSpaceAndKeepTheirHashes() {
        let text = "# 一\n## 二\n### 三\n###### 六\n####### 七\n#没有空格"
        XCTAssertEqual(texts(text, .heading(1)), ["# 一"])
        XCTAssertEqual(texts(text, .heading(2)), ["## 二"])
        XCTAssertEqual(texts(text, .heading(3)), ["### 三"])
        XCTAssertEqual(texts(text, .heading(6)), ["###### 六"])
        XCTAssertEqual(texts(text, .syntax).prefix(4), ["# ", "## ", "### ", "###### "], "the hashes are syntax (dimmed), still there")
        XCTAssertTrue(texts(text, .heading(7)).isEmpty, "seven hashes is not a heading")
    }

    func testInlineEmphasisWithBothMarkers() {
        let text = "要 **粗** 和 __也粗__，*斜* 和 _也斜_，::高亮:: 与 ~~删掉~~"
        XCTAssertEqual(texts(text, .bold), ["**粗**", "__也粗__"])
        XCTAssertEqual(texts(text, .italic), ["*斜*", "_也斜_"])
        XCTAssertEqual(texts(text, .highlight), ["::高亮::"])
        XCTAssertEqual(texts(text, .strike), ["~~删掉~~"])
        XCTAssertEqual(texts(text, .syntax), ["**", "**", "__", "__", "*", "*", "_", "_", "::", "::", "~~", "~~"])
    }

    func testRangesAreUTF16LikeTheTextStorage() {
        let text = "😀 **加粗** 👍"
        let run = try? XCTUnwrap(MarkdownStyler.runs(in: text).first { $0.kind == .bold })
        XCTAssertEqual(run?.range, NSRange(location: 3, length: 6), "emoji is two UTF-16 units")
    }

    func testSnakeCaseAndLoneStarsAreNotEmphasis() {
        XCTAssertTrue(texts("file_name_here 和 2 * 3 * 4", .italic).isEmpty)
        XCTAssertTrue(texts("**没关上", .bold).isEmpty)
    }

    func testEmphasisNextToChineseCharacters() {
        XCTAssertEqual(texts("出发，**别忘了**护照", .bold), ["**别忘了**"])
        XCTAssertEqual(texts("记得_带伞_哦", .italic), ["_带伞_"])
    }

    func testQuoteListsAndTasks() {
        let text = "> 引用\n- 一\n* 二\n+ 三\n• 四\n  1. 编号\n- [ ] 待办\n- [x] 做完\n- [~] 取消"
        XCTAssertEqual(texts(text, .quote), ["> 引用"])
        XCTAssertEqual(texts(text, .listMarker), ["- ", "* ", "+ ", "• ", "1. ", "- [ ] ", "- [x] ", "- [~] "])
        XCTAssertEqual(texts(text, .taskDone), ["做完"])
        XCTAssertEqual(texts(text, .taskCanceled), ["取消"])
    }

    func testInlineCodeAndFencesProtectTheirContent() {
        let text = "用 `**不粗**` 吧\n```swift\nlet a = **b**\n```\n**粗**"
        XCTAssertEqual(texts(text, .code), ["`**不粗**`"])
        XCTAssertEqual(texts(text, .codeBlock), ["```swift", "let a = **b**", "```"])
        XCTAssertEqual(texts(text, .bold), ["**粗**"], "nothing is styled inside code")
        XCTAssertTrue(MarkdownStyler.isInCode(text, at: (text as NSString).range(of: "let").location))
        XCTAssertTrue(MarkdownStyler.isInCode(text, at: (text as NSString).range(of: "不粗").location))
        XCTAssertFalse(MarkdownStyler.isInCode(text, at: (text as NSString).range(of: "吧").location))
    }

    func testAnUnclosedFenceRunsToTheEnd() {
        XCTAssertEqual(texts("```\n还没关\n**x**", .codeBlock), ["```", "还没关", "**x**"])
    }

    func testLinksAndRules() {
        let text = "看 [地图](https://maps.example/rome) 吧\n---\n***\n- - 不是"
        let run = MarkdownStyler.runs(in: text).first { if case .link = $0.kind { true } else { false } }
        XCTAssertEqual(run?.kind, .link("https://maps.example/rome"))
        XCTAssertEqual(run.map { (text as NSString).substring(with: $0.range) }, "[地图](https://maps.example/rome)")
        XCTAssertEqual(texts(text, .rule), ["---", "***"])
    }

    // MARK: 属性

    private let style = MarkdownStyle(font: .systemFont(ofSize: 12), color: .textColor)

    private func traits(_ s: NSAttributedString, at text: String) -> NSFontDescriptor.SymbolicTraits {
        let at = (s.string as NSString).range(of: text).location
        return ((s.attribute(.font, at: at, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits) ?? []
    }

    func testStyledTextKeepsTheExactPlainString() {
        let text = "# 行程\n- [ ] **订机票** _早点_\n> 引用 ::重要:: ~~旧~~ `code` [x](y.com)\n---"
        let s = MarkdownStyler.attributed(text, style: style)
        XCTAssertEqual(s.string, text, "styling never edits the text")
    }

    func testFontsColoursAndDecorations() throws {
        let text = "# 大标题\n正文 **粗** *斜* ***都有*** ::亮:: ~~划~~ `码`\n- [x] 完成了\n[链](https://a.example)"
        let s = MarkdownStyler.attributed(text, style: style)
        let ns = text as NSString
        let heading = try XCTUnwrap(s.attribute(.font, at: ns.range(of: "大标题").location, effectiveRange: nil) as? NSFont)
        XCTAssertGreaterThan(heading.pointSize, 12, "# is bigger")
        XCTAssertTrue(heading.fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertTrue(traits(s, at: "粗").contains(.bold))
        XCTAssertTrue(traits(s, at: "斜").contains(.italic))
        XCTAssertTrue(traits(s, at: "都有").contains([.bold, .italic]), "*** is bold and italic")
        XCTAssertFalse(traits(s, at: "正文").contains(.bold))
        XCTAssertNotNil(s.attribute(.backgroundColor, at: ns.range(of: "亮").location, effectiveRange: nil))
        XCTAssertEqual(s.attribute(.strikethroughStyle, at: ns.range(of: "划").location, effectiveRange: nil) as? Int,
                       NSUnderlineStyle.single.rawValue)
        XCTAssertTrue(traits(s, at: "码").contains(.monoSpace))
        XCTAssertEqual(s.attribute(.strikethroughStyle, at: ns.range(of: "完成了").location, effectiveRange: nil) as? Int,
                       NSUnderlineStyle.single.rawValue, "a done task is struck through")
        XCTAssertEqual((s.attribute(.link, at: ns.range(of: "链").location, effectiveRange: nil) as? URL)?.absoluteString,
                       "https://a.example")
        let hashColour = s.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        XCTAssertEqual(hashColour, Theme.markdownSyntax, "syntax characters are dimmed, not hidden")
        XCTAssertEqual(s.attribute(.foregroundColor, at: ns.range(of: "正文").location, effectiveRange: nil) as? NSColor, .textColor)
    }

    func testBareLinksAreStillDetected() {
        let text = "看 https://example.com/a 或写信 a@b.example"
        let s = MarkdownStyler.attributed(text, style: style)
        let ns = text as NSString
        XCTAssertEqual((s.attribute(.link, at: ns.range(of: "example.com").location, effectiveRange: nil) as? URL)?.absoluteString,
                       "https://example.com/a")
        XCTAssertEqual((s.attribute(.link, at: ns.range(of: "a@b").location, effectiveRange: nil) as? URL)?.absoluteString,
                       "mailto:a@b.example")
    }

    func testListLinesHangTheirWrappedTextAfterTheMarker() throws {
        let s = MarkdownStyler.attributed("- 一行很长的列表项", style: style)
        let para = try XCTUnwrap(s.attribute(.paragraphStyle, at: 3, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertGreaterThan(para.headIndent, 0, "wrapped lines line up with the text after the bullet")
    }
}
