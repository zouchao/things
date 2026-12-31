// 只占一行的带属性文字（N74）：放不下时末尾省略号，照 Things。

import AppKit

extension NSAttributedString {
    /// 标签设的 lineBreakMode 只管普通文字：文字带着自己的属性、却没有段落样式时，标签照默认的样式折行，
    /// 第二行画到下一行上。所以给标签带属性的文字都要经过这里，换行方式写在文字的段落样式里。
    /// 段落分隔符挡不住（每段另起一行），逐个换成空格；长度不变，高亮的位置还对得上。
    public var singleLine: NSAttributedString {
        let text = NSMutableAttributedString(attributedString: self)
        for (i, unit) in string.utf16.enumerated() where Self.lineBreaks.contains(unit) {
            text.replaceCharacters(in: NSRange(location: i, length: 1), with: " ")
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        return text
    }

    /// LF、VT、FF、CR、NEL、行分隔符、段落分隔符。
    private static let lineBreaks: Set<UInt16> = [0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029]
}
