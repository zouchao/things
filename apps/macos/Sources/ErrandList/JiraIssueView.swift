// Jira 工单那一行（N51）。照 CalendarEventView 的只读行量（quickfind-lists-311.png，1px = 1pt）：
// 字号 13、行距 16，没有复选框、不能选中、不能拖；点一下跳浏览器 https://<site>/browse/<KEY>。
//
// 左边是状态色点（Jira 的 statusCategory：待办灰蓝、进行中蓝、完成绿）＋工单号（同一个颜色），
// 再是灰色的摘要；最右边是到期，今天到期／已过期用截止日的红（和任务行同一套说法）。
// Things 没有「外部工单」列表，这一行的排法是 Errand 自己的：只读行的字号、行距、左边距照事件行，
// 右边的到期照「有截止日期」列表（deadlines-list-mac-user.png）。

import AppKit
import ErrandCommands
import ErrandStore

final class JiraIssueView: NSTableCellView {
    var onOpen: (() -> Void)?
    private var key = ""
    private var summary = ""
    private var ink: NSColor = Theme.jiraStatusNew
    private var due: RowFormat.Deadline?
    private var spoken = ""

    /// 状态色点：6pt 的圆，离工单号 6；工单号离摘要 6（事件行的时间离标题也是 6）。
    static let dotSide: CGFloat = 6
    static let dotGap: CGFloat = 6
    static let keyGap: CGFloat = 6
    /// 到期和摘要之间至少留这么多，摘要先截断。
    static let dueGap: CGFloat = 12
    static var font: NSFont { .systemFont(ofSize: 13) }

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
        key = row.jira?.key ?? ""
        summary = row.title
        ink = Theme.jiraStatus(row.jira?.statusCategory ?? "new")
        due = row.deadline
        spoken = row.jiraSpoken ?? row.title
        setAccessibilityLabel(spoken)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let left = ListMetrics.leading
        let right = bounds.width - ListMetrics.trailing
        guard right > left else { return }
        let middle = bounds.height / 2
        var x = left
        ink.setFill()
        NSBezierPath(ovalIn: NSRect(x: x, y: middle - Self.dotSide / 2, width: Self.dotSide, height: Self.dotSide)).fill()
        x += Self.dotSide + Self.dotGap
        let number = Self.attributed(key, color: ink)
        number.draw(in: NSRect(x: x, y: middle - number.size().height / 2,
                               width: number.size().width, height: number.size().height))
        x += number.size().width + Self.keyGap
        // 到期靠右（「有截止日期」列表那样）：摘要先让位给它。
        var available = max(0, right - x)
        if let due {
            let text = Self.attributed(due.text, color: due.isDue ? Theme.deadlineText : Theme.fg2)
            let width = min(text.size().width, available)
            text.draw(with: NSRect(x: right - width, y: middle - text.size().height / 2,
                                   width: width, height: text.size().height),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            available = max(0, available - width - Self.dueGap)
        }
        let title = Self.attributed(summary, color: Theme.fg2)
        title.draw(with: NSRect(x: x, y: middle - title.size().height / 2, width: available, height: title.size().height),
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

/// 一条工单都没有时的那一行（空态）。和「移出列表」的提示条不同：没有「好」按钮，就是一句说明。
final class JiraEmptyView: NSTableCellView {
    private let label = NSTextField(wrappingLabelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.textColor = Theme.textPlaceholder
        label.font = .systemFont(ofSize: 13)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ListMetrics.leading),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ListMetrics.trailing),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 8),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func configure(title: String) {
        label.stringValue = title
        setAccessibilityLabel(title)
    }
}