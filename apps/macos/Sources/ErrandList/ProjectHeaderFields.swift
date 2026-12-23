// 项目页标题下面的几行（N15，照 Things：docs/things-reference/project-header-mac-user.png）：
// 每样东西各占一行，行上面一条细线——When（★ 今天、🌙 今晚、日期、某天）、截止日（旗子 +「截止：周三 4月21日」+ 灰色的「今天」
// 「还剩 N 天」「已过 N 天」）、标签胶囊（和卡片里同一种）。下面是备注（ProjectNotesView，不在这里）。
// 没有值的行不出现；一行都没有时连线也没有，备注直接跟在标题下面（project-notes-poster-mac.jpg）。
// 点一行打开对应的面板（When、截止日、标签），由窗口接：清除就在面板里（Things：「tap the deadline and hit the Clear button」）。
// 领域只有标签行（Things 的领域没有日期，也没有备注）。

import AppKit
import ErrandStore

@MainActor
public final class ProjectHeaderFields: NSView {
    /// 点了 When、截止日、标签那一行：窗口打开面板，挂在这一行下面。
    public var onWhen: ((NSView) -> Void)?
    public var onDeadline: ((NSView) -> Void)?
    public var onTags: ((NSView) -> Void)?
    /// 高度变了（行出现、消失，标签换行）：窗口按 fittingHeight 改约束。
    public var onHeightChange: (() -> Void)?

    let whenRow = HeaderDateRow(command: "when.jump_start")
    let deadlineRow = HeaderDateRow(command: "deadline.set")
    let tagRow = CardTagRow()
    private let tagCell = NSView()
    /// 每一行上面一条线，最后一条在备注上面。
    private let rules = (0..<4).map { _ in ThemedBackgroundView(color: Theme.line) }
    private let stack = NSStackView()
    private var notesFollow = false

    /// 日期行的高度（Things 截图里一行约是正文字高的 2.2 倍）；标签行是胶囊的高度加上下各 `tagPadding`。
    static let rowHeight: CGFloat = 26
    static let tagPadding: CGFloat = 4
    /// 最后一条线到备注文字的空隙。
    static let notesGap: CGFloat = 6

    public init() {
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        whenRow.target = self
        whenRow.action = #selector(when)
        deadlineRow.target = self
        deadlineRow.action = #selector(deadline)
        tagRow.target = self
        tagRow.action = #selector(tags)
        tagCell.translatesAutoresizingMaskIntoConstraints = false
        tagCell.addSubview(tagRow)
        let rows: [NSView] = [whenRow, deadlineRow, tagCell]
        for (rule, row) in zip(rules, rows) {
            stack.addArrangedSubview(rule)
            stack.addArrangedSubview(row)
        }
        stack.addArrangedSubview(rules[3])
        var constraints: [NSLayoutConstraint] = [
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.leading),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.trailing),
            stack.topAnchor.constraint(equalTo: topAnchor),
            whenRow.heightAnchor.constraint(equalToConstant: Self.rowHeight),
            deadlineRow.heightAnchor.constraint(equalToConstant: Self.rowHeight),
            tagCell.widthAnchor.constraint(equalTo: stack.widthAnchor),
            tagRow.leadingAnchor.constraint(equalTo: tagCell.leadingAnchor),
            tagRow.trailingAnchor.constraint(equalTo: tagCell.trailingAnchor),
            tagRow.topAnchor.constraint(equalTo: tagCell.topAnchor, constant: Self.tagPadding),
            tagRow.bottomAnchor.constraint(equalTo: tagCell.bottomAnchor, constant: -Self.tagPadding),
        ]
        for rule in rules {
            rule.translatesAutoresizingMaskIntoConstraints = false
            constraints.append(rule.heightAnchor.constraint(equalToConstant: 1))
            constraints.append(rule.widthAnchor.constraint(equalTo: stack.widthAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        update(when: nil, deadline: nil, tags: [], today: .today(), notesFollow: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// 和备注、标题的图标对齐（ProjectNotesView 同样的边距）。
    public static let leading: CGFloat = 18 + ListMetrics.leadingInset
    public static let trailing: CGFloat = 40

    /// `when` 是收件箱、随时或 nil（领域、别的列表）时没有 When 行。`notesFollow`：下面还有备注（项目），最后一行下面再画一条线。
    public func update(when: When?, deadline: LocalDay?, tags: [String], today: LocalDay, notesFollow: Bool) {
        if let (symbol, text) = Self.whenText(when, today: today) {
            whenRow.show(symbol: symbol, text: text, spoken: L10n.format("card.open_when", text))
            whenRow.isHidden = false
        } else {
            whenRow.isHidden = true
        }
        if let deadline {
            let due = deadline <= today
            let text = L10n.format("card.deadline", Self.deadlineDate(deadline, today: today))
            let detail = Self.relative(deadline, today: today)
            deadlineRow.show(symbol: .deadline, tint: due ? Theme.deadlineIcon : Theme.fg2, text: text, detail: detail,
                             textColor: due ? Theme.deadlineText : Theme.fg,
                             spoken: "\(L10n.format("card.open_deadline", Self.deadlineDate(deadline, today: today)))，\(detail)")
            deadlineRow.isHidden = false
        } else {
            deadlineRow.isHidden = true
        }
        tagRow.show(tags)
        tagRow.isHidden = tags.isEmpty
        tagCell.isHidden = tags.isEmpty
        self.notesFollow = notesFollow
        for (rule, row) in zip(rules, [whenRow, deadlineRow, tagCell] as [NSView]) { rule.isHidden = row.isHidden }
        rules[3].isHidden = !notesFollow || visibleRows.isEmpty
        onHeightChange?()
    }

    private var visibleRows: [NSView] { [whenRow, deadlineRow, tagCell].filter { !$0.isHidden } }

    /// 窗口给这一块的高度：看得见的行和线；一行都没有时 0。
    public var fittingHeight: CGFloat {
        var h: CGFloat = 0
        if !whenRow.isHidden { h += Self.rowHeight }
        if !deadlineRow.isHidden { h += Self.rowHeight }
        if !tagCell.isHidden {
            let width = max(bounds.width - Self.leading - Self.trailing, 200)
            let lines = CardTagRow.lines(titles: tagRow.titles, caret: false, width: width)
            h += CardTagRow.height(lines: max(lines, 1)) + 2 * Self.tagPadding
        }
        return h + CGFloat(ruleCount) + (rules[3].isHidden ? 0 : Self.notesGap)
    }

    var ruleCount: Int { rules.filter { !$0.isHidden }.count }

    public override func layout() {
        super.layout()
        onHeightChange?()
    }

    @objc private func when() { onWhen?(whenRow) }
    @objc private func deadline() { onDeadline?(deadlineRow) }
    @objc private func tags() { onTags?(tagRow) }

    /// When 行：今天（或更早）★ 今天、今晚 🌙、以后的日子是日历和「周二 12月22日」（不是今年再加年份）、某天。
    static func whenText(_ when: When?, today: LocalDay) -> (ThingsSymbol, String)? {
        switch when {
        case .on(let day, true)? where day <= today: (.evening, L10n["section.evening"])
        case .on(let day, _)? where day <= today: (.today, L10n["row.today"])
        case .on(let day, _)?: (.upcoming, longDate(day, today: today))
        case .someday?: (.someday, L10n["view.someday"])
        default: nil
        }
    }

    private static func longDate(_ day: LocalDay, today: LocalDay) -> String {
        DateSuggestionText.longDate(day, key: day.year == today.year ? "date_field.date_title_this_year" : "date_field.date_title")
    }

    /// 截止日：今年写星期和月日（Things「Deadline: Wed, Apr 21」），别的年份写年月日（「Deadline: Mar 10, 2026」）。
    static func deadlineDate(_ day: LocalDay, today: LocalDay) -> String {
        day.year == today.year ? longDate(day, today: today) : RowFormat.deadlineDate(day)
    }

    /// 截止日后面的灰字（Things：「today」「N days left」「N days ago」）。
    static func relative(_ day: LocalDay, today: LocalDay) -> String {
        let days = today.days(until: day)
        switch days {
        case 0: return L10n["project_header.due_today"]
        case 1: return L10n["project_header.day_left"]
        case -1: return L10n["project_header.day_ago"]
        case ..<0: return L10n.format("project_header.days_ago", -days)
        default: return L10n.format("project_header.days_left", days)
        }
    }
}

/// 表头里的一行日期：图标 + 文字 + 灰色补充，整行是一个按钮（点了打开面板）。
final class HeaderDateRow: NSButton {
    private(set) var text = ""
    private(set) var detail = ""
    private(set) var textColor = Theme.fg

    init(command: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageLeading
        imageHugsTitle = true
        alignment = .left
        identifier = NSUserInterfaceItemIdentifier(command)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// 彩色符号（今天、今晚、计划、某天）自带颜色；截止日的旗子按 `tint` 着色。
    func show(symbol: ThingsSymbol, tint: NSColor? = nil, text: String, detail: String = "", textColor: NSColor = Theme.fg,
              spoken: String) {
        self.text = text
        self.detail = detail
        self.textColor = textColor
        image = symbol.image(size: 14)
        contentTintColor = tint
        let title = NSMutableAttributedString(string: " \(text)", attributes: [.font: Theme.Font.body, .foregroundColor: textColor])
        if !detail.isEmpty {
            title.append(NSAttributedString(string: "    \(detail)", attributes: [.font: Theme.Font.body, .foregroundColor: Theme.textPlaceholder]))
        }
        attributedTitle = title
        setAccessibilityLabel(spoken)
    }
}
