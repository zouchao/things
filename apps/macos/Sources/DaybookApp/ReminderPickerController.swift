// ReminderPicker（ui-design §5.8，⇧⌘A）：时间输入 + 常用时刻按钮，没有计划日期时标题提示会同时安排到今天。
// 规则（校验、规范化、标题）在 DaybookList 的 ReminderPickerModel，这里只做界面。
// 列表上方的未覆盖提示条也在这里：「N 个提醒未能交给系统，最早 X」（design.md §4.6）。

import AppKit
import DaybookCommands
import DaybookList
import DaybookPlatform
import DaybookStore

@MainActor
final class ReminderPickerController: NSViewController, NSTextFieldDelegate {
    enum Result: Equatable {
        case set(String)
        case remove
    }

    private let localizer: Localizer
    private(set) var model: ReminderPickerModel
    private let done: (Result?) -> Void
    let input = NSTextField()
    private let hint = NSTextField(labelWithString: "")

    init(localizer: Localizer, model: ReminderPickerModel, done: @escaping (Result?) -> Void) {
        self.localizer = localizer
        self.model = model
        self.done = done
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let title = NSTextField(labelWithString: model.title)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.setAccessibilityIdentifier("reminder.title")
        input.stringValue = model.time
        input.placeholderString = "09:00"
        input.delegate = self
        input.setAccessibilityLabel(localizer["reminder.picker.time"])
        input.setAccessibilityIdentifier("reminder.input")
        input.widthAnchor.constraint(equalToConstant: 80).isActive = true
        let set = NSButton(title: localizer["reminder.picker.set"], target: self, action: #selector(confirm))
        set.keyEquivalent = "\r"
        let presets = ReminderPickerModel.presets.map { time -> NSButton in
            let b = NSButton(title: time, target: self, action: #selector(pickPreset(_:)))
            b.bezelStyle = .recessed
            return b
        }
        hint.textColor = .systemRed
        hint.font = .systemFont(ofSize: 11)
        hint.isHidden = true
        var views: [NSView] = [title, row([NSTextField(labelWithString: localizer["reminder.picker.time"]), input, set]),
                               row(presets), hint]
        if model.canRemove {
            views.append(NSButton(title: localizer["reminder.picker.remove"], target: self, action: #selector(remove)))
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view = stack
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let r = NSStackView(views: views)
        r.orientation = .horizontal
        r.spacing = 6
        return r
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(input)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): confirm(); return true
        case #selector(NSResponder.cancelOperation(_:)): done(nil); return true
        default: return false
        }
    }

    /// 回车或「设置」：不合法时留在弹窗里提示格式，不写入。
    @objc func confirm() {
        guard let time = ReminderPickerModel.normalise(input.stringValue) else {
            hint.stringValue = localizer["reminder.picker.invalid"]
            hint.isHidden = false
            NSSound.beep()
            return
        }
        done(.set(time))
    }

    @objc private func pickPreset(_ sender: NSButton) { done(.set(sender.title)) }
    @objc private func remove() { done(.remove) }

    var hintText: String? { hint.isHidden ? nil : hint.stringValue }
}

/// 列表上方的提示条：未覆盖或错过的提醒。没有内容时高度为 0。
@MainActor
final class ReminderBanner: NSView {
    private let label = NSTextField(labelWithString: "")
    private let settings = NSButton()
    private let dismiss = NSButton()
    private var height: NSLayoutConstraint!
    var onSettings: (() -> Void)?
    /// 用户点了「知道了」：错过汇总只显示一次，未覆盖在数量变化前不再出现。
    var onDismiss: (() -> Void)?

    init(localizer: Localizer) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.12).cgColor
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityIdentifier("reminder.banner")
        settings.title = localizer["reminder.banner.settings"]
        settings.bezelStyle = .inline
        settings.target = self
        settings.action = #selector(openSettings)
        dismiss.title = localizer["reminder.banner.dismiss"]
        dismiss.bezelStyle = .inline
        dismiss.target = self
        dismiss.action = #selector(close)
        for v in [label, settings, dismiss] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        height = heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            height,
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: settings.leadingAnchor, constant: -8),
            dismiss.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            dismiss.centerYAnchor.constraint(equalTo: centerYAnchor),
            settings.trailingAnchor.constraint(equalTo: dismiss.leadingAnchor, constant: -6),
            settings.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        show(nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    var text: String? { isHidden ? nil : label.stringValue }

    func show(_ text: String?) {
        label.stringValue = text ?? ""
        isHidden = text == nil
        height.constant = text == nil ? 0 : 28
        setAccessibilityElement(text != nil)
    }

    @objc private func openSettings() { onSettings?() }
    @objc private func close() { onDismiss?() }
}
