// 任务行（ui-design.md §5.1）、展开的卡片（§5.2）和分组标题。只负责显示和把用户输入交给控制器；
// 颜色全部来自 Theme 的语义 token。

import AppKit
import DaybookStore

/// 行背景：悬停 `--line` 30%、选中 `--select`。展开的卡片自己画背景，这里不画选中色。
final class TaskTableRowView: NSTableRowView {
    /// 单元格始终和行一样高。默认的自动缩放按「行视图变了多少，单元格跟着变多少」：重载时单元格已经是
    /// 目标高度，行高动画再把差值加一遍 —— 展开时单元格比行高出一截（标题和备注被挤出可见区域），
    /// 收起时被压成 0（空白新行）。这里直接把单元格设成行的大小。
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        fitCells()
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        fitCells()
    }

    private func fitCells() {
        for case let cell as NSTableCellView in subviews where cell.frame.height != bounds.height || cell.frame.minY != 0 {
            cell.frame = NSRect(x: cell.frame.minX, y: 0, width: cell.frame.width, height: bounds.height)
        }
    }

    var isCard = false { didSet { needsDisplay = true } }
    /// 计划中的重复期次（§5.1）：预测行虚线框，副本实线框。
    var repeatStyle: RepeatStyle? { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func drawBackground(in dirtyRect: NSRect) {
        drawRepeatFrame()
        guard hovering, !isSelected, !isCard else { return }
        Theme.line.withAlphaComponent(0.3).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 6, yRadius: 6).fill()
    }

    private func drawRepeatFrame() {
        guard !isCard, let style = repeatStyle, style != .template else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 4.5, dy: 2.5), xRadius: 6, yRadius: 6)
        path.lineWidth = 1
        if style == .forecast { path.setLineDash([4, 3], count: 2, phase: 0) }
        Theme.controlBorder.setStroke()
        path.stroke()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard !isCard else { return }
        Theme.select.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 6, yRadius: 6).fill()
    }

    // 选中色是浅色，行内文字不反白
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// 卡片里的输入交给控制器。
@MainActor
protocol TaskCardDelegate: AnyObject {
    func card(_ id: TaskID, didChangeTitle title: String)
    func card(_ id: TaskID, didChangeNotes notes: String)
    func cardDidRequestClose(_ id: TaskID)
    func card(_ id: TaskID, didToggleStatus alternate: Bool)
    func card(_ id: TaskID, didRemoveChip chip: TaskCellView.Chip)
    func cardDidRequestMove(_ id: TaskID)
    /// 副本卡片里的「打开模板」（§5.7）。
    func cardDidRequestTemplate(_ id: TaskID)
    /// 卡片右下角的图标（日期、标签、截止日）：发和菜单、快捷键同一条命令。
    func card(_ id: TaskID, didRequestCommand command: String)
    /// 右下角的清单图标：显示第一格并把焦点放进去。
    func cardDidRequestChecklist(_ id: TaskID)
}

/// 一行任务。折叠时是一行（复选框、星标、标题、备注图标、元信息），展开时变成卡片。
final class TaskCellView: NSTableCellView, NSTextFieldDelegate, NSTextViewDelegate {
    enum Chip { case when, deadline, reminder }

    weak var delegate: TaskCardDelegate?
    private(set) var rowID: TaskID = ""

    let checkbox = NSButton()
    private let star = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    private let notesIcon = NSImageView()
    /// 模板用循环箭头（§5.1）。
    private let repeatIcon = NSImageView()
    /// 卡片里标明「模板」或「仅此副本」，副本可跳到模板（§5.7）。
    let repeatChip = NSButton()
    private let meta = NSStackView()
    private let deadlineLabel = NSTextField(labelWithString: "")
    private let deadlineFlag = NSImageView()
    /// 铃铛 + HH:MM（ui-design §5.8）。
    private let reminderIcon = NSImageView()
    private let reminderLabel = NSTextField(labelWithString: "")
    private let containerLabel = NSTextField(labelWithString: "")
    /// 「2/5」与标签名（T15、T16）。
    let checklistLabel = NSTextField(labelWithString: "")
    let tagsLabel = NSTextField(labelWithString: "")
    /// 卡片里的清单（T15）：每项一个圆形复选框和输入框，最后一行新建。文字和备注文字左对齐，复选框在左边的空白里。
    let checklistStack = NSStackView()
    let newChecklistField = PasteAwareTextField()
    /// 新建那一格：左边一个空心圆，「清单项」和清单文字对齐。
    private(set) lazy var newChecklistRow = ChecklistRowView(box: nil, field: newChecklistField)
    private(set) var checklistRows: [(id: String, box: ChecklistCheckbox, field: PasteAwareTextField)] = []
    /// 每项现在的标题：失焦时没改就不提交（否则 Tab 经过每一项都写一次库）。
    private var checklistTitles: [String: String] = [:]
    var onChecklistToggle: ((String) -> Void)?
    var onChecklistRename: ((String, String) -> Void)?
    var onChecklistAdd: ((String) -> Void)?
    /// 粘贴列表变成清单（ui-design §5.19）；返回 true 表示已转换，不再粘贴文本。
    var onPaste: ((String, PasteTarget) -> Bool)?

    // 卡片
    /// 背景跟着外观走（ThemedBackgroundView）：不能在配置时设一次 cgColor。
    let card = ThemedBackgroundView(color: Theme.bg)
    /// 当前画的是展开的卡片（而不是一行）。
    var isShowingCard: Bool { !card.isHidden }
    let titleField = NSTextField()
    let notesView = CardNotesView()
    private let notesScroll = NotesScrollView()
    let whenChip = NSButton()
    let deadlineChip = NSButton()
    let reminderChip = NSButton()
    let moveButton = NSButton()
    /// 右下角：只为还没设置的属性放图标（Things 的卡片；ui-design §5.2）。点了打开对应的编辑。
    let addWhenButton = NSButton()
    let addTagsButton = NSButton()
    let addChecklistButton = NSButton()
    let addDeadlineButton = NSButton()
    private lazy var iconBar = NSStackView(views: [addWhenButton, addTagsButton, addChecklistButton, addDeadlineButton])
    private var collapsedConstraints: [NSLayoutConstraint] = []
    private var expandedConstraints: [NSLayoutConstraint] = []

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func symbol(_ name: String, _ label: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: label)
    }

    private func build() {
        // 复选框 16×16，热区 28×28（§4.3）。图标随状态变化：方框 / 勾 / ×
        checkbox.isBordered = false
        checkbox.bezelStyle = .regularSquare
        checkbox.imagePosition = .imageOnly
        checkbox.imageScaling = .scaleProportionallyDown
        checkbox.target = self
        checkbox.action = #selector(toggleStatus)
        checkbox.setAccessibilityRole(.checkBox)

        star.image = symbol("star.fill", L10n["row.today"])
        star.contentTintColor = Theme.today
        notesIcon.image = symbol("doc.text", L10n["row.has_notes"])
        notesIcon.contentTintColor = Theme.fg2
        repeatIcon.image = symbol("arrow.triangle.2.circlepath", L10n["repeat.badge.template"])
        repeatIcon.contentTintColor = Theme.fg2
        deadlineFlag.image = symbol("flag.fill", L10n["row.deadline"])
        deadlineFlag.contentTintColor = Theme.deadlineIcon
        reminderIcon.image = symbol("bell", L10n["reminder.picker.title"])
        reminderIcon.contentTintColor = Theme.fg2

        titleLabel.font = Theme.Font.body
        titleLabel.textColor = Theme.fg
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for label in [deadlineLabel, containerLabel, checklistLabel, tagsLabel, reminderLabel] {
            label.font = Theme.Font.meta
            label.textColor = Theme.fg2
        }
        meta.orientation = .horizontal
        meta.spacing = 4
        meta.addArrangedSubview(checklistLabel)
        meta.setCustomSpacing(12, after: checklistLabel)
        meta.addArrangedSubview(tagsLabel)
        meta.setCustomSpacing(12, after: tagsLabel)
        meta.addArrangedSubview(reminderIcon)
        meta.addArrangedSubview(reminderLabel)
        meta.setCustomSpacing(12, after: reminderLabel)
        meta.addArrangedSubview(deadlineFlag)
        meta.addArrangedSubview(deadlineLabel)
        meta.setCustomSpacing(12, after: deadlineLabel)
        meta.addArrangedSubview(containerLabel)
        meta.setContentHuggingPriority(.required, for: .horizontal)

        // 卡片：圆角 8 + 阴影（§4.3）
        card.layer?.cornerRadius = 8
        card.shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 8
            s.shadowOffset = NSSize(width: 0, height: -2)
            s.shadowColor = NSColor.shadowColor.withAlphaComponent(0.12)
            return s
        }()
        titleField.font = Theme.Font.body
        titleField.textColor = Theme.fg
        titleField.isBordered = false
        titleField.drawsBackground = false
        titleField.focusRingType = .none
        titleField.placeholderString = L10n["row.untitled"]
        titleField.delegate = self
        titleField.setAccessibilityLabel(L10n["card.title"])

        notesView.isRichText = false
        notesView.font = Theme.Font.meta
        notesView.textColor = Theme.fg
        notesView.insertionPointColor = Theme.fg
        notesView.drawsBackground = false
        notesView.delegate = self
        notesView.setAccessibilityLabel(L10n["card.notes"])
        notesView.placeholderText = L10n["card.notes"]
        // 备注文字和标题文字左对齐（Things 一样）：备注框和标题输入框的文字区左边重合，行片段不再缩进。
        notesView.textContainer?.lineFragmentPadding = 0
        notesView.isVerticallyResizable = true
        notesView.textContainer?.widthTracksTextView = true
        notesScroll.documentView = notesView
        notesScroll.drawsBackground = false
        notesScroll.hasVerticalScroller = true
        notesScroll.autohidesScrollers = true

        for chip in [whenChip, deadlineChip, reminderChip, moveButton, repeatChip] {
            chip.bezelStyle = .inline
            chip.font = Theme.Font.meta
            chip.target = self
        }
        whenChip.action = #selector(removeWhen)
        deadlineChip.action = #selector(removeDeadline)
        reminderChip.action = #selector(removeReminder)
        moveButton.image = symbol("arrow.right", L10n["command.todo.move"])
        moveButton.title = ""
        moveButton.toolTip = "\(L10n["command.todo.move"])  ⇧⌘M"
        moveButton.action = #selector(requestMove)
        repeatChip.action = #selector(openTemplate)
        moveButton.setAccessibilityLabel(L10n["command.todo.move"])
        for (button, symbolName, command, label) in [
            (addWhenButton, "calendar", "when.jump_start", L10n["command.when.jump_start"]),
            (addTagsButton, "tag", "tags.edit", L10n["command.tags.edit"]),
            (addChecklistButton, "checklist", "checklist.add", L10n["command.checklist.add"]),
            (addDeadlineButton, "flag", "deadline.set", L10n["command.deadline.set"]),
        ] {
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.imagePosition = .imageOnly
            button.image = symbol(symbolName, label)
            button.contentTintColor = Theme.fg2
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.identifier = NSUserInterfaceItemIdentifier(command)
            button.target = self
            button.action = #selector(iconPressed(_:))
        }
        iconBar.orientation = .horizontal
        iconBar.spacing = 10

        for view in [checkbox, star, titleLabel, notesIcon, repeatIcon, meta, card] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        checklistStack.orientation = .vertical
        // 不显示清单时把各行藏起来：藏起来的行不占高度，备注和底部一行之间不留清单的空。
        checklistStack.detachesHiddenViews = true
        checklistStack.alignment = .leading
        checklistStack.spacing = 0
        checklistStack.setAccessibilityLabel(L10n["card.checklist"])
        styleChecklistField(newChecklistField)
        newChecklistField.placeholderAttributedString = NSAttributedString(string: L10n["checklist.placeholder"], attributes: [
            .font: Theme.Font.meta, .foregroundColor: Theme.textPlaceholder,
        ])
        newChecklistField.setAccessibilityPlaceholderValue(L10n["checklist.placeholder"])
        newChecklistField.onTab = { [weak self] backwards in
            guard let self else { return false }
            return focusNext(from: newChecklistField, backwards: backwards)
        }
        newChecklistField.onCommit = { [weak self] text in
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            self?.newChecklistField.stringValue = ""
            self?.onChecklistAdd?(text)
        }
        newChecklistField.onPaste = { [weak self] text in self?.onPaste?(text, .checklist) ?? false }
        notesView.onPaste = { [weak self] text in self?.onPaste?(text, .notes) ?? false }
        for view in [titleField, notesScroll, checklistStack, whenChip, deadlineChip, reminderChip, moveButton, repeatChip, iconBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(view)
        }
        // 卡片在复选框之下，复选框在两种状态下都可用
        addSubview(checkbox, positioned: .above, relativeTo: card)

        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            checkbox.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            checkbox.widthAnchor.constraint(equalToConstant: 28),
            checkbox.heightAnchor.constraint(equalToConstant: 28),
            star.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: 2),
            star.centerYAnchor.constraint(equalTo: checkbox.centerYAnchor),
            star.widthAnchor.constraint(equalToConstant: 12),
            titleLabel.centerYAnchor.constraint(equalTo: checkbox.centerYAnchor),
            notesIcon.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
            notesIcon.centerYAnchor.constraint(equalTo: checkbox.centerYAnchor),
            notesIcon.widthAnchor.constraint(equalToConstant: 12),
            repeatIcon.leadingAnchor.constraint(equalTo: notesIcon.trailingAnchor, constant: 4),
            repeatIcon.centerYAnchor.constraint(equalTo: checkbox.centerYAnchor),
            repeatIcon.widthAnchor.constraint(equalToConstant: 12),
            meta.leadingAnchor.constraint(greaterThanOrEqualTo: repeatIcon.trailingAnchor, constant: 8),
            meta.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            meta.centerYAnchor.constraint(equalTo: checkbox.centerYAnchor),

            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.cardInset),
            card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.cardInset),
            card.topAnchor.constraint(equalTo: topAnchor, constant: 0),
            card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            titleField.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: Self.textLeading),
            titleField.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -Self.textTrailing),
            titleField.topAnchor.constraint(equalTo: card.topAnchor, constant: 7),
            notesScroll.leadingAnchor.constraint(equalTo: titleField.leadingAnchor),
            notesScroll.trailingAnchor.constraint(equalTo: titleField.trailingAnchor),
            notesScroll.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 4),
            notesScroll.bottomAnchor.constraint(equalTo: checklistStack.topAnchor, constant: -4),
            // 清单文字的起点 = 备注文字的起点：备注框左边 + 文字的内边距，再减去复选框那一栏。
            checklistStack.leadingAnchor.constraint(equalTo: notesScroll.leadingAnchor,
                                                    constant: notesTextOffset - ChecklistRowView.textInset),
            checklistStack.trailingAnchor.constraint(equalTo: titleField.trailingAnchor),
            checklistStack.bottomAnchor.constraint(equalTo: whenChip.topAnchor, constant: -6),
            whenChip.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            whenChip.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            // 底部一行固定高：卡片高度由 TaskListModel 按内容算，这里不能随按钮样式变。
            whenChip.heightAnchor.constraint(equalToConstant: 18),
            deadlineChip.leadingAnchor.constraint(equalTo: whenChip.trailingAnchor, constant: 8),
            deadlineChip.centerYAnchor.constraint(equalTo: whenChip.centerYAnchor),
            reminderChip.leadingAnchor.constraint(equalTo: deadlineChip.trailingAnchor, constant: 8),
            reminderChip.centerYAnchor.constraint(equalTo: whenChip.centerYAnchor),
            moveButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            moveButton.centerYAnchor.constraint(equalTo: whenChip.centerYAnchor),
            iconBar.trailingAnchor.constraint(equalTo: moveButton.leadingAnchor, constant: -12),
            iconBar.centerYAnchor.constraint(equalTo: whenChip.centerYAnchor),
            repeatChip.trailingAnchor.constraint(equalTo: iconBar.leadingAnchor, constant: -8),
            repeatChip.centerYAnchor.constraint(equalTo: whenChip.centerYAnchor),
        ])
        let titleLeadingStar = titleLabel.leadingAnchor.constraint(equalTo: star.trailingAnchor, constant: 4)
        titleLeadingStar.priority = .defaultHigh
        titleLeadingStar.isActive = true
        textField = titleLabel

        // Tab 顺序（UI04）：标题 → 备注 → 清单各项 → 新建清单项 → 芯片 → 图标 → 按钮。
        // 标题和备注里的 Tab 由 focusNext 按 cardTabOrder 处理；按钮之间靠 key view 链
        whenChip.nextKeyView = deadlineChip
        deadlineChip.nextKeyView = reminderChip
        reminderChip.nextKeyView = repeatChip
        repeatChip.nextKeyView = moveButton
        moveButton.nextKeyView = titleField
    }

    private static let cardInset: CGFloat = 2
    private static let textLeading: CGFloat = 36
    private static let textTrailing: CGFloat = 12

    /// 宽 `cellWidth` 的单元格里，备注框要多高才放得下 `notes`：按实际排版的行数，至少一行（空的时候是灰色提示），
    /// 最多 maxNotesLines 行，再多就在框里滚动。行高由 TaskListModel 按这个高度算。
    static func notesHeight(for notes: String, cellWidth: CGFloat) -> CGFloat {
        let line = TaskListModel.notesLineHeight
        let width = cellWidth - 2 * cardInset - textLeading - textTrailing
        guard !notes.isEmpty, width > 0 else { return line }
        let storage = NSTextStorage(string: notes, attributes: [.font: Theme.Font.meta])
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let used = ceil(layout.usedRect(for: container).height)
        return min(max(used, line), CGFloat(TaskListModel.maxNotesLines) * line)
    }

    /// 备注文字离备注框左边多远（文字容器的内边距 + 行片段的内边距）。
    private var notesTextOffset: CGFloat {
        notesView.textContainerInset.width + (notesView.textContainer?.lineFragmentPadding ?? 0)
    }

    /// 备注文字在这个单元格里的 x。
    var notesTextX: CGFloat { notesView.convert(NSPoint(x: notesTextOffset, y: 0), to: self).x }

    /// 清单文字在这个单元格里的 x（各行一样，取新建那一格）。
    var checklistTextX: CGFloat { newChecklistRow.convert(NSPoint(x: ChecklistRowView.textInset, y: 0), to: self).x }

    /// 按 cardTabOrder 把焦点移到下一个（或上一个）控件。
    @discardableResult
    func focusNext(from current: NSView, backwards: Bool = false) -> Bool {
        let order = cardTabOrder
        guard let i = order.firstIndex(where: { current === $0 || current.isDescendant(of: $0) }) else { return false }
        let next = order[(i + (backwards ? order.count - 1 : 1)) % order.count]
        return window?.makeFirstResponder(next) ?? false
    }

    /// 卡片里实际参与 Tab 的控件，按顺序（隐藏的芯片跳过）。
    var cardTabOrder: [NSView] {
        var order: [NSView] = [titleField, notesView]
        if !checklistStack.isHidden { order += checklistRows.map(\.field) + [newChecklistField] }
        if !whenChip.isHidden { order.append(whenChip) }
        if !deadlineChip.isHidden { order.append(deadlineChip) }
        if !reminderChip.isHidden { order.append(reminderChip) }
        if !repeatChip.isHidden { order.append(repeatChip) }
        // 右下角的图标（还没设置的属性）：按从左到右的顺序。
        order += [addWhenButton, addTagsButton, addChecklistButton, addDeadlineButton].filter { !$0.isHidden }
        order.append(moveButton)
        return order
    }

    func configure(_ row: TaskListModel.Row, task: TaskRow?, expanded: Bool, draft: TaskListModel.Draft?, today: LocalDay) {
        rowID = row.id
        let done = row.status != .open
        let title = row.title.isEmpty ? L10n["row.untitled"] : row.title
        // 完成：`--text-completed` + 划线（§5.1）；空标题用占位色
        let color = done ? Theme.textCompleted : (row.title.isEmpty ? Theme.textPlaceholder : Theme.fg)
        var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color, .font: Theme.Font.body]
        if done { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        titleLabel.attributedStringValue = NSAttributedString(string: title, attributes: attributes)

        let (symbolName, stateLabel): (String, String) = switch row.status {
        case .open: ("square", L10n["status.open"])
        case .completed: ("checkmark.square.fill", L10n["status.completed"])
        case .canceled: ("xmark.square", L10n["status.canceled"])
        }
        checkbox.image = symbol(symbolName, stateLabel)
        checkbox.contentTintColor = row.status == .completed ? Theme.accent : Theme.controlBorder
        checkbox.setAccessibilityValue(row.status == .completed ? 1 : 0)
        checkbox.setAccessibilityLabel(L10n.format("row.complete_checkbox", title))

        star.isHidden = !row.showsTodayStar && !row.isEvening
        if row.isEvening {
            star.image = symbol("moon.fill", L10n["section.evening"])
            star.contentTintColor = Theme.evening
        } else {
            star.image = symbol("star.fill", L10n["row.today"])
            star.contentTintColor = Theme.today
        }
        notesIcon.isHidden = row.notes.isEmpty
        repeatIcon.isHidden = row.repeatStyle != .template

        if let deadline = row.deadline {
            deadlineFlag.isHidden = false
            deadlineLabel.isHidden = false
            deadlineLabel.stringValue = deadline.text
            // 过期时整段红色（§5.1）
            deadlineLabel.textColor = deadline.isDue ? Theme.deadlineText : Theme.fg2
        } else {
            deadlineFlag.isHidden = true
            deadlineLabel.isHidden = true
        }
        reminderIcon.isHidden = row.reminderTime == nil
        reminderLabel.isHidden = row.reminderTime == nil
        reminderLabel.stringValue = row.reminderTime ?? ""
        containerLabel.isHidden = row.containerTitle == nil
        containerLabel.stringValue = row.containerTitle ?? ""
        checklistLabel.isHidden = row.checklistText == nil
        checklistLabel.stringValue = row.checklistText ?? ""
        tagsLabel.isHidden = row.tagTitles.isEmpty
        tagsLabel.stringValue = row.tagTitles.joined(separator: " · ")

        // 读屏：标题、状态、日期、所属项目一起读（§9 第 2 条）
        let repeatLabel: String? = switch row.repeatStyle {
        case .template: L10n["repeat.badge.template"]
        case .copy: L10n["repeat.badge.copy"]
        case .forecast: L10n["repeat.badge.forecast"]
        case nil: nil
        }
        let parts = [title, stateLabel, repeatLabel, row.showsTodayStar ? L10n["row.today"] : nil, row.isEvening ? L10n["section.evening"] : nil,
                     row.reminderTime.map { L10n.format("row.reminder_spoken", $0) },
                     row.deadline.map { L10n.format("row.deadline_spoken", $0.text) }, row.containerTitle,
                     row.checklistText.map { "\(L10n["card.checklist"]) \($0)" },
                     row.tagTitles.isEmpty ? nil : "\(L10n["card.tags"]) \(row.tagTitles.joined(separator: ", "))"]
            .compactMap { $0 }
        setAccessibilityLabel(parts.joined(separator: L10n["list.separator"]))
        setAccessibilityExpanded(expanded)

        // 折叠行的元素在展开时让位给卡片
        for view in [star, titleLabel, notesIcon, repeatIcon, meta] as [NSView] { view.alphaValue = expanded ? 0 : 1 }
        card.isHidden = !expanded
        if expanded {
            let text = draft?.title ?? row.title
            if titleField.stringValue != text { titleField.stringValue = text }
            let notes = draft?.notes ?? row.notes
            if notesView.string != notes { notesView.string = notes }
            configureChips(task, today: today)
            configureRepeatChip(row.repeatStyle)
        }
    }

    private func configureRepeatChip(_ style: RepeatStyle?) {
        switch style {
        case .template:
            repeatChip.isHidden = false
            repeatChip.title = "⟳ \(L10n["repeat.badge.template"])"
            repeatChip.isEnabled = false
        case .copy, .forecast:
            // 副本、预测行：标明「仅此副本」，点芯片跳到模板。
            repeatChip.isHidden = false
            repeatChip.title = "\(L10n["repeat.badge.copy"]) · \(L10n["repeat.open_template"])"
            repeatChip.isEnabled = true
        case nil:
            repeatChip.isHidden = true
        }
        repeatChip.setAccessibilityLabel(repeatChip.isHidden ? nil : repeatChip.title)
    }

    private func configureChips(_ task: TaskRow?, today: LocalDay) {
        // 已设置的属性显示为芯片，点 × 移除（§5.2）
        var whenText: String?
        switch task?.when {
        case .on(let day, let evening) where day <= today: whenText = evening ? "☾ \(L10n["section.evening"])" : "★ \(L10n["row.today"])"
        case .on(let day, _): whenText = RowFormat.title(of: .day(day), today: today)
        case .someday: whenText = L10n["command.when.someday"]
        default: whenText = nil
        }
        whenChip.isHidden = whenText == nil
        whenChip.title = whenText.map { "\($0) ×" } ?? ""
        whenChip.setAccessibilityLabel(whenText.map { L10n.format("card.remove_when", $0) })
        let deadline = task?.deadline.map { RowFormat.deadline($0, today: today).text }
        deadlineChip.isHidden = deadline == nil
        deadlineChip.title = deadline.map { "⚑ \($0) ×" } ?? ""
        deadlineChip.setAccessibilityLabel(deadline.map { L10n.format("card.remove_deadline", $0) })
        // 日期芯片旁的铃铛 + HH:MM（§5.8），× 只移除提醒、不动日期。
        let reminder = task?.status == .open ? task?.reminderTime : nil
        reminderChip.isHidden = reminder == nil
        reminderChip.title = reminder.map { "\(L10n.format("reminder.chip", $0)) ×" } ?? ""
        reminderChip.setAccessibilityLabel(reminder.map { L10n.format("card.remove_reminder", $0) })
        addWhenButton.isHidden = !whenChip.isHidden
        addDeadlineButton.isHidden = !deadlineChip.isHidden
        // 标签：没有标签时放图标；有标签时也放（Things 里标签编辑总在这里），点了打开标签编辑。
        addTagsButton.isHidden = false
    }

    /// 卡片里的清单；nil 表示数据源不支持清单（不显示）。
    /// 用户点了右下角的清单图标：没有清单项时也显示第一格。收起或换一张卡时清掉。
    var checklistRequested = false

    func configureChecklist(_ items: [ChecklistItem]?) {
        // 没有清单项、也没点过清单图标：不显示清单（Things 一样），右下角放清单图标。
        let shows = items.map { !$0.isEmpty || checklistRequested } ?? false
        checklistStack.isHidden = !shows
        defer { checklistStack.arrangedSubviews.forEach { $0.isHidden = !shows } }
        addChecklistButton.isHidden = items == nil || shows
        guard let items else { return }
        if checklistRows.map(\.id) != items.map(\.id) {
            checklistStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            checklistRows = items.map { item in
                let box = ChecklistCheckbox()
                box.target = self
                box.action = #selector(checklistToggled(_:))
                box.identifier = NSUserInterfaceItemIdentifier(item.id)
                let field = PasteAwareTextField()
                styleChecklistField(field)
                field.onCommit = { [weak self] text in
                    guard let self, text != checklistTitles[item.id] else { return }
                    checklistTitles[item.id] = text
                    onChecklistRename?(item.id, text)
                }
                field.onPaste = { [weak self] text in self?.onPaste?(text, .checklist) ?? false }
                field.onTab = { [weak self, weak field] backwards in
                    guard let self, let field else { return false }
                    return focusNext(from: field, backwards: backwards)
                }
                addChecklistRow(ChecklistRowView(box: box, field: field))
                return (item.id, box, field)
            }
        }
        // 新建清单项那一格始终在最后（空清单时也在）。
        if checklistStack.arrangedSubviews.last !== newChecklistRow { addChecklistRow(newChecklistRow) }
        newChecklistRow.drawsSeparator = false
        checklistTitles = Dictionary(items.map { ($0.id, $0.title) }, uniquingKeysWith: { $1 })
        for (row, item) in zip(checklistRows, items) {
            row.box.isOn = item.isDone
            row.box.setAccessibilityLabel(item.title)
            if row.field.currentEditor() == nil { row.field.attributedStringValue = checklistText(item) }
        }
    }

    private func addChecklistRow(_ row: ChecklistRowView) {
        checklistStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: checklistStack.widthAnchor).isActive = true
    }

    /// 勾掉的项：`--text-completed` + 删除线（和任务一样，§5.1）。
    private func checklistText(_ item: ChecklistItem) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [.font: Theme.Font.meta, .foregroundColor: item.isDone ? Theme.textCompleted : Theme.fg]
        if item.isDone { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return NSAttributedString(string: item.title, attributes: attributes)
    }

    private func styleChecklistField(_ field: NSTextField) {
        field.font = Theme.Font.meta
        field.textColor = Theme.fg
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.lineBreakMode = .byTruncatingTail
    }

    @objc private func checklistToggled(_ sender: ChecklistCheckbox) {
        if let id = sender.identifier?.rawValue { onChecklistToggle?(id) }
    }

    /// ⇧⌘C：焦点到新建清单项。
    func focusNewChecklistItem() {
        window?.makeFirstResponder(newChecklistField)
    }

    @objc private func toggleStatus() {
        // 按住 ⌥ 点复选框 = 取消（§7）
        let alternate = NSApp.currentEvent?.modifierFlags.contains(.option) ?? false
        delegate?.card(rowID, didToggleStatus: alternate)
    }

    @objc private func removeWhen() { delegate?.card(rowID, didRemoveChip: .when) }
    @objc private func removeDeadline() { delegate?.card(rowID, didRemoveChip: .deadline) }
    @objc private func removeReminder() { delegate?.card(rowID, didRemoveChip: .reminder) }
    @objc private func requestMove() { delegate?.cardDidRequestMove(rowID) }

    @objc private func iconPressed(_ sender: NSButton) {
        guard let command = sender.identifier?.rawValue else { return }
        if command == "checklist.add" {
            delegate?.cardDidRequestChecklist(rowID)
        } else {
            delegate?.card(rowID, didRequestCommand: command)
        }
    }
    @objc private func openTemplate() { delegate?.cardDidRequestTemplate(rowID) }

    // MARK: 输入

    func controlTextDidChange(_ obj: Notification) {
        delegate?.card(rowID, didChangeTitle: titleField.stringValue)
    }

    /// 标题结束编辑（点到备注、清单、别处）：字段编辑器撤走后由输入框自己画字。用户在真实应用里点备注下面的空白后
    /// 标题变成空白，诊断日志里输入框的内容、位置、可见性都正常、只是没有重画；这里显式要求重画。
    func controlTextDidEndEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === titleField else { return }
        titleField.needsDisplay = true
        titleField.superview?.setNeedsDisplay(titleField.frame)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // 输入法组字期间的回车 / Esc 属于输入法（§5.11）
        if textView.hasMarkedText() { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)):
            delegate?.cardDidRequestClose(rowID)
            return true
        case #selector(NSResponder.insertTab(_:)):
            return focusNext(from: titleField)
        case #selector(NSResponder.insertBacktab(_:)):
            return focusNext(from: titleField, backwards: true)
        default:
            return false
        }
    }

    func textDidChange(_ notification: Notification) {
        delegate?.card(rowID, didChangeNotes: notesView.string)
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        switch selector {
        case #selector(NSResponder.insertTab(_:)):
            return focusNext(from: notesView)
        case #selector(NSResponder.insertBacktab(_:)):
            return focusNext(from: notesView, backwards: true)
        case #selector(NSResponder.cancelOperation(_:)):
            delegate?.cardDidRequestClose(rowID)
            return true
        default:
            return false
        }
    }
}

/// 备注编辑器。⌘Return 保存并关闭（§7），其余按普通多行文本。
final class CardNotesView: NSTextView {
    var onCommandReturn: (() -> Void)?
    /// 粘贴带列表符号的多行文本时转为清单项（ui-design §5.19），返回 true 表示已处理。
    var onPaste: ((String) -> Bool)?
    /// 空的时候显示的灰色提示（Things 的「Notes」）：没有它，空备注框在卡片里看不出来，也不知道该点哪儿。
    var placeholderText = "" { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholderText.isEmpty else { return }
        let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0),
                             y: textContainerInset.height)
        (placeholderText as NSString).draw(at: origin, withAttributes: [
            .font: font ?? Theme.Font.meta, .foregroundColor: Theme.textPlaceholder,
        ])
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func paste(_ sender: Any?) {
        if let text = NSPasteboard.general.string(forType: .string), onPaste?(text) == true { return }
        super.paste(sender)
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.keyCode == 36 || event.keyCode == 76, !hasMarkedText() {
            onCommandReturn?()
            return
        }
        super.keyDown(with: event)
    }
}

/// 备注的滚动框：每次布局都让里面的文本和自己一样宽。
/// 用户看不到备注时，真实应用里的诊断日志是：滚动框 668 宽，文本视图 0 宽（text=(0,0,0,84)）——
/// 行高动画里单元格被直接改尺寸，滚动框跟着约束变宽了，文档视图却没被重新铺开，60 个字排在 0 宽的一列里。
/// 这里不依赖那一步：布局时按可见宽度设文本视图的宽。
final class NotesScrollView: NSScrollView {
    override func layout() {
        super.layout()
        fitDocumentWidth()
    }

    override func tile() {
        super.tile()
        fitDocumentWidth()
    }

    private func fitDocumentWidth() {
        guard let text = documentView as? NSTextView else { return }
        let width = contentSize.width
        guard width > 0, abs(text.frame.width - width) > 0.5 else { return }
        text.setFrameSize(NSSize(width: width, height: max(text.frame.height, contentSize.height)))
    }
}

/// 清单项的输入框：回车或失焦提交；粘贴多行时交给 onPaste，转成多个清单项（§5.19）。
/// Tab / ⇧Tab 交给 onTab（卡片按 cardTabOrder 走），返回 false 时照常。
final class PasteAwareTextField: NSTextField, NSTextFieldDelegate {
    var onCommit: ((String) -> Void)?
    var onPaste: ((String) -> Bool)?
    var onTab: ((_ backwards: Bool) -> Bool)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func controlTextDidEndEditing(_ obj: Notification) {
        onCommit?(stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            onCommit?(stringValue)
            return true
        case #selector(NSResponder.insertTab(_:)):
            return onTab?(false) ?? false
        case #selector(NSResponder.insertBacktab(_:)):
            return onTab?(true) ?? false
        default:
            return false
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⌘V：字段编辑器会先问这里。多行文本交给清单处理；单行照常粘贴。
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "v",
           currentEditor() != nil, let text = NSPasteboard.general.string(forType: .string),
           text.contains("\n"), onPaste?(text) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// 分组标题：Heading 字号，下方 1px 强调色线（§4.2）。
final class SectionHeaderView: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let rule = NSBox()

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.font = Theme.Font.heading
        label.textColor = Theme.fg
        rule.boxType = .custom
        rule.borderWidth = 0
        rule.fillColor = Theme.accent
        for view in [label, rule] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: rule.topAnchor, constant: -4),
            rule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            rule.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            rule.heightAnchor.constraint(equalToConstant: 1),
        ])
        textField = label
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(title: String, isDropTarget: Bool) {
        label.stringValue = title
        label.textColor = isDropTarget ? Theme.accent : Theme.fg
        setAccessibilityLabel(L10n.format("section.spoken", title))
    }
}
