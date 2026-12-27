// Jump Start（⌘S、卡片的日历图标）与截止日弹窗（⇧⌘D），D2 照 Things 3 重做：紧凑的一列。
// When 模式：自然语言输入框（边输入边显示核心的识别结果，回车交给核心的 JumpStart 命令）、
// ⭐ 今天、🌙 今晚、自绘月历（星期一开头，今天画成 ★，今天以前空着，`>` 翻月）、🗄 某天、＋ 添加提醒、
// 已有日期时的「清除」（回到随时，提醒一起清掉）。截止日模式是输入框、月历和「清除」。
// K2（Things：→ + Add Reminder → 输入时间）：「添加提醒」不关弹窗，换成输入时间的那一步：选项收起，只列带时间的建议行
// （「3pm」→ 今天还来得及就是今天、明天、后天）；项已有日期时时间落在那一天。⇧⌘A 直接打开在这一步。
// 已有提醒时那一行写「提醒 09:00」。
// I3（Things）：一输入，选项就换成建议行（核心的 parse_date_candidates）：左边识别出的结果、右边灰字，
// ↑↓ 选，回车把那一行的规范文字交给 Jump Start（截止日直接写日子，不带时间）。清空输入框后选项回来。
// 嵌入模式（`embedded`）没有自己的输入框：卡片里的日期输入框（DateInputBox）把文字和按键转进来，
// 整列画成 Things 的深色下拉列表，浅色外观下也是深色。
// 月历排法与键盘选择在 ErrandList 的 JumpStartModel，这里只做界面。
// 键盘：打开时焦点在输入框；↑↓ 在各行和月历之间走（有建议行时在建议行里走），月历里 ←→↑↓ 按天 / 周；
// 回车确认；Esc 关闭不写；输入法组字时的拼音不算输入，回车和 Esc 归输入法。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore

@MainActor
final class DatePickerController: NSViewController, NSTextFieldDelegate, InlineDatePicker, AnchoredPanelContent {
    enum Mode { case when, deadline }
    enum Choice: Equatable {
        case when(When)
        case deadline(LocalDay?)
        /// Jump Start 输入框里的文字，交给核心解析。
        case text(String)
        /// 建议行（I3）：When 模式交给 Jump Start 的规范文字；截止日模式是 `.deadline(day)`。
        case suggestion(DateCandidate)
    }

    // N38（when-picker-mac.jpg、natural-language-mac-sheet.jpg，按正文 14pt 换算）。
    private static let width: CGFloat = 218
    private static let inset: CGFloat = 5
    private static let cell = NSSize(width: 29, height: 21.5)

    private let localizer: Localizer
    private let mode: Mode
    private let today: LocalDay
    private let preview: (String) -> DatePreview?
    private let suggest: (String) -> [DateCandidate]
    private let embedded: Bool
    /// 已有的提醒（`HH:MM`）：「添加提醒」那一行写成「提醒 09:00」。
    private let reminder: String?
    /// 项已有的计划日（今晚是「tonight」）：输入时间那一步把它写在时间前面，提醒落在那一天。
    private let reminderDay: String?
    /// 正在「添加提醒」那一步（输入时间）。
    private(set) var isAddingReminder = false
    /// 打开时就在这一步（⇧⌘A）：Esc 关弹窗；从「添加提醒」那一行进来的，Esc 回到选项。
    private let opensOnReminder: Bool
    private let done: (Choice?) -> Void
    let input = NSTextField()
    private let previewLabel = NSTextField(labelWithString: "")
    private var recognized: DatePreview?
    private let calendar = NSStackView()
    private var buttons: [JumpStartModel.Selection: PickerButton] = [:]
    /// Jump Start 的各行（今天 … 清除）；打字时藏起来，换成建议行。
    private let choices = NSStackView()
    private let suggestionList = SuggestionRowsView()
    /// 输入的文字（已上屏）：嵌入模式由卡片的输入框给。
    private(set) var text = ""
    /// 打字后的建议行；没有字时为 nil（显示 Jump Start 的各行）。
    private(set) var suggestions: [DateCandidate]?
    private(set) var highlightedSuggestion: Int?
    /// 键盘选中的行或日子；改它就重画高亮，翻月时重排月历。
    var model: JumpStartModel {
        didSet {
            if model.grid != oldValue.grid { buildCalendar() }
            showSelection()
        }
    }

    /// `hasDate`：选中项已有计划日期（截止日模式：已有截止日期），多一行「清除」。
    /// `suggest`：输入的文字 → 建议行（核心的 parse_date_candidates）；没给时只有 D2 的预览。
    /// `embedded`：放进卡片日期输入框的下拉列表，没有自己的输入框，深色。
    /// `offersReminder`：有没有「添加提醒」那一行（笔记没有提醒，N31）。
    /// `reminder`、`reminderDay`：已有的提醒和计划日（K2）；`addingReminder`：打开时就在输入时间那一步（⇧⌘A）。
    init(localizer: Localizer, mode: Mode, today: LocalDay, hasDate: Bool = false,
         preview: @escaping (String) -> DatePreview? = { _ in nil },
         suggest: ((String) -> [DateCandidate])? = nil, embedded: Bool = false, offersReminder: Bool = true,
         reminder: String? = nil, reminderDay: String? = nil, addingReminder: Bool = false,
         done: @escaping (Choice?) -> Void) {
        self.localizer = localizer
        self.mode = mode
        self.today = today
        self.preview = preview
        self.suggest = suggest ?? { _ in [] }
        self.hasSuggestions = suggest != nil
        self.embedded = embedded
        self.reminder = reminder
        self.reminderDay = reminderDay
        self.opensOnReminder = addingReminder && mode == .when
        self.done = done
        model = JumpStartModel(mode: mode == .when ? .when : .deadline, today: today, hasDate: hasDate, offersReminder: offersReminder)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private let hasSuggestions: Bool
    /// 自己的输入框；嵌入模式没有。
    private var fieldBox: PanelFieldBox?
    private var placeholder: String { localizer[mode == .when ? "date_field.when" : "date_field.deadline"] }
    /// 空着的输入框（只有字，没有框）下面空得少，画出框以后和建议行离开一点。
    private static let fieldToChoices: CGFloat = 2
    private static let fieldToSuggestions: CGFloat = 7

    var previewText: String { previewLabel.stringValue }

    private var locale: Locale { Locale(identifier: localizer.chain.first ?? "en") }

    override func loadView() {
        let root = KeyCatcher()
        root.onCommand = { [weak self] in self?.handle($0) ?? false }
        if embedded {
            // Things 的下拉列表在浅色外观下也是深色（和 H3 的标签下拉列表同一个样子）。
            root.appearance = NSAppearance(named: .darkAqua)
            root.wantsLayer = true
            root.layer?.backgroundColor = SuggestionRowsView.background.cgColor
            root.layer?.cornerRadius = 9
        }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        // 打字时藏起来的选项不占高度：下拉列表缩到只有建议行那么高（Things）。
        stack.detachesHiddenViews = true
        stack.edgeInsets = NSEdgeInsets(top: Self.inset, left: Self.inset, bottom: Self.inset, right: Self.inset)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            // 建议行比 Jump Start 那一列宽时（「周三 3月17日 2027 20:00  89 天后」），整列跟着变宽。
            stack.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.width),
        ])
        let rowWidth = Self.width - 2 * Self.inset
        func row(_ selection: JumpStartModel.Selection, _ key: String, _ symbol: String?, _ tint: NSColor?, id: String,
                 grey: Bool = false) -> PickerButton {
            let b = PickerButton(title: localizer[key], symbol: symbol, tint: tint, grey: grey)
            b.setAccessibilityIdentifier(id)
            b.target = self
            b.action = #selector(pick(_:))
            b.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true
            b.onHover = { [weak self] in self?.hover(selection) }
            buttons[selection] = b
            return b
        }

        choices.orientation = .vertical
        choices.alignment = .leading
        choices.spacing = 0
        choices.detachesHiddenViews = true
        suggestionList.isHidden = true
        suggestionList.onPick = { [weak self] i in self?.pickSuggestion(i) }
        suggestionList.onHover = { [weak self] i in self?.highlightSuggestion(i) }
        suggestionList.widthAnchor.constraint(greaterThanOrEqualToConstant: rowWidth).isActive = true
        // 截止日也有输入框（I3，Things：⇧⌘D 打「10w」）；嵌入模式的输入框在卡片里。
        if !embedded, mode == .when || hasSuggestions {
            input.placeholderString = placeholder
            input.delegate = self
            let fieldBox = PanelFieldBox(field: input, radius: 6, plainWhenEmpty: true, clearLabel: localizer["jump_start.clear"])
            fieldBox.onClear = { [weak self] in self?.inputChanged() }
            self.fieldBox = fieldBox
            input.setAccessibilityLabel(localizer["command.when.jump_start"])
            input.setAccessibilityIdentifier("jumpstart.input")
            previewLabel.font = .systemFont(ofSize: 11)
            previewLabel.textColor = Theme.fg2
            previewLabel.isHidden = true
            stack.addArrangedSubview(fieldBox)
            stack.addArrangedSubview(previewLabel)
            // 建议行更宽时框跟着变宽。
            fieldBox.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -Self.inset).isActive = true
            stack.setCustomSpacing(Self.fieldToChoices, after: fieldBox)
            stack.setCustomSpacing(6, after: previewLabel)
        }
        stack.addArrangedSubview(suggestionList)
        stack.addArrangedSubview(choices)
        if mode == .when {
            choices.addArrangedSubview(row(.today, "jump_start.today", "star.fill", Theme.today, id: "jumpstart.today"))
            choices.addArrangedSubview(row(.evening, "jump_start.evening", "moon.fill", Theme.evening, id: "jumpstart.evening"))
        }
        calendar.orientation = .vertical
        calendar.alignment = .centerX
        calendar.spacing = 0
        calendar.setAccessibilityLabel(localizer[mode == .when ? "command.when.jump_start" : "command.deadline.set"])
        calendar.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true
        choices.addArrangedSubview(calendar)
        choices.setCustomSpacing(3, after: calendar)
        if mode == .when {
            choices.addArrangedSubview(row(.someday, "jump_start.someday", "archivebox.fill", Theme.someday, id: "jumpstart.someday"))
        }
        if model.items.contains(.addReminder) {
            let b = row(.addReminder, "jump_start.add_reminder", reminder == nil ? "plus" : "bell", Theme.fg2, id: "jumpstart.reminder",
                        grey: reminder == nil)
            if let reminder { b.title = String(format: localizer["jump_start.reminder"], reminder) }
            choices.addArrangedSubview(b)
        }
        if model.items.contains(.clear) {
            choices.addArrangedSubview(row(.clear, "jump_start.clear", nil, nil, id: "jumpstart.clear"))
        }
        view = root
        buildCalendar()
        showSelection()
        if opensOnReminder { beginReminder() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        focusInitialResponder()
    }

    /// 有输入框时焦点在输入框；没有时（旧的截止日、嵌入模式）由根视图接按键。
    func focusInitialResponder() {
        view.window?.makeFirstResponder(input.superview != nil ? input : view)
    }

    // MARK: 月历

    private func buildCalendar() {
        for v in calendar.arrangedSubviews { calendar.removeArrangedSubview(v); v.removeFromSuperview() }
        for key in buttons.keys { if case .day = key { buttons[key] = nil } }
        let grid = model.grid
        if let title = grid.title(locale: locale) {
            // 不是当月：月份名和 `<`（Things 没有年月标题栏，当月什么都不显示）。
            let back = PickerButton(title: "", symbol: "chevron.left", tint: Theme.fg2)
            back.setAccessibilityIdentifier("jumpstart.previous_month")
            back.setAccessibilityLabel(localizer["jump_start.previous_month"])
            back.target = self
            back.action = #selector(previousMonth)
            let name = NSTextField(labelWithString: title)
            name.font = .systemFont(ofSize: 12, weight: .semibold)
            name.textColor = Theme.fg
            let header = NSStackView(views: [back, name])
            header.spacing = 4
            header.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 2, right: 0)
            calendar.addArrangedSubview(header)
            header.widthAnchor.constraint(equalTo: calendar.widthAnchor).isActive = true
        }
        let weekdays = MonthGrid.weekdaySymbols(locale: locale).map { symbol -> NSView in
            let l = NSTextField(labelWithString: symbol)
            l.font = .systemFont(ofSize: 10, weight: .bold)
            l.textColor = Theme.fg2
            l.alignment = .center
            return l
        }
        let gridView = NSGridView(views: [weekdays])
        gridView.rowSpacing = 0
        gridView.columnSpacing = 0
        var cells: [NSView] = []
        for cell in grid.cells {
            switch cell {
            case .blank: cells.append(NSView())
            case .day(let day):
                let today = grid.isToday(day)
                let b = PickerButton(title: today ? "" : "\(day.day)", symbol: today ? "star.fill" : nil, tint: Theme.fg,
                                     centered: true)
                b.setAccessibilityIdentifier("jumpstart.day.\(day)")
                b.setAccessibilityLabel(day.description)
                b.target = self
                b.action = #selector(pick(_:))
                b.onHover = { [weak self] in self?.hover(.day(day)) }
                buttons[.day(day)] = b
                cells.append(b)
            case .next:
                let b = PickerButton(title: "", symbol: "chevron.right", tint: Theme.fg2, centered: true)
                b.setAccessibilityIdentifier("jumpstart.next_month")
                b.setAccessibilityLabel(localizer["jump_start.next_month"])
                b.target = self
                b.action = #selector(nextMonth)
                cells.append(b)
            }
            if cells.count == 7 { gridView.addRow(with: cells); cells = [] }
        }
        for i in 0..<gridView.numberOfColumns { gridView.column(at: i).width = Self.cell.width; gridView.column(at: i).xPlacement = .fill }
        for i in 1..<gridView.numberOfRows { gridView.row(at: i).height = Self.cell.height; gridView.row(at: i).yPlacement = .fill }
        gridView.row(at: 0).height = 21
        gridView.row(at: 0).yPlacement = .center
        calendar.addArrangedSubview(gridView)
        resize()
    }

    @objc private func nextMonth() { model.showNextMonth() }
    @objc private func previousMonth() { model.showPreviousMonth() }

    private func showSelection() {
        for (selection, b) in buttons { b.isCurrent = selection == model.selection }
    }

    private func hover(_ selection: JumpStartModel.Selection) {
        guard model.selection != selection else { return }
        model.select(selection)
    }

    /// 内容（那一列）的大小。按列本身算：根视图放进弹窗或下拉列表以后，它的 frame 会变成约束，按它算缩不回去。
    private func resize() {
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.subviews.first?.fittingSize ?? view.fittingSize
    }

    // MARK: 选择

    @objc private func pick(_ sender: PickerButton) {
        guard let selection = buttons.first(where: { $0.value === sender })?.key else { return }
        confirm(selection)
    }

    private func confirm(_ selection: JumpStartModel.Selection) {
        switch model.outcome(selection) {
        case .when(let when): done(.when(when))
        case .deadline(let day): done(.deadline(day))
        case .addReminder: beginReminder()
        }
    }

    // MARK: 添加提醒（K2）

    /// 换成输入时间的那一步：选项收起，输入框换提示，焦点在输入框。
    private func beginReminder() {
        guard mode == .when else { return }
        isAddingReminder = true
        input.placeholderString = localizer["jump_start.reminder_placeholder"]
        input.stringValue = ""
        setText("")
        // 嵌入模式的输入框在卡片里，焦点留在那里。
        if !embedded { view.window?.makeFirstResponder(input.superview != nil ? input : view) }
    }

    /// 从「添加提醒」那一行进来的，Esc 回到选项。
    private func endReminder() {
        isAddingReminder = false
        input.placeholderString = placeholder
        input.stringValue = ""
        setText("")
    }

    /// 输入时间那一步的建议行：只要带时间的；项已有日期时先按那一天找（「2027-01-05 3pm」）。
    private func reminderSuggestions(_ text: String) -> [DateCandidate] {
        let timed = { (t: String) in self.suggest(t).filter { $0.time != nil } }
        if let day = reminderDay {
            let onDay = timed("\(day) \(text)")
            if !onDay.isEmpty { return onDay }
        }
        return timed(text)
    }

    // MARK: 建议行（I3）

    var isShowingSuggestions: Bool { suggestions != nil }

    /// 卡片的输入框（嵌入模式）或自己的输入框里的文字变了（已上屏的）。
    func setText(_ text: String) {
        self.text = text
        fieldBox?.refresh()
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if isAddingReminder, trimmed.isEmpty {
            // 还没打字：一行灰字说怎么写（嵌入模式里卡片的输入框不换提示）。
            suggestions = []
            highlightedSuggestion = nil
            showSuggestions()
            return
        }
        guard hasSuggestions, !trimmed.isEmpty else {
            suggestions = nil
            highlightedSuggestion = nil
            showSuggestions()
            return
        }
        let list = isAddingReminder ? reminderSuggestions(trimmed) : suggest(trimmed)
        suggestions = list
        highlightedSuggestion = list.isEmpty ? nil : 0
        showSuggestions()
    }

    private func showSuggestions() {
        let typing = suggestions != nil
        choices.isHidden = typing
        suggestionList.isHidden = !typing
        // 藏起来的选项要真的拿出栈，下拉列表才缩到建议行那么高（只设 detachesHiddenViews 时 fittingSize 还按原来的高度）。
        if let stack = choices.superview as? NSStackView ?? suggestionList.superview as? NSStackView {
            if typing, stack.arrangedSubviews.contains(choices) {
                stack.removeArrangedSubview(choices)
                choices.removeFromSuperview()
                if let fieldBox { stack.setCustomSpacing(Self.fieldToSuggestions, after: fieldBox) }
            } else if !typing, !stack.arrangedSubviews.contains(choices) {
                stack.addArrangedSubview(choices)
                if let fieldBox { stack.setCustomSpacing(Self.fieldToChoices, after: fieldBox) }
            }
        }
        if hasSuggestions { previewLabel.isHidden = true }
        let empty = isAddingReminder && text.trimmingCharacters(in: .whitespaces).isEmpty
            ? localizer["jump_start.reminder_placeholder"] : localizer["date_field.none"]
        let rows: [SuggestionRowsView.Row] = suggestions.map { list in
            list.isEmpty ? [.init(title: empty, detail: "", icon: nil)]
                : list.map { c in
                    let t = DateSuggestionText(c, today: today)
                    return .init(title: t.title, detail: t.detail, icon: Self.icon(c, mode: mode))
                }
        } ?? []
        suggestionList.rows = rows
        suggestionList.highlighted = highlightedSuggestion
        resize()
    }

    /// 建议行前面的图标：日期是日历（Things 红色的日历），今天 ⭐、今晚 🌙、某天 🗄；截止日是旗子。
    private static func icon(_ c: DateCandidate, mode: Mode) -> (String, NSColor) {
        if mode == .deadline { return ("flag.fill", Theme.deadlineIcon) }
        switch c.label {
        case .today: return ("star.fill", Theme.today)
        case .evening: return ("moon.fill", Theme.evening)
        case .someday: return ("archivebox.fill", Theme.someday)
        case .anytime: return ("tray.full", Theme.fg2)
        default: return ("calendar", Theme.deadlineIcon)
        }
    }

    private func moveSuggestion(_ delta: Int) {
        guard let list = suggestions, !list.isEmpty else { return }
        let next = min(max((highlightedSuggestion ?? -1) + delta, 0), list.count - 1)
        highlightSuggestion(next)
    }

    private func highlightSuggestion(_ i: Int) {
        guard let list = suggestions, list.indices.contains(i) else { return }
        highlightedSuggestion = i
        suggestionList.highlighted = i
    }

    private func pickSuggestion(_ i: Int) {
        guard let list = suggestions, list.indices.contains(i) else { return }
        let c = list[i]
        switch mode {
        case .when: done(.suggestion(c))
        case .deadline: done(.deadline(c.day(today: today)))
        }
    }

    /// 嵌入模式：卡片的输入框转来的编辑命令（↑↓、回车、Esc）。处理了返回 true。
    func perform(_ selector: Selector) -> Bool { handle(selector) }

    @objc func pickReminder() { confirm(.addReminder) }

    /// 输入框和根视图收到的编辑命令（↑↓←→、回车、Esc）。处理了返回 true。
    private func handle(_ selector: Selector) -> Bool {
        if isAddingReminder, !opensOnReminder, selector == #selector(NSResponder.cancelOperation(_:)) {
            endReminder()
            return true
        }
        if suggestions != nil {
            switch selector {
            case #selector(NSResponder.moveDown(_:)): moveSuggestion(1)
            case #selector(NSResponder.moveUp(_:)): moveSuggestion(-1)
            case #selector(NSResponder.insertNewline(_:)):
                if let i = highlightedSuggestion { pickSuggestion(i) } else { NSSound.beep() }
            case #selector(NSResponder.cancelOperation(_:)): done(nil)
            default: return false
            }
            return true
        }
        let hasText = !text.trimmingCharacters(in: .whitespaces).isEmpty
        switch selector {
        case #selector(NSResponder.moveDown(_:)): model.moveDown()
        case #selector(NSResponder.moveUp(_:)): model.moveUp()
        // 输入框有字时 ←→ 移动光标；没字时在月历里按天走。
        case #selector(NSResponder.moveLeft(_:)) where !hasText: model.moveLeft()
        case #selector(NSResponder.moveRight(_:)) where !hasText: model.moveRight()
        case #selector(NSResponder.insertNewline(_:)):
            if hasText { confirmText() } else { confirm(model.selection) }
        case #selector(NSResponder.cancelOperation(_:)): done(nil)
        default: return false
        }
        return true
    }

    // MARK: 输入框

    func controlTextDidChange(_ obj: Notification) {
        // 输入法组字期间的拼音不是输入（G1）。
        fieldBox?.refresh()
        if (input.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
        inputChanged()
    }

    private func inputChanged() {
        text = input.stringValue
        if hasSuggestions { setText(text) } else { refresh() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // 输入法组字时回车用于选字、Esc 取消组字，都不归弹窗。
        if textView.hasMarkedText() { return false }
        return handle(selector)
    }

    /// 回车：识别出了整段日期才确认；否则留在弹窗里，预览已经说明没识别出。
    @discardableResult
    func confirmText() -> Bool {
        let text = input.stringValue.trimmingCharacters(in: .whitespaces)
        guard let recognized, recognized.when != nil, recognized.title.isEmpty, recognized.rejected.isEmpty else {
            NSSound.beep()
            return false
        }
        done(.text(text))
        return true
    }

    private func refresh() {
        let text = input.stringValue.trimmingCharacters(in: .whitespaces)
        recognized = text.isEmpty ? nil : preview(text)
        let wasHidden = previewLabel.isHidden
        previewLabel.isHidden = text.isEmpty
        defer { if wasHidden != previewLabel.isHidden { resize() } }
        guard let r = recognized, let when = r.when, r.title.isEmpty, r.rejected.isEmpty else {
            previewLabel.stringValue = localizer["jump_start.preview.none"]
            return
        }
        var summary = Self.label(when, today: today, localizer: localizer)
        if let time = r.reminderTime {
            summary += " · " + String(format: localizer["quick_add.preview.reminder"], time)
        }
        previewLabel.stringValue = String(format: localizer["jump_start.preview"], summary)
    }

    /// 预览里的 When：今天、今晚、某天、随时用文案，具体日期用 `YYYY-MM-DD`。
    static func label(_ when: When, today: LocalDay, localizer: Localizer) -> String {
        switch when {
        case .on(let day, true) where day == today: localizer["when.label.evening"]
        case .on(let day, _) where day == today: localizer["when.label.today"]
        case .on(let day, _): day.description
        case .someday: localizer["when.label.someday"]
        case .anytime: localizer["when.label.anytime"]
        case .inbox: localizer["quick_add.preview.inbox"]
        }
    }
}

/// 弹窗的根视图：截止日模式没有输入框，按键由它接，经 interpretKeyEvents 变成编辑命令。
@MainActor
private final class KeyCatcher: NSView {
    var onCommand: (Selector) -> Bool = { _ in false }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        interpretKeyEvents([event])
    }

    override func doCommand(by selector: Selector) {
        if !onCommand(selector) { super.doCommand(by: selector) }
    }
}

/// 一行（图标 + 文字）或月历里的一格。当前选中的用实心强调色、白字（Things 的高亮）。
/// 颜色在 updateLayer 里按当时的外观解析，切深色 / 浅色后跟着变。
@MainActor
final class PickerButton: NSButton {
    var isCurrent = false {
        didSet { if isCurrent != oldValue { needsDisplay = true; updateTitle() } }
    }
    var onHover: (() -> Void)?
    /// 图标的 SF Symbol 名（今天那格是 star.fill）。
    let symbol: String?
    static let rowHeight: CGFloat = 24
    private let grey: Bool
    private let tint: NSColor?
    private let centered: Bool

    init(title: String, symbol: String?, tint: NSColor?, grey: Bool = false, centered: Bool = false) {
        self.grey = grey
        self.symbol = symbol
        self.tint = tint
        self.centered = centered
        super.init(frame: .zero)
        cell = InsetButtonCell(textCell: title)
        self.title = title
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = 5
        if let symbol {
            // J1：今天、今晚、某天是 Things 的符号；今天那格的 ★ 是模板图，跟着选中变白。箭头、＋ 还是 SF Symbols。
            if let things = ThingsSymbol(systemName: symbol) {
                image = centered ? things.template(size: 13) : things.image(size: 16)
            } else {
                let config = NSImage.SymbolConfiguration(pointSize: centered ? 11 : 13, weight: .semibold)
                image = NSImage(systemSymbolName: symbol, accessibilityDescription: title.isEmpty ? nil : title)?
                    .withSymbolConfiguration(config)
            }
            contentTintColor = tint
        }
        imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        imageHugsTitle = true
        alignment = centered ? .center : .left
        font = .systemFont(ofSize: 13, weight: .medium)
        // 月历的格子由网格给高度。
        if !centered { heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true }
        updateTitle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func updateTitle() {
        guard !title.isEmpty else {
            // 只有图标的格子（今天的 ★）：选中时图标也变白。
            if centered, tint === Theme.fg { contentTintColor = isCurrent ? Theme.onAccent : Theme.fg2 }
            return
        }
        let color = isCurrent ? Theme.onAccent : grey ? Theme.fg2 : Theme.fg
        let style = NSMutableParagraphStyle()
        style.alignment = centered ? .center : .left
        let plain = title
        attributedTitle = NSAttributedString(string: plain, attributes: [.foregroundColor: color, .font: font!, .paragraphStyle: style])
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        var resolved = NSColor.clear.cgColor
        if isCurrent { effectiveAppearance.performAsCurrentDrawingAppearance { resolved = Theme.pickerSelection.cgColor } }
        layer?.backgroundColor = resolved
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover?() }
}

/// 行的图标在同一列正中，文字从同一个 x 开始，不管图标多宽（Things 一样）；没有图标的行（清除）文字也在那里。
private final class InsetButtonCell: NSButtonCell {
    private static let iconCenter: CGFloat = 12
    private static let text: CGFloat = 25

    override func imageRect(forBounds rect: NSRect) -> NSRect {
        var r = super.imageRect(forBounds: rect)
        if alignment != .center { r.origin.x = rect.minX + Self.iconCenter - r.width / 2 }
        return r
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        var r = super.titleRect(forBounds: rect)
        if alignment != .center {
            r.origin.x = rect.minX + Self.text
            r.size.width = rect.maxX - r.minX
        }
        return r
    }
}

#if DEBUG
extension DatePickerController {
    func typeForTesting(_ text: String) {
        input.stringValue = text
        self.text = text
        if hasSuggestions { setText(text) } else { refresh() }
    }

    var fieldBoxForTesting: PanelFieldBox { fieldBox! }
    var suggestionListForTesting: SuggestionRowsView { suggestionList }
    var suggestionTexts: [(title: String, detail: String)] { suggestionList.rows.map { ($0.title, $0.detail) } }
    var reminderRowTitle: String? { buttons[.addReminder]?.title }
    func pickHighlightedForTesting() { _ = handle(#selector(NSResponder.insertNewline(_:))) }
    func pickClearForTesting() { confirm(.clear) }
    var isChoicesHidden: Bool { choices.isHidden }
    var hasClearRow: Bool { buttons[.clear] != nil && !choices.isHidden }

    func isHighlighted(_ id: String) -> Bool { buttonForTesting(id)?.isCurrent ?? false }
    func buttonForTesting(_ id: String) -> PickerButton? { buttons.values.first { $0.accessibilityIdentifier() == id } }
}
#endif

/// 建议行（I3，Things 的深色下拉列表）：图标、识别出的结果，右边灰字；高亮的一行蓝底（和 H3 标签下拉列表同一个样子）。
@MainActor
final class SuggestionRowsView: NSView {
    struct Row: Equatable {
        let title: String
        let detail: String
        /// SF Symbol 名和颜色；nil 是「没有识别出日期」那一行。
        let icon: (String, NSColor)?

        static func == (a: Row, b: Row) -> Bool { a.title == b.title && a.detail == b.detail && a.icon?.0 == b.icon?.0 }
    }

    var rows: [Row] = [] { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var highlighted: Int? { didSet { needsDisplay = true } }
    var onPick: ((Int) -> Void)?
    var onHover: ((Int) -> Void)?

    static let rowHeight: CGFloat = 24
    static let background = NSColor(srgbRed: 0.17, green: 0.18, blue: 0.20, alpha: 0.97)
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let detailFont = NSFont.systemFont(ofSize: 13)
    private static let text = NSColor(white: 0.96, alpha: 1)
    private static let grey = NSColor(white: 0.62, alpha: 1)

    override var isFlipped: Bool { true }
    /// 宽度放得下最长的一行：图标、标题、间隔、右边的灰字。
    override var intrinsicContentSize: NSSize {
        let widest = rows.map { row -> CGFloat in
            let title = ceil((row.title as NSString).size(withAttributes: [.font: Self.font]).width)
            let detail = ceil((row.detail as NSString).size(withAttributes: [.font: Self.detailFont]).width)
            return 7 + (row.icon == nil ? 0 : 21) + title + 24 + detail + 8
        }.max() ?? 0
        return NSSize(width: widest, height: CGFloat(rows.count) * Self.rowHeight)
    }

    private func rowRect(_ i: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(i) * Self.rowHeight, width: bounds.width, height: Self.rowHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        for (i, row) in rows.enumerated() {
            let r = rowRect(i)
            let current = i == highlighted
            if current {
                Theme.pickerSelection.setFill()
                NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            }
            var x = r.minX + 7
            if let (symbol, tint) = row.icon {
                let color = current && tint == Theme.fg2 ? Self.text : tint
                // J1：Things 的符号；彩色的自带颜色，单色的（截止日的旗子）用这一行的颜色。
                let image = ThingsSymbol(systemName: symbol).map { $0.color == nil ? $0.image(size: 14, tint: color) : $0.image(size: 14) }
                    ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 12, weight: .regular).applying(.init(paletteColors: [color])))
                image?.draw(in: NSRect(x: x, y: r.midY - 7, width: 14, height: 14))
                x += 21
            }
            let detailAttrs: [NSAttributedString.Key: Any] = [.font: Self.detailFont,
                                                              .foregroundColor: current ? Self.text.withAlphaComponent(0.8) : Self.grey]
            let detail = row.detail as NSString
            let detailWidth = ceil(detail.size(withAttributes: detailAttrs).width)
            detail.draw(at: NSPoint(x: r.maxX - 8 - detailWidth, y: r.midY - detail.size(withAttributes: detailAttrs).height / 2),
                        withAttributes: detailAttrs)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: row.icon == nil ? Self.grey : Self.text,
                                                        .paragraphStyle: style]
            let h = (row.title as NSString).size(withAttributes: attrs).height
            (row.title as NSString).draw(in: NSRect(x: x, y: r.midY - h / 2, width: max(r.maxX - 16 - detailWidth - x, 20), height: h),
                                         withAttributes: attrs)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func index(_ event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        return rows.indices.first { rowRect($0).contains(p) }
    }

    override func mouseDown(with event: NSEvent) {
        guard let i = index(event), rows[i].icon != nil else { return }
        highlighted = i
        onPick?(i)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        if let i = index(event), rows[i].icon != nil { onHover?(i) }
    }
}
