// 使用教程窗口（N70）：设置 › 集成 › 某个集成标题区的「使用教程」打开它，只显示那个集成的节（N73）。
// 只有一个窗口：换一个集成就换内容和标题，从头看。形状照快捷键帮助面板
// （ShortcutHelpWindow）：可关、可拉大的 utility 面板，内容纵向滚动。
// 每行两段：上面是**用法原文**（等宽、可选中拷贝，长行按字符折行，不横向溢出），下面是本地化说明。
// 打开时只 orderFront，不 makeKey、不激活应用——不抢前台（UsageGuideTests 钉住）。
// 面板是 nonactivatingPanel：即使应用不在前台，显示它也不会把应用激活到前面。

import AppKit
import ErrandCommands

@MainActor
public final class UsageGuideWindowController: NSWindowController {
    public private(set) var sections: [UsageGuide.Section] = []
    private let guide: UsageGuide
    private let localizer: Localizer
    /// 文档里的用法行数（测试：与模型一一对应）。
    public var rowCount: Int { sections.reduce(0) { $0 + $1.rows.count } }

    public init(guide: UsageGuide = UsageGuide(), localizer: Localizer) {
        self.guide = guide
        self.localizer = localizer
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 620),
                             styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 320)
        super.init(window: window)
    }

    /// 换成这一个集成的教程（`name` 是它的显示名，写进标题）。
    public func load(_ ids: [String], for name: String) {
        sections = guide.sections(ids, localizer: localizer)
        window?.title = String(format: localizer["settings.integrations.guide.window"], name)
        window?.contentView = content()
    }

    private func content() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for section in sections {
            let title = NSTextField(labelWithString: section.title)
            title.font = .systemFont(ofSize: 13, weight: .semibold)
            stack.addView(title, in: .top)
            stack.setCustomSpacing(4, after: title)
            let note = NSTextField(wrappingLabelWithString: section.note)
            note.textColor = .secondaryLabelColor
            note.font = .systemFont(ofSize: 11)
            stack.addView(note, in: .top)
            note.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -48).isActive = true
            stack.setCustomSpacing(10, after: note)
            for row in section.rows {
                let syntax = NSTextField(wrappingLabelWithString: row.syntax)
                syntax.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                syntax.isSelectable = true
                // 命令和链接里没有空格可断：按字符折行，免得横向溢出。
                syntax.lineBreakMode = .byCharWrapping
                syntax.maximumNumberOfLines = 0
                stack.addView(syntax, in: .top)
                syntax.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -48).isActive = true
                let detail = NSTextField(wrappingLabelWithString: row.detail)
                detail.textColor = .secondaryLabelColor
                detail.font = .systemFont(ofSize: 11)
                detail.maximumNumberOfLines = 0
                stack.addView(detail, in: .top)
                detail.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -48).isActive = true
                stack.setCustomSpacing(8, after: detail)
            }
            if let last = stack.views.last { stack.setCustomSpacing(18, after: last) }
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.contentView = FlippedClipView()
        scroll.documentView = stack
        stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor).isActive = true
        stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor).isActive = true
        stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        return scroll
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
}