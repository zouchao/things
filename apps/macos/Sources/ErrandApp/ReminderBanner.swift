// 列表上方的提示条：「N 个提醒未能交给系统，最早 X」与错过汇总（design.md §4.6）。

import AppKit
import DaybookCommands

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
