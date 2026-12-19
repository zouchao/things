// Jump Start 的 M1 简化版（⌘S、⇧⌘D）：今天、今晚、明天、某天、随时，或在日历里选一天。
// 自然语言输入、提醒随 T19、T17（M2）。

import AppKit
import DaybookCommands
import DaybookStore

@MainActor
final class DatePickerController: NSViewController {
    enum Mode { case when, deadline }
    enum Choice { case when(When), deadline(LocalDay?) }

    private let localizer: Localizer
    private let mode: Mode
    private let today: LocalDay
    private let done: (Choice?) -> Void
    private let picker = NSDatePicker()

    init(localizer: Localizer, mode: Mode, today: LocalDay, done: @escaping (Choice?) -> Void) {
        self.localizer = localizer
        self.mode = mode
        self.today = today
        self.done = done
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        var buttons: [NSButton] = []
        func add(_ key: String, _ action: Selector) {
            let b = NSButton(title: localizer[key], target: self, action: action)
            b.bezelStyle = .recessed
            buttons.append(b)
        }
        switch mode {
        case .when:
            add("command.when.today", #selector(pickToday))
            add("command.when.evening", #selector(pickEvening))
            add("picker.tomorrow", #selector(pickTomorrow))
            add("command.when.someday", #selector(pickSomeday))
            add("command.when.anytime", #selector(pickAnytime))
        case .deadline:
            add("command.deadline.clear", #selector(clearDeadline))
        }
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.dateValue = Date()
        picker.setAccessibilityLabel(localizer[mode == .when ? "command.when.jump_start" : "command.deadline.set"])
        let ok = NSButton(title: localizer["picker.choose"], target: self, action: #selector(pickDate))
        ok.keyEquivalent = "\r"
        let row = NSStackView(views: buttons)
        row.orientation = mode == .when ? .vertical : .horizontal
        row.alignment = .leading
        let stack = NSStackView(views: [row, picker, ok])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view = stack
    }

    @objc private func pickToday() { done(.when(.on(today, evening: false))) }
    @objc private func pickEvening() { done(.when(.on(today, evening: true))) }
    @objc private func pickTomorrow() { done(.when(.on(today.adding(days: 1), evening: false))) }
    @objc private func pickSomeday() { done(.when(.someday)) }
    @objc private func pickAnytime() { done(.when(.anytime)) }
    @objc private func clearDeadline() { done(.deadline(nil)) }

    @objc private func pickDate() {
        let day = LocalDay.today(now: picker.dateValue)
        switch mode {
        case .when: done(.when(.on(day, evening: false)))
        case .deadline: done(.deadline(day))
        }
    }
}
