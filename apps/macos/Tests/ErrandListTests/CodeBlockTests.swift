// K1：备注里的代码块（``` … ```）照 Things（Markdown Guide 的 md-codefences-for-code.jpg）画成一整块浅灰圆角底：
// 包括两行 ```，宽到文字区的右边，不是只在字后面；行内 `code` 还是字后面的底色。代码块的字在底里缩进一点。
// 卡片的高度照旧由同样的排版算出来（单元格高度 == 行高）。粘贴进代码块按原样（不转清单项）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class CodeBlockTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let style = MarkdownStyle(font: Theme.Font.meta, color: Theme.fg2)

    private func editor(_ text: String, width: CGFloat = 400) -> MarkdownNotesView {
        let notes = MarkdownNotesView()
        notes.frame = NSRect(x: 0, y: 0, width: width, height: 400)
        notes.textContainer?.lineFragmentPadding = 0
        notes.textContainer?.widthTracksTextView = true
        notes.textContainer?.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        notes.markdownStyle = style
        notes.setMarkdown(text)
        notes.layoutManager?.ensureLayout(for: notes.textContainer!)
        return notes
    }

    /// 某一行（字符范围）排出来的行片段。
    private func fragments(of range: NSRange, in notes: MarkdownNotesView) -> [NSRect] {
        let layout = notes.layoutManager!
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var out: [NSRect] = []
        layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in out.append(rect) }
        return out
    }

    func testTheWholeFenceIsOneRoundedBlockAsWideAsTheTextArea() throws {
        let text = "前面\n```\nlet a = 1\nlet b = 2\n```\n后面"
        let notes = editor(text)
        let layout = try XCTUnwrap(notes.layoutManager as? MarkdownLayoutManager, "the notes draw their own code blocks")
        let blocks = layout.codeBlockRects()
        XCTAssertEqual(blocks.count, 1, "one background for the whole fence, not one per line")
        let block = try XCTUnwrap(blocks.first)
        let width = try XCTUnwrap(notes.textContainer).size.width
        XCTAssertEqual(block.minX, 0, accuracy: 0.5, "from the left edge of the text area")
        XCTAssertEqual(block.width, width, accuracy: 0.5, "to the right edge, not just behind the glyphs")
        let ns = text as NSString
        for line in ["```", "let a = 1", "let b = 2"] + ["```"] {
            let range = line == "```" ? ns.range(of: "```") : ns.range(of: line)
            for f in fragments(of: range, in: notes) {
                XCTAssertLessThanOrEqual(block.minY, f.minY + 0.5, "\(line) is inside the block")
                XCTAssertGreaterThanOrEqual(block.maxY, f.maxY - 0.5, "\(line) is inside the block")
            }
        }
        let closing = ns.range(of: "```", options: .backwards)
        XCTAssertGreaterThanOrEqual(block.maxY, try XCTUnwrap(fragments(of: closing, in: notes).last).maxY - 0.5,
                                    "the closing fence too")
        for outside in ["前面", "后面"] {
            let f = try XCTUnwrap(fragments(of: ns.range(of: outside), in: notes).first)
            XCTAssertFalse(block.insetBy(dx: 0, dy: 0.5).intersects(f), "\(outside) is outside the block")
        }
        XCTAssertEqual(MarkdownLayoutManager.cornerRadius, 4)
    }

    func testFenceLinesHaveNoGlyphBackgroundButInlineCodeKeepsIt() throws {
        let text = "看 `码` 这里\n```\n代码\n```"
        let s = MarkdownStyler.attributed(text, style: style)
        let ns = text as NSString
        XCTAssertNotNil(s.attribute(.backgroundColor, at: ns.range(of: "码").location, effectiveRange: nil),
                        "inline code keeps the per-glyph background")
        XCTAssertNil(s.attribute(.backgroundColor, at: ns.range(of: "代码").location, effectiveRange: nil),
                     "the block draws its own background")
        XCTAssertNotNil(s.attribute(MarkdownStyler.codeBlockKey, at: ns.range(of: "代码").location, effectiveRange: nil))
        // 一整块：从开头的 ``` 到结尾的 ```，中间的换行也算，一个连续的范围。
        var block = NSRange()
        _ = s.attribute(MarkdownStyler.codeBlockKey, at: ns.range(of: "```").location, longestEffectiveRange: &block,
                        in: NSRange(location: 0, length: ns.length))
        XCTAssertEqual(ns.substring(with: block), "```\n代码\n```")
        // 字在底里缩进一点（Things），左右都留空。
        let p = try XCTUnwrap(s.attribute(.paragraphStyle, at: ns.range(of: "代码").location, effectiveRange: nil)
            as? NSParagraphStyle)
        XCTAssertGreaterThan(p.firstLineHeadIndent, 0)
        XCTAssertEqual(p.headIndent, p.firstLineHeadIndent)
        XCTAssertLessThan(p.tailIndent, 0)
    }

    func testTwoFencesAreTwoBlocksAndAnUnclosedOneRunsToTheEnd() throws {
        let notes = editor("```\n一\n```\n中间\n```\n二")
        let blocks = try XCTUnwrap(notes.layoutManager as? MarkdownLayoutManager).codeBlockRects()
        XCTAssertEqual(blocks.count, 2)
        XCTAssertLessThan(blocks[0].maxY, blocks[1].minY, "the text in between has no background")
    }

    func testBothThemesUseTheCodeToken() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            var colour = NSColor.clear
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                colour = MarkdownLayoutManager.blockColor.usingColorSpace(.sRGB)!
            }
            var expected = NSColor.clear
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                expected = Theme.markdownCode.usingColorSpace(.sRGB)!
            }
            XCTAssertEqual(colour, expected, "\(name.rawValue)")
        }
    }

    func testMeasuredHeightIsTheEditorsLaidOutHeight() throws {
        let text = "```\n一行很长很长的代码 let a = 1 + 2 + 3 + 4 + 5 + 6 + 7 + 8 + 9 + 10 + 11 + 12\n```"
        let notes = editor(text, width: 220)
        let used = ceil(notes.layoutManager!.usedRect(for: notes.textContainer!).height + MarkdownStyle.lineSpacing)
        XCTAssertEqual(MarkdownNotesView.height(of: text, width: 220, style: style), used, accuracy: 0.5,
                       "the card's row height comes from the same layout")
    }

    // MARK: 粘贴

    func testPastingIntoAFenceKeepsTheTextAsIs() throws {
        let notes = editor("```\n\n```\n")
        let board = NSPasteboard(name: .init("errand.test.\(UUID())"))
        notes.pasteboard = board
        var askedToConvert = false
        notes.onPaste = { _ in askedToConvert = true; return true }
        notes.isAutomaticQuoteSubstitutionEnabled = true
        notes.isAutomaticDashSubstitutionEnabled = true
        notes.setSelectedRange(NSRange(location: 4, length: 0))
        notes.didChangeSelection()
        board.clearContents()
        board.setString("- 'a' -- b\n- \"c\"", forType: .string)
        notes.paste(nil)
        XCTAssertFalse(askedToConvert, "a list pasted into code is code, not checklist items")
        XCTAssertEqual(notes.string, "```\n- 'a' -- b\n- \"c\"\n```\n", "dumb quotes and dashes stay")
    }

    func testPastingAListOutsideCodeStillOffersTheChecklist() throws {
        let notes = editor("正文")
        let board = NSPasteboard(name: .init("errand.test.\(UUID())"))
        notes.pasteboard = board
        var offered: String?
        notes.onPaste = { offered = $0; return true }
        notes.setSelectedRange(NSRange(location: 2, length: 0))
        board.clearContents()
        board.setString("- a\n- b", forType: .string)
        notes.paste(nil)
        XCTAssertEqual(offered, "- a\n- b")
        XCTAssertEqual(notes.string, "正文")
    }
}
