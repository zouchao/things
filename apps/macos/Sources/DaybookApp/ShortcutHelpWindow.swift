// 快捷键帮助面板（⌘?，UI14）：行来自 B4 的 ShortcutHelp，与菜单同一份目录、键位表和文案。

import AppKit
import DaybookCommands

@MainActor
public final class ShortcutHelpWindowController: NSWindowController {
    public let sections: [ShortcutHelp.Section]

    public init(help: ShortcutHelp, localizer: Localizer) {
        sections = help.sections(localizer: localizer)
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 560),
                             styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: true)
        window.title = localizer["command.help.shortcuts"]
        window.isReleasedWhenClosed = false
        super.init(window: window)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        for section in sections {
            let header = NSTextField(labelWithString: section.title)
            header.font = .systemFont(ofSize: 13, weight: .semibold)
            stack.addView(header, in: .top)
            stack.setCustomSpacing(6, after: header)
            for row in section.rows {
                let title = NSTextField(labelWithString: row.title)
                let keys = NSTextField(labelWithString: row.keys.joined(separator: "  "))
                keys.textColor = .secondaryLabelColor
                keys.alignment = .right
                let line = NSStackView(views: [title, keys])
                line.distribution = .fill
                title.setContentHuggingPriority(.defaultLow, for: .horizontal)
                line.setAccessibilityElement(true)
                line.setAccessibilityLabel(row.keys.isEmpty ? row.title : "\(row.title)，\(row.keys.joined(separator: "，"))")
                stack.addView(line, in: .top)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
            }
            if let last = stack.views.last { stack.setCustomSpacing(14, after: last) }
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let clip = FlippedClipView()
        scroll.contentView = clip
        scroll.documentView = stack
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalTo: clip.widthAnchor).isActive = true
        window.contentView = scroll
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// 面板里的行数（测试：与已启用命令一一对应）。
    public var rowCount: Int { sections.reduce(0) { $0 + $1.rows.count } }
}

/// 文档从上往下排。
final class FlippedClipView: NSClipView {
    override var isFlipped: Bool { true }
}
