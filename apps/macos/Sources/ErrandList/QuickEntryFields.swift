// 快速添加面板里设过的值（N19，照 Things 的 Quick Entry：docs/things-reference/quick-entry-mac-user.png）：
// - 右下角四个图标：日历（When）、标签、清单、旗子（截止日），和卡片右下角同一组按钮（TaskCellView.styleIconButton）；
//   已经设了的那一项不再放图标（Things 的卡片一样）；
// - 设了以后卡片里出现对应的一行：清单行在备注下面（卡片的 ChecklistRowView），标签是卡片的绿色胶囊（CardTagRow），
//   When、截止日是卡片的日期行（CardDateRow），× 去掉；
// - 这里只摆视图、收集输入，不读库也不写库：点图标、点胶囊、点日期行由面板交给调用方打开卡片用的那几个选择器。

import AppKit
import ErrandStore

@MainActor
public final class QuickEntryFieldsView: NSView {
    /// 右下角的图标，identifier 是命令 ID（when.jump_start、tags.edit、checklist.add、deadline.set）。
    public let whenButton = NSButton()
    public let tagsButton = NSButton()
    public let checklistButton = NSButton()
    public let deadlineButton = NSButton()
    let whenRow = CardDateRow(command: "when.jump_start")
    let deadlineRow = CardDateRow(command: "deadline.set")
    let tagRow = CardTagRow()
    let checklistStack = NSStackView()
    private(set) var checklistFields: [PasteAwareTextField] = []
    /// 拖动清单项（N28）：和卡片同一个拖动。
    private lazy var checklistDrag = ChecklistDrag(stack: checklistStack) { [weak self] in self?.window?.contentView }
    private let iconBar = NSStackView()
    private let lowerStack = NSStackView()

    /// 点了图标、标签行或日期行：命令 ID 和点的那个视图（选择器挂在它下面）。
    public var onRequest: ((String, NSView) -> Void)?
    public var onRemoveWhen: (() -> Void)?
    public var onRemoveDeadline: (() -> Void)?
    /// 清单项变了（输入、新建、删除）：现在的全部项，按顺序。
    public var onChecklistChange: (([String]) -> Void)?
    /// 清单里按 ⌫ 删掉了最后一项、空的项回车：焦点交回备注。
    public var onLeaveChecklist: (() -> Void)?
    /// 高度变了（多了一行清单、标签换行）：面板跟着改大小。
    public var onHeightChange: (() -> Void)?

    public static let checklistLeading: CGFloat = -ChecklistRowView.circleInset

    public init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        for (button, command) in [(whenButton, "when.jump_start"), (tagsButton, "tags.edit"),
                                  (checklistButton, "checklist.add"), (deadlineButton, "deadline.set")] {
            TaskCellView.styleIconButton(button, command: command)
            button.target = self
            button.action = #selector(iconPressed(_:))
            button.setAccessibilityIdentifier("quickadd.\(command)")
            iconBar.addArrangedSubview(button)
        }
        iconBar.orientation = .horizontal
        iconBar.spacing = TaskCellView.iconSpacing
        iconBar.detachesHiddenViews = true
        for row in [whenRow, deadlineRow] {
            row.button.target = self
            row.button.action = #selector(rowPressed(_:))
            row.removeButton.target = self
            row.isHidden = true
        }
        whenRow.removeButton.action = #selector(removeWhen)
        deadlineRow.removeButton.action = #selector(removeDeadline)
        tagRow.target = self
        tagRow.action = #selector(tagRowPressed)
        tagRow.onPillClick = { [weak self] _ in self?.tagRowPressed() }
        tagRow.isHidden = true
        checklistStack.orientation = .vertical
        checklistStack.alignment = .leading
        checklistStack.spacing = 0
        checklistStack.detachesHiddenViews = true
        checklistStack.isHidden = true
        checklistStack.setAccessibilityLabel(L10n["card.checklist"])
        lowerStack.orientation = .vertical
        lowerStack.alignment = .leading
        lowerStack.spacing = TaskListModel.dateRowSpacing
        lowerStack.detachesHiddenViews = true
        for view in [tagRow, whenRow, deadlineRow] as [NSView] { lowerStack.addArrangedSubview(view) }
        for view in [checklistStack, lowerStack, iconBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            // 清单的圆的左边和备注文字对齐（卡片一样）：栈往左挪圆的内边距。
            checklistStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.checklistLeading),
            checklistStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            checklistStack.topAnchor.constraint(equalTo: topAnchor),
            lowerStack.topAnchor.constraint(equalTo: checklistStack.bottomAnchor, constant: 15),
            lowerStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            lowerStack.trailingAnchor.constraint(lessThanOrEqualTo: iconBar.leadingAnchor, constant: -12),
            lowerStack.bottomAnchor.constraint(equalTo: bottomAnchor),
            lowerStack.heightAnchor.constraint(greaterThanOrEqualToConstant: TaskListModel.dateRowHeight),
            tagRow.widthAnchor.constraint(equalToConstant: 300),
            iconBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            iconBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            iconBar.heightAnchor.constraint(equalToConstant: TaskListModel.dateRowHeight),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// 按草稿的值显示：设了的出现那一行、图标收起；没设的只有图标。`checklist` 为 nil 时清单行不动（它们自己是输入的地方，
    /// 只有换了一份草稿时才从外面填）；给了时也只改变了的行（打字时不丢焦点）。
    public func show(when: When?, reminder: String?, deadline: LocalDay?, tags: [String], checklist: [String]?, today: LocalDay) {
        let hasWhen = when.map { whenRow.showWhen($0, reminder: reminder, today: today) } ?? false
        whenRow.isHidden = !hasWhen
        whenButton.isHidden = hasWhen
        if let deadline { deadlineRow.showDeadline(deadline, today: today) }
        deadlineRow.isHidden = deadline == nil
        deadlineButton.isHidden = deadline != nil
        tagRow.show(tags)
        tagRow.isHidden = tags.isEmpty
        tagsButton.isHidden = !tags.isEmpty
        if let checklist {
            checklistDrag.reset()
            if checklist != self.checklist { setChecklist(checklist) }
        }
        checklistButton.isHidden = !checklistFields.isEmpty
        onHeightChange?()
    }

    public var checklist: [String] { checklistFields.map(\.stringValue) }

    /// 保存前：刚松手、还在落下的那一项先换好顺序。
    public func settleChecklistDrag() { checklistDrag.settle() }

    private func setChecklist(_ items: [String]) {
        while checklistFields.count > items.count { removeRow(at: checklistFields.count - 1) }
        while checklistFields.count < items.count { insertRow(at: checklistFields.count) }
        for (field, text) in zip(checklistFields, items) where field.stringValue != text { field.stringValue = text }
        refreshChecklist()
    }

    /// ⇧⌘C 和清单图标：在最后加一项并把焦点放进去（已有空的最后一项时直接聚焦它）。
    public func addChecklistItem() {
        settleChecklistDrag()
        if let last = checklistFields.last, last.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
            return focus(last)
        }
        focus(insertRow(at: checklistFields.count))
        commitChecklist()
    }

    @discardableResult
    private func insertRow(at index: Int) -> PasteAwareTextField {
        let field = PasteAwareTextField()
        field.font = Theme.Font.body
        field.textColor = Theme.fg
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.lineBreakMode = .byTruncatingTail
        field.placeholderString = L10n["checklist.placeholder"]
        field.setAccessibilityLabel(L10n["checklist.placeholder"])
        field.onTextChange = { [weak self] _ in self?.commitChecklist() }
        // 回车：在下面新建一项（Things 的卡片一样）；空的一项回车结束清单，回到备注。
        field.onReturn = { [weak self, weak field] text in
            self?.settleChecklistDrag()
            guard let self, let field, let i = checklistFields.firstIndex(where: { $0 === field }) else { return }
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                removeRow(at: i)
                commitChecklist()
                onLeaveChecklist?()
                return
            }
            focus(insertRow(at: i + 1))
            commitChecklist()
        }
        // 空的一项按 ⌫：删掉，焦点到上一项（没有就回备注）。
        field.onDeleteEmpty = { [weak self, weak field] in
            self?.settleChecklistDrag()
            guard let self, let field, let i = checklistFields.firstIndex(where: { $0 === field }) else { return }
            removeRow(at: i)
            commitChecklist()
            if i > 0 { focus(checklistFields[i - 1]) } else { onLeaveChecklist?() }
        }
        let row = ChecklistRowView(box: nil, field: field, movable: true)
        row.handle?.onBegin = { [weak self, weak row] p in if let row { self?.checklistDrag.begin(row, at: p) } }
        row.handle?.onDrag = { [weak self] p in self?.checklistDrag.move(to: p) }
        row.handle?.onDrop = { [weak self] p in self?.checklistDrag.end(at: p) { order, _ in self?.reorderChecklist(order) } }
        row.handle?.onCancel = { [weak self] in self?.checklistDrag.cancel() }
        checklistFields.insert(field, at: index)
        checklistStack.insertArrangedSubview(row, at: index)
        row.widthAnchor.constraint(equalTo: checklistStack.widthAnchor).isActive = true
        refreshChecklist()
        return field
    }

    /// 拖好了：行视图挪到新位置（不离开窗口，正在编辑的那一项焦点不丢）。
    private func reorderChecklist(_ order: [ChecklistRowView]) {
        let fields = order.compactMap { $0.field as? PasteAwareTextField }
        guard fields != checklistFields else { return }
        checklistFields = fields
        for (i, row) in order.enumerated() where checklistStack.arrangedSubviews.firstIndex(of: row) != i {
            checklistStack.removeArrangedSubview(row)
            checklistStack.insertArrangedSubview(row, at: i)
        }
        refreshChecklist()
        commitChecklist()
    }

    private func removeRow(at index: Int) {
        let field = checklistFields.remove(at: index)
        if let row = field.superview {
            checklistStack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        refreshChecklist()
    }

    private func refreshChecklist() {
        checklistStack.isHidden = checklistFields.isEmpty
        checklistButton.isHidden = !checklistFields.isEmpty
        for (i, field) in checklistFields.enumerated() {
            let row = field.superview as? ChecklistRowView
            row?.drawsTopSeparator = i == 0
            row?.drawsSeparator = i < checklistFields.count - 1
        }
        onHeightChange?()
    }

    private func commitChecklist() { onChecklistChange?(checklist) }

    private func focus(_ field: NSTextField) {
        window?.makeFirstResponder(field)
        if let editor = field.currentEditor() { editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0) }
    }

    /// 视图里的清单输入框（面板判断焦点在不在面板里的输入框上用）。
    public func ownsEditor(_ responder: NSResponder?) -> Bool {
        checklistFields.contains { $0.currentEditor() === responder }
    }

    @objc private func iconPressed(_ sender: NSButton) {
        guard let command = sender.identifier?.rawValue else { return }
        if command == "checklist.add" { return addChecklistItem() }
        onRequest?(command, sender)
    }

    @objc private func rowPressed(_ sender: NSButton) {
        guard let command = sender.identifier?.rawValue else { return }
        onRequest?(command, sender.superview ?? sender)
    }

    @objc private func tagRowPressed() { onRequest?("tags.edit", tagRow) }
    @objc private func removeWhen() { onRemoveWhen?() }
    @objc private func removeDeadline() { onRemoveDeadline?() }

    /// 选择器挂在哪里：设了的那一行，没设时是那个图标。
    public func anchor(for command: String) -> NSView {
        switch command {
        // 提醒没有自己的图标：Things 的提醒在 When 里设。
        case "when.jump_start", "reminder.set": whenRow.isHidden ? whenButton : whenRow
        case "deadline.set": deadlineRow.isHidden ? deadlineButton : deadlineRow
        case "tags.edit": tagRow.isHidden ? tagsButton : tagRow
        default: checklistButton
        }
    }

    // 测试读：各行显示了什么。
    public var whenText: String? { whenRow.isHidden ? nil : whenRow.button.accessibilityLabel() }
    public var deadlineText: String? { deadlineRow.isHidden ? nil : deadlineRow.button.accessibilityLabel() }
    public var tagTitles: [String] { tagRow.isHidden ? [] : tagRow.titles }
    public var visibleIcons: [String] {
        iconBar.arrangedSubviews.filter { !$0.isHidden }.compactMap { $0.identifier?.rawValue }
    }
    public var checklistFieldsForTesting: [NSTextField] { checklistFields }
}
