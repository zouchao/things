// 日历事件那一行（N45）。照 Things 的官方配图：左边是日历颜色的时间（全天和跨天的后面几天是一根小竖条），
// 右边是灰色的标题，字号 13、行距 16。今天、明天、某一天外面有一整块浅灰圆角底，计划里没有。
// 只读：没有复选框，不能选中、不能拖；点一下打开 Apple 日历里的那一天。
//
// 量自 quickfind-lists-311.png（1px = 1pt）：块上下各留 8，行距 16，小竖条 3×8、离标题 4，
// 时间离标题 6，块里内容离块左边 10。

import AppKit
import ErrandStore

final class CalendarEventView: NSTableCellView {
    var onOpen: (() -> Void)?
    private var block: TaskListModel.EventBlock?
    private var endsGroup = false
    private var time: String?
    private var ink: NSColor = Theme.fg2
    private var text: String = ""
    private var spoken: String = ""

    /// 块里内容离块左边的空。
    private static let inset: CGFloat = 10
    private static let barWidth: CGFloat = 3
    private static let barHeight: CGFloat = 8
    private static let barGap: CGFloat = 4
    private static let timeGap: CGFloat = 6
    private static let radius: CGFloat = 6
    private static var font: NSFont { .systemFont(ofSize: 13) }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        setAccessibilityRole(.button)
        setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func configure(_ row: TaskListModel.Row) {
        block = row.eventBlock
        endsGroup = row.eventEndsGroup
        time = row.eventTime
        text = row.title
        ink = row.eventColor.map(Theme.calendarInk) ?? Theme.fg2
        spoken = row.eventSpoken ?? row.title
        setAccessibilityLabel(spoken)
        needsDisplay = true
    }

    /// 这一行下面到任务之间的空：底色不画到那里。
    private var gap: CGFloat {
        guard endsGroup else { return 0 }
        return block == nil ? TaskListModel.eventGroupGap : TaskListModel.eventBlockGap
    }

    private var topPadding: CGFloat {
        block == .first || block == .single ? TaskListModel.eventBlockPadding : 0
    }

    override func draw(_ dirtyRect: NSRect) {
        let left = ListMetrics.leading
        let width = bounds.width - ListMetrics.leading - ListMetrics.trailing
        guard width > 0 else { return }
        if block != nil {
            let rect = NSRect(x: left, y: 0, width: width, height: bounds.height - gap)
            let path = NSBezierPath(roundedRect: rect, xRadius: Self.radius, yRadius: Self.radius)
            // 中间的行是方的：只有整段的两头圆。
            if block == .middle || block == .last {
                path.append(NSBezierPath(rect: NSRect(x: left, y: 0, width: width, height: Self.radius)))
            }
            if block == .middle || block == .first {
                path.append(NSBezierPath(rect: NSRect(x: left, y: rect.maxY - Self.radius, width: width, height: Self.radius)))
            }
            Theme.eventBlock.setFill()
            path.fill()
        }
        var x = left + (block == nil ? 0 : Self.inset)
        let box = NSRect(x: x, y: topPadding, width: width, height: TaskListModel.eventRowHeight)
        if let time {
            let drawn = Self.attributed(time, color: ink)
            drawn.draw(in: NSRect(x: x, y: box.midY - drawn.size().height / 2,
                                  width: drawn.size().width, height: drawn.size().height))
            x += drawn.size().width + Self.timeGap
        } else {
            ink.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: box.midY - Self.barHeight / 2,
                                             width: Self.barWidth, height: Self.barHeight),
                         xRadius: 1, yRadius: 1).fill()
            x += Self.barWidth + Self.barGap
        }
        let title = Self.attributed(text, color: Theme.fg2)
        let available = max(0, left + width - x - (block == nil ? 0 : Self.inset))
        title.draw(with: NSRect(x: x, y: box.midY - title.size().height / 2, width: available, height: title.size().height),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private static func attributed(_ text: String, color: NSColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }

    override func mouseDown(with event: NSEvent) { onOpen?() }

    override func accessibilityPerformPress() -> Bool {
        onOpen?()
        return true
    }
}