// 备注的 Markdown 渲染（J2、T30，Things 的 Markdown Guide）：边写边渲染，语法字符一直显示（变淡，不隐藏），
// 只设文字属性，绝不改字。存的仍是纯文本，搜索、导出、同步都按原文。
//
// 为什么不用核心里的 pulldown-cmark（design.md §4.11 的设想）：Things 的规则是"按行"的、宽松的
// （没有空行也能开列表、`::高亮::`、`- [~]`、未闭合的代码块一直到末尾），和 CommonMark 的块结构不一样；
// 每敲一个字都要跨 FFI 解析整条备注、再把字节偏移换回 UTF-16，也划不来。这里逐行扫，范围直接是
// NSString 的 UTF-16 范围（和 NSTextStorage 一致），纯函数、可测。Windows 端以后要同样的规则时，再把这张规则表移进核心。

import AppKit

public enum MarkdownStyler {
    public enum Kind: Hashable, Sendable {
        case heading(Int)
        case bold, italic, boldItalic, highlight, strike
        case quote, listMarker, taskDone, taskCanceled
        case code, codeBlock, rule
        case link(String)
        /// 语法字符（`#`、`**`、`::`、`[`…）：变淡。
        case syntax
    }

    public struct Run: Hashable, Sendable {
        public let kind: Kind
        public let range: NSRange
    }

    // MARK: 识别

    /// 全文里每种样式的范围（UTF-16）。语法字符另出一段 `.syntax`。
    public static func runs(in text: String) -> [Run] {
        var out: [Run] = []
        let ns = text as NSString
        var inFence = false
        for line in lines(ns) {
            let s = ns.substring(with: line)
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                out.append(Run(kind: .codeBlock, range: line))
                inFence.toggle()
                continue
            }
            if inFence {
                out.append(Run(kind: .codeBlock, range: line))
                continue
            }
            out += block(s, at: line.location)
        }
        return out
    }

    /// 每个代码块的整个范围：从开头的 ``` 到结尾的 ```（含中间的换行），没关上的到全文末尾。
    /// 编辑器按它画一整块圆角底（K1，Things）。
    public static func codeBlocks(in text: String) -> [NSRange] {
        var out: [NSRange] = []
        var start: Int?
        let ns = text as NSString
        for line in lines(ns) {
            guard ns.substring(with: line).trimmingCharacters(in: .whitespaces).hasPrefix("```") else { continue }
            if let s = start {
                out.append(NSRange(location: s, length: line.upperBound - s))
                start = nil
            } else {
                start = line.location
            }
        }
        if let s = start { out.append(NSRange(location: s, length: ns.length - s)) }
        return out
    }

    /// 代码块的范围带这个属性（值是 true）；底色由 MarkdownLayoutManager 按整块画，不是 `.backgroundColor`。
    public static let codeBlockKey = NSAttributedString.Key("errand.codeBlock")

    /// `at` 处的字在代码里（行内代码或代码块）：智能引号、破折号在那里关掉（Things 一样）。
    public static func isInCode(_ text: String, at location: Int) -> Bool {
        runs(in: text).contains { run in
            (run.kind == .code || run.kind == .codeBlock)
                && (NSLocationInRange(location, run.range) || (location == run.range.upperBound && run.kind == .codeBlock))
        }
    }

    /// 每一行的范围（不含换行符）。
    static func lines(_ ns: NSString) -> [NSRange] {
        var out: [NSRange] = []
        var start = 0
        while start <= ns.length {
            let rest = NSRange(location: start, length: ns.length - start)
            let nl = ns.range(of: "\n", options: [], range: rest)
            let end = nl.location == NSNotFound ? ns.length : nl.location
            out.append(NSRange(location: start, length: end - start))
            if nl.location == NSNotFound { break }
            start = end + 1
        }
        return out
    }

    private static let heading = try! NSRegularExpression(pattern: "^(#{1,6}) +\\S")
    private static let rule = try! NSRegularExpression(pattern: "^ {0,3}(?:-{3,}|\\*{3,}) *$")
    private static let quote = try! NSRegularExpression(pattern: "^ *(> ?)")
    /// 列表符号（`-`、`*`、`+`、`•`、`1.`、`1)`），后面可跟任务框 `[ ]`、`[x]`、`[~]`。
    static let list = try! NSRegularExpression(pattern: "^( *)([-*+•]|\\d{1,9}[.)]) +(\\[([ xX~])\\] +)?")

    private static func block(_ s: String, at base: Int) -> [Run] {
        let ns = s as NSString
        let whole = NSRange(location: 0, length: ns.length)
        func shift(_ r: NSRange) -> NSRange { NSRange(location: r.location + base, length: r.length) }
        if rule.firstMatch(in: s, range: whole) != nil {
            return [Run(kind: .rule, range: shift(whole)), Run(kind: .syntax, range: shift(whole))]
        }
        if let m = heading.firstMatch(in: s, range: whole) {
            let hashes = m.range(at: 1)
            let level = hashes.length
            return [Run(kind: .heading(level), range: shift(whole)),
                    Run(kind: .syntax, range: shift(NSRange(location: 0, length: hashes.length + 1)))]
                + inline(ns, from: hashes.length + 1, base: base)
        }
        var out: [Run] = []
        var body = 0
        if let m = quote.firstMatch(in: s, range: whole) {
            out += [Run(kind: .quote, range: shift(whole)), Run(kind: .syntax, range: shift(m.range(at: 1)))]
            body = m.range.upperBound
        } else if let m = list.firstMatch(in: s, range: whole) {
            let marker = NSRange(location: m.range(at: 2).location, length: m.range.upperBound - m.range(at: 2).location)
            out.append(Run(kind: .listMarker, range: shift(marker)))
            body = m.range.upperBound
            if m.range(at: 4).location != NSNotFound {
                let rest = shift(NSRange(location: body, length: ns.length - body))
                switch ns.substring(with: m.range(at: 4)).lowercased() {
                case "x": out.append(Run(kind: .taskDone, range: rest))
                case "~": out.append(Run(kind: .taskCanceled, range: rest))
                default: break
                }
            }
        }
        return out + inline(ns, from: body, base: base)
    }

    // MARK: 行内

    /// 一对标记包住的内容：按优先顺序试，先认出来的占住那段字，后面的规则不再看那里。
    /// NSRegularExpression 不可变、可跨线程用（Apple 文档），这里的规则表只读。
    private struct Inline {
        let pattern: NSRegularExpression
        let kind: (NSTextCheckingResult, NSString) -> Kind
        /// 开头、结尾的语法字符各几个。
        let open: Int, close: (NSTextCheckingResult) -> Int
    }

    /// `*` 可以夹在字中间（CommonMark，`中**文**字` 也算）；`_` 只在 ASCII 词边界上，`file_name` 不算斜体，
    /// 中文挨着 `_` 照样算（\w 包括汉字，不能用它当边界）。
    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }

    nonisolated(unsafe) private static let inlines: [Inline] = [
        Inline(pattern: re("`[^`\\n]+`"), kind: { _, _ in .code }, open: 1, close: { _ in 1 }),
        Inline(pattern: re("\\[([^\\]\\n]+)\\]\\(([^)\\s]*)\\)"),
               kind: { m, ns in .link(ns.substring(with: m.range(at: 2))) }, open: 1,
               close: { m in m.range(at: 2).length + 3 }),
        Inline(pattern: re("(?<!\\*)\\*\\*\\*(?![\\s*])[^\\n]*?(?<![\\s*])\\*\\*\\*(?!\\*)"),
               kind: { _, _ in .boldItalic }, open: 3, close: { _ in 3 }),
        Inline(pattern: re("(?<!\\*)\\*\\*(?![\\s*])[^\\n]*?(?<![\\s*])\\*\\*(?!\\*)"), kind: { _, _ in .bold }, open: 2, close: { _ in 2 }),
        Inline(pattern: re("(?<![_A-Za-z0-9])__(?![\\s_])[^\\n]*?(?<![\\s_])__(?![_A-Za-z0-9])"), kind: { _, _ in .bold }, open: 2, close: { _ in 2 }),
        Inline(pattern: re("(?<!\\*)\\*(?![\\s*])[^*\\n]*?(?<![\\s*])\\*(?!\\*)"), kind: { _, _ in .italic }, open: 1, close: { _ in 1 }),
        Inline(pattern: re("(?<![_A-Za-z0-9])_(?![\\s_])[^_\\n]*?(?<![\\s_])_(?![_A-Za-z0-9])"), kind: { _, _ in .italic }, open: 1, close: { _ in 1 }),
        Inline(pattern: re("::(?!\\s)[^\\n]*?(?<!\\s)::"), kind: { _, _ in .highlight }, open: 2, close: { _ in 2 }),
        Inline(pattern: re("~~(?!\\s)[^\\n]*?(?<!\\s)~~"), kind: { _, _ in .strike }, open: 2, close: { _ in 2 }),
    ]

    private static func inline(_ ns: NSString, from: Int, base: Int) -> [Run] {
        guard from < ns.length else { return [] }
        var taken = IndexSet()
        var found: [(Run, [Run])] = []
        let s = ns as String
        for rule in inlines {
            for m in rule.pattern.matches(in: s, range: NSRange(location: from, length: ns.length - from)) {
                let r = m.range
                guard !taken.intersects(integersIn: r.location..<r.upperBound) else { continue }
                // 代码、链接里面不再认别的样式；粗体、高亮可以套着斜体等，只占住两头的标记。
                let kind = rule.kind(m, ns)
                let close = rule.close(m)
                let syntax = [NSRange(location: r.location, length: rule.open),
                              NSRange(location: r.upperBound - close, length: close)]
                switch kind {
                case .code, .link: taken.insert(integersIn: r.location..<r.upperBound)
                default: syntax.forEach { taken.insert(integersIn: $0.location..<$0.upperBound) }
                }
                func shift(_ r: NSRange) -> NSRange { NSRange(location: r.location + base, length: r.length) }
                found.append((Run(kind: kind, range: shift(r)), syntax.map { Run(kind: .syntax, range: shift($0)) }))
            }
        }
        // 按位置排，语法字符跟在各自的样式后面。
        return found.sorted { $0.0.range.location < $1.0.range.location }.flatMap { [$0.0] + $0.1 }
    }

    // MARK: 属性

    /// 按样式排出带属性的文字；`string` 和原文一模一样。
    public static func attributed(_ text: String, style: MarkdownStyle) -> NSAttributedString {
        let out = NSMutableAttributedString(string: text, attributes: style.base)
        apply(to: out, style: style)
        return out
    }

    /// 在已有的文字上重新设属性（编辑器里每次改字后调用）。输入法正在组字时编辑器不调用它：组的字保持输入法的样式。
    public static func apply(to storage: NSMutableAttributedString, style: MarkdownStyle) {
        let text = storage.string
        let whole = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        defer { storage.endEditing() }
        func set(_ attrs: [NSAttributedString.Key: Any], _ range: NSRange) { storage.addAttributes(attrs, range: range) }
        for key in [NSAttributedString.Key.link, .backgroundColor, .strikethroughStyle, codeBlockKey] {
            storage.removeAttribute(key, range: whole)
        }
        set(style.base, whole)
        let ns = text as NSString
        // 列表、引用的折行跟在符号后面对齐（Things 一样）
        for line in lines(ns) {
            let s = ns.substring(with: line)
            if let m = list.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) {
                let prefix = (s as NSString).substring(to: m.range.upperBound)
                set([.paragraphStyle: style.hanging(prefix)], line)
            }
        }
        var traits: [Int: NSFontDescriptor.SymbolicTraits] = [:]
        func addTraits(_ t: NSFontDescriptor.SymbolicTraits, _ r: NSRange) {
            for i in r.location..<r.upperBound { traits[i, default: []].insert(t) }
        }
        var sizes: [NSRange: CGFloat] = [:]
        var mono: [NSRange] = []
        for run in runs(in: text) {
            let r = run.range
            switch run.kind {
            case .heading(let n):
                sizes[r] = style.headingSize(n)
                addTraits(.bold, r)
            case .bold: addTraits(.bold, r)
            case .italic: addTraits(.italic, r)
            case .boldItalic: addTraits([.bold, .italic], r)
            case .highlight: set([.backgroundColor: Theme.markdownHighlight], r)
            case .strike, .taskCanceled:
                set([.strikethroughStyle: NSUnderlineStyle.single.rawValue], r)
                if run.kind == .taskCanceled { set([.foregroundColor: Theme.markdownSyntax], r) }
            case .taskDone:
                set([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: Theme.markdownSyntax], r)
            case .quote: set([.foregroundColor: Theme.markdownQuote], r)
            case .listMarker: set([.foregroundColor: Theme.markdownSyntax], r)
            case .code:
                mono.append(r)
                set([.backgroundColor: Theme.markdownCode], r)
            case .codeBlock:
                // 整块的底由排版器画；这里只让字在底里缩进一点
                mono.append(r)
                set([.paragraphStyle: style.codeBlock], r)
            case .rule: break // 整行都是语法字符，已经变淡
            case .link(let target):
                let url = URL(string: target.contains(":") ? target : "https://\(target)")
                if let url { set([.link: url], r) }
            case .syntax: set([.foregroundColor: Theme.markdownSyntax], r)
            }
        }
        for block in codeBlocks(in: text) { set([codeBlockKey: true], block) }
        // 字体最后合成：字号（标题）+ 粗斜体 + 等宽（代码），各自叠加
        let base = style.font
        var i = 0
        while i < storage.length {
            let t = traits[i] ?? []
            let size = sizes.first { NSLocationInRange(i, $0.key) }?.value ?? base.pointSize
            let isMono = mono.contains { NSLocationInRange(i, $0) }
            var j = i + 1
            while j < storage.length, (traits[j] ?? []) == t,
                  (sizes.first { NSLocationInRange(j, $0.key) }?.value ?? base.pointSize) == size,
                  mono.contains(where: { NSLocationInRange(j, $0) }) == isMono { j += 1 }
            if !t.isEmpty || size != base.pointSize || isMono {
                set([.font: style.font(size: size, traits: t, mono: isMono)], NSRange(location: i, length: j - i))
            }
            i = j
        }
        // 没写成 [文字](网址) 的网址、邮箱也是链接（Things 自动识别）
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            detector.enumerateMatches(in: text, range: whole) { match, _, _ in
                guard let match, let url = match.url,
                      storage.attribute(.link, at: match.range.location, effectiveRange: nil) == nil else { return }
                set([.link: url], match.range)
            }
        }
    }
}

/// 渲染用的基础字体、颜色。卡片里的备注、项目备注都是正文字号、次要文字色；行距照 Things 量（一行 19pt，N38）。
public struct MarkdownStyle {
    public let font: NSFont
    public let color: NSColor

    /// 备注：正文字号，淡一档的颜色。卡片和快速添加的备注都是（N19）。
    public static var notes: MarkdownStyle { MarkdownStyle(font: Theme.Font.body, color: Theme.fg2) }

    public init(font: NSFont, color: NSColor) {
        self.font = font
        self.color = color
    }

    var base: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: color, .paragraphStyle: paragraph()]
    }

    static let lineSpacing: CGFloat = 2

    private func paragraph() -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = Self.lineSpacing
        return p
    }

    /// `#` 最大，`###` 以下和正文一样大、只加粗（Things 一样）。
    func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: font.pointSize + 6
        case 2: font.pointSize + 3
        case 3: font.pointSize + 1
        default: font.pointSize
        }
    }

    func font(size: CGFloat, traits: NSFontDescriptor.SymbolicTraits, mono: Bool) -> NSFont {
        var f = mono ? NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular) : font.withSize(size)
        if traits.contains(.bold) { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
        if traits.contains(.italic) {
            let italic = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask)
            // 系统字体没有斜体字形时（中文），用倾斜矩阵画斜
            f = italic.fontDescriptor.symbolicTraits.contains(.italic) ? italic
                : NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(.italic)),
                         size: size) ?? f
        }
        return f
    }

    /// 代码块里的行：左右各缩进一点，字不贴着底的边（Things）。
    var codeBlock: NSParagraphStyle {
        let p = paragraph()
        p.firstLineHeadIndent = MarkdownLayoutManager.blockInset
        p.headIndent = MarkdownLayoutManager.blockInset
        p.tailIndent = -MarkdownLayoutManager.blockInset
        return p
    }

    /// 折行和列表符号后面的文字对齐。
    func hanging(_ prefix: String) -> NSParagraphStyle {
        let p = paragraph()
        p.headIndent = ceil((prefix as NSString).size(withAttributes: [.font: font]).width)
        return p
    }
}
