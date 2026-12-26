// 项目页标题下面的几行（N15，照 Things：docs/things-reference/project-header-mac-user.png）：
// 每样东西各占一行，行上面一条细线——When（★ 今天、🌙 今晚、日期、某天）、截止日（旗子 +「截止：周三 4月21日」+ 灰色的「今天」
// 「还剩 N 天」「已过 N 天」）、标签胶囊（和卡片里同一种）。下面是备注（ProjectNotesView，不在这里）。
// 没有值的行不出现；一行都没有时连线也没有，备注直接跟在标题下面（project-notes-poster-mac.jpg）。
// 点 When、截止日打开对应的面板，由窗口接：清除就在面板里（Things：「tap the deadline and hit the Clear button」）；
// 鼠标移到截止日上还有一个 ×（N29，Things 的日期行）。标签在这一行里直接打字（N29，tags-tagginglists-mac.jpg）：和卡片
// 同一个输入框、下拉列表和规则（TagFieldEditor），还没有标签时这一行只在编辑时出现。
// 领域只有标签行（Things 的领域没有日期，也没有备注）。

import AppKit
import ErrandStore

@MainActor
public final class ProjectHeaderFields: NSView {
    /// 点了 When、截止日那一行：窗口打开面板，挂在这一行下面。
    public var onWhen: ((NSView) -> Void)?
    public var onDeadline: ((NSView) -> Void)?
    /// 截止日的 ×。
    public var onClearDeadline: (() -> Void)?
    /// 标签行里打上、新建、去掉一个标签（ID；新建是名字）：窗口写库，然后 `update`。
    public var onApplyTag: ((String) -> Void)?
    public var onCreateTag: ((String) -> Void)?
    public var onRemoveTag: ((String) -> Void)?
    /// 标签编辑结束、焦点还在输入框里：窗口把它交还给列表。
    public var onReturnFocus: (() -> Void)?
    /// 高度变了（行出现、消失，标签换行）：窗口按 fittingHeight 改约束。
    public var onHeightChange: (() -> Void)?

    let whenRow = HeaderDateRow(command: "when.jump_start")
    let deadlineRow = HeaderDateRow(command: "deadline.set")
    let tagRow = CardTagRow()
    let tagField = TagFieldEditor()
    let tagPanel = TagSuggestionPanel()
    private var tagPopup: PopupStack.Entry?
    /// 现在显示的列表：换了列表就结束标签编辑。
    private var list: ViewID?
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
        deadlineRow.onRemove = { [weak self] in self?.onClearDeadline?() }
        tagRow.target = self
        tagRow.action = #selector(tags)
        tagRow.onPillClick = { [weak self] in self?.beginTagEditing(selecting: $0) }
        tagField.row = tagRow
        tagField.panel = tagPanel
        tagField.input.dock(false)
        tagField.input.field.placeholderString = L10n["card.tags"]
        tagField.onApply = { [weak self] in self?.onApplyTag?($0) }
        tagField.onCreate = { [weak self] in self?.onCreateTag?($0) }
        tagField.onRemove = { [weak self] in self?.onRemoveTag?($0) }
        tagField.onEnd = { [weak self] in self?.endTagEditing(returnFocus: $0) }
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
        update(list: nil, when: nil, reminder: nil, deadline: nil, tags: [], allTags: [], today: .today(), notesFollow: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// 左边和标题的图标对齐；右边比分组标题的线缩进 10 点（Things）。备注（ProjectNotesView）用同样的边距。
    public static let leading: CGFloat = 18 + ListMetrics.leadingInset
    public static let trailing: CGFloat = 22

    /// `when` 是收件箱、随时或 nil（领域、别的列表）时没有 When 行；`reminder`（HH:MM）跟在 When 后面。
    /// `notesFollow`：下面还有备注（项目），最后一行下面再画一条线。
    public func update(list: ViewID?, when: When?, reminder: String?, deadline: LocalDay?, tags: [TagInfo], allTags: [TagInfo],
                       today: LocalDay, notesFollow: Bool) {
        if list != self.list { endTagEditing(returnFocus: false) }
        self.list = list
        if let (symbol, text) = Self.whenText(when, today: today) {
            let spoken = reminder.map { "\(text)，\(L10n.format("row.reminder_spoken", $0))" } ?? text
            whenRow.show(symbol: symbol, text: text, reminder: reminder, spoken: L10n.format("card.open_when", spoken))
            whenRow.isHidden = false
        } else {
            whenRow.isHidden = true
        }
        if let deadline {
            let due = deadline <= today
            let date = Self.deadlineDate(deadline, today: today)
            let detail = Self.relative(deadline, today: today)
            deadlineRow.show(symbol: .deadline, tint: due ? Theme.deadlineIcon : Theme.fg2, text: L10n.format("card.deadline", date),
                             detail: detail, textColor: due ? Theme.deadlineText : Theme.fg,
                             spoken: "\(L10n.format("card.open_deadline", date))，\(detail)",
                             removeLabel: L10n.format("card.remove_deadline", date))
            deadlineRow.isHidden = false
        } else {
            deadlineRow.isHidden = true
        }
        tagField.applied = tags
        tagField.choices = allTags
        tagRow.show(tags.map(\.title))
        self.notesFollow = notesFollow
        layoutRows()
        if tagField.isEditing { tagField.updateSuggestions() }
    }

    /// 标签行在有标签或正在编辑时出现；线跟着看得见的行。
    private func layoutRows() {
        let showsTags = !tagField.applied.isEmpty || tagField.isEditing
        tagRow.isHidden = !showsTags
        tagCell.isHidden = !showsTags
        for (rule, row) in zip(rules, [whenRow, deadlineRow, tagCell] as [NSView]) { rule.isHidden = row.isHidden }
        rules[3].isHidden = !notesFollow || visibleRows.isEmpty
        onHeightChange?()
    }

    /// 在标签行里打字（点标签行、··· 菜单的「标签…」、标题里按 ⇧⌘T）；`index`：点的那个胶囊，选中它。
    public func beginTagEditing(selecting index: Int? = nil) {
        if !tagField.isEditing {
            tagField.isEditing = true
            tagRow.setCaret(tagField.input)
            layoutRows()
            // 点标签行和下拉列表以外的地方就结束，这一下被吞掉（和卡片一样，N21）。
            tagPopup = PopupStack.shared.open(windows: [tagPanel], kind: .popover, takesKey: false, over: nil,
                                              contains: { [weak self] window, point in
                guard let self else { return false }
                return window === tagPanel || window === tagRow.window && tagRow.convert(tagRow.bounds, to: nil).contains(point)
            }) { [weak self] _ in
                self?.tagPopup = nil
                self?.endTagEditing(returnFocus: true)
            }
        }
        window?.layoutIfNeeded()
        tagField.focus()
        tagRow.selectedIndex = index
    }

    private func endTagEditing(returnFocus: Bool) {
        guard tagField.isEditing else { return }
        tagField.isEditing = false
        if let tagPopup {
            self.tagPopup = nil
            PopupStack.shared.remove(tagPopup)
        }
        tagPanel.hide()
        if returnFocus { onReturnFocus?() }
        tagField.input.field.stringValue = ""
        tagRow.selectedIndex = nil
        tagRow.setCaret(nil)
        layoutRows()
    }

    private var visibleRows: [NSView] { [whenRow, deadlineRow, tagCell].filter { !$0.isHidden } }

    /// 窗口给这一块的高度：看得见的行和线；一行都没有时 0。
    public var fittingHeight: CGFloat {
        var h: CGFloat = 0
        if !whenRow.isHidden { h += Self.rowHeight }
        if !deadlineRow.isHidden { h += Self.rowHeight }
        if !tagCell.isHidden {
            let width = max(bounds.width - Self.leading - Self.trailing, 200)
            let lines = CardTagRow.lines(titles: tagRow.titles, caret: tagField.isEditing, width: width)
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
    @objc private func tags() { beginTagEditing() }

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

/// 表头里的一行日期：图标 + 文字（+ 提醒的铃铛和时刻、灰色补充），整行是一个按钮（点了打开面板）。
/// 有 `onRemove` 的那一行，鼠标移上去时文字后面出现 ×（Things：不在行上时没有）。
final class HeaderDateRow: NSButton {
    private(set) var text = ""
    private(set) var reminder: String?
    private(set) var detail = ""
    private(set) var textColor = Theme.fg
    let removeButton = NSButton()
    var onRemove: (() -> Void)?

    private static let removeSize: CGFloat = 16
    private static let removeGap: CGFloat = 8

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
        removeButton.isBordered = false
        removeButton.bezelStyle = .regularSquare
        removeButton.imagePosition = .imageOnly
        removeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        removeButton.contentTintColor = Theme.fg2
        removeButton.target = self
        removeButton.action = #selector(remove)
        // 只在悬停时出现，读屏走整行的自定义动作。
        removeButton.setAccessibilityElement(false)
        removeButton.isHidden = true
        addSubview(removeButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// 彩色符号（今天、今晚、计划、某天）自带颜色；截止日的旗子按 `tint` 着色。
    func show(symbol: ThingsSymbol, tint: NSColor? = nil, text: String, reminder: String? = nil, detail: String = "",
              textColor: NSColor = Theme.fg, spoken: String, removeLabel: String? = nil) {
        self.text = text
        self.reminder = reminder
        self.detail = detail
        self.textColor = textColor
        image = symbol.image(size: 14)
        contentTintColor = tint
        let attrs: [NSAttributedString.Key: Any] = [.font: Theme.Font.body, .foregroundColor: textColor]
        let title = NSMutableAttributedString(string: " \(text)", attributes: attrs)
        if let reminder { title.append(CardDateRow.reminderText(reminder, color: textColor, attributes: attrs)) }
        if !detail.isEmpty {
            title.append(NSAttributedString(string: "    \(detail)", attributes: [.font: Theme.Font.body, .foregroundColor: Theme.textPlaceholder]))
        }
        attributedTitle = title
        setAccessibilityLabel(spoken)
        removeButton.toolTip = removeLabel
        setAccessibilityCustomActions(removeLabel.map { label in
            [NSAccessibilityCustomAction(name: label) { [weak self] in
                self?.remove()
                return true
            }]
        })
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// 文字后面一直留着 × 的位置：它出现时文字不动。
    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        if onRemove != nil { size.width += Self.removeGap + Self.removeSize }
        return size
    }

    override func layout() {
        super.layout()
        removeButton.frame = NSRect(x: super.intrinsicContentSize.width + Self.removeGap, y: (bounds.height - Self.removeSize) / 2,
                                    width: Self.removeSize, height: Self.removeSize)
    }

    @objc private func remove() { onRemove?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { removeButton.isHidden = onRemove == nil }
    override func mouseExited(with event: NSEvent) { removeButton.isHidden = true }

    /// 这一行没了（× 就是把它去掉的）：撤销回来时不再是悬停的样子。
    override func viewDidHide() {
        super.viewDidHide()
        removeButton.isHidden = true
    }
}
