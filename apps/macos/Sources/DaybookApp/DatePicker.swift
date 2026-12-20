// Jump Start（⌘S、卡片的日历图标）与截止日弹窗（⇧⌘D），D2 照 Things 3 重做：紧凑的一列。
// When 模式：自然语言输入框（边输入边显示核心的识别结果，回车交给核心的 JumpStart 命令）、
// ⭐ 今天、🌙 今晚、自绘月历（星期一开头，今天画成 ★，今天以前空着，`>` 翻月）、🗄 某天、＋ 添加提醒、
// 已有日期时的「清除」（回到随时）。截止日模式只有月历和「清除」。
// 月历排法与键盘选择在 DaybookList 的 JumpStartModel，这里只做界面。
// 键盘：打开时焦点在输入框；↑↓ 在各行和月历之间走，月历里 ←→↑↓ 按天 / 周；回车确认（输入框有字时确认文字）；
// Esc 关闭不写；输入法组字时回车和 Esc 归输入法。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookList
import DaybookStore

@MainActor
final class DatePickerController: NSViewController, NSTextFieldDelegate {
    enum Mode { case when, deadline }
    enum Choice: Equatable {
        case when(When)
        case deadline(LocalDay?)
        /// Jump Start 输入框里的文字，交给核心解析。
        case text(String)
        /// Jump Start 的「添加提醒」（ui-design §5.3）：关掉日期弹窗，打开 ReminderPicker。
        case reminder
    }

    private static let width: CGFloat = 236
    private static let cell = NSSize(width: 30, height: 24)

    private let localizer: Localizer
    private let mode: Mode
    private let today: LocalDay
    private let preview: (String) -> DatePreview?
    private let done: (Choice?) -> Void
    let input = NSTextField()
    private let previewLabel = NSTextField(labelWithString: "")
    private var recognized: DatePreview?
    private let calendar = NSStackView()
    private var buttons: [JumpStartModel.Selection: PickerButton] = [:]
    /// 键盘选中的行或日子；改它就重画高亮，翻月时重排月历。
    var model: JumpStartModel {
        didSet {
            if model.grid != oldValue.grid { buildCalendar() }
            showSelection()
        }
    }

    /// `hasDate`：选中项已有计划日期（截止日模式：已有截止日期），多一行「清除」。
    init(localizer: Localizer, mode: Mode, today: LocalDay, hasDate: Bool = false,
         preview: @escaping (String) -> DatePreview? = { _ in nil }, done: @escaping (Choice?) -> Void) {
        self.localizer = localizer
        self.mode = mode
        self.today = today
        self.preview = preview
        self.done = done
        model = JumpStartModel(mode: mode == .when ? .when : .deadline, today: today, hasDate: hasDate)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    var previewText: String { previewLabel.stringValue }

    private var locale: Locale { Locale(identifier: localizer.chain.first ?? "en") }

    override func loadView() {
        let root = KeyCatcher()
        root.onCommand = { [weak self] in self?.handle($0) ?? false }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        let rowWidth = Self.width - 12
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

        if mode == .when {
            input.placeholderString = localizer["jump_start.placeholder"]
            input.delegate = self
            input.focusRingType = .none
            input.setAccessibilityLabel(localizer["command.when.jump_start"])
            input.setAccessibilityIdentifier("jumpstart.input")
            input.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true
            previewLabel.font = .systemFont(ofSize: 11)
            previewLabel.textColor = Theme.fg2
            previewLabel.isHidden = true
            stack.addArrangedSubview(input)
            stack.addArrangedSubview(previewLabel)
            stack.setCustomSpacing(6, after: input)
            stack.setCustomSpacing(6, after: previewLabel)
            stack.addArrangedSubview(row(.today, "jump_start.today", "star.fill", Theme.today, id: "jumpstart.today"))
            stack.addArrangedSubview(row(.evening, "jump_start.evening", "moon.fill", Theme.evening, id: "jumpstart.evening"))
        }
        calendar.orientation = .vertical
        calendar.alignment = .centerX
        calendar.spacing = 0
        calendar.setAccessibilityLabel(localizer[mode == .when ? "command.when.jump_start" : "command.deadline.set"])
        calendar.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true
        stack.addArrangedSubview(calendar)
        if mode == .when {
            stack.addArrangedSubview(row(.someday, "jump_start.someday", "archivebox.fill", Theme.someday, id: "jumpstart.someday"))
            stack.addArrangedSubview(row(.addReminder, "jump_start.add_reminder", "plus", Theme.fg2, id: "jumpstart.reminder",
                                         grey: true))
        }
        if model.items.contains(.clear) {
            stack.addArrangedSubview(row(.clear, "jump_start.clear", nil, nil, id: "jumpstart.clear"))
        }
        view = root
        buildCalendar()
        showSelection()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        focusInitialResponder()
    }

    /// When 模式焦点在输入框；截止日模式没有输入框，由根视图接按键。
    func focusInitialResponder() {
        view.window?.makeFirstResponder(mode == .when ? input : view)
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
            l.font = .systemFont(ofSize: 10, weight: .semibold)
            l.textColor = Theme.fg2
            l.alignment = .center
            return l
        }
        let gridView = NSGridView(views: [weekdays])
        gridView.rowSpacing = 1
        gridView.columnSpacing = 1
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
        gridView.row(at: 0).bottomPadding = 2
        calendar.addArrangedSubview(gridView)
        calendar.setCustomSpacing(4, after: gridView)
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

    private func resize() {
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.fittingSize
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
        case .reminder: done(.reminder)
        }
    }

    @objc func pickReminder() { confirm(.addReminder) }

    /// 输入框和根视图收到的编辑命令（↑↓←→、回车、Esc）。处理了返回 true。
    private func handle(_ selector: Selector) -> Bool {
        let hasText = !input.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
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
        refresh()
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
            let config = NSImage.SymbolConfiguration(pointSize: centered ? 11 : 13, weight: .semibold)
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: title.isEmpty ? nil : title)?
                .withSymbolConfiguration(config)
            contentTintColor = tint
        }
        imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        imageHugsTitle = true
        alignment = centered ? .center : .left
        font = centered ? .systemFont(ofSize: 12, weight: .medium) : .systemFont(ofSize: 13, weight: .semibold)
        heightAnchor.constraint(equalToConstant: centered ? 24 : 26).isActive = true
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

/// 行的图标和文字离左边留 6pt（Things 的行有内边距）；图标和文字之间留 6pt。
private final class InsetButtonCell: NSButtonCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        rect.insetBy(dx: alignment == .center ? 0 : 6, dy: 0)
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        var r = super.titleRect(forBounds: rect)
        if image != nil, alignment != .center { r.origin.x += 6 }
        return r
    }
}

#if DEBUG
extension DatePickerController {
    func typeForTesting(_ text: String) {
        input.stringValue = text
        refresh()
    }

    func isHighlighted(_ id: String) -> Bool {
        buttons.values.first { $0.accessibilityIdentifier() == id }?.isCurrent ?? false
    }
}
#endif
