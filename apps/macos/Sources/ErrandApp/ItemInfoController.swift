// 显示简介（N26，Things 的 Get Info，3.11：「See the exact date and time when a to-do or project was created or
// completed」）：标题、是任务还是项目，下面每行一个时间。只读；「好」、Return、Esc 关掉。
// 和重复对话框一样是深色面板，在自己的窗口上，不挡别的窗口（Things 3.24.2 修过「a dialog such as Get Info in one
// window could block menu commands in other windows」）。

import AppKit
import ErrandCommands
import ErrandStore

@MainActor
final class ItemInfoController: NSViewController {
    struct Row: Equatable {
        let label: String
        let value: String
    }

    let info: ItemInfo
    let okButton = NSButton()
    private let localizer: Localizer
    private let done: () -> Void

    init(info: ItemInfo, localizer: Localizer, done: @escaping () -> Void) {
        self.info = info
        self.localizer = localizer
        self.done = done
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// 只列发生过的。日期和时间按用户的地区格式和时区。
    static func rows(_ info: ItemInfo, localizer: Localizer, locale: Locale = .current, timeZone: TimeZone = .current) -> [Row] {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .long
        formatter.timeStyle = .short
        let times: [(String, Date?)] = [
            ("info.created", info.createdAt), ("info.modified", info.updatedAt),
            (info.status == .canceled ? "info.canceled" : "info.completed", info.closedAt),
            ("info.logged", info.loggedAt), ("info.trashed", info.trashedAt),
        ]
        return times.compactMap { key, date in date.map { Row(label: localizer[key], value: formatter.string(from: $0)) } }
    }

    override func loadView() {
        let title = NSTextField(wrappingLabelWithString: info.title.isEmpty ? localizer["row.untitled"] : info.title)
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 1)
        title.maximumNumberOfLines = 3
        title.cell?.truncatesLastVisibleLine = true
        title.preferredMaxLayoutWidth = Self.width - 2 * Self.inset
        let kind = NSTextField(labelWithString: localizer[info.isProject ? "info.project" : info.isNote ? "info.note" : "info.todo"])
        kind.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        kind.textColor = .secondaryLabelColor

        let grid = NSGridView(views: Self.rows(info, localizer: localizer).map { row in
            let label = NSTextField(labelWithString: row.label)
            label.textColor = .secondaryLabelColor
            return [label, NSTextField(labelWithString: row.value)]
        })
        grid.column(at: 0).xPlacement = .trailing
        grid.columnSpacing = 10
        grid.rowSpacing = 6
        grid.rowAlignment = .firstBaseline

        okButton.title = localizer["repeat.ok"]
        okButton.bezelStyle = .rounded
        okButton.keyEquivalent = "\r"
        okButton.target = self
        okButton.action = #selector(ok)

        let separator = NSBox()
        separator.boxType = .separator
        let footer = NSStackView(views: [NSView(), okButton])
        let stack = NSStackView(views: [title, kind, separator, grid, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(2, after: title)
        stack.edgeInsets = NSEdgeInsets(top: 14, left: Self.inset, bottom: 12, right: Self.inset)
        for wide in [separator, footer] {
            wide.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * Self.inset).isActive = true
        }
        stack.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.width).isActive = true
        // 深色面板上的按钮、文字都按深色外观画（和重复对话框一样）。
        stack.appearance = NSAppearance(named: .darkAqua)
        view = stack
        preferredContentSize = stack.fittingSize
    }

    private static let width: CGFloat = 300
    private static let inset: CGFloat = 14

    @objc private func ok() { done() }
}
