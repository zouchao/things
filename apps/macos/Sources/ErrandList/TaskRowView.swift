// 任务行（ui-design.md §5.1，对照 Things 3 的列表行）、展开的卡片（§5.2）和分组标题。只负责显示和把用户输入交给控制器；
// 颜色全部来自 Theme 的语义 token。

import AppKit
import ErrandStore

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
        guard hovering, !isSelected, !isCard else { return }
        Theme.line.withAlphaComponent(0.3).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 6, yRadius: 6).fill()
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
    /// 卡片右下角的图标和日期行（日期、标签、截止日）：发和菜单、快捷键同一条命令。
    func card(_ id: TaskID, didRequestCommand command: String, from source: NSView)
    /// 右下角的清单图标：新建第一项并把焦点放进去。
    func cardDidRequestChecklist(_ id: TaskID)
    /// H3：右下角的标签图标、标签行、胶囊：在卡片里编辑标签（`selecting` 是点的那个胶囊）。数据源不能改标签时退回 tags.edit。
    func card(_ id: TaskID, didRequestTagEditingSelecting index: Int?, from source: NSView)
    /// 标签输入框结束编辑：Esc（`focusList`，焦点回列表，卡片不收起）或点了别处。
    func cardDidEndTagEditing(_ id: TaskID, focusList: Bool)
    func card(_ id: TaskID, didApplyTag tag: String)
    /// 新建标签并加上（一个撤销组）。
    func card(_ id: TaskID, didCreateTag title: String)
    func card(_ id: TaskID, didRemoveTag tag: String)
    /// I3：日历图标、旗子、日期行：在卡片里原地编辑日期。返回 false 时（没有内嵌的日期选择）退回原来的命令。
    func card(_ id: TaskID, didRequestDateEditing mode: DateFieldMode, from source: NSView) -> Bool
    /// K2：收起的行左边悬停出现的日历、读屏的「计划…」：选中这一行，打开它的 Jump Start（和 ⌘S 一样）。
    func rowDidRequestWhen(_ id: TaskID, from source: NSView)
    /// 这一行现在能不能显示悬停的日历（拖动时、日志和垃圾箱里不能）。
    func rowCanShowHoverDate(_ id: TaskID) -> Bool
}

/// 一行任务。折叠时是一行（复选框、适用时的 ⭐ / 🌙 / 🔄、标题、📄 ☰ 和标签胶囊、截止日，聚合列表里下面一行项目名），
/// 展开时变成卡片。
final class TaskCellView: NSTableCellView, NSTextFieldDelegate, NSTextViewDelegate {
    enum Chip { case when, deadline, reminder }

    weak var delegate: TaskCardDelegate?
    /// 控制器在新任务入库、单元格没重建时（组字期间推迟了重载）把占位 ID 换成真实 ID。
    var rowID: TaskID = ""

    let checkbox = NSButton()
    /// K2：鼠标在收起的行上时，复选框左边出现的灰色小日历（Things），点了打开这一行的 Jump Start。
    let hoverDateButton = NSButton()
    /// 标题前面的图标：只放适用的那几个（Things：标题紧挨复选框，不为图标留位置）。
    let leadingIcons = NSStackView()
    let starIcon = NSImageView()
    let eveningIcon = NSImageView()
    let repeatIcon = NSImageView()
    /// 「重复」列表行首的灰色日期块（I4，Things 的「Sep 2」「Thu」），在蓝箭头前面。
    let dateChip = DateChipLabel()
    let titleLabel = NSTextField(labelWithString: "")
    /// 标题后面：📄 备注、☰ 清单，再后面是标签胶囊。
    let trailingIcons = NSStackView()
    let notesIcon = NSImageView()
    let checklistIcon = NSImageView()
    let tagPills = NSStackView()
    /// 聚合列表里标题下面的项目 / 领域名（灰字）。
    let containerLabel = NSTextField(labelWithString: "")
    /// 副本卡片里的「这是重复任务的一份副本」，点了跳到模板（Things）。
    let repeatChip = NSButton()
    /// 模板卡片里的规则行（「⟳ 每月第三个周二」），点了弹出规则菜单（I4，Things）。
    let ruleButton = NSButton()
    /// 规则行的文字和规则菜单由控制器给（单元格不读库）。
    var ruleText: (() -> String?)?
    var ruleMenuProvider: (() -> NSMenu?)?
    /// 最右边：铃铛 + HH:MM（§5.8）、红旗 + 截止日。
    private let meta = NSStackView()
    let deadlineLabel = NSTextField(labelWithString: "")
    let deadlineFlag = NSImageView()
    private let reminderIcon = NSImageView()
    private let reminderLabel = NSTextField(labelWithString: "")
    /// 项目行（H2、K3，list-someday.jpg、all-projects-mac.jpg）：复选框的位置画进度饼（蓝色，休眠的项目灰色），
    /// 粗体标题后面是描边小框里的未完成数。
    let projectPie = ProgressPie()
    /// 重复项目（模板）：饼的位置换成蓝色循环箭头（L4，用户定的），标题前不再另画一个。
    let projectRepeatIcon = NSImageView()
    let countBox = CountBoxLabel()
    /// 清单项（T15）：每项一个圆形复选框和输入框。没有常驻的新建一格：回车在当前项后面新建一项（Things 一样），
    /// 新建的那一项在输入之前只在界面上（pendingChecklist），有了文字才入库。
    let checklistStack = NSStackView()
    private(set) var checklistRows: [(id: String, box: ChecklistCheckbox, field: PasteAwareTextField)] = []
    /// 正在新建的那一项：插在哪一项后面（nil 是最前面）和它的输入框。
    private(set) var pendingChecklist: (after: String?, field: PasteAwareTextField)?
    /// 每项现在的标题：失焦时没改就不提交（否则 Tab 经过每一项都写一次库）。
    private var checklistTitles: [String: String] = [:]
    var onChecklistToggle: ((String) -> Void)?
    var onChecklistRename: ((String, String) -> Void)?
    /// 新建一项：标题、插在哪一项后面；返回新项的 ID（入库失败时 nil）。
    var onChecklistAdd: ((String, String?) -> String?)?
    var onChecklistDelete: ((String) -> Void)?
    /// 拖动把手：把这一项移到 after / before 之间（核心的 checklist.reorder，一次撤销）。
    var onChecklistMove: ((String, String?, String?) -> Void)?
    /// 正在新建的清单项变了（出现、换位置、消失）：控制器记下来（重载后还原）并改卡片高度。
    var onPendingChecklistChange: ((String??) -> Void)?
    /// 这一行现在的单元格。写库会同步重查、重载表格，单元格可能换了一个：之后的聚焦要在现在的那个上做。
    var liveCell: (() -> TaskCellView?)?
    private var live: TaskCellView { liveCell?() ?? self }
    /// 粘贴列表变成清单（ui-design §5.19）；返回 true 表示已转换，不再粘贴文本。
    var onPaste: ((String, PasteTarget) -> Bool)?

    // 卡片
    /// 背景跟着外观走（ThemedBackgroundView）：不能在配置时设一次 cgColor。
    let card = ThemedBackgroundView(color: Theme.bg)
    /// 当前画的是展开的卡片（而不是一行）。
    var isShowingCard: Bool { !card.isHidden }
    let titleField = NSTextField()
    let notesView = MarkdownNotesView()
    private let notesScroll = NotesScrollView()
    /// 有日期时底部单独一行（list-inbox.jpg）：「📅 周二 11月11日 🔔 19:00」「⚑ 截止：周五 11月14日  还剩 17 天」。
    let whenRow = CardDateRow(command: "when.jump_start")
    let deadlineRow = CardDateRow(command: "deadline.set")
    private let dateStack = NSStackView()
    /// 已打的标签（H1）：日期行上面一行胶囊，点了在卡片里编辑标签。没有标签时不显示，右下角放标签图标。
    let cardTagRow = CardTagRow()
    /// 标签输入框（H3）：编辑标签时出现。还没有标签时在右下角图标的位置，有标签时跟在最后一个胶囊后面。
    let tagInput = TagInputBox()
    /// 正在卡片里编辑标签。
    private(set) var isEditingTags = false
    /// 库里的全部标签（按标签窗口的顺序），下拉列表从这里挑；控制器在配置前给。
    var tagChoices: [TagInfo] = []
    /// 已打的标签，和胶囊一一对应。
    private(set) var appliedTags: [(id: String, title: String)] = []
    private(set) var tagSuggestions = TagSuggestions()
    /// 下拉列表（控制器的，一个列表一个）。
    weak var tagPanel: TagSuggestionPanel?
    /// When / 截止日输入框（I3）：编辑日期时出现，在那个图标或日期行的位置上。
    let dateInput = DateInputBox()
    /// 正在编辑哪个日期；nil 是没在编辑。
    private(set) var dateEditMode: DateFieldMode?
    /// 有没有 When、截止日那一行（configureDates 算的，编辑时那一行让给输入框）。
    private var whenShown = false
    private var deadlineShown = false
    /// 标签行 + 日期行，自上而下；底部和右下角的图标在同一行上。
    private let lowerStack = NSStackView()
    let moveButton = NSButton()
    /// 右下角：只为还没设置的属性放图标（Things 的卡片；ui-design §5.2）。点了打开对应的编辑。
    let addWhenButton = NSButton()
    let addTagsButton = NSButton()
    let addChecklistButton = NSButton()
    let addDeadlineButton = NSButton()
    private lazy var iconBar = NSStackView(views: [addWhenButton, addTagsButton, addChecklistButton, addDeadlineButton])
    private var titleCenter: NSLayoutConstraint!
    private var titleTop: NSLayoutConstraint!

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

    private static let iconSize: CGFloat = 12

    private func icon(_ view: NSImageView, _ name: String, _ label: String, _ tint: NSColor, size: CGFloat = iconSize) {
        view.image = symbol(name, label)?.withSymbolConfiguration(.init(pointSize: size - 1, weight: .regular))
        constrain(view, tint, size)
    }

    /// Things 官方符号（J1）：彩色的自带颜色，单色的是模板图，按 tint 着色。
    private func icon(_ view: NSImageView, _ symbol: ThingsSymbol, _ tint: NSColor? = nil, size: CGFloat = iconSize) {
        view.image = symbol.image(size: size)
        view.imageScaling = .scaleProportionallyUpOrDown
        constrain(view, tint, size)
    }

    private func constrain(_ view: NSImageView, _ tint: NSColor?, _ size: CGFloat) {
        view.contentTintColor = tint
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: size).isActive = true
        view.heightAnchor.constraint(equalToConstant: size).isActive = true
        view.setAccessibilityElement(false)
    }

    private func build() {
        // 复选框 16×16，热区 28×28（§4.3）。图标随状态变化：方框 / 勾 / ×；某天里是虚线框
        checkbox.isBordered = false
        checkbox.bezelStyle = .regularSquare
        checkbox.imagePosition = .imageOnly
        checkbox.imageScaling = .scaleProportionallyDown
        checkbox.target = self
        checkbox.action = #selector(toggleStatus)
        checkbox.setAccessibilityRole(.checkBox)

        hoverDateButton.isBordered = false
        hoverDateButton.bezelStyle = .regularSquare
        hoverDateButton.imagePosition = .imageOnly
        hoverDateButton.image = ThingsSymbol.when.image(size: 13)
        hoverDateButton.contentTintColor = Theme.fg2
        hoverDateButton.toolTip = "\(L10n["menu.row.when"])  ⌘S"
        hoverDateButton.setAccessibilityLabel(L10n["menu.row.when"])
        // 读屏用这一行的「计划…」操作；这个按钮只给鼠标。
        hoverDateButton.setAccessibilityElement(false)
        hoverDateButton.target = self
        hoverDateButton.action = #selector(hoverDatePressed)
        hoverDateButton.isHidden = true

        icon(starIcon, .today)
        icon(eveningIcon, .evening)
        // 标题前的重复标记（N13，Things 3.23）：图在 configure 里按种类换（徽章或灰箭头）。
        constrain(repeatIcon, nil, 16)
        repeatIcon.imageScaling = .scaleProportionallyUpOrDown
        icon(projectRepeatIcon, .repeat, Theme.repeatArrow, size: 16)
        projectRepeatIcon.isHidden = true
        icon(notesIcon, "doc", L10n["row.has_notes"], Theme.fg2, size: 11)
        icon(checklistIcon, "list.bullet", L10n["row.has_checklist"], Theme.fg2, size: 11)
        for (stack, views) in [(leadingIcons, [dateChip, starIcon, eveningIcon, repeatIcon]), (trailingIcons, [countBox, notesIcon, checklistIcon, tagPills])] {
            stack.orientation = .horizontal
            stack.spacing = 4
            stack.detachesHiddenViews = true
            views.forEach { stack.addArrangedSubview($0) }
            stack.setContentHuggingPriority(.required, for: .horizontal)
            stack.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        trailingIcons.setCustomSpacing(6, after: checklistIcon)
        trailingIcons.setCustomSpacing(8, after: countBox)
        tagPills.orientation = .horizontal
        tagPills.spacing = 4
        deadlineFlag.image = ThingsSymbol.deadline.image(size: Self.iconSize)
        deadlineFlag.contentTintColor = Theme.deadlineIcon
        reminderIcon.image = symbol("bell", L10n["reminder.title"])
        reminderIcon.contentTintColor = Theme.fg2

        titleLabel.font = Theme.Font.body
        titleLabel.textColor = Theme.fg
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        for label in [deadlineLabel, reminderLabel] {
            label.font = Theme.Font.meta
            label.textColor = Theme.fg2
        }
        deadlineLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        containerLabel.font = Theme.Font.meta
        containerLabel.textColor = Theme.fg2
        containerLabel.lineBreakMode = .byTruncatingTail
        containerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        meta.orientation = .horizontal
        meta.spacing = 4
        meta.detachesHiddenViews = true
        meta.addArrangedSubview(reminderIcon)
        meta.addArrangedSubview(reminderLabel)
        meta.setCustomSpacing(12, after: reminderLabel)
        meta.addArrangedSubview(deadlineFlag)
        meta.addArrangedSubview(deadlineLabel)
        meta.setContentHuggingPriority(.required, for: .horizontal)
        meta.setContentCompressionResistancePriority(.required, for: .horizontal)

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

        // 备注比标题淡一档（次要文字色），一眼分得出标题和备注；空备注的「备注」提示再淡一档。
        // Markdown 边写边渲染（J2）：网址、邮箱、[文字](网址) 是强调色的链接，点了打开。
        notesView.markdownStyle = MarkdownStyle(font: Theme.Font.meta, color: Theme.fg2)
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

        for chip in [moveButton, repeatChip, ruleButton] {
            chip.bezelStyle = .inline
            chip.font = Theme.Font.meta
            chip.target = self
        }
        ruleButton.image = ThingsSymbol.repeat.image(size: 14)
        ruleButton.imagePosition = .imageLeading
        ruleButton.contentTintColor = Theme.repeatArrow
        ruleButton.action = #selector(showRuleMenu)
        ruleButton.toolTip = L10n["repeat.rule_menu_tip"]
        for row in [whenRow, deadlineRow] {
            row.button.target = self
            row.button.action = #selector(dateRowPressed(_:))
            row.removeButton.target = self
        }
        whenRow.removeButton.action = #selector(removeWhen)
        dateInput.isHidden = true
        deadlineRow.removeButton.action = #selector(removeDeadline)
        dateStack.orientation = .vertical
        dateStack.alignment = .leading
        dateStack.spacing = TaskListModel.dateRowSpacing
        dateStack.detachesHiddenViews = true
        dateStack.addArrangedSubview(whenRow)
        dateStack.addArrangedSubview(deadlineRow)
        cardTagRow.target = self
        cardTagRow.action = #selector(tagRowPressed)
        cardTagRow.onPillClick = { [weak self] i in
            guard let self else { return }
            delegate?.card(rowID, didRequestTagEditingSelecting: i, from: cardTagRow)
        }
        cardTagRow.isHidden = true
        tagInput.isHidden = true
        wireTagField()
        lowerStack.orientation = .vertical
        lowerStack.alignment = .leading
        lowerStack.spacing = TaskListModel.dateRowSpacing
        lowerStack.detachesHiddenViews = true
        lowerStack.addArrangedSubview(cardTagRow)
        lowerStack.addArrangedSubview(dateStack)
        moveButton.image = symbol("arrow.right", L10n["command.todo.move"])
        moveButton.title = ""
        moveButton.toolTip = "\(L10n["command.todo.move"])  ⇧⌘M"
        moveButton.action = #selector(requestMove)
        repeatChip.action = #selector(openTemplate)
        moveButton.setAccessibilityLabel(L10n["command.todo.move"])
        // When 和截止日是 Things 的日历、旗子（J1）；标签、清单 Things 没给符号，还是 SF Symbols。
        for (button, image, command, label) in [
            (addWhenButton, ThingsSymbol.when.image(size: 16), "when.jump_start", L10n["command.when.jump_start"]),
            (addTagsButton, symbol("tag", L10n["command.tags.edit"]), "tags.edit", L10n["command.tags.edit"]),
            (addChecklistButton, symbol("checklist", L10n["command.checklist.add"]), "checklist.add", L10n["command.checklist.add"]),
            (addDeadlineButton, ThingsSymbol.deadline.image(size: 15), "deadline.set", L10n["command.deadline.set"]),
        ] {
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.imagePosition = .imageOnly
            button.image = image
            button.contentTintColor = Theme.fg2
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.identifier = NSUserInterfaceItemIdentifier(command)
            button.target = self
            button.action = #selector(iconPressed(_:))
        }
        iconBar.orientation = .horizontal
        iconBar.spacing = 10
        iconBar.detachesHiddenViews = true
        dockTagInput()

        for view in [hoverDateButton, checkbox, leadingIcons, titleLabel, trailingIcons, containerLabel, meta, card] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        checklistStack.orientation = .vertical
        // 不显示清单时把各行藏起来：藏起来的行不占高度，备注和底部一行之间不留清单的空。
        checklistStack.detachesHiddenViews = true
        checklistStack.alignment = .leading
        checklistStack.spacing = 0
        checklistStack.setAccessibilityLabel(L10n["card.checklist"])
        notesView.onPaste = { [weak self] text in self?.onPaste?(text, .notes) ?? false }
        for view in [titleField, notesScroll, checklistStack, lowerStack, moveButton, repeatChip, ruleButton, iconBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(view)
        }
        // 卡片在复选框之下，复选框在两种状态下都可用
        addSubview(checkbox, positioned: .above, relativeTo: card)
        projectPie.translatesAutoresizingMaskIntoConstraints = false
        addSubview(projectPie)
        addSubview(projectRepeatIcon)
        NSLayoutConstraint.activate([
            projectRepeatIcon.centerXAnchor.constraint(equalTo: checkbox.centerXAnchor),
            projectRepeatIcon.centerYAnchor.constraint(equalTo: checkbox.centerYAnchor),
            projectPie.centerXAnchor.constraint(equalTo: checkbox.centerXAnchor),
            projectPie.centerYAnchor.constraint(equalTo: checkbox.centerYAnchor),
            projectPie.widthAnchor.constraint(equalToConstant: 15),
            projectPie.heightAnchor.constraint(equalToConstant: 15),
        ])

        titleCenter = titleLabel.centerYAnchor.constraint(equalTo: checkbox.centerYAnchor)
        titleTop = titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6)
        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6 + ListMetrics.leadingInset),
            checkbox.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            checkbox.widthAnchor.constraint(equalToConstant: 28),
            checkbox.heightAnchor.constraint(equalToConstant: 28),
            // 离方框约 6pt（方框本身在热区里左边还有 6pt 空白），和方框在同一行上；在 ListMetrics.leadingInset 挪出来的那一段里，
            // 离单元格左边也有空。
            hoverDateButton.trailingAnchor.constraint(equalTo: checkbox.leadingAnchor),
            hoverDateButton.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
            hoverDateButton.centerYAnchor.constraint(equalTo: checkbox.centerYAnchor),
            hoverDateButton.widthAnchor.constraint(equalToConstant: 13),
            hoverDateButton.heightAnchor.constraint(equalToConstant: 13),
            // 标题紧挨复选框（Things 约 8pt，从方框的右边算）；前面的图标插在中间，没有图标时不占位置。
            leadingIcons.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: Self.titleGap),
            leadingIcons.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            titleCenter,
            trailingIcons.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 5),
            trailingIcons.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            trailingIcons.trailingAnchor.constraint(lessThanOrEqualTo: meta.leadingAnchor, constant: -8),
            containerLabel.leadingAnchor.constraint(equalTo: leadingIcons.leadingAnchor),
            containerLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 0),
            containerLabel.trailingAnchor.constraint(lessThanOrEqualTo: meta.leadingAnchor, constant: -8),
            meta.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            meta.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.cardInset + ListMetrics.leadingInset),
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
            // 清单的圆在备注文字下面（Things）：圆的左边 = 备注文字的起点，文字跟在圆后面。
            checklistStack.leadingAnchor.constraint(equalTo: notesScroll.leadingAnchor,
                                                    constant: notesTextOffset - ChecklistRowView.circleInset),
            checklistStack.trailingAnchor.constraint(equalTo: titleField.trailingAnchor),
            checklistStack.bottomAnchor.constraint(equalTo: lowerStack.topAnchor, constant: -6),
            // 标签行（有标签时）和日期行（有日期时）和备注文字对齐；最后一行和右下角的图标在同一行上。
            // 没有日期时日期栈只占底部一行的高度；标签行在它上面，可以伸到右边（上面没有图标）。
            lowerStack.leadingAnchor.constraint(equalTo: notesScroll.leadingAnchor, constant: notesTextOffset - 1),
            lowerStack.trailingAnchor.constraint(lessThanOrEqualTo: titleField.trailingAnchor),
            // 标签行占满到右边（胶囊放不下时换行，按这个宽度算，见 tagRowWidth）。
            cardTagRow.trailingAnchor.constraint(equalTo: titleField.trailingAnchor),
            lowerStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            dateStack.trailingAnchor.constraint(lessThanOrEqualTo: iconBar.leadingAnchor, constant: -12),
            dateStack.heightAnchor.constraint(greaterThanOrEqualToConstant: TaskListModel.dateRowHeight),
            whenRow.widthAnchor.constraint(lessThanOrEqualTo: dateStack.widthAnchor),
            moveButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            moveButton.centerYAnchor.constraint(equalTo: iconBar.centerYAnchor),
            iconBar.trailingAnchor.constraint(equalTo: moveButton.leadingAnchor, constant: -12),
            iconBar.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            iconBar.heightAnchor.constraint(equalToConstant: TaskListModel.dateRowHeight),
            repeatChip.trailingAnchor.constraint(equalTo: iconBar.leadingAnchor, constant: -8),
            repeatChip.centerYAnchor.constraint(equalTo: iconBar.centerYAnchor),
            ruleButton.trailingAnchor.constraint(equalTo: iconBar.leadingAnchor, constant: -8),
            ruleButton.centerYAnchor.constraint(equalTo: iconBar.centerYAnchor),
        ])
        textField = titleLabel

        // Tab 顺序（UI04）：标题 → 备注 → 清单各项 → 标签行 → 日期行 → 图标 → 按钮。
        // 标题和备注里的 Tab 由 focusNext 按 cardTabOrder 处理；按钮之间靠 key view 链
        cardTagRow.nextKeyView = whenRow.button
        whenRow.button.nextKeyView = deadlineRow.button
        deadlineRow.button.nextKeyView = repeatChip
        repeatChip.nextKeyView = ruleButton
        ruleButton.nextKeyView = moveButton
        moveButton.nextKeyView = titleField
    }

    private static let cardInset: CGFloat = 2
    private static let textLeading: CGFloat = 36
    private static let textTrailing: CGFloat = 12
    /// 复选框热区右边到标题（或前面的图标）的距离：方框本身右边还有 6pt 空白，合起来约 8pt（Things）。
    static let titleGap: CGFloat = 2

    /// 宽 `cellWidth` 的单元格里，备注框要多高才放得下 `notes`：按实际排版的行数，至少一行（空的时候是灰色提示），
    /// 最多 maxNotesLines 行，再多就在框里滚动。行高由 TaskListModel 按这个高度算。
    static func notesHeight(for notes: String, cellWidth: CGFloat) -> CGFloat {
        let line = TaskListModel.notesLineHeight
        let width = cellWidth - 2 * cardInset - ListMetrics.leadingInset - textLeading - textTrailing
        // 按渲染后的文字排（标题更大、代码等宽），和编辑器里看到的一样高：单元格高度 == 行高。
        let used = MarkdownNotesView.height(of: notes, width: width, style: MarkdownStyle(font: Theme.Font.meta, color: Theme.fg2))
        return min(max(used, line), CGFloat(TaskListModel.maxNotesLines) * line)
    }

    /// 备注文字离备注框左边多远（文字容器的内边距 + 行片段的内边距）。
    private var notesTextOffset: CGFloat {
        notesView.textContainerInset.width + (notesView.textContainer?.lineFragmentPadding ?? 0)
    }

    /// 备注文字在这个单元格里的 x。
    var notesTextX: CGFloat { notesView.convert(NSPoint(x: notesTextOffset, y: 0), to: self).x }

    /// 清单文字在这个单元格里的 x（各行一样）。
    var checklistTextX: CGFloat? {
        guard let row = checklistStack.arrangedSubviews.first else { return nil }
        return row.convert(NSPoint(x: ChecklistRowView.textInset, y: 0), to: self).x
    }

    /// 按 cardTabOrder 把焦点移到下一个（或上一个）控件。
    @discardableResult
    func focusNext(from current: NSView, backwards: Bool = false) -> Bool {
        let order = cardTabOrder
        guard let i = order.firstIndex(where: { current === $0 || current.isDescendant(of: $0) }) else { return false }
        let next = order[(i + (backwards ? order.count - 1 : 1)) % order.count]
        return window?.makeFirstResponder(next) ?? false
    }

    /// 清单各行的输入框，按显示顺序（包括正在新建的那一项）。
    var checklistFields: [PasteAwareTextField] {
        checklistStack.arrangedSubviews.compactMap { ($0 as? ChecklistRowView)?.field as? PasteAwareTextField }
    }

    /// 卡片里实际参与 Tab 的控件，按顺序（隐藏的跳过）。
    var cardTabOrder: [NSView] {
        var order: [NSView] = [titleField, notesView]
        if !checklistStack.isHidden { order += checklistFields as [NSView] }
        if !cardTagRow.isHidden { order.append(cardTagRow) }
        if !whenRow.isHidden { order.append(whenRow.button) }
        if !deadlineRow.isHidden { order.append(deadlineRow.button) }
        if !repeatChip.isHidden { order.append(repeatChip) }
        if !ruleButton.isHidden { order.append(ruleButton) }
        // 右下角的图标（还没设置的属性）：按从左到右的顺序。
        order += [addWhenButton, addTagsButton, addChecklistButton, addDeadlineButton].filter { !$0.isHidden }
        order.append(moveButton)
        return order
    }

    /// 这一行是重复模板：清单不能勾（Things：只能在副本里勾）。
    private(set) var isTemplateRow = false
    /// 标题前画的是哪种重复标记（N13）；没有时为 nil。
    private(set) var repeatMark: RepeatMark?

    func configure(_ row: TaskListModel.Row, task: TaskRow?, expanded: Bool, draft: TaskListModel.Draft?, today: LocalDay) {
        isTemplateRow = row.repeatStyle == .template
        rowID = row.id
        let done = row.status != .open
        let title = row.title.isEmpty ? L10n["row.untitled"] : row.title
        // 完成：`--text-completed` + 划线（§5.1）；空标题用占位色
        let color = done ? Theme.textCompleted : (row.title.isEmpty ? Theme.textPlaceholder : Theme.fg)
        // 项目行的标题是粗体（Things 的某天、所有项目）。
        let font = row.projectProgress == nil ? Theme.Font.body : NSFont.systemFont(ofSize: Theme.Font.body.pointSize, weight: .semibold)
        var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color, .font: font]
        if done { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        titleLabel.attributedStringValue = NSAttributedString(string: title, attributes: attributes)

        let (symbolName, stateLabel): (String, String) = switch row.status {
        case .open: ("square", L10n["status.open"])
        case .completed: ("checkmark.square.fill", L10n["status.completed"])
        case .canceled: ("xmark.square", L10n["status.canceled"])
        }
        // 某天里的未完成项：虚线框（list-someday.jpg）。
        checkbox.image = row.isSomeday && row.status == .open ? CheckboxImage.dashed : symbol(symbolName, stateLabel)
        checkbox.contentTintColor = row.status == .completed ? Theme.accent : Theme.controlBorder
        checkbox.setAccessibilityValue(row.status == .completed ? 1 : 0)
        checkbox.setAccessibilityLabel(L10n.format("row.complete_checkbox", title))
        // 项目行：饼图代替复选框，标题后面描边小框里的未完成数（Things 的某天、所有项目）。
        // 内容区的饼是蓝色；某天里休眠的项目是灰色（list-someday.jpg）。
        let progress = row.projectProgress
        // 项目行的复选框仍在饼的下面接点击（L2，Things：点圆环完成项目），只是不画；完成后饼变成实心勾。
        // 重复项目的模板画循环箭头（L4），不能从圆环勾掉（模板本身不关闭）。
        let repeatingProject = progress != nil && row.repeatStyle == .template
        if progress != nil { checkbox.image = nil }
        checkbox.isHidden = repeatingProject
        projectPie.isHidden = progress == nil || repeatingProject
        projectRepeatIcon.isHidden = !repeatingProject
        projectPie.fraction = progress?.fraction ?? 0
        projectPie.isClosed = progress != nil && row.status != .open
        projectPie.color = row.isSomeday ? Theme.pie : Theme.projectContent
        projectPie.isDashed = row.isSomeday
        countBox.isHidden = (progress?.open ?? 0) == 0
        countBox.stringValue = progress.map { String($0.open) } ?? ""

        // 标题前：「重复」列表的日期块、⭐（今天的项，不在今天列表里）、🌙（今晚的项，同上）、
        // 重复标记（N13，Things 3.23）：模板和计划里的期次是蓝色圆底箭头，生成的副本是小灰箭头。
        dateChip.isHidden = row.dateChip == nil
        dateChip.stringValue = row.dateChip ?? ""
        starIcon.isHidden = !row.showsTodayStar || row.isEvening
        eveningIcon.isHidden = !row.isEvening
        repeatMark = repeatingProject ? nil : row.repeatStyle.map { $0 == .copy ? .copy : .badge }
        switch repeatMark {
        case .badge:
            repeatIcon.image = RepeatMarkImage.badge(size: 16)
            repeatIcon.contentTintColor = nil
        case .copy:
            repeatIcon.image = ThingsSymbol.repeat.image(size: 13)
            repeatIcon.contentTintColor = Theme.repeatCopyIcon
        case nil: repeatIcon.image = nil
        }
        repeatIcon.isHidden = repeatMark == nil
        leadingIcons.isHidden = dateChip.isHidden && starIcon.isHidden && eveningIcon.isHidden && repeatIcon.isHidden
        let titleAfterIcons = leadingIcons.isHidden ? checkbox.trailingAnchor : leadingIcons.trailingAnchor
        titleLeading?.isActive = false
        titleLeading = titleLabel.leadingAnchor.constraint(equalTo: titleAfterIcons, constant: leadingIcons.isHidden ? Self.titleGap : 4)
        titleLeading?.isActive = true

        // 标题后：📄、☰、标签胶囊。
        notesIcon.isHidden = row.notes.isEmpty
        checklistIcon.isHidden = row.checklistText == nil
        tagPills.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for tag in row.tagTitles { tagPills.addArrangedSubview(TagPillView(title: tag)) }
        tagPills.isHidden = row.tagTitles.isEmpty
        trailingIcons.isHidden = countBox.isHidden && notesIcon.isHidden && checklistIcon.isHidden && tagPills.isHidden

        // 聚合列表：标题下面一行灰字的项目 / 领域名，行变高（44pt）。
        containerLabel.isHidden = row.containerTitle == nil
        containerLabel.stringValue = row.containerTitle ?? ""
        titleCenter.isActive = containerLabel.isHidden
        titleTop.isActive = !containerLabel.isHidden

        if let deadline = row.deadline {
            deadlineFlag.isHidden = false
            deadlineLabel.isHidden = false
            deadlineLabel.stringValue = deadline.text
            // 截止日红旗 + 相对日期；今天到期、过期时文字也是红色（§5.1）
            deadlineLabel.textColor = deadline.isDue ? Theme.deadlineText : Theme.fg2
            // 「有截止日期」（N17）：还没到的截止日是灰旗（Things 的「1 day left」）；别的列表的旗总是红的。
            deadlineFlag.contentTintColor = row.greyFlagAhead && !deadline.isDue ? Theme.fg2 : Theme.deadlineIcon
        } else {
            deadlineFlag.isHidden = true
            deadlineLabel.isHidden = true
        }
        reminderIcon.isHidden = row.reminderTime == nil
        reminderLabel.isHidden = row.reminderTime == nil
        reminderLabel.stringValue = row.reminderTime ?? ""

        // 读屏：标题、状态、日期、所属项目一起读（§9 第 2 条）
        let repeatLabel: String? = switch row.repeatStyle {
        case .template: row.dateChip.map { L10n.format("repeat.spoken.next", $0) } ?? L10n["repeat.spoken.template"]
        case .copy: L10n["repeat.spoken.copy"]
        case .forecast: row.occurrence.map { L10n.format("repeat.spoken.forecast", RowFormat.monthDay($0)) }
            ?? L10n["repeat.spoken.template"]
        case nil: nil
        }
        let parts = [row.repeatStyle == .template ? nil : row.dateChip, title, stateLabel, repeatLabel, row.showsTodayStar ? L10n["row.today"] : nil, row.isEvening ? L10n["section.evening"] : nil,
                     row.reminderTime.map { L10n.format("row.reminder_spoken", $0) },
                     row.projectProgress.flatMap { $0.open > 0 ? String(L10n.format("row.project_remaining", $0.open).dropFirst()) : nil },
                     row.deadline.map { L10n.format("row.deadline_spoken", $0.text) }, row.containerTitle,
                     row.checklistText.map { "\(L10n["card.checklist"]) \($0)" },
                     row.tagTitles.isEmpty ? nil : "\(L10n["card.tags"]) \(row.tagTitles.joined(separator: ", "))"]
            .compactMap { $0 }
        setAccessibilityLabel(parts.joined(separator: L10n["list.separator"]))
        setAccessibilityExpanded(expanded)
        isExpandedRow = expanded
        setHovered(isHovered)
        let canPlan = delegate?.rowCanShowHoverDate(row.id) ?? false
        setAccessibilityCustomActions(canPlan && !expanded ? [NSAccessibilityCustomAction(name: L10n["menu.row.when"]) { [weak self] in
            guard let self else { return false }
            delegate?.rowDidRequestWhen(rowID, from: self)
            return true
        }] : [])

        // 折叠行的元素在展开时让位给卡片
        for view in [leadingIcons, titleLabel, trailingIcons, containerLabel, meta, projectPie, projectRepeatIcon] as [NSView] { view.alphaValue = expanded ? 0 : 1 }
        card.isHidden = !expanded
        if expanded {
            let text = draft?.title ?? row.title
            if titleField.stringValue != text { titleField.stringValue = text }
            let notes = draft?.notes ?? row.notes
            notesView.setMarkdown(notes)
            configureDates(task, today: today)
            configureRepeatChip(row.repeatStyle)
            configureTags(row.tagTitles, ids: task?.tagIDs)
        }
    }

    private var titleLeading: NSLayoutConstraint?

    private func configureRepeatChip(_ style: RepeatStyle?) {
        // 模板：规则行，点了弹出规则菜单；副本、预测行：「这是重复任务的一份副本」，点了跳到模板（Things）。
        ruleButton.isHidden = style != .template
        if style == .template { ruleButton.title = ruleText?() ?? L10n["repeat.badge.template"] }
        ruleButton.setAccessibilityLabel(ruleButton.isHidden ? nil : L10n.format("repeat.rule_spoken", ruleButton.title))
        repeatChip.isHidden = style != .copy && style != .forecast
        repeatChip.title = L10n["repeat.copy_line"]
        repeatChip.toolTip = L10n["repeat.open_template"]
        repeatChip.setAccessibilityLabel(repeatChip.isHidden ? nil : repeatChip.title)
    }

    /// 规则行的菜单（修改规则…、创建下一份、显示上一份、暂停 / 恢复、停止）。
    func ruleMenu() -> NSMenu { ruleMenuProvider?() ?? NSMenu() }

    @objc private func showRuleMenu() {
        ruleMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: ruleButton.bounds.maxY + 4), in: ruleButton)
    }

    /// 卡片里有几行日期（When、截止日），控制器据此算卡片高度。
    static func dateRows(for task: TaskRow?) -> Int {
        guard let task else { return 0 }
        let when = if case .on = task.when { true } else { task.when == .someday }
        return (when ? 1 : 0) + (task.deadline == nil ? 0 : 1)
    }

    private func configureDates(_ task: TaskRow?, today: LocalDay) {
        // 已设置的日期各占一行（list-inbox.jpg），点了打开编辑，× 移除（§5.2）；没设置的在右下角是图标。
        let reminder = task?.status == .open ? task?.reminderTime : nil
        switch task?.when {
        case .on(let day, let evening):
            let (symbol, text): (ThingsSymbol, String) =
                if day <= today, evening { (.evening, L10n["section.evening"]) }
                else if day <= today { (.today, L10n["row.today"]) }
                else { (.upcoming, RowFormat.cardDate(day)) }
            let spoken = reminder.map { "\(text)，\(L10n.format("row.reminder_spoken", $0))" } ?? text
            whenRow.show(symbol: symbol, text: text, reminder: reminder,
                         spoken: L10n.format("card.open_when", spoken), removeLabel: L10n.format("card.remove_when", text))
            whenShown = true
        case .someday:
            let text = L10n["view.someday"]
            whenRow.show(symbol: .someday, text: text,
                         spoken: L10n.format("card.open_when", text), removeLabel: L10n.format("card.remove_when", text))
            whenShown = true
        default:
            whenShown = false
        }
        if let deadline = task?.deadline {
            // Things：「Deadline: Jan 19, 2026  70 days left」（I3）。
            let date = RowFormat.deadlineDate(deadline)
            let text = L10n.format("card.deadline", date)
            let detail = RowFormat.daysLeft(until: deadline, today: today)
            deadlineRow.show(symbol: .deadline, tint: deadline <= today ? Theme.deadlineIcon : Theme.fg, text: text, detail: detail,
                             textColor: deadline <= today ? Theme.deadlineText : Theme.fg,
                             spoken: "\(L10n.format("card.open_deadline", date))，\(detail)",
                             removeLabel: L10n.format("card.remove_deadline", date))
            deadlineShown = true
        } else {
            deadlineShown = false
        }
        layoutDateEditing()
    }

    /// 日期行、右下角图标和日期输入框按「有没有这个日期」「是不是在编辑它」摆好（I3）：
    /// 输入框原地换掉那一行（有日期时）或那个图标（还没有日期时）。只摆视图，不动焦点。
    private func layoutDateEditing() {
        let mode = dateEditMode
        whenRow.isHidden = !whenShown || mode == .when
        deadlineRow.isHidden = !deadlineShown || mode == .deadline
        addWhenButton.isHidden = whenShown || mode == .when
        addDeadlineButton.isHidden = deadlineShown || mode == .deadline
        if let stack = dateInput.superview as? NSStackView, stack.arrangedSubviews.contains(dateInput) {
            stack.removeArrangedSubview(dateInput)
        }
        dateInput.removeFromSuperview()
        dateInput.isHidden = mode == nil
        guard let mode else { return }
        switch (mode, mode == .when ? whenShown : deadlineShown) {
        case (.when, true): dateStack.insertArrangedSubview(dateInput, at: 0)
        case (.deadline, true): dateStack.insertArrangedSubview(dateInput, at: dateStack.arrangedSubviews.firstIndex(of: deadlineRow) ?? 1)
        case (.when, false): iconBar.insertArrangedSubview(dateInput, at: iconBar.arrangedSubviews.firstIndex(of: addWhenButton) ?? 0)
        case (.deadline, false):
            iconBar.insertArrangedSubview(dateInput, at: iconBar.arrangedSubviews.firstIndex(of: addDeadlineButton) ?? iconBar.arrangedSubviews.count)
        }
    }

    /// 开始 / 结束在卡片里编辑日期（控制器调，它记着状态，重载后还原）。换了模式时清空输入框。
    func setDateEditing(_ mode: DateFieldMode?) {
        if let mode, mode != dateEditMode || dateInput.isHidden { dateInput.configure(mode) }
        dateEditMode = mode
        layoutDateEditing()
    }

    /// 卡片里的标签行（H1，Things）：有标签时一行胶囊，点了在卡片里编辑标签，右下角不再放标签图标；没有标签时放图标。
    /// `ids` 是任务上的标签 ID（按库里的顺序）；和 tagChoices 一起得出胶囊对应的标签。
    private func configureTags(_ titles: [String], ids: [String]?) {
        let names = Dictionary(tagChoices.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        appliedTags = (ids ?? []).compactMap { id in names[id].map { (id, $0) } }
        let shown = appliedTags.isEmpty ? titles : appliedTags.map(\.title)
        cardTagRow.show(shown)
        layoutTagEditing(titles: shown)
    }

    /// 标签行、输入框、右下角图标按「有没有标签」「是不是在编辑」摆好（H3）。
    private func layoutTagEditing(titles: [String]) {
        let inRow = isEditingTags && !titles.isEmpty
        if inRow {
            if tagInput.superview !== cardTagRow {
                iconBar.removeArrangedSubview(tagInput)
                tagInput.removeFromSuperview()
                tagInput.dock(false)
                cardTagRow.setCaret(tagInput)
            }
        } else {
            cardTagRow.setCaret(nil)
            dockTagInput()
        }
        tagInput.isHidden = !isEditingTags
        cardTagRow.isHidden = titles.isEmpty
        addTagsButton.isHidden = !titles.isEmpty || isEditingTags
        if !isEditingTags { cardTagRow.selectedIndex = nil }
    }

    /// 输入框放回右下角图标栏，标签图标后面（还没有标签时的位置）。
    private func dockTagInput() {
        guard tagInput.superview !== iconBar else { return }
        tagInput.removeFromSuperview()
        tagInput.dock(true)
        let at = (iconBar.arrangedSubviews.firstIndex(of: addTagsButton) ?? 0) + 1
        iconBar.insertArrangedSubview(tagInput, at: at)
    }

    /// 开始 / 结束在卡片里编辑标签（控制器调，它记着状态，重载后还原）。只摆视图，不动焦点。
    func setTagEditing(_ editing: Bool) {
        isEditingTags = editing
        if !editing { tagInput.field.stringValue = "" }
        layoutTagEditing(titles: cardTagRow.titles)
        if editing { updateTagSuggestions() } else { tagPanel?.hide() }
    }

    /// 标签行在宽 `cellWidth` 的单元格里有多宽（和约束一致：从日期行的左边到标题的右边）。
    static func tagRowWidth(cellWidth: CGFloat) -> CGFloat {
        cellWidth - 2 * cardInset - ListMetrics.leadingInset - textLeading - textTrailing + 1
    }

    /// 卡片里的标签行排成几行：编辑时（且已有标签）输入框跟在最后一个胶囊后面，也占位置。
    static func tagLines(titles: [String], editing: Bool, cellWidth: CGFloat) -> Int {
        guard !titles.isEmpty else { return 0 }
        return CardTagRow.lines(titles: titles, caret: editing, width: tagRowWidth(cellWidth: cellWidth))
    }

    /// 按输入框里（已上屏）的文字重新挑下拉列表的行，摆在输入框下面。
    func updateTagSuggestions() {
        let field = tagInput.field
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
        let query = field.currentEditor()?.string ?? field.stringValue
        tagSuggestions.update(all: tagChoices, applied: Set(appliedTags.map(\.id)), query: query)
        showTagPanel()
    }

    private func showTagPanel() {
        guard isEditingTags, let tagPanel else {
            tagPanel?.hide()
            return
        }
        window?.layoutIfNeeded()
        tagPanel.onPick = { [weak self] i in self?.pickTag(i) }
        tagPanel.show(tagSuggestions, below: tagInput)
    }

    private func pickTag(_ index: Int) {
        guard index < tagSuggestions.items.count else { return }
        let item = tagSuggestions.items[index]
        // 先清空：加上之后数据变化会重载这张卡片，输入框里不能还留着刚才的字。
        tagInput.field.stringValue = ""
        tagInput.field.currentEditor()?.string = ""
        switch item {
        case .tag(let id, _): delegate?.card(rowID, didApplyTag: id)
        case .create(let name): delegate?.card(rowID, didCreateTag: name)
        }
    }

    private func wireTagField() {
        let field = tagInput.field
        field.onChange = { [weak self] _ in
            self?.cardTagRow.selectedIndex = nil
            self?.updateTagSuggestions()
        }
        field.onMove = { [weak self] delta in
            self?.tagSuggestions.move(delta)
            self?.showTagPanel()
        }
        field.onReturn = { [weak self] in
            guard let self else { return }
            if let i = tagSuggestions.highlighted {
                pickTag(i)
            } else if field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
                // 空框里回车：结束编辑（和 Esc 一样，卡片不收起）。
                delegate?.cardDidEndTagEditing(rowID, focusList: true)
            }
        }
        field.onCancel = { [weak self] in
            guard let self else { return }
            delegate?.cardDidEndTagEditing(rowID, focusList: true)
        }
        field.onDelete = { [weak self] in
            guard let self else { return false }
            if let selected = cardTagRow.selectedIndex {
                cardTagRow.selectedIndex = nil
                if selected < appliedTags.count { delegate?.card(rowID, didRemoveTag: appliedTags[selected].id) }
                return true
            }
            // 空框里 ⌫：先选中最后一个胶囊，再按一次才去掉（Things）。
            let text = field.currentEditor()?.string ?? field.stringValue
            guard text.isEmpty, !appliedTags.isEmpty else { return false }
            cardTagRow.selectedIndex = appliedTags.count - 1
            return true
        }
        field.onEnd = { [weak self] in
            guard let self, isEditingTags else { return }
            delegate?.cardDidEndTagEditing(rowID, focusList: false)
        }
    }

    // MARK: 清单

    /// 卡片里的清单；nil 表示数据源不支持清单（不显示）。没有清单项、也没有正在新建的项时不显示（Things 一样），
    /// 右下角放清单图标。
    /// `pending`：控制器记着的、正在新建的那一项插在哪一项后面（.some(nil) 是最前面，nil 是没有在新建）。
    func configureChecklist(_ items: [ChecklistItem]?, pending: String?? = nil) {
        if let pending {
            pendingChecklist = (pending, pendingChecklist?.field ?? makePendingField())
        } else {
            pendingChecklist = nil
        }
        guard let items else {
            checklistStack.isHidden = true
            addChecklistButton.isHidden = true
            return
        }
        // 正在新建的项挂在一个已经不在了的项后面：放到最后。
        if let p = pendingChecklist, let after = p.after, !items.contains(where: { $0.id == after }) {
            pendingChecklist = (items.last?.id, p.field)
        }
        let ids = items.map(\.id)
        if checklistRows.map(\.id) != ids {
            let old = Dictionary(checklistRows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            checklistRows = items.map { item in
                if let row = old[item.id] { return row }
                let box = ChecklistCheckbox()
                box.target = self
                box.action = #selector(checklistToggled(_:))
                box.identifier = NSUserInterfaceItemIdentifier(item.id)
                let field = PasteAwareTextField()
                styleChecklistField(field)
                wireChecklistField(field, id: item.id)
                return (item.id, box, field)
            }
        }
        checklistTitles = Dictionary(items.map { ($0.id, $0.title) }, uniquingKeysWith: { $1 })
        for (row, item) in zip(checklistRows, items) {
            row.box.isOn = item.isDone
            // 模板里的清单项不能勾（核心也拒绝），标题照常能改。
            row.box.isEnabled = !isTemplateRow
            row.box.toolTip = isTemplateRow ? L10n["repeat.template_checklist"] : nil
            row.box.setAccessibilityLabel(item.title)
            styleChecklistItem(row.field, item)
        }
        layoutChecklist()
    }

    /// 按 checklistRows 和正在新建的项重排清单栈（复用已有的行视图，焦点不丢）。
    private func layoutChecklist() {
        var views: [ChecklistRowView] = checklistRows.map { row in
            (row.field.superview as? ChecklistRowView) ?? ChecklistRowView(box: row.box, field: row.field)
        }
        for (view, row) in zip(views, checklistRows) {
            view.handle?.onBegin = { [weak self] p in self?.beginChecklistDrag(row.id, at: p) }
            view.handle?.onDrag = { [weak self] p in self?.moveChecklistDrag(to: p) }
            view.handle?.onDrop = { [weak self] p in self?.endChecklistDrag(at: p) }
            view.handle?.onCancel = { [weak self] in self?.cancelChecklistDrag() }
        }
        if let p = pendingChecklist {
            let view = (p.field.superview as? ChecklistRowView) ?? ChecklistRowView(box: nil, field: p.field)
            let at = p.after.flatMap { a in checklistRows.firstIndex { $0.id == a }.map { $0 + 1 } } ?? 0
            views.insert(view, at: min(at, views.count))
        }
        if checklistStack.arrangedSubviews != views {
            for view in checklistStack.arrangedSubviews where !views.contains(where: { $0 === view }) {
                checklistStack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            for (i, view) in views.enumerated() {
                if checklistStack.arrangedSubviews.firstIndex(of: view) != i {
                    if view.superview != nil { checklistStack.removeArrangedSubview(view) }
                    checklistStack.insertArrangedSubview(view, at: i)
                    if view.constraints.allSatisfy({ $0.secondItem !== checklistStack }) {
                        view.widthAnchor.constraint(equalTo: checklistStack.widthAnchor).isActive = true
                    }
                }
            }
        }
        for (i, view) in views.enumerated() { view.drawsSeparator = i < views.count - 1 || pendingChecklist == nil || view.box != nil }
        let shows = !views.isEmpty
        checklistStack.isHidden = !shows
        addChecklistButton.isHidden = shows
    }

    private func wireChecklistField(_ field: PasteAwareTextField, id: String) {
        field.onCommit = { [weak self] text in
            guard let self, text != checklistTitles[id] else { return }
            checklistTitles[id] = text
            onChecklistRename?(id, text)
        }
        field.onReturn = { [weak self] text in
            guard let self else { return }
            // 回车：先保存这一项，再在它后面新建一项并聚焦（Things）。空的一项回车：删掉它，回到备注。
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                checklistTitles[id] = text
                onChecklistDelete?(id)
                let cell = live
                cell.window?.makeFirstResponder(cell.notesView)
                return
            }
            if text != checklistTitles[id] {
                checklistTitles[id] = text
                onChecklistRename?(id, text)
            }
            live.startNewChecklistItem(after: id)
        }
        field.onDeleteEmpty = { [weak self] in
            guard let self else { return }
            // 空的一项按 ⌫：删掉它，焦点到上一项的末尾（没有上一项就回备注）。
            let previous = previousID(before: id)
            checklistTitles[id] = ""
            onChecklistDelete?(id)
            let cell = live
            cell.focusEnd(of: previous.flatMap { p in cell.checklistRows.first { $0.id == p }?.field })
        }
        field.onPaste = { [weak self] text in self?.onPaste?(text, .checklist) ?? false }
        field.onTab = { [weak self, weak field] backwards in
            guard let self, let field else { return false }
            return focusNext(from: field, backwards: backwards)
        }
    }

    private func previousID(before id: String) -> String? {
        guard let i = checklistRows.firstIndex(where: { $0.id == id }), i > 0 else { return nil }
        return checklistRows[i - 1].id
    }

    func focusEnd(of field: NSTextField?) {
        guard let field else {
            window?.makeFirstResponder(notesView)
            return
        }
        window?.makeFirstResponder(field)
        if let editor = field.currentEditor() { editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0) }
    }

    /// 在 `after` 后面（nil 是最后）放一个空的新清单项并聚焦。输入文字后回车或离开才入库。
    func startNewChecklistItem(after: String?) {
        let after = after ?? checklistRows.last?.id
        let field = pendingChecklist?.field ?? makePendingField()
        field.stringValue = ""
        pendingChecklist = (after, field)
        layoutChecklist()
        onPendingChecklistChange?(.some(after))
        window?.makeFirstResponder(field)
    }

    private func makePendingField() -> PasteAwareTextField {
        let field = PasteAwareTextField()
        styleChecklistField(field)
        field.setAccessibilityPlaceholderValue(L10n["checklist.placeholder"])
        field.setAccessibilityLabel(L10n["checklist.placeholder"])
        field.onPaste = { [weak self] text in self?.onPaste?(text, .checklist) ?? false }
        field.onTab = { [weak self, weak field] backwards in
            guard let self, let field else { return false }
            return focusNext(from: field, backwards: backwards)
        }
        field.onReturn = { [weak self] text in
            guard let self else { return }
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
                // 空的新项回车：不建，回到备注（Things：结束清单输入）。
                endPendingChecklist()
                window?.makeFirstResponder(notesView)
                return
            }
            // 先清空：入库时表格重载可能让这一格失焦，失焦时不能再按原文字建一次。
            let after = pendingChecklist?.after ?? nil
            field.stringValue = ""
            guard let id = onChecklistAdd?(text, after) else { return }
            live.startNewChecklistItem(after: id)
        }
        field.onDeleteEmpty = { [weak self] in
            guard let self else { return }
            let previous = pendingChecklist?.after ?? nil
            endPendingChecklist()
            focusEnd(of: previous.flatMap { p in checklistRows.first { $0.id == p }?.field })
        }
        field.onCommit = { [weak self, weak field] text in
            // 离开（点别处、Tab）：有文字就入库，没有就收起这一格。
            guard let self, let field, pendingChecklist?.field === field else { return }
            let after = pendingChecklist?.after ?? nil
            endPendingChecklist()
            if !text.trimmingCharacters(in: .whitespaces).isEmpty { _ = onChecklistAdd?(text, after) }
        }
        return field
    }

    /// 收起正在新建的那一项（没有入库）。
    func endPendingChecklist() {
        guard pendingChecklist != nil else { return }
        pendingChecklist = nil
        layoutChecklist()
        onPendingChecklistChange?(.none)
    }

    // MARK: 拖动清单项（N5）

    /// 「减少动态效果」打开时直接挪到位、不播动画。测试里换掉。
    static var checklistReducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// 正在拖的项：按下时指针在清单栈里的 y、位置计算、按下时清单栈里的行（含正在新建的那一格，它也让位）。
    private var checklistDrag: (id: String, startY: CGFloat, layout: ChecklistDragLayout, views: [ChecklistRowView])?
    /// 落下 / 回原位的动画走完之前，同一次拖动的收尾只做一次。
    private var checklistDragGeneration = 0
    /// 拖动中，或者松手后落下、回原位的动画还没走完。
    var isDraggingChecklist: Bool { checklistDrag != nil }

    private var checklistAnimates: Bool { !Self.checklistReducesMotion() }

    /// 按住 ☰：这一项抬起来（不变淡），之后跟着指针走。`point` 在清单栈坐标里。
    func beginChecklistDrag(_ id: String, at point: NSPoint) {
        if checklistDrag != nil { finishChecklistDrag() }
        let views = checklistStack.arrangedSubviews.compactMap { $0 as? ChecklistRowView }
        guard let row = checklistRows.first(where: { $0.id == id })?.field.superview as? ChecklistRowView,
              let from = views.firstIndex(where: { $0 === row }) else { return }
        checklistDragGeneration += 1
        checklistDrag = (id, point.y, ChecklistDragLayout(count: views.count, from: from, rowHeight: TaskListModel.checklistRowHeight),
                         views)
        row.isLifted = true
    }

    /// 拖动中：被拖的项跟着指针（不出清单的两头），别的项滑开，在落点空出一格。
    func moveChecklistDrag(to point: NSPoint) {
        guard var drag = checklistDrag else { return }
        drag.layout.drag(by: checklistStack.isFlipped ? point.y - drag.startY : drag.startY - point.y)
        checklistDrag = drag
        for (i, view) in drag.views.enumerated() {
            let offset = drag.layout.offset(of: i)
            guard offset != view.dragOffset else { continue }
            view.setDragOffset(offset, animated: i != drag.layout.from && checklistAnimates)
        }
    }

    /// 松手：在卡片里就落进空位，然后发一次 checklist.reorder（一次撤销）；在卡片外面松手和 Esc 一样取消。
    func endChecklistDrag(at point: NSPoint) {
        guard let drag = checklistDrag else { return }
        guard card.bounds.contains(card.convert(point, from: checklistStack)) else {
            cancelChecklistDrag()
            return
        }
        moveChecklistDrag(to: point)
        guard let final = checklistDrag else { return }
        let move = checklistMove(for: final.layout, views: final.views, id: drag.id)
        settleChecklistDrag(landing: final.layout.landingOffset) { [weak self] in
            if let move { self?.onChecklistMove?(move.id, move.after, move.before) }
        }
    }

    /// Esc、在卡片外面松手：全部回到原位，不发命令。
    func cancelChecklistDrag() {
        guard checklistDrag != nil else { return }
        for view in checklistDrag?.views ?? [] where view.dragOffset != 0 {
            view.setDragOffset(0, animated: checklistAnimates)
        }
        settleChecklistDrag(landing: nil, then: nil)
    }

    /// 被拖的项滑到 `landing`（nil：已经在回原位），动画走完后收尾、再执行 `then`。
    private func settleChecklistDrag(landing: CGFloat?, then: (() -> Void)?) {
        guard let drag = checklistDrag else { return }
        let dragged = drag.views[drag.layout.from]
        guard checklistAnimates else {
            finishChecklistDrag()
            then?()
            return
        }
        if let landing { dragged.setDragOffset(landing, animated: true) }
        let generation = checklistDragGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + ChecklistDragLayout.duration) { [weak self] in
            guard let self, checklistDragGeneration == generation, checklistDrag != nil else { return }
            finishChecklistDrag()
            then?()
        }
    }

    /// 所有行回到排版的位置（不动画），放下被拖的项。紧接着发的 reorder 会按新顺序重排清单栈，中间不会闪一下。
    private func finishChecklistDrag() {
        guard let drag = checklistDrag else { return }
        checklistDrag = nil
        for view in drag.views {
            view.setDragOffset(0, animated: false)
            view.isLifted = false
        }
    }

    /// 按落点排出新顺序（正在新建的那一格不算），求被拖的项的新邻居；顺序没变是 nil。
    private func checklistMove(for layout: ChecklistDragLayout, views: [ChecklistRowView],
                               id: String) -> (id: String, after: String?, before: String?)? {
        var order = views
        order.insert(order.remove(at: layout.from), at: layout.target)
        let ids = order.compactMap { view in checklistRows.first { $0.field.superview === view }?.id }
        guard ids != checklistRows.map(\.id), let to = ids.firstIndex(of: id) else { return nil }
        return (id, to > 0 ? ids[to - 1] : nil, to + 1 < ids.count ? ids[to + 1] : nil)
    }

    /// 把 `id` 移到第 `index` 项之前（index 按移动前的顺序，可以等于项数），交给核心的 checklist.reorder。
    func moveChecklist(_ id: String, toIndex index: Int) {
        var ids = checklistRows.map(\.id)
        guard let from = ids.firstIndex(of: id) else { return }
        let to = index > from ? index - 1 : index
        guard to != from else { return }
        ids.remove(at: from)
        ids.insert(id, at: to)
        let after = to > 0 ? ids[to - 1] : nil
        let before = to + 1 < ids.count ? ids[to + 1] : nil
        onChecklistMove?(id, after, before)
    }

    /// 勾掉的项：`--text-completed`，没有删除线（Things 的 checklist-done-mac.png）。颜色放在输入框的 textColor 上：
    /// 点进去编辑时编辑器沿用它，离开编辑时 AppKit 用它重画文字，不会变回黑色。
    private func styleChecklistItem(_ field: NSTextField, _ item: ChecklistItem) {
        let color = item.isDone ? Theme.textCompleted : Theme.fg
        field.textColor = color
        if let editor = field.currentEditor() as? NSTextView {
            editor.textColor = color
            editor.typingAttributes[.foregroundColor] = color
        } else {
            field.stringValue = item.title
        }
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

    /// ⇧⌘C 和清单图标：在最后新建一项并聚焦（已经在新建时直接聚焦那一项）。
    func focusNewChecklistItem() {
        if let field = pendingChecklist?.field {
            window?.makeFirstResponder(field)
        } else {
            startNewChecklistItem(after: nil)
        }
    }

    // MARK: 悬停的日历（K2）

    private var isExpandedRow = false
    private(set) var isHovered = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    /// 鼠标进出这一行：收起的任务行、不在拖动、不在日志 / 垃圾箱里时显示日历。
    func setHovered(_ hovered: Bool) {
        isHovered = hovered
        hoverDateButton.isHidden = !(hovered && !isExpandedRow && (delegate?.rowCanShowHoverDate(rowID) ?? false))
    }

    @objc private func hoverDatePressed() { delegate?.rowDidRequestWhen(rowID, from: hoverDateButton) }

    @objc private func toggleStatus() {
        // 按住 ⌥ 点复选框 = 取消（§7）
        let alternate = NSApp.currentEvent?.modifierFlags.contains(.option) ?? false
        delegate?.card(rowID, didToggleStatus: alternate)
    }

    @objc private func removeWhen() { delegate?.card(rowID, didRemoveChip: .when) }
    @objc private func removeDeadline() { delegate?.card(rowID, didRemoveChip: .deadline) }
    @objc private func requestMove() { delegate?.cardDidRequestMove(rowID) }

    /// 点日期行：When 打开 Jump Start，截止日打开截止日选择（和右下角的图标同一条命令），弹窗挂在这一行下面。
    @objc private func dateRowPressed(_ sender: NSButton) {
        guard let command = sender.identifier?.rawValue, let row = sender.superview else { return }
        // I3：日期行原地变成输入框（Things）；没有内嵌的日期选择时照旧发命令。
        let mode: DateFieldMode = command == "deadline.set" ? .deadline : .when
        if delegate?.card(rowID, didRequestDateEditing: mode, from: row) == true { return }
        delegate?.card(rowID, didRequestCommand: command, from: row)
    }

    /// 点标签行的空白处（或 Tab 到这一行按空格）：在卡片里编辑标签，光标在最后一个胶囊后面。
    @objc private func tagRowPressed() {
        delegate?.card(rowID, didRequestTagEditingSelecting: nil, from: cardTagRow)
    }

    @objc private func iconPressed(_ sender: NSButton) {
        guard let command = sender.identifier?.rawValue else { return }
        if command == "checklist.add" {
            delegate?.cardDidRequestChecklist(rowID)
        } else if command == "tags.edit" {
            // 标签图标原地变成输入框（H3，Things），不弹窗。
            delegate?.card(rowID, didRequestTagEditingSelecting: nil, from: sender)
        } else if command == "when.jump_start" || command == "deadline.set",
                  delegate?.card(rowID, didRequestDateEditing: command == "deadline.set" ? .deadline : .when, from: sender) == true {
            // 日历图标、旗子原地变成输入框（I3，Things），不弹窗。
        } else {
            delegate?.card(rowID, didRequestCommand: command, from: sender)
        }
    }
    @objc private func openTemplate() { delegate?.cardDidRequestTemplate(rowID) }

    // MARK: 输入

    /// 输入法正在组字时，stringValue 里带着还没上屏的拼音（"mai"）：不算输入，不交给控制器（不进草稿、不安排保存）。
    /// 选字上屏后还会再来一次变化通知，那时才交（Things 一样）。
    func controlTextDidChange(_ obj: Notification) {
        if (titleField.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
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
        case #selector(NSResponder.deleteBackward(_:)) where textView.string.isEmpty && notesView.string.isEmpty
            && TaskListModel.isPendingID(rowID):
            // 还没入库的空白新建，在空标题里按 ⌫：这一条消失（收起时丢掉空白新建，Things 一样）。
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
        // 和标题一样：组字期间的拼音不是输入。
        if notesView.hasMarkedText() { return }
        delegate?.card(rowID, didChangeNotes: notesView.string)
    }

    /// 点链接：用默认程序打开网址、发邮件（Things 一样）；`errand://` 先交给窗口（⌘ 点在新窗口打开，M2）。
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
        guard let url else { return false }
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        if (delegate as? TaskListController)?.onOpenLink?(url, flags) == true { return true }
        NSWorkspace.shared.open(url)
        return true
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

/// 清单项的输入框：失焦提交，回车交给 onReturn（没有时也是提交）；粘贴多行时交给 onPaste，转成多个清单项（§5.19）。
/// 空的时候按 ⌫ 交给 onDeleteEmpty。Tab / ⇧Tab 交给 onTab（卡片按 cardTabOrder 走），返回 false 时照常。
final class PasteAwareTextField: NSTextField, NSTextFieldDelegate {
    var onCommit: ((String) -> Void)?
    var onReturn: ((String) -> Void)?
    var onDeleteEmpty: (() -> Void)?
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
            if let onReturn { onReturn(stringValue) } else { onCommit?(stringValue) }
            return true
        case #selector(NSResponder.deleteBackward(_:)) where stringValue.isEmpty && textView.string.isEmpty:
            guard let onDeleteEmpty else { return false }
            onDeleteEmpty()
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

/// 分组标题（F1，照 Things 的 list-upcoming.jpg / list-anytime.jpg）：
/// - 计划的某天：大号日子数字 + 灰色的「明天」/ 星期，右边一条细灰线。只有有任务的日子才有这一行（G2）。
/// - 计划的某月：同样的样式，没有大数字（「2027年1月」）。
/// - 随时、某天的领域 / 项目：图标（立方体 / 进度饼）+ 粗体名字，下面一条细灰线。
/// - 其余（今晚、日志的日期）：Heading 字号 + 下面一条细灰线。
/// 拖动经过时文字变成强调色。
final class SectionHeaderView: NSTableCellView {
    enum Style: Equatable {
        case day(number: String, detail: String)
        case month(String)
        case container(TaskSection.ContainerKind, String)
        /// 分组的今天（K4；L3 照 Mac 的 today-grouped-mac.png）：同样的图标，名字大一号，没有 ›（那是 iOS 的样子），
        /// 点标题打开那个列表。
        case openable(TaskSection.ContainerKind, String)
        /// 今天列表的「今晚」：前面是月亮（J1，list-today.jpg 的「🌙 This Evening」）。
        case evening(String)
        case plain(String)
        /// 「重复」列表最后的灰色「已暂停」（I4）。
        case paused(String)
        /// 领域页的「计划」「某天」（N8，用户的 Things 截图）：那个列表的彩色图标、粗体名字，线在下面。
        case list(ListIcon, String)
    }

    let number = NSTextField(labelWithString: "")
    let label = NSTextField(labelWithString: "")
    let icon = NSImageView()
    /// 项目分组标题前的蓝色进度饼（K3）：真实进度，和侧边栏同一个口径。
    let pie = ProgressPie()
    let rule = NSBox()
    /// 点了这一行（分组的今天打开那个列表）；别的标题为 nil。
    var onClick: (() -> Void)?
    private(set) var style: Style = .plain("")
    private var ruleBesideLabel: [NSLayoutConstraint] = []
    private var ruleBelowLabel: [NSLayoutConstraint] = []
    private var labelAfterNumber: NSLayoutConstraint!
    private var labelAfterIcon: NSLayoutConstraint!
    private var labelAtLeading: NSLayoutConstraint!

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        number.font = NSFont.systemFont(ofSize: 24, weight: .bold)
        number.textColor = Theme.fg
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        icon.imageScaling = .scaleProportionallyUpOrDown
        rule.boxType = .custom
        rule.borderWidth = 0
        rule.fillColor = Theme.line
        pie.color = Theme.projectContent
        pie.isHidden = true
        for view in [number, label, icon, pie, rule] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        labelAfterNumber = label.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: 6)
        labelAfterIcon = label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8)
        labelAtLeading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12 + ListMetrics.leadingInset)
        // 日、月：线在文字右边，和数字的中线对齐（Things 的线从「Tomorrow」后面接出去）。
        ruleBesideLabel = [
            rule.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 10),
            rule.topAnchor.constraint(equalTo: number.topAnchor, constant: 4),
        ]
        // 领域、项目、其他：线在文字下面，从左边到右边。
        ruleBelowLabel = [
            rule.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12 + ListMetrics.leadingInset),
            rule.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ]
        NSLayoutConstraint.activate([
            number.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12 + ListMetrics.leadingInset),
            number.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            label.firstBaselineAnchor.constraint(equalTo: number.firstBaselineAnchor),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12 + ListMetrics.leadingInset),
            icon.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            pie.centerXAnchor.constraint(equalTo: icon.centerXAnchor),
            pie.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            pie.widthAnchor.constraint(equalToConstant: 15),
            pie.heightAnchor.constraint(equalToConstant: 15),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            rule.heightAnchor.constraint(equalToConstant: 1),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
        ])
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(click)))
        textField = label
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func click() { onClick?() }

    /// `view`：今天里的领域、项目标题能点开那个列表（K4，分组的今天）。
    static func style(for section: TaskSection.Kind, title: String, today: LocalDay, view: ViewID? = nil) -> Style {
        // 「有截止日期」（N17，deadlines-list-mac-user.png）：日子、月份都是普通的粗体小标题，不是计划页的大日期。
        if view == .deadlines { return .plain(title) }
        switch section {
        case .container(let kind, _, let name) where view == .today: return .openable(kind, name)
        case .day(let day):
            let (number, detail) = RowFormat.dayHeader(day, today: today)
            return .day(number: number, detail: detail)
        case .month: return .month(title)
        case .container(let kind, _, let name): return .container(kind, name)
        case .eveningGroup(let kind, _, let name): return .openable(kind, name)
        case .evening: return .evening(title)
        case .paused: return .paused(title)
        case .upcoming: return .list(.upcoming, title)
        case .someday: return .list(.someday, title)
        default: return .plain(title)
        }
    }

    /// `progress`：项目分组标题的饼图份额（K3，真实进度）；别的标题不用。
    func configure(_ style: Style, spoken: String, isDropTarget: Bool, progress: Double? = nil) {
        self.style = style
        NSLayoutConstraint.deactivate(ruleBesideLabel + ruleBelowLabel + [labelAfterNumber, labelAfterIcon, labelAtLeading])
        number.isHidden = true
        icon.isHidden = true
        pie.isHidden = true
        let tint = isDropTarget ? Theme.accent : Theme.fg
        switch style {
        case .day(let n, let detail):
            number.isHidden = false
            number.stringValue = n
            number.textColor = tint
            label.stringValue = detail
            label.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
            label.textColor = isDropTarget ? Theme.accent : Theme.fg2
            NSLayoutConstraint.activate(ruleBesideLabel + [labelAfterNumber])
        case .month(let title):
            // 没有大数字：数字留空（隐藏但仍给文字定基线），线照日的位置排。
            number.stringValue = ""
            label.stringValue = title
            label.font = NSFont.systemFont(ofSize: 18, weight: .bold)
            label.textColor = tint
            NSLayoutConstraint.activate(ruleBesideLabel + [labelAtLeading])
        case .container(let kind, let title), .openable(let kind, let title):
            // 内容区（K3，list-anytime.jpg）：领域是绿色立方体，项目是蓝色的真实进度饼。
            if kind == .area {
                icon.isHidden = false
                icon.image = ThingsSymbol.area.image(size: 16)
                icon.contentTintColor = ListIcon.area.color(in: .content)
            } else {
                pie.isHidden = false
                pie.fraction = progress ?? 0
            }
            // 标签在图标列后面：两种都用同一个约束（饼和图标同一个位置）。
            number.stringValue = ""
            label.stringValue = title
            // 分组的今天（today-grouped-mac.png）：名字比行里的字大一号。
            let isOpenable = if case .openable = style { true } else { false }
            label.font = NSFont.systemFont(ofSize: isOpenable ? 15 : 14, weight: .bold)
            label.textColor = tint
            NSLayoutConstraint.activate(ruleBelowLabel + [labelAfterIcon])
        case .evening(let title), .list(_, let title):
            icon.isHidden = false
            if case .list(let list, _) = style {
                icon.image = list.image(size: 16, place: .content)
            } else {
                icon.image = ThingsSymbol.evening.image(size: 16)
            }
            icon.contentTintColor = nil
            number.stringValue = ""
            label.stringValue = title
            label.font = NSFont.systemFont(ofSize: 14, weight: .bold)
            label.textColor = tint
            NSLayoutConstraint.activate(ruleBelowLabel + [labelAfterIcon])
        case .plain(let title):
            number.stringValue = ""
            label.stringValue = title
            label.font = Theme.Font.heading
            label.textColor = tint
            NSLayoutConstraint.activate(ruleBelowLabel + [labelAtLeading])
        case .paused(let title):
            number.stringValue = ""
            label.stringValue = title
            label.font = Theme.Font.heading
            label.textColor = Theme.fg2
            NSLayoutConstraint.activate(ruleBelowLabel + [labelAtLeading])
        }
        setAccessibilityLabel(spoken)
    }

    var titleColorForTesting: NSColor? { label.textColor }
}

/// 随时里折起来的长分组末尾：灰色「显示另外 N 项」，点一下展开（Things 的 Show 18 more）。
final class ShowMoreView: NSTableCellView {
    let button = NSButton()
    var onPress: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        button.isBordered = false
        button.target = self
        button.action = #selector(press)
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12 + ListMetrics.leadingInset),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(title: String, spoken: String) {
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: Theme.Font.body, .foregroundColor: Theme.fg2,
        ])
        button.setAccessibilityLabel(spoken)
    }

    @objc private func press() { onPress?() }
}
