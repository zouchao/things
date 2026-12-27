// N35：把 PrintDocument 排到纸上。一行文字是一条 Line；一项（标题、标签、备注、清单）是一个整体，页底放不下就整个换到下一页；
// 分组标题跟着它的第一项走。比一页还长的一项只能断开，断在两行文字之间。
// 每页顶上是列表名和日期，页底是页码（Things 0.9.1.1、1.5.2、3.11.1）。纸上总是浅色（`draw` 里固定用浅色外观）。

import AppKit
import ErrandStore

/// 一段排好的文字，按行取用。
@MainActor
private final class PrintText {
    struct Fragment {
        let glyphs: NSRange
        let rect: NSRect
        let used: NSRect
        /// 字的中线离这一行顶上多远：复选框、图标、右边的字和它对齐（行里有中文时，行的中间和字的中间不一样）。
        let middle: CGFloat
        let text: String
    }

    private let storage: NSTextStorage
    private let manager = MarkdownLayoutManager()
    private(set) var lines: [Fragment] = []

    init(_ string: NSAttributedString, width: CGFloat) {
        storage = NSTextStorage(attributedString: string)
        let container = NSTextContainer(size: NSSize(width: max(width, 20), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { [manager] rect, used, _, glyphs, _ in
            let chars = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let text = (string.string as NSString).substring(with: chars).trimmingCharacters(in: .newlines)
            let font = string.attribute(.font, at: chars.location, effectiveRange: nil) as? NSFont
            let middle = manager.location(forGlyphAt: glyphs.location).y - (font?.capHeight ?? 0) / 2
            self.lines.append(Fragment(glyphs: glyphs, rect: rect, used: used, middle: middle, text: text))
        }
    }

    /// 画相连的几行；`top` 是第一行的左上角。代码块的底是整块画的，裁到这几行里。
    func draw(_ range: ClosedRange<Int>, top: NSPoint) {
        let first = lines[range.lowerBound], last = lines[range.upperBound]
        let glyphs = NSUnionRange(first.glyphs, last.glyphs)
        let origin = NSPoint(x: top.x, y: top.y - first.rect.minY)
        NSGraphicsContext.saveGraphicsState()
        let width = manager.textContainers[0].size.width
        NSBezierPath(rect: NSRect(x: top.x - 2, y: top.y, width: width + 4, height: last.rect.maxY - first.rect.minY)).addClip()
        manager.drawBackground(forGlyphRange: glyphs, at: origin)
        NSGraphicsContext.restoreGraphicsState()
        manager.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }
}

@MainActor
public struct PrintLayout {
    struct Line {
        let text: String
        var frame: NSRect
        /// 属于 `PrintDocument.blocks` 的哪一块；列表名、项目的日期和备注是 nil。
        let block: Int?
        fileprivate let source: PrintText?
        fileprivate let index: Int
        fileprivate let textX: CGFloat
        /// 文字以外的东西（复选框、标签、截止日、线），画在 `frame` 里。
        fileprivate let ornament: ((NSRect) -> Void)?
    }

    struct Page { var lines: [Line] = [] }

    /// 还没有放到页上的一行。
    private struct Piece {
        var text = ""
        var height: CGFloat
        /// 和上一行之间的空；在页顶时不要。
        var before: CGFloat = 0
        var block: Int?
        var source: PrintText?
        var index = 0
        var textX: CGFloat = 0
        var ornament: ((NSRect) -> Void)?
    }

    public let pageSize: NSSize
    let contentRect: NSRect
    private(set) var pages: [Page] = []
    private let document: PrintDocument
    private let options: PrintOptions
    private let scale: CGFloat
    /// 所有尺寸跟着字号和缩放走；中号是 11pt。
    private let k: CGFloat

    static func bodySize(_ size: PrintOptions.TextSize) -> CGFloat {
        switch size {
        case .small: 9.5
        case .medium: 11
        case .large: 13
        }
    }

    public var pageCount: Int { pages.count }

    /// `scale`：打印面板里的缩放。内容按它放大缩小，页边距在纸上总是一样宽。
    public init(document: PrintDocument, options: PrintOptions, pageSize: NSSize, scale: CGFloat) {
        self.document = document
        self.options = options
        self.pageSize = pageSize
        self.scale = max(scale, 0.1)
        k = Self.bodySize(options.textSize) / 11 * self.scale
        // 自己留页边距，页眉、页脚也在打印机印得到的地方（有的打印机页底 41pt 印不到）。
        contentRect = NSRect(x: 48, y: 64, width: pageSize.width - 96, height: pageSize.height - 64 - 72)
        paginate(units())
    }

    // MARK: 分页

    private mutating func paginate(_ units: [[Piece]]) {
        pages = [Page()]
        var y = contentRect.minY
        func height(_ pieces: some Collection<Piece>, atTop: Bool) -> CGFloat {
            pieces.reduce(0) { $0 + $1.before + $1.height } - (atTop ? pieces.first?.before ?? 0 : 0)
        }
        func breakPage(_ pages: inout [Page]) {
            pages.append(Page())
            y = contentRect.minY
        }
        for unit in units {
            let atTop = pages[pages.count - 1].lines.isEmpty
            let room = contentRect.maxY - y
            if height(unit, atTop: atTop) > room, !atTop {
                // 整个放到下一页；一页也放不下的从这里开始，但开头几行要在一起。
                let fitsOnOnePage = height(unit, atTop: true) <= contentRect.height
                if fitsOnOnePage || height(unit.prefix(4), atTop: false) > room { breakPage(&pages) }
            }
            for piece in unit {
                var before = pages[pages.count - 1].lines.isEmpty ? 0 : piece.before
                if y + before + piece.height > contentRect.maxY, before > 0 || !pages[pages.count - 1].lines.isEmpty {
                    breakPage(&pages)
                    before = 0
                }
                y += before
                let frame = NSRect(x: contentRect.minX, y: y, width: contentRect.width, height: piece.height)
                pages[pages.count - 1].lines.append(Line(text: piece.text, frame: frame, block: piece.block, source: piece.source,
                                                         index: piece.index, textX: piece.textX, ornament: piece.ornament))
                y += piece.height
            }
        }
    }

    /// 不能分开的一组组行：列表名（和备注的第一行）、备注的每一行、每一项（第一项带着它上面的分组标题）。
    private func units() -> [[Piece]] {
        var units = [titlePieces()]
        for (i, line) in notePieces(document.notes, indent: 0, block: nil, before: 8 * k).enumerated() {
            if i == 0 { units[0].append(line) } else { units.append([line]) }
        }
        var headers: [Piece] = []
        for (i, block) in document.blocks.enumerated() {
            switch block {
            case .header(let header):
                let pieces = headerPieces(header, block: i)
                // 计划里没有任务的一天，后面又是标题：自己一组。
                let leads = i + 1 < document.blocks.count && { if case .header = document.blocks[i + 1] { header.style.isEvening } else { true } }()
                if leads { headers += pieces } else { units.append(headers + pieces); headers = [] }
            case .item(let item):
                var pieces = itemPieces(item, block: i)
                if i == 0, !pieces.isEmpty { pieces[0].before = 14 * k }
                units.append(headers + pieces)
                headers = []
            }
        }
        return units
    }

    // MARK: 每一块的行

    private func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size * k, weight: weight) }

    private func string(_ text: String, _ font: NSFont, _ color: NSColor, firstIndent: CGFloat = 0, struck: Bool = false) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = firstIndent
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        if struck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return NSAttributedString(string: text, attributes: attributes)
    }

    private func pieces(_ text: NSAttributedString, x: CGFloat, width: CGFloat, block: Int?, before: CGFloat = 0) -> [Piece] {
        let source = PrintText(text, width: width)
        return source.lines.enumerated().map { i, line in
            Piece(text: line.text, height: line.rect.height, before: i == 0 ? before : 0, block: block, source: source, index: i, textX: x)
        }
    }

    /// 第一行的中线：复选框、图标和它对齐。
    private static func firstLineMiddle(_ pieces: [Piece]) -> CGFloat {
        guard let first = pieces.first, let source = first.source else { return 0 }
        return source.lines[first.index].middle
    }

    private func titlePieces() -> [Piece] {
        let side = 20 * k
        let hasIcon = document.glyph != nil || document.icon != nil
        let x = hasIcon ? side + 8 * k : 0
        var out = pieces(string(document.title, font(20, .bold), Theme.fg), x: x, width: contentRect.width - x, block: nil)
        let middle = Self.firstLineMiddle(out)
        let glyph = document.glyph, icon = document.icon
        if hasIcon {
            out[0].ornament = { frame in
                let rect = NSRect(x: frame.minX, y: frame.minY + middle - side / 2, width: side, height: side)
                if let glyph { Self.draw(glyph, in: rect) } else { icon?.draw(upright: rect, place: .content) }
            }
        }
        for detail in document.details {
            switch detail {
            case .when(let symbol, let text, let reminder):
                out.append(detailPiece(symbol, symbol.color ?? Theme.fg2, text, Theme.fg, reminder: reminder))
            case .deadline(let deadline):
                out.append(detailPiece(.deadline, Theme.deadlineIcon, L10n.format("card.deadline", deadline.text),
                                       deadline.isDue ? Theme.deadlineText : Theme.fg, reminder: nil))
            case .tags(let titles): out += pillPieces(titles.map(Pill.tag), indent: 0, block: nil, before: 5 * k)
            case .filter(let text):
                out += pieces(string(text, font(11), Theme.fg2), x: 0, width: contentRect.width, block: nil, before: 5 * k)
            }
        }
        return out
    }

    /// 列表名下面的 When、截止日：图标 + 文字（+ 提醒的时刻）。
    private func detailPiece(_ symbol: ThingsSymbol, _ tint: NSColor, _ text: String, _ color: NSColor, reminder: String?) -> Piece {
        let side = 11 * k, x = side + 6 * k
        var piece = pieces(string(text, font(11), color), x: x, width: contentRect.width - x, block: nil, before: 5 * k)[0]
        let middle = Self.firstLineMiddle([piece])
        let end = x + piece.source!.lines[0].used.maxX + 8 * k
        let time = reminder.map { string($0, font(11), color) }
        piece.ornament = { [k] frame in
            symbol.draw(in: NSRect(x: frame.minX, y: frame.minY + middle - side / 2, width: side, height: side), color: ThingsSymbol.resolve(tint))
            if let time { Self.drawReminder(time, at: NSPoint(x: frame.minX + end, y: frame.minY + middle), size: 10 * k) }
        }
        return piece
    }

    private func headerPieces(_ header: PrintDocument.Header, block: Int) -> [Piece] {
        let width = contentRect.width, before = 16 * k
        var number: NSAttributedString?
        var glyph: PrintDocument.Glyph?
        var symbol: (NSRect) -> Void = { _ in }
        var x: CGFloat = 0
        let side = 13 * k
        let label: NSAttributedString
        var ruleBeside = false
        switch header.style {
        case .day(let n, let detail):
            number = string(n, font(18, .bold), Theme.fg)
            label = string(detail, font(12, .semibold), Theme.fg2)
            ruleBeside = true
        case .month(let title):
            label = string(title, font(14, .bold), Theme.fg)
            ruleBeside = true
        case .container(let kind, let title), .openable(let kind, let title):
            label = string(title, font(12, .bold), Theme.fg)
            x = side + 6 * k
            if kind == .area { symbol = { ListIcon.area.draw(upright: $0, place: .content) } }
            else { glyph = .project(header.progress, closed: false, dashed: false) }
        case .evening(let title):
            label = string(title, font(12, .bold), Theme.fg)
            x = side + 6 * k
            symbol = { ThingsSymbol.evening.draw(in: $0, color: ThingsSymbol.resolve(Theme.evening)) }
        case .list(let icon, let title):
            label = string(title, font(12, .bold), Theme.fg)
            x = side + 6 * k
            symbol = { icon.draw(upright: $0, place: .content) }
        case .plain(let title): label = string(title, font(12, .semibold), header.isHeading ? Theme.projectContent : Theme.fg)
        case .paused(let title): label = string(title, font(12, .semibold), Theme.fg2)
        }
        let numberSize = number?.size() ?? .zero
        if number != nil { x = ceil(numberSize.width) + 5 * k }
        var out = pieces(label, x: x, width: width - x - (ruleBeside ? 30 : 0), block: block, before: before)
        out[0].text = [number?.string, out[0].text].compactMap { $0 }.joined(separator: " ")
        let middle = Self.firstLineMiddle(out)
        if ruleBeside {
            let end = x + (out[0].source?.lines[0].used.maxX ?? 0) + 8 * k
            // 数字比后面的字大：行高够放下数字，两者的中线对齐。
            let height = max(out[0].height, ceil(numberSize.height))
            out[0].height = height
            out[0].ornament = { frame in
                number?.draw(at: NSPoint(x: frame.minX, y: frame.midY - numberSize.height / 2))
                Self.rule(NSRect(x: frame.minX + end, y: frame.midY, width: frame.width - end, height: 0.5))
            }
            return out
        }
        let hasIcon = x > 0
        out[0].ornament = { frame in
            guard hasIcon else { return }
            let rect = NSRect(x: frame.minX, y: frame.minY + middle - side / 2, width: side, height: side)
            if let glyph { Self.draw(glyph, in: rect) } else { symbol(rect) }
        }
        out.append(Piece(height: 4 * k, block: block, ornament: { frame in
            Self.rule(NSRect(x: frame.minX, y: frame.maxY - 1, width: frame.width, height: 0.5))
        }))
        return out
    }

    private func itemPieces(_ item: PrintDocument.Item, block: Int) -> [Piece] {
        let row = item.row, done = row.status != .open
        let side = 11 * k, icon = 11 * k
        // 右边：提醒、截止日，只占第一行；标题让开它们（Things 0.9.1.1：长的不再叠在一起）。
        let time = row.reminderTime.map { string($0, font(9.5), Theme.fg2) }
        let deadline = item.deadline.map { string($0.text, font(9.5), $0.isDue && !done ? Theme.deadlineText : Theme.fg2) }
        let timeWidth = time.map { ceil($0.size().width) + icon + 2 * k } ?? 0
        let deadlineWidth = deadline.map { ceil($0.size().width) + icon + 2 * k } ?? 0
        let right = timeWidth + deadlineWidth + (timeWidth > 0 && deadlineWidth > 0 ? 8 * k : 0)
        // 标题前：日期块、⭐ / 🌙、重复标记，和屏幕上一样。
        let chip = row.dateChip.map { string($0, font(8.5, .medium), Theme.onDateChip) }
        let chipWidth = chip.map { ceil($0.size().width) + 8 * k } ?? 0
        let symbol: ThingsSymbol? = row.isEvening ? .evening : row.showsTodayStar ? .today : nil
        let mark: RepeatMark? = item.glyph == .repeatingProject ? nil : row.repeatStyle.map { $0 == .copy ? .copy : .badge }
        // 日志里的项（N34c）：标题前是蓝字的完成日；所属的项目、备注、清单和标题对齐，不和日期对齐。
        let dateFont = font(9.5, .semibold)
        let date = row.closedDate.map { PrintText(string($0, dateFont, Theme.accent), width: contentRect.width) }
        let left = 18 * k, indent = left + (date.map { ceil($0.lines[0].used.width) + 7 * k } ?? 0)
        let gap = 4 * k
        let leading = (chip == nil ? 0 : chipWidth + gap) + (symbol == nil ? 0 : icon + gap) + (mark == nil ? 0 : icon + gap)

        let titleWidth = contentRect.width - indent - (right > 0 ? right + 10 * k : 0)
        let weight: NSFont.Weight = row.projectProgress == nil ? .regular : .semibold
        let titleFont = font(11, weight)
        var out = pieces(string(item.title, titleFont, row.titleColor, firstIndent: leading, struck: row.isTitleStruck), x: indent, width: titleWidth,
                         block: block, before: 6 * k)
        let middle = Self.firstLineMiddle(out)
        out[0].ornament = { [k] frame in
            let y = frame.minY + middle
            func square(_ x: CGFloat, _ size: CGFloat) -> NSRect { NSRect(x: x, y: y - size / 2, width: size, height: size) }
            Self.draw(item.glyph, in: square(frame.minX, side))
            if let date {
                // 和标题同一条基线。
                let line = date.lines[0], down = (titleFont.capHeight - dateFont.capHeight) / 2
                date.draw(0...0, top: NSPoint(x: frame.minX + left, y: y + down - line.middle))
            }
            var x = frame.minX + indent
            if let chip {
                let size = chip.size()
                Theme.dateChip.setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: y - size.height / 2 - k, width: chipWidth, height: size.height + 2 * k),
                             xRadius: 3 * k, yRadius: 3 * k).fill()
                chip.draw(at: NSPoint(x: x + (chipWidth - size.width) / 2, y: y - size.height / 2))
                x += chipWidth + gap
            }
            if let symbol {
                symbol.draw(in: square(x, icon), color: ThingsSymbol.resolve(symbol.color ?? Theme.fg2))
                x += icon + gap
            }
            switch mark {
            case .badge: RepeatMarkImage.drawBadge(in: square(x, icon))
            case .copy: ThingsSymbol.repeat.draw(in: square(x, icon), color: ThingsSymbol.resolve(Theme.repeatCopyIcon))
            case nil: break
            }
            x = frame.maxX - right
            if let time {
                Self.drawReminder(time, at: NSPoint(x: x, y: y), size: icon)
                x += timeWidth + 8 * k
            }
            if let deadline {
                ThingsSymbol.deadline.draw(in: square(x, icon), color: ThingsSymbol.resolve(Theme.deadlineIcon))
                deadline.draw(at: NSPoint(x: x + icon + 2 * k, y: y - deadline.size().height / 2))
            }
        }
        // 标题后：项目的未完成数、标签；放不下的另起一行。
        let open = row.projectProgress?.open ?? 0
        let pills = (open > 0 ? [Pill.count("\(open)")] : []) + row.tagTitles.map(Pill.tag)
        addPills(pills, after: &out, indent: indent, titleWidth: titleWidth, block: block)
        if let container = row.containerTitle {
            out += pieces(string(container, font(9.5), Theme.fg2), x: indent, width: contentRect.width - indent, block: block, before: k)
        }
        out += notePieces(item.notes, indent: indent, block: block, before: 2 * k)
        for (i, entry) in item.checklist.enumerated() {
            let ring = 8 * k, x = indent + ring + 6 * k
            var lines = pieces(string(entry.title, font(10), entry.isDone ? Theme.textCompleted : Theme.fg), x: x,
                               width: contentRect.width - x, block: block, before: (i == 0 ? 3 : 2) * k)
            guard !lines.isEmpty else { continue }
            let middle = Self.firstLineMiddle(lines), left = indent
            lines[0].ornament = { frame in
                let rect = NSRect(x: frame.minX + left, y: frame.minY + middle - ring / 2, width: ring, height: ring)
                if entry.isDone { ChecklistCheckbox.drawTick(in: rect, flipped: true) } else {
                    ChecklistCheckbox.drawRing(in: rect, color: Theme.accent, lineWidth: 1)
                }
            }
            out += lines
        }
        return out
    }

    private func notePieces(_ notes: String, indent: CGFloat, block: Int?, before: CGFloat) -> [Piece] {
        let text = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard options.notes != .none, !text.isEmpty else { return [] }
        let style = MarkdownStyle(font: font(10), color: Theme.fg2)
        let width = contentRect.width - indent
        let styled = NSMutableAttributedString(attributedString: MarkdownStyler.attributed(text, style: style))
        // `.link` 只在屏幕上自动变蓝，打印时是平常的颜色：直接写成蓝字和下划线，纸上和预览才一样。
        styled.enumerateAttribute(.link, in: NSRange(location: 0, length: styled.length)) { link, range, _ in
            guard link != nil else { return }
            styled.removeAttribute(.link, range: range)
            styled.addAttributes([.foregroundColor: Theme.accent, .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
        }
        var out = pieces(styled, x: indent, width: width, block: block, before: before)
        if options.notes == .lines, out.count > PrintOptions.limitedNotesLines {
            out = Array(out.prefix(PrintOptions.limitedNotesLines)) + pieces(string("…", font(10), Theme.fg2), x: indent, width: width, block: block)
        }
        return out
    }

    // MARK: 标签

    private enum Pill {
        case tag(String)
        case count(String)

        var title: String { switch self { case .tag(let t), .count(let t): t } }
    }

    private struct PlacedPill {
        let pill: Pill
        let x: CGFloat
        let width: CGFloat
    }

    private var pillHeight: CGFloat { 12 * k }

    private func pillWidth(_ pill: Pill) -> CGFloat {
        ceil(string(pill.title, font(8.5), Theme.fg2).size().width) + 10 * k
    }

    /// 从 `x` 开始排，放不下换行；返回每一行。
    private func flow(_ pills: [Pill], from start: CGFloat, indent: CGFloat, firstMax: CGFloat) -> [[PlacedPill]] {
        var rows: [[PlacedPill]] = [[]]
        var x = start, limit = firstMax
        for pill in pills {
            let width = min(pillWidth(pill), contentRect.width - indent)
            if x + width > limit, !(rows.count > 1 && rows[rows.count - 1].isEmpty) {
                rows.append([])
                x = indent
                limit = contentRect.width
            }
            rows[rows.count - 1].append(PlacedPill(pill: pill, x: x, width: width))
            x += width + 4 * k
        }
        return rows
    }

    private func addPills(_ pills: [Pill], after out: inout [Piece], indent: CGFloat, titleWidth: CGFloat, block: Int) {
        guard !pills.isEmpty, let last = out.last, let line = last.source?.lines[last.index] else { return }
        let rows = flow(pills, from: indent + line.used.maxX + 6 * k, indent: indent, firstMax: indent + titleWidth)
        if !rows[0].isEmpty {
            let before = last.ornament, middle = line.middle
            let draw = pillDrawing(rows[0])
            out[out.count - 1].ornament = { frame in
                before?(frame)
                draw(frame.minX, frame.minY + middle)
            }
        }
        out += pillRows(rows.dropFirst(), block: block, before: 2 * k)
    }

    private func pillPieces(_ pills: [Pill], indent: CGFloat, block: Int?, before: CGFloat) -> [Piece] {
        pillRows(flow(pills, from: indent, indent: indent, firstMax: contentRect.width)[...], block: block, before: before)
    }

    private func pillRows(_ rows: ArraySlice<[PlacedPill]>, block: Int?, before: CGFloat) -> [Piece] {
        rows.filter { !$0.isEmpty }.map { row in
            let draw = pillDrawing(row)
            return Piece(text: row.map(\.pill.title).joined(separator: " "), height: pillHeight + k, before: before, block: block,
                         ornament: { draw($0.minX, $0.midY) })
        }
    }

    private func pillDrawing(_ row: [PlacedPill]) -> (_ left: CGFloat, _ middle: CGFloat) -> Void {
        let height = pillHeight
        let texts = row.map { string($0.pill.title, font(8.5), Theme.fg2) }
        return { [k] left, middle in
            for (placed, text) in zip(row, texts) {
                let rect = NSRect(x: left + placed.x, y: middle - height / 2, width: placed.width, height: height)
                let radius: CGFloat
                if case .count = placed.pill { radius = 2.5 * k } else { radius = height / 2 }
                let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.35, dy: 0.35), xRadius: radius, yRadius: radius)
                border.lineWidth = 0.7
                (radius < height / 2 ? Theme.countBox : Theme.controlBorder.withAlphaComponent(0.6)).setStroke()
                border.stroke()
                Self.drawTruncated(text, in: NSRect(x: rect.minX + 5 * k, y: middle - text.size().height / 2, width: rect.width - 9 * k,
                                                    height: text.size().height))
            }
        }
    }

    // MARK: 画

    /// 画一页；`origin` 是纸的左上角，坐标向下（翻转的视图）。总是浅色。
    func draw(page number: Int, at origin: NSPoint = .zero) {
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            MainActor.assumeIsolated { drawLight(page: number, at: origin) }
        }
    }

    private func drawLight(page number: Int, at origin: NSPoint) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let move = NSAffineTransform()
        move.translateX(by: origin.x, yBy: origin.y)
        move.concat()

        drawMargins(page: number)
        let lines = pages[number].lines
        var i = 0
        while i < lines.count {
            // 同一段文字连着的几行一次画完（代码块的底中间没有接缝）。
            var j = i
            while j + 1 < lines.count, let source = lines[j].source, lines[j + 1].source === source, lines[j + 1].index == lines[j].index + 1 { j += 1 }
            if let source = lines[i].source {
                // 行比字高时（计划的大数字）字在中间。
                let slack = i == j ? (lines[i].frame.height - source.lines[lines[i].index].rect.height) / 2 : 0
                source.draw(lines[i].index...lines[j].index, top: NSPoint(x: lines[i].frame.minX + lines[i].textX, y: lines[i].frame.minY + slack))
            }
            for line in lines[i...j] { line.ornament?(line.frame) }
            i = j + 1
        }
    }

    /// 页顶：日期在右边，从第二页起左边是列表名（第一页有大标题）；页底正中是页码。
    private func drawMargins(page number: Int) {
        let small = NSFont.systemFont(ofSize: 9 * min(scale, 1.2))
        let attributes: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: Theme.fg2]
        let date = NSAttributedString(string: document.date, attributes: attributes)
        let width = ceil(date.size().width), height = ceil(date.size().height)
        date.draw(at: NSPoint(x: contentRect.maxX - width, y: 34))
        if number > 0 {
            Self.drawTruncated(NSAttributedString(string: document.title, attributes: attributes),
                               in: NSRect(x: contentRect.minX, y: 34, width: contentRect.width - width - 16, height: height))
        }
        let page = NSAttributedString(string: L10n.format("print.page_of", number + 1, pages.count), attributes: attributes)
        page.draw(at: NSPoint(x: contentRect.midX - page.size().width / 2, y: pageSize.height - 58))
    }

    private static func drawTruncated(_ text: NSAttributedString, in rect: NSRect) {
        let copy = NSMutableAttributedString(attributedString: text)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        copy.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: copy.length))
        copy.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private static func rule(_ rect: NSRect) {
        Theme.countBox.setFill()
        rect.fill()
    }

    /// 铃铛 + 时刻；`point` 是左边、中线。
    private static func drawReminder(_ time: NSAttributedString, at point: NSPoint, size: CGFloat) {
        drawBell(in: NSRect(x: point.x, y: point.y - size / 2, width: size, height: size), color: Theme.fg2)
        time.draw(at: NSPoint(x: point.x + size + 2, y: point.y - time.size().height / 2))
    }

    /// 和 SF Symbols 的 bell 一样的铃铛。符号本身存进 PDF 是一个实心方块，所以自己画。
    private static func drawBell(in rect: NSRect, color: NSColor) {
        func at(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y) }
        let path = NSBezierPath()
        path.move(to: at(0.12, 0.76))
        path.line(to: at(0.88, 0.76))
        path.curve(to: at(0.76, 0.46), controlPoint1: at(0.80, 0.68), controlPoint2: at(0.76, 0.62))
        path.curve(to: at(0.24, 0.46), controlPoint1: at(0.76, 0.02), controlPoint2: at(0.24, 0.02))
        path.curve(to: at(0.12, 0.76), controlPoint1: at(0.24, 0.62), controlPoint2: at(0.20, 0.68))
        path.close()
        path.move(to: at(0.40, 0.86))
        path.curve(to: at(0.60, 0.86), controlPoint1: at(0.43, 0.97), controlPoint2: at(0.57, 0.97))
        path.lineWidth = rect.width * 0.075
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }

    /// 行最前面的复选框、饼、笔记、领域图标。
    private static func draw(_ glyph: PrintDocument.Glyph, in rect: NSRect) {
        switch glyph {
        case .checkbox(let status, let dashed): drawCheckbox(status, dashed: dashed, in: rect)
        case .project(let fraction, let closed, let dashed):
            let color = dashed ? Theme.pie : Theme.projectContent
            upright(rect) { square in
                if closed { ProgressPie.drawClosed(color: color, in: square) } else {
                    ProgressPie.draw(fraction: fraction, color: color, in: square, dashed: dashed)
                }
            }
        case .repeatingProject: RepeatMarkImage.drawBadge(in: rect)
        case .note: ListIcon.notes.draw(upright: rect)
        case .list(let icon): icon?.draw(upright: rect, place: .content)
        }
    }

    /// 方框、蓝底白勾、方框里一个叉；某天的是虚线。
    private static func drawCheckbox(_ status: TaskStatus, dashed: Bool, in rect: NSRect) {
        let w = rect.width
        let box = NSBezierPath(roundedRect: rect.insetBy(dx: w * 0.06, dy: w * 0.06), xRadius: w * 0.2, yRadius: w * 0.2)
        box.lineWidth = 0.9
        func stroke(_ color: NSColor, _ points: [(CGFloat, CGFloat)]) {
            let path = NSBezierPath()
            for (i, p) in points.enumerated() {
                let point = NSPoint(x: rect.minX + w * p.0, y: rect.minY + w * p.1)
                if i == 0 { path.move(to: point) } else { path.line(to: point) }
            }
            path.lineWidth = w * 0.11
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            color.setStroke()
            path.stroke()
        }
        if status == .completed {
            Theme.accent.setFill()
            box.fill()
            stroke(.white, [(0.28, 0.52), (0.44, 0.68), (0.73, 0.34)])
            return
        }
        if dashed { box.setLineDash([w * 0.16, w * 0.13], count: 2, phase: 0) }
        Theme.controlBorder.setStroke()
        box.stroke()
        if status == .canceled {
            stroke(Theme.controlBorder, [(0.32, 0.32), (0.68, 0.68)])
            stroke(Theme.controlBorder, [(0.68, 0.32), (0.32, 0.68)])
        }
    }

    /// 那些按「y 向上」画的图形（饼、自己画的列表图标）：在翻转的页里翻回来。
    static func upright(_ rect: NSRect, _ draw: (NSRect) -> Void) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let flip = NSAffineTransform()
        flip.translateX(by: rect.minX, yBy: rect.maxY)
        flip.scaleX(by: 1, yBy: -1)
        flip.concat()
        draw(NSRect(origin: .zero, size: rect.size))
    }
}

private extension SectionHeaderView.Style {
    var isEvening: Bool { if case .evening = self { true } else { false } }
}

private extension ListIcon {
    /// 画在翻转的页上：Things 符号自己认得翻转，自己画的要翻回来。
    @MainActor
    func draw(upright rect: NSRect, place: Place = .content) {
        if symbol != nil || self == .repeating { return draw(in: rect, place: place) }
        PrintLayout.upright(rect) { draw(in: $0, place: place) }
    }
}
