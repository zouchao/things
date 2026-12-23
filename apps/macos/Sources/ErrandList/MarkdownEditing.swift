// 备注里的列表和格式快捷键（J2、T30，Things 的「Writing Notes」「Markdown Guide」）：纯函数，输入全文和选区，
// 返回一次替换。编辑器用 shouldChangeText / replaceCharacters 应用它，撤销是一步，输入法、拼写检查照常。

import DaybookCommands
import Foundation

public struct MarkdownEdit: Equatable, Sendable {
    /// 被替换的原文范围（UTF-16）。
    public let range: NSRange
    public let replacement: String
    /// 替换之后的选区（在新文字里）。
    public let selection: NSRange
}

public enum MarkdownEditing {
    /// 缩进一档两个空格（Things：Increase indent (2 spaces)）。
    static let indentUnit = "  "

    /// 一行开头的列表前缀：缩进、符号、任务框。
    struct ListPrefix {
        let indent: String
        let marker: String
        let task: String?
        /// 整个前缀（含后面的空格）的长度。
        let length: Int
        var number: Int? { Int(marker.dropLast()) }
    }

    static func listPrefix(_ line: String) -> ListPrefix? {
        let ns = line as NSString
        guard let m = MarkdownStyler.list.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ListPrefix(indent: ns.substring(with: m.range(at: 1)), marker: ns.substring(with: m.range(at: 2)),
                          task: m.range(at: 4).location == NSNotFound ? nil : ns.substring(with: m.range(at: 4)),
                          length: m.range.length)
    }

    private static let quotePrefix = try! NSRegularExpression(pattern: "^( *)> ?")

    /// 光标所在行（或选区覆盖的各行）的范围，不含换行符。
    static func lineRanges(_ ns: NSString, _ selection: NSRange) -> [NSRange] {
        MarkdownStyler.lines(ns).filter { line in
            NSLocationInRange(selection.location, NSRange(location: line.location, length: line.length + 1))
                || (selection.length > 0 && NSIntersectionRange(line, selection).length > 0)
                || (line.length == 0 && line.location == selection.location)
        }
    }

    // MARK: Return、Space

    /// Return：在列表、任务、引用里续下一项（编号 +1、任务框清空）；空的一项结束列表（有缩进时先退一档）。
    /// nil：普通换行。
    public static func newline(_ text: String, selection: NSRange) -> MarkdownEdit? {
        let ns = text as NSString
        guard selection.length == 0, !MarkdownStyler.isInCode(text, at: selection.location),
              let line = lineRanges(ns, selection).first else { return nil }
        let s = ns.substring(with: line)
        let prefix: String
        let used: Int
        if let p = listPrefix(s) {
            if p.length == (s as NSString).length {
                // 空的一项：有缩进先退一档，没有就去掉符号、结束列表
                if !p.indent.isEmpty {
                    let indent = String(p.indent.dropFirst(min(indentUnit.count, p.indent.count)))
                    let replacement = indent + (s as NSString).substring(from: p.indent.count)
                    return MarkdownEdit(range: line, replacement: replacement,
                                        selection: NSRange(location: line.location + (replacement as NSString).length, length: 0))
                }
                return MarkdownEdit(range: line, replacement: "", selection: NSRange(location: line.location, length: 0))
            }
            let marker = p.number.map { "\($0 + 1)\(p.marker.last!)" } ?? p.marker
            prefix = p.indent + marker + " " + (p.task == nil ? "" : "[ ] ")
            used = p.length
        } else if let m = quotePrefix.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) {
            if m.range.length == (s as NSString).length {
                return MarkdownEdit(range: line, replacement: "", selection: NSRange(location: line.location, length: 0))
            }
            prefix = (s as NSString).substring(with: m.range(at: 1)) + "> "
            used = m.range.length
        } else {
            return nil
        }
        // 光标在符号里面（还没到正文）时按普通换行
        guard selection.location >= line.location + used else { return nil }
        let insert = "\n" + prefix
        return MarkdownEdit(range: selection, replacement: insert,
                            selection: NSRange(location: selection.location + (insert as NSString).length, length: 0))
    }

    /// Space：光标在列表符号前面（只有缩进在左边）时缩进这一行（Things）；nil：普通空格。
    public static func space(_ text: String, selection: NSRange) -> MarkdownEdit? {
        let ns = text as NSString
        guard selection.length == 0, let line = lineRanges(ns, selection).first,
              let p = listPrefix(ns.substring(with: line)),
              selection.location - line.location <= p.indent.count else { return nil }
        let at = NSRange(location: line.location, length: 0)
        return MarkdownEdit(range: at, replacement: indentUnit,
                            selection: NSRange(location: selection.location + indentUnit.count, length: 0))
    }

    // MARK: 快捷键

    public static func apply(_ action: MarkdownAction, to text: String, selection: NSRange) -> MarkdownEdit? {
        switch action {
        case .heading(let n): lines(text, selection) { line in
            let level = line.prefix { $0 == "#" }.count
            let body = level > 0 && line.dropFirst(level).hasPrefix(" ") ? String(line.dropFirst(level + 1)) : line
            return level == n ? body : String(repeating: "#", count: n) + " " + body
        }
        case .quote: toggleLines(text, selection, has: { $0.hasPrefix("> ") }, add: { "> " + $0 }, remove: { String($0.dropFirst(2)) })
        case .bulletList:
            toggleLines(text, selection, has: { listPrefix($0).map { $0.number == nil && $0.task == nil } ?? false },
                        add: { "- " + stripList($0) }, remove: stripList)
        case .numberedList: numbered(text, selection)
        case .taskList:
            toggleLines(text, selection, has: { listPrefix($0)?.task != nil },
                        add: { "- [ ] " + stripList($0) }, remove: stripList)
        case .completeTask: lines(text, selection) { mark($0, "x") }
        case .cancelTask: lines(text, selection) { mark($0, "~") }
        case .indent: lines(text, selection) { indentUnit + $0 }
        case .outdent:
            lines(text, selection) { line in
                let spaces = min(line.prefix { $0 == " " }.count, indentUnit.count)
                return String(line.dropFirst(spaces))
            }
        case .bold: wrap(text, selection, "**")
        case .italic: wrap(text, selection, "*")
        case .highlight: wrap(text, selection, "::")
        case .strike: wrap(text, selection, "~~")
        case .code: wrap(text, selection, "`")
        case .codeBlock: codeBlock(text, selection)
        case .link: link(text, selection)
        }
    }

    /// 去掉列表符号和任务框，保留缩进。
    static func stripList(_ line: String) -> String {
        guard let p = listPrefix(line) else { return line }
        return p.indent + (line as NSString).substring(from: p.length)
    }

    /// 任务框改成 `state`；已经是就改回 `[ ]`；不是任务就变成这个状态的任务。
    private static func mark(_ line: String, _ state: String) -> String {
        guard let p = listPrefix(line), let task = p.task else {
            return "- [\(state)] " + stripList(line).trimmingCharacters(in: .init(charactersIn: " "))
        }
        let next = task.lowercased() == state ? " " : state
        return p.indent + p.marker + " [\(next)] " + (line as NSString).substring(from: p.length)
    }

    private static func numbered(_ text: String, _ selection: NSRange) -> MarkdownEdit? {
        let ns = text as NSString
        let ranges = lineRanges(ns, selection)
        let all = ranges.allSatisfy { listPrefix(ns.substring(with: $0))?.number != nil }
        var n = 0
        return lines(text, selection) { line in
            if all { return stripList(line) }
            n += 1
            let p = listPrefix(line)
            return (p?.indent ?? "") + "\(n). " + (stripList(line) as NSString).substring(from: p?.indent.count ?? 0)
        }
    }

    private static func toggleLines(_ text: String, _ selection: NSRange, has: (String) -> Bool,
                                    add: @escaping (String) -> String, remove: @escaping (String) -> String) -> MarkdownEdit? {
        let ns = text as NSString
        let all = lineRanges(ns, selection).allSatisfy { has(ns.substring(with: $0)) }
        return lines(text, selection) { all ? remove($0) : add($0) }
    }

    /// 把选区覆盖的各行逐行改写，作为一次替换。选区跟着行首的变化平移（单光标）或盖住改写后的各行（多行选区）。
    private static func lines(_ text: String, _ selection: NSRange, _ change: (String) -> String) -> MarkdownEdit? {
        let ns = text as NSString
        let ranges = lineRanges(ns, selection)
        guard let first = ranges.first, let last = ranges.last else { return nil }
        let span = NSRange(location: first.location, length: last.upperBound - first.location)
        let old = ranges.map { ns.substring(with: $0) }
        let new = old.map(change)
        guard new != old else { return nil }
        let replacement = new.joined(separator: "\n")
        let selectionOut: NSRange
        if selection.length > 0 {
            selectionOut = NSRange(location: span.location, length: (replacement as NSString).length)
        } else {
            let delta = (new[0] as NSString).length - (old[0] as NSString).length
            selectionOut = NSRange(location: max(first.location, selection.location + delta), length: 0)
        }
        return MarkdownEdit(range: span, replacement: replacement, selection: selectionOut)
    }

    /// 行内样式：包住选区；已经包着就拿掉；没选字时插入一对标记，光标在中间。
    private static func wrap(_ text: String, _ selection: NSRange, _ mark: String) -> MarkdownEdit? {
        let ns = text as NSString
        let m = (mark as NSString).length
        let inner = ns.substring(with: selection)
        if selection.length >= 2 * m, inner.hasPrefix(mark), inner.hasSuffix(mark) {
            let bare = (inner as NSString).substring(with: NSRange(location: m, length: selection.length - 2 * m))
            return MarkdownEdit(range: selection, replacement: bare,
                                selection: NSRange(location: selection.location, length: (bare as NSString).length))
        }
        if selection.location >= m, selection.upperBound + m <= ns.length,
           ns.substring(with: NSRange(location: selection.location - m, length: m)) == mark,
           ns.substring(with: NSRange(location: selection.upperBound, length: m)) == mark, selection.length > 0 {
            let outer = NSRange(location: selection.location - m, length: selection.length + 2 * m)
            return MarkdownEdit(range: outer, replacement: inner,
                                selection: NSRange(location: outer.location, length: selection.length))
        }
        return MarkdownEdit(range: selection, replacement: mark + inner + mark,
                            selection: NSRange(location: selection.location + m, length: selection.length))
    }

    private static func codeBlock(_ text: String, _ selection: NSRange) -> MarkdownEdit? {
        let ns = text as NSString
        let inner = ns.substring(with: selection)
        let replacement = "```\n" + inner + "\n```"
        return MarkdownEdit(range: selection, replacement: replacement,
                            selection: NSRange(location: selection.location + 4, length: selection.length))
    }

    /// 选的是网址：`[|](网址)`；选的是文字：`[文字](|)`；什么都没选：`[|]()`。
    private static func link(_ text: String, _ selection: NSRange) -> MarkdownEdit? {
        let inner = (text as NSString).substring(with: selection)
        let isURL = inner.range(of: "^[a-z][a-z0-9+.-]*://\\S+$|^\\S+\\.[a-z]{2,}(/\\S*)?$",
                                options: [.regularExpression, .caseInsensitive]) != nil
        if isURL {
            return MarkdownEdit(range: selection, replacement: "[](\(inner))",
                                selection: NSRange(location: selection.location + 1, length: 0))
        }
        let replacement = "[\(inner)]()"
        let caret = inner.isEmpty ? selection.location + 1 : selection.location + (replacement as NSString).length - 1
        return MarkdownEdit(range: selection, replacement: replacement, selection: NSRange(location: caret, length: 0))
    }
}
