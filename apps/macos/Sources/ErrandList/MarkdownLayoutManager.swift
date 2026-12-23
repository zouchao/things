// K1：备注里代码块（``` … ```）的底。Things（Markdown Guide 的 md-codefences-for-code.jpg）把整块画成一块浅灰圆角底：
// 包括开头、结尾的 ```，宽到文字区的右边。`.backgroundColor` 只画在字后面、每行一截，所以由排版器按
// `MarkdownStyler.codeBlockKey` 的范围自己画：块里所有行片段并成一个矩形，左右撑满文字容器。
// 行内 `code` 仍用 `.backgroundColor`（字后面）。

import AppKit

public final class MarkdownLayoutManager: NSLayoutManager {
    static let cornerRadius: CGFloat = 4
    /// 块里的字离底的左右边（段落缩进，MarkdownStyle.codeBlock）。
    static let blockInset: CGFloat = 6
    /// 深浅外观跟着切换（画的时候按当前外观取色）。
    static var blockColor: NSColor { Theme.markdownCode }

    /// 每个代码块的底在文字容器坐标里的矩形（第一个容器）。
    public func codeBlockRects() -> [NSRect] {
        guard let storage = textStorage, let container = textContainers.first else { return [] }
        var out: [NSRect] = []
        storage.enumerateAttribute(MarkdownStyler.codeBlockKey, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil, let rect = blockRect(range, in: container) else { return }
            out.append(rect)
        }
        return out
    }

    /// 这段字的所有行片段并起来，左右撑满容器。末尾是块的最后一个换行时，光标所在的空行也算（未闭合的块）。
    private func blockRect(_ range: NSRange, in container: NSTextContainer) -> NSRect? {
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var union = NSRect.null
        if glyphs.length > 0 {
            enumerateLineFragments(forGlyphRange: glyphs) { rect, _, c, _, _ in
                if c === container { union = union.union(rect) }
            }
        }
        if let storage = textStorage, range.upperBound == storage.length, storage.string.hasSuffix("\n"),
           !extraLineFragmentRect.isEmpty {
            union = union.union(extraLineFragmentRect)
        }
        guard !union.isNull else { return nil }
        return NSRect(x: 0, y: union.minY, width: container.size.width, height: union.height)
    }

    public override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if let storage = textStorage, let container = textContainers.first {
            let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            Self.blockColor.setFill()
            storage.enumerateAttribute(MarkdownStyler.codeBlockKey, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                // 只画和这次要画的字有交集的块；块整个算（圆角在块的两头，不在每一截上）
                guard value != nil, NSIntersectionRange(range, chars).length > 0 || range.location == chars.upperBound,
                      let rect = blockRect(range, in: container) else { return }
                NSBezierPath(roundedRect: rect.offsetBy(dx: origin.x, dy: origin.y), xRadius: Self.cornerRadius,
                             yRadius: Self.cornerRadius).fill()
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}
