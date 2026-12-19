// Jump Start（⌘S、ui-design §5.3）与截止日弹窗（⇧⌘D）。
// When 模式顶上是自然语言输入框：边输入边显示核心的识别结果（"→ 2026-12-23 · 提醒 20:00  回车确认"），
// 回车交给核心的 JumpStart 命令（同一个 nlp_date，带时间即设置提醒）。下面仍是 M1 的按钮和日历。

import AppKit
import DaybookCommands
import DaybookCoreStore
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

    private let localizer: Localizer
    private let mode: Mode
    private let today: LocalDay
    private let preview: (String) -> DatePreview?
    private let done: (Choice?) -> Void
    private let picker = NSDatePicker()
    let input = NSTextField()
    private let previewLabel = NSTextField(labelWithString: "")
    private var recognized: DatePreview?

    init(localizer: Localizer, mode: Mode, today: LocalDay, preview: @escaping (String) -> DatePreview? = { _ in nil },
         done: @escaping (Choice?) -> Void) {
        self.localizer = localizer
        self.mode = mode
        self.today = today
        self.preview = preview
        self.done = done
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    var previewText: String { previewLabel.stringValue }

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
        var views: [NSView] = [row, picker, ok]
        if mode == .when {
            // 日历下面：🔔 添加提醒（§5.3）。
            let reminder = NSButton(title: "🔔 " + localizer["reminder.jump_start"], target: self, action: #selector(pickReminder))
            reminder.bezelStyle = .recessed
            reminder.setAccessibilityIdentifier("jumpstart.reminder")
            views.append(reminder)
            input.placeholderString = localizer["jump_start.placeholder"]
            input.delegate = self
            input.setAccessibilityLabel(localizer["command.when.jump_start"])
            input.setAccessibilityIdentifier("jumpstart.input")
            previewLabel.font = .systemFont(ofSize: 11)
            previewLabel.textColor = .secondaryLabelColor
            previewLabel.isHidden = true
            input.widthAnchor.constraint(equalToConstant: 260).isActive = true
            views.insert(contentsOf: [input, previewLabel], at: 0)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view = stack
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if mode == .when { view.window?.makeFirstResponder(input) }
    }

    // MARK: 输入框

    func controlTextDidChange(_ obj: Notification) {
        refresh()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            // 输入框为空时回车照常选日历里的日期。
            if input.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { pickDate() } else { _ = confirmText() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            done(nil)
            return true
        default:
            return false
        }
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
        previewLabel.isHidden = text.isEmpty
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

    // MARK: 按钮与日历

    @objc private func pickToday() { done(.when(.on(today, evening: false))) }
    @objc private func pickEvening() { done(.when(.on(today, evening: true))) }
    @objc private func pickTomorrow() { done(.when(.on(today.adding(days: 1), evening: false))) }
    @objc private func pickSomeday() { done(.when(.someday)) }
    @objc private func pickAnytime() { done(.when(.anytime)) }
    @objc private func clearDeadline() { done(.deadline(nil)) }
    @objc func pickReminder() { done(.reminder) }

    @objc private func pickDate() {
        let day = LocalDay.today(now: picker.dateValue)
        switch mode {
        case .when: done(.when(.on(day, evening: false)))
        case .deadline: done(.deadline(day))
        }
    }
}

#if DEBUG
extension DatePickerController {
    func typeForTesting(_ text: String) {
        input.stringValue = text
        refresh()
    }
}
#endif
