// RepeatPicker（ui-design.md §5.7，⇧⌘R）：按日程 / 完成后，每 N 天/周/月/年，周的星期几、月的哪天
// （含最后一天、第 N 个星期几），结束日或次数，截止日与提前天数。下方实时预览：规则描述 +
// 接下来最多 4 次的出现日和截止日（核心计算，与实际生成同一个纯函数）；完成后模式写
// 「今天完成 → 下次出现在 X」。模板另有「创建下一份、暂停/恢复、停止」。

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
        case createNext, pause, resume
    }

    private let localizer: Localizer
    private let store: CoreTaskStore
    private let existing: RepeatRuleInfo?
    private let done: (Result?) -> Void
    private(set) var model: RepeatPickerModel

    private let mode = NSSegmentedControl()
    private let interval = NSTextField()
    private let unit = NSPopUpButton()
    private let weekdays = NSSegmentedControl()
    private let monthDay = NSPopUpButton()
    private let end = NSPopUpButton()
    private let endDate = NSDatePicker()
    private let endCount = NSTextField()
    private let deadline = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let lead = NSTextField()
    private let summary = NSTextField(labelWithString: "")
    private let preview = NSTextField(wrappingLabelWithString: "")
    private var weekdayRow: NSView!
    private var monthRow: NSView!
    private var leadRow: NSView!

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

    override func loadView() {
        mode.segmentCount = 2
        mode.setLabel(localizer["repeat.mode.schedule"], forSegment: 0)
        mode.setLabel(localizer["repeat.mode.after_completion"], forSegment: 1)
        mode.target = self
        mode.action = #selector(changed)

        interval.integerValue = model.interval
        interval.widthAnchor.constraint(equalToConstant: 44).isActive = true
        interval.target = self
        interval.action = #selector(changed)
        interval.setAccessibilityLabel(localizer["repeat.every"])
        for u in RepeatPickerModel.Unit.allCases { unit.addItem(withTitle: localizer["repeat.unit.\(u.rawValue)"]) }
        unit.target = self
        unit.action = #selector(changed)

        weekdays.segmentCount = 7
        weekdays.trackingMode = .selectAny
        for wd in RepeatWeekday.allCases {
            weekdays.setLabel(localizer["date.weekday.\(wd.rawValue == 6 ? 1 : wd.rawValue + 2)"], forSegment: wd.rawValue)
        }
        weekdays.target = self
        weekdays.action = #selector(changed)

        monthDay.target = self
        monthDay.action = #selector(changed)
        buildMonthDayMenu()

        for key in ["never", "until", "count"] { end.addItem(withTitle: localizer["repeat.ends.\(key)"]) }
        end.target = self
        end.action = #selector(changed)
        endDate.datePickerElements = .yearMonthDay
        endDate.datePickerStyle = .textFieldAndStepper
        endDate.target = self
        endDate.action = #selector(changed)
        endCount.widthAnchor.constraint(equalToConstant: 44).isActive = true
        endCount.target = self
        endCount.action = #selector(changed)

        deadline.title = localizer["repeat.deadline"]
        deadline.target = self
        deadline.action = #selector(changed)
        lead.widthAnchor.constraint(equalToConstant: 44).isActive = true
        lead.target = self
        lead.action = #selector(changed)

        summary.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        preview.textColor = .secondaryLabelColor
        preview.preferredMaxLayoutWidth = 300
        preview.setAccessibilityRole(.staticText)
        let box = NSStackView(views: [summary, preview])
        box.orientation = .vertical
        box.alignment = .leading
        box.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        box.wantsLayer = true
        box.layer?.cornerRadius = 6
        box.layer?.borderWidth = 1
        box.layer?.borderColor = NSColor.separatorColor.cgColor

        weekdayRow = weekdays
        monthRow = row([label("repeat.on"), monthDay])
        leadRow = row([deadline, lead])

        var buttons: [NSView] = []
        if let existing {
            if existing.setting.mode == .schedule || existing.state == .paused {
                buttons.append(button("command.repeat.create_next", #selector(createNext)))
            }
            buttons.append(existing.state == .paused ? button("command.repeat.resume", #selector(resume))
                           : button("command.repeat.pause", #selector(pause)))
        }
        let remove = button("repeat.remove", #selector(removeRepeat))
        remove.isHidden = existing == nil
        let ok = button("repeat.done", #selector(confirm))
        ok.keyEquivalent = "\r"
        let footer = row(buttons + [remove, NSView(), ok])

        let stack = NSStackView(views: [
            mode, row([label("repeat.every"), interval, unit]), weekdayRow, monthRow,
            row([label("repeat.ends"), end, endDate, endCount]), leadRow, box, footer,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view = stack
        syncControls()
        refreshPreview()
    }

    private func button(_ key: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: localizer[key], target: self, action: action)
        b.bezelStyle = .rounded
        return b
    }

    /// 「在 [5 日 ▾]」：1–31 日、最后一天、第 1–4 个和最后一个星期几（按当前星期几）。
    private var monthChoices: [RepeatPickerModel.MonthDay] = []

    private func buildMonthDayMenu() {
        monthChoices = (1...31).map { .day($0) } + [.last]
        let weekday = RepeatWeekday(rawValue: (store.today.weekday + 5) % 7) ?? .monday
        for n in [1, 2, 3, 4, -1] { monthChoices.append(.weekday(ordinal: n, weekday)) }
        if case .weekday(let n, let wd) = model.monthDay, !monthChoices.contains(model.monthDay) {
            monthChoices.append(.weekday(ordinal: n, wd))
        }
        monthDay.removeAllItems()
        for choice in monthChoices {
            switch choice {
            case .day(let d): monthDay.addItem(withTitle: String(format: localizer["repeat.month_day"], d))
            case .last: monthDay.addItem(withTitle: localizer["repeat.last_day_option"])
            case .weekday(let n, let wd):
                monthDay.addItem(withTitle: String(format: localizer["repeat.nth_option"], localizer["repeat.ordinal.\(n)"],
                                                   localizer["date.weekday.\(wd.rawValue == 6 ? 1 : wd.rawValue + 2)"]))
            }
        }
    }

    /// 模型 → 控件。
    private func syncControls() {
        mode.selectedSegment = model.mode == .schedule ? 0 : 1
        interval.integerValue = model.interval
        unit.selectItem(at: RepeatPickerModel.Unit.allCases.firstIndex(of: model.unit) ?? 1)
        for wd in RepeatWeekday.allCases { weekdays.setSelected(model.weekdays.contains(wd), forSegment: wd.rawValue) }
        monthDay.selectItem(at: monthChoices.firstIndex(of: model.monthDay) ?? 0)
        switch model.end {
        case .never: end.selectItem(at: 0)
        case .until(let d):
            end.selectItem(at: 1)
            endDate.dateValue = Self.date(d)
        case .count(let n):
            end.selectItem(at: 2)
            endCount.integerValue = n
        }
        deadline.state = model.leadDays == nil ? .off : .on
        lead.integerValue = model.leadDays ?? 0
        updateVisibility()
    }

    /// 星期几只在「按日程 + 周」，哪天只在「按日程 + 月」，截止日只在固定日程（§5.7）。
    private func updateVisibility() {
        let schedule = model.mode == .schedule
        weekdayRow.isHidden = !(schedule && model.unit == .week)
        monthRow.isHidden = !(schedule && model.unit == .month)
        leadRow.isHidden = !schedule
        lead.isEnabled = model.leadDays != nil
        endDate.isHidden = end.indexOfSelectedItem != 1
        endCount.isHidden = end.indexOfSelectedItem != 2
    }

    /// 控件 → 模型，然后刷新预览。
    @objc private func changed() {
        model.mode = mode.selectedSegment == 0 ? .schedule : .afterCompletion
        model.interval = max(1, min(999, interval.integerValue))
        model.unit = RepeatPickerModel.Unit.allCases[max(0, unit.indexOfSelectedItem)]
        model.weekdays = Set(RepeatWeekday.allCases.filter { weekdays.isSelected(forSegment: $0.rawValue) })
        if monthDay.indexOfSelectedItem >= 0 { model.monthDay = monthChoices[monthDay.indexOfSelectedItem] }
        model.end = switch end.indexOfSelectedItem {
        case 1: .until(LocalDay.today(now: endDate.dateValue))
        case 2: .count(max(1, endCount.integerValue))
        default: .never
        }
        model.leadDays = deadline.state == .on ? max(0, min(365, lead.integerValue)) : nil
        updateVisibility()
        refreshPreview()
    }

    private func refreshPreview() {
        summary.stringValue = model.summary
        do {
            preview.stringValue = model.previewText(try store.repeatPreview(model.setting))
        } catch {
            preview.stringValue = localizer["repeat.preview_none"]
        }
        preview.setAccessibilityLabel("\(summary.stringValue). \(preview.stringValue)")
    }

    private static func date(_ d: LocalDay) -> Date {
        var c = DateComponents()
        (c.year, c.month, c.day) = (d.year, d.month, d.day)
        return Calendar.current.date(from: c) ?? Date()
    }

    @objc private func confirm() { done(.set(model.setting)) }
    @objc private func removeRepeat() { done(.remove) }
    @objc private func createNext() { done(.createNext) }
    @objc private func pause() { done(.pause) }
    @objc private func resume() { done(.resume) }

    override func cancelOperation(_ sender: Any?) { done(nil) }

    var previewForTesting: String { preview.stringValue }
}
