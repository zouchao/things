// 弹窗顶上的输入框（N38，照 Things：quickfind-mac-poster.jpg、natural-language-mac-sheet.jpg）：
// 圆角的浅色块，左边放大镜，有字时右边一个 ✕ 清空。日期弹窗空着的时候没有框，只有居中的「计划」两个字。

import AppKit
import ErrandList

@MainActor
final class PanelFieldBox: NSView {
    static let height: CGFloat = 24
    /// 字从框的左边往里 25：和下面各行的字对齐。
    private static let textInset: CGFloat = 25

    let field: NSTextField
    let clear = NSButton()
    private let glass = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil) ?? NSImage())
    private let radius: CGFloat
    private let plainWhenEmpty: Bool
    private var leading: NSLayoutConstraint!
    /// 空着、没有框时：光标和提示一起在正中。只挪位置，不改文字框的对齐——编辑中改对齐，AppKit 会结束编辑。
    private var centered: NSLayoutConstraint!
    private var trailing: NSLayoutConstraint!
    /// 点了 ✕：框已经空了。
    var onClear: (() -> Void)?

    /// `plainWhenEmpty`：空的时候不画框，提示居中（日期弹窗）。
    init(field: NSTextField, radius: CGFloat, plainWhenEmpty: Bool = false, clearLabel: String) {
        self.field = field
        self.radius = radius
        self.plainWhenEmpty = plainWhenEmpty
        super.init(frame: .zero)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        glass.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        glass.contentTintColor = Theme.fg2
        clear.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: clearLabel)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        clear.isBordered = false
        clear.refusesFirstResponder = true
        clear.contentTintColor = Theme.fg2
        clear.target = self
        clear.action = #selector(clearClicked)
        clear.setAccessibilityLabel(clearLabel)
        for view in [glass, field, clear] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        leading = field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.textInset)
        centered = field.leadingAnchor.constraint(equalTo: centerXAnchor)
        trailing = field.trailingAnchor.constraint(equalTo: trailingAnchor)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            glass.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            glass.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing,
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            clear.centerXAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            clear.centerYAnchor.constraint(equalTo: centerYAnchor),
            clear.widthAnchor.constraint(equalToConstant: 24),
            clear.heightAnchor.constraint(equalToConstant: 24),
        ])
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// 画着框（不是居中的提示）。
    var showsBox: Bool { !glass.isHidden }

    /// 框里的字变了：有没有 ✕、画不画框。组字时的拼音也算有字。
    func refresh() {
        let text = field.currentEditor()?.string ?? field.stringValue
        let plain = plainWhenEmpty && text.isEmpty
        glass.isHidden = plain
        clear.isHidden = text.isEmpty
        (plain ? leading : centered)?.isActive = false
        (plain ? centered : leading)?.isActive = true
        centered.constant = -((field.placeholderString ?? "") as NSString).size(withAttributes: [.font: field.font!]).width / 2
        trailing.constant = plain ? -6 : text.isEmpty ? -8 : -26
        needsDisplay = true
    }

    @objc private func clearClicked() {
        field.stringValue = ""
        refresh()
        onClear?()
        if field.currentEditor() == nil { window?.makeFirstResponder(field) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard showsBox else { return }
        Theme.panelField.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}
