// RepeatPicker（Things 的 Repeat 对话框，I4；⇧⌘R、文件 › 新建重复任务、项目 ··· › 重复）：
//   顶部：实时描述（「每月第三个周二」）。
//   重复：[完成后 / 每天 / 每周 / 每月 / 每年 ▾]，每 [N] 天/周/月/年（完成后模式是「完成后 [N] [周 ▾]」）。
//   日期规则（每周、每月、每年）：每行一条，行尾 ＋ 在下面加一条、– 去掉这一条（只剩一条时 – 不可用）。
//     每周 [周一 ▾]；每月 [第三个 ▾][周二 ▾] 或 [15 日 ▾]；每年 [3月 ▾] + 同上。
//   结束（固定日程）：[永不 / 于某天 / 重复 N 次后 ▾] + 日期或次数。
//   [✓] 添加截止日期  提前 [N] 天，下面一行说明（「每月 15 日截止，10 日出现」）。
//   提醒：[✓] 提醒 [09:00]。
//   预览（接下来最多 4 次，核心算）；底部：模板另有「移除重复」，然后 取消 / 好。
// Return = 好，Esc = 取消（不写入）。
// M1：和 Jump Start、移动菜单一样是深色面板（用户：「用深色」），浅色、深色外观下都是；控件都按深色外观画。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookList
import DaybookStore

@MainActor
final class RepeatPickerController: NSViewController {
    enum Result {
        case set(RepeatSetting)
        case remove
    }

    private let localizer: Localizer
    private let store: CoreTaskStore
    private let existing: RepeatRuleInfo?
    private let done: (Result?) -> Void
    private(set) var model: RepeatPickerModel

    let summary = NSTextField(labelWithString: "")
    let kindPopup = NSPopUpButton()
    let interval = NSTextField()
    let intervalUnit = NSTextField(labelWithString: "")
    let afterUnit = NSPopUpButton()
    private let ruleStack = NSStackView()
    /// 每条日期规则一行：控件 + ＋ / –。
    private(set) var ruleRows: [DayRuleRow] = []
    let endPopup = NSPopUpButton()
    let endDate = NSDatePicker()
    let endCount = NSTextField()
    let deadline = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let lead = NSTextField()
    let leadSuffix = NSTextField(labelWithString: "")
    let explanation = NSTextField(wrappingLabelWithString: "")
    let reminder = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let reminderTime = NSDatePicker()
    let preview = NSTextField(wrappingLabelWithString: "")
    let okButton = NSButton()
    let cancelButton = NSButton()
    let removeButton = NSButton()
    private var intervalRow: NSStackView!
    private var endRow: NSStackView!
    private var deadlineRow: NSStackView!

    init(localizer: Localizer, store: CoreTaskStore, existing: RepeatRuleInfo?, done: @escaping (Result?) -> Void) {
        self.localizer = localizer
        self.store = store
        self.existing = existing
        self.done = done
        model = existing.map { RepeatPickerModel(today: store.today, setting: $0.setting, until: $0.until, count: $0.remaining) }
            ?? RepeatPickerModel(today: store.today)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func label(_ key: String) -> NSTextField { NSTextField(labelWithString: localizer[key]) }

    private func row(_ views: [NSView]) -> NSStackView {
        let r = NSStackView(views: views)
        r.orientation = .horizontal
        r.spacing = 6
        return r
    }

    private func number(_ field: NSTextField) {
        field.widthAnchor.constraint(equalToConstant: 44).isActive = true
        field.alignment = .right
        field.target = self
        field.action = #selector(changed)
        let formatter = NumberFormatter()
        formatter.minimum = 0
        formatter.maximum = 999
        formatter.allowsFloats = false
        field.formatter = formatter
    }

    override func loadView() {
        summary.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 1)
        summary.lineBreakMode = .byWordWrapping
        summary.maximumNumberOfLines = 2
        summary.preferredMaxLayoutWidth = 300
        summary.setAccessibilityRole(.staticText)

        for kind in RepeatPickerModel.Kind.allCases { kindPopup.addItem(withTitle: kind.title) }
        // 「完成后」和固定日程之间一条分隔线（Things 的菜单）。
        kindPopup.menu?.insertItem(.separator(), at: 1)
        kindPopup.target = self
        kindPopup.action = #selector(changed)
        kindPopup.setAccessibilityLabel(localizer["repeat.title"])

        number(interval)
        interval.setAccessibilityLabel(localizer["repeat.every"])
        for unit in RepeatPickerModel.Unit.allCases { afterUnit.addItem(withTitle: localizer["repeat.unit.\(unit.rawValue)"]) }
        afterUnit.target = self
        afterUnit.action = #selector(changed)
        intervalRow = row([label("repeat.every"), interval, intervalUnit, afterUnit])

        ruleStack.orientation = .vertical
        ruleStack.alignment = .leading
        ruleStack.spacing = 4

        for choice in RepeatPickerModel.EndChoice.allCases {
            let key = switch choice { case .never: "never"; case .onDate: "until"; case .afterCount: "count" }
            endPopup.addItem(withTitle: localizer["repeat.ends.\(key)"])
        }
        endPopup.target = self
        endPopup.action = #selector(changed)
        endDate.datePickerElements = .yearMonthDay
        endDate.datePickerStyle = .textFieldAndStepper
        endDate.target = self
        endDate.action = #selector(changed)
        number(endCount)
        endCount.setAccessibilityLabel(localizer["repeat.ends.count"])
        endRow = row([label("repeat.ends"), endPopup, endDate, endCount])

        deadline.title = localizer["repeat.deadline"]
        deadline.target = self
        deadline.action = #selector(changed)
        number(lead)
        lead.setAccessibilityLabel(localizer["repeat.lead_days_label"])
        leadSuffix.stringValue = localizer["repeat.days_earlier"]
        explanation.textColor = .secondaryLabelColor
        explanation.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        explanation.preferredMaxLayoutWidth = 300
        deadlineRow = row([deadline, lead, leadSuffix])

        reminder.title = localizer["repeat.reminder"]
        reminder.target = self
        reminder.action = #selector(changed)
        reminderTime.datePickerElements = .hourMinute
        reminderTime.datePickerStyle = .textFieldAndStepper
        reminderTime.target = self
        reminderTime.action = #selector(changed)

        preview.textColor = .secondaryLabelColor
        preview.preferredMaxLayoutWidth = 300
        preview.setAccessibilityRole(.staticText)

        removeButton.title = localizer["repeat.remove"]
        removeButton.bezelStyle = .rounded
        removeButton.target = self
        removeButton.action = #selector(removeRepeat)
        removeButton.isHidden = existing == nil
        cancelButton.title = localizer["settings.cancel"]
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        okButton.title = localizer["repeat.ok"]
        okButton.bezelStyle = .rounded
        okButton.keyEquivalent = "\r"
        okButton.target = self
        okButton.action = #selector(confirm)
        let footer = row([removeButton, NSView(), cancelButton, okButton])
        footer.distribution = .fill

        let separator = NSBox()
        separator.boxType = .separator
        let stack = NSStackView(views: [
            summary, separator, row([label("repeat.title"), kindPopup]), intervalRow, ruleStack, endRow,
            deadlineRow, explanation, row([reminder, reminderTime]), preview, footer,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 12, right: 14)
        separator.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
        // 深色面板上的弹出菜单、步进器、日期、输入框、文字都按深色外观画（不留浅色底），挂在哪里都一样。
        stack.appearance = NSAppearance(named: .darkAqua)
        view = stack
        syncControls()
    }

    /// 弹窗的大小：按内容算，行数随日期规则变。
    var preferredSize: NSSize {
        view.layoutSubtreeIfNeeded()
        return NSSize(width: 360, height: max(300, view.fittingSize.height))
    }

    // MARK: 模型 → 控件

    private func syncControls() {
        let kinds = RepeatPickerModel.Kind.allCases
        let index = kinds.firstIndex(of: model.kind) ?? 2
        kindPopup.selectItem(at: index == 0 ? 0 : index + 1)
        interval.integerValue = model.interval
        afterUnit.selectItem(at: RepeatPickerModel.Unit.allCases.firstIndex(of: model.afterUnit) ?? 1)
        rebuildRuleRows()
        switch model.end {
        case .never: endPopup.selectItem(at: 0)
        case .until(let d):
            endPopup.selectItem(at: 1)
            endDate.dateValue = Self.date(d)
        case .count(let n):
            endPopup.selectItem(at: 2)
            endCount.integerValue = n
        }
        deadline.state = model.addsDeadline ? .on : .off
        lead.integerValue = model.leadDays
        reminder.state = model.reminderTime == nil ? .off : .on
        reminderTime.dateValue = Self.time(model.reminderTime ?? "09:00")
        refresh()
    }

    private func rebuildRuleRows() {
        ruleRows.forEach { $0.removeFromSuperview() }
        ruleRows = model.dayRules.enumerated().map { i, rule in
            let r = DayRuleRow(kind: model.kind, rule: rule, localizer: localizer)
            r.onChange = { [weak self] rule in self?.setRule(rule, at: i) }
            r.onAdd = { [weak self] in self?.addRule(after: i) }
            r.onRemove = { [weak self] in self?.removeRule(at: i) }
            return r
        }
        ruleRows.forEach { ruleStack.addArrangedSubview($0) }
    }

    /// 文案、可见性和预览跟着模型走（每次改动都调）。
    private func refresh() {
        let schedule = model.kind != .afterCompletion
        intervalUnit.stringValue = switch model.kind {
        case .daily: localizer["repeat.unit.day"]
        case .weekly: localizer["repeat.unit.week"]
        case .monthly: localizer["repeat.unit.month"]
        case .yearly: localizer["repeat.unit.year"]
        case .afterCompletion: ""
        }
        intervalUnit.isHidden = !schedule
        afterUnit.isHidden = schedule
        ruleStack.isHidden = !model.showsDayRules
        for r in ruleRows { r.minus.isEnabled = model.canRemoveDayRule }
        endRow.isHidden = !model.showsEnd
        endDate.isHidden = endPopup.indexOfSelectedItem != 1
        endCount.isHidden = endPopup.indexOfSelectedItem != 2
        deadlineRow.isHidden = !model.showsDeadline
        lead.isEnabled = model.addsDeadline
        explanation.stringValue = model.deadlineExplanation ?? ""
        explanation.isHidden = model.deadlineExplanation == nil
        reminderTime.isEnabled = model.reminderTime != nil
        summary.stringValue = model.summary
        do {
            preview.stringValue = model.previewText(try store.repeatPreview(model.setting))
            okButton.isEnabled = true
        } catch {
            preview.stringValue = localizer["repeat.preview_none"]
            okButton.isEnabled = false
        }
        preview.setAccessibilityLabel("\(summary.stringValue). \(preview.stringValue)")
        // 说明行出现、预览变成三行、规则多了少了：面板跟着变高变矮，顶上的描述不被裁掉。
        if isViewLoaded { resizePopover() }
    }

    // MARK: 控件 → 模型

    @objc private func changed() {
        let selected = kindPopup.indexOfSelectedItem
        let kinds = RepeatPickerModel.Kind.allCases
        let kind = selected <= 0 ? kinds[0] : kinds[min(kinds.count - 1, selected - 1)]
        let kindChanged = kind != model.kind
        model.kind = kind
        model.interval = max(1, min(999, interval.integerValue))
        model.afterUnit = RepeatPickerModel.Unit.allCases[max(0, afterUnit.indexOfSelectedItem)]
        model.end = switch endPopup.indexOfSelectedItem {
        case 1: .until(LocalDay.today(now: endDate.dateValue))
        case 2: .count(max(1, endCount.integerValue))
        default: .never
        }
        model.addsDeadline = deadline.state == .on
        model.leadDays = max(0, min(365, lead.integerValue))
        model.reminderTime = reminder.state == .on ? Self.clock(reminderTime.dateValue) : nil
        if kindChanged { rebuildRuleRows() }
        refresh()
    }

    func setRule(_ rule: RepeatPickerModel.DayRule, at index: Int) {
        guard model.dayRules.indices.contains(index) else { return }
        model.dayRules[index] = rule
        refresh()
    }

    func addRule(after index: Int) {
        model.addDayRule(after: index)
        rebuildRuleRows()
        refresh()
    }

    func removeRule(at index: Int) {
        model.removeDayRule(at: index)
        rebuildRuleRows()
        refresh()
    }

    /// 测试：改模型后同步控件（等同于用户操作控件）。
    func apply(_ change: (inout RepeatPickerModel) -> Void) {
        change(&model)
        syncControls()
    }

    /// 内容变了：面板跟着变高、变矮（AnchoredPanel 看 preferredContentSize）。
    private func resizePopover() { preferredContentSize = preferredSize }

    // MARK: 日期换算

    private static func date(_ d: LocalDay) -> Date {
        var c = DateComponents()
        (c.year, c.month, c.day) = (d.year, d.month, d.day)
        return Calendar.current.date(from: c) ?? Date()
    }

    private static func time(_ hhmm: String) -> Date {
        let parts = hhmm.split(separator: ":").compactMap { Int($0) }
        var c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        (c.hour, c.minute) = (parts.first ?? 9, parts.count > 1 ? parts[1] : 0)
        return Calendar.current.date(from: c) ?? Date()
    }

    private static func clock(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 9, c.minute ?? 0)
    }

    @objc func confirm() {
        guard okButton.isEnabled else { return }
        done(.set(model.setting))
    }
    @objc private func removeRepeat() { done(.remove) }
    @objc func cancel() { done(nil) }

    override func cancelOperation(_ sender: Any?) { done(nil) }

    var previewForTesting: String { preview.stringValue }
}

/// 日期规则的一行：每周 [周一 ▾]；每月 [第三个 ▾][周二 ▾] 或 [15 日 ▾]；每年 [3月 ▾] + 同上；行尾 ＋ –。
@MainActor
final class DayRuleRow: NSStackView {
    var onChange: ((RepeatPickerModel.DayRule) -> Void)?
    var onAdd: (() -> Void)?
    var onRemove: (() -> Void)?
    let month = NSPopUpButton()
    /// 每月、每年：「第 N 个」或「N 日」。
    let which = NSPopUpButton()
    /// 星期几（每周），或者「第 N 个」后面的天 / 工作日 / 周末日 / 星期几。
    let day = NSPopUpButton()
    let plus = NSButton()
    let minus = NSButton()
    private let kind: RepeatPickerModel.Kind
    /// `which` 的每一项：序号（.nth）或几号（.monthDay）。
    private var whichChoices: [Which] = []
    private enum Which: Equatable { case ordinal(Int), monthDay(Int) }

    init(kind: RepeatPickerModel.Kind, rule: RepeatPickerModel.DayRule, localizer: Localizer) {
        self.kind = kind
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 4
        for m in 1...12 { month.addItem(withTitle: RepeatPickerModel.monthTitle(m)) }
        whichChoices = RepeatPickerModel.ordinalChoices.map(Which.ordinal) + (1...31).map(Which.monthDay) + [.monthDay(-1)]
        for choice in whichChoices {
            switch choice {
            case .ordinal(let n): which.addItem(withTitle: RepeatPickerModel.ordinalTitle(n))
            case .monthDay(let d): which.addItem(withTitle: RepeatPickerModel.monthDayTitle(d))
            }
        }
        // 序号和几号之间一条分隔线。
        which.menu?.insertItem(.separator(), at: RepeatPickerModel.ordinalChoices.count)
        for button in [month, which, day] {
            button.target = self
            button.action = #selector(changed)
        }
        for (button, symbol, key, action) in [(plus, "plus", "repeat.add_rule", #selector(add)), (minus, "minus", "repeat.remove_rule", #selector(remove))] {
            button.bezelStyle = .rounded
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: localizer[key])
            button.imagePosition = .imageOnly
            button.toolTip = localizer[key]
            button.target = self
            button.action = action
            button.setAccessibilityLabel(localizer[key])
        }
        let fields: [NSView] = switch kind {
        case .weekly: [day]
        case .monthly: [which, day]
        default: [month, which, day]
        }
        fields.forEach(addArrangedSubview)
        addArrangedSubview(NSView())
        addArrangedSubview(minus)
        addArrangedSubview(plus)
        show(rule)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private var dayKinds: [RepeatPickerModel.DayKind] = []

    private func show(_ rule: RepeatPickerModel.DayRule) {
        var inner = rule
        if case .yearDay(let m, let r) = rule {
            month.selectItem(at: m - 1)
            inner = r
        }
        dayKinds = kind == .weekly ? RepeatWeekday.allCases.map(RepeatPickerModel.DayKind.weekday) : RepeatPickerModel.DayKind.allCases
        day.removeAllItems()
        dayKinds.forEach { day.addItem(withTitle: $0.title) }
        switch inner {
        case .weekday(let wd):
            day.selectItem(at: dayKinds.firstIndex(of: .weekday(wd)) ?? 0)
        case .nth(let n, let k):
            selectWhich(.ordinal(n))
            day.selectItem(at: dayKinds.firstIndex(of: k) ?? 0)
            day.isHidden = false
        case .monthDay(let d):
            selectWhich(.monthDay(d))
            day.isHidden = true
        case .yearDay:
            break
        }
    }

    private func selectWhich(_ choice: Which) {
        guard let i = whichChoices.firstIndex(of: choice) else { return }
        // 分隔线占了一个位置。
        which.selectItem(at: i >= RepeatPickerModel.ordinalChoices.count ? i + 1 : i)
    }

    private var selectedWhich: Which {
        var i = which.indexOfSelectedItem
        if i > RepeatPickerModel.ordinalChoices.count { i -= 1 }
        return whichChoices[max(0, min(whichChoices.count - 1, i))]
    }

    /// 当前控件表示的规则。
    var rule: RepeatPickerModel.DayRule {
        let dayKind = dayKinds[max(0, day.indexOfSelectedItem)]
        if kind == .weekly, case .weekday(let wd) = dayKind { return .weekday(wd) }
        let inner: RepeatPickerModel.DayRule = switch selectedWhich {
        case .ordinal(let n): .nth(n, dayKind)
        case .monthDay(let d): .monthDay(d)
        }
        return kind == .yearly ? .yearDay(month: month.indexOfSelectedItem + 1, inner) : inner
    }

    @objc private func changed() {
        if kind != .weekly { day.isHidden = { if case .monthDay = selectedWhich { true } else { false } }() }
        onChange?(rule)
    }

    @objc private func add() { onAdd?() }
    @objc private func remove() { onRemove?() }

    /// 测试：选「第 N 个 / N 日」和后面的天。
    func choose(ordinal: Int? = nil, monthDay: Int? = nil, day kind: RepeatPickerModel.DayKind? = nil, month m: Int? = nil) {
        if let m { month.selectItem(at: m - 1) }
        if let ordinal { selectWhich(.ordinal(ordinal)) }
        if let monthDay { selectWhich(.monthDay(monthDay)) }
        if let kind, let i = dayKinds.firstIndex(of: kind) { day.selectItem(at: i) }
        changed()
    }
}
