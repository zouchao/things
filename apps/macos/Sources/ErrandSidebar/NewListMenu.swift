// N14：侧边栏底栏「+ 新建列表」的菜单，照 Things 3 的 Mac 版（newlist-menu-mac-user.png）。
// 按钮上面一个深色圆角面板（AnchoredPanel 的 .dark，Things 的菜单在浅色外观下也是深色），和侧边栏差不多宽，两行：
// 项目饼 / 领域立方体图标、粗体标题、下面换行的浅色说明。高亮的一行蓝底、文字和图标变白。
// 悬停、↑↓ 移动高亮，回车或点击执行，Esc、点到别处关掉。Things 的这个菜单不显示快捷键（⌥⌘N 在文件菜单里）。

import AppKit
import ErrandCommands
import ErrandList

/// 一行：执行哪个命令，用哪个侧边栏图标，标题和说明。
public struct NewListMenuRow: Equatable, Sendable {
    public let command: String
    public let icon: ListIcon
    public let title: String
    public let detail: String

    /// 新建项目、新建领域（标题和文件菜单里的命令同名）。
    public static var standard: [NewListMenuRow] {
        [NewListMenuRow(command: "project.create", icon: .project, title: L10n["command.project.create"],
                        detail: L10n["sidebar.new_list.project_detail"]),
         NewListMenuRow(command: "area.create", icon: .area, title: L10n["command.area.create"],
                        detail: L10n["sidebar.new_list.area_detail"])]
    }
}

@MainActor
public final class NewListMenuController: NSViewController, AnchoredPanelContent {
    public let rows: [NewListMenuRow]
    private let width: CGFloat
    private let onPick: (String) -> Void
    private let onCancel: () -> Void
    let rowsView = NewListRowsView()

    public init(rows: [NewListMenuRow], width: CGFloat, onPick: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.rows = rows
        self.width = width
        self.onPick = onPick
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        rowsView.appearance = NSAppearance(named: .darkAqua)
        rowsView.rows = rows
        rowsView.highlighted = rows.isEmpty ? nil : 0
        rowsView.onPick = { [weak self] i in self?.runRow(i) }
        rowsView.onCancel = { [weak self] in self?.onCancel() }
        rowsView.frame = NSRect(x: 0, y: 0, width: width, height: 0)
        rowsView.frame.size.height = rowsView.contentHeight
        view = rowsView
        preferredContentSize = rowsView.frame.size
    }

    public func focusInitialResponder() { view.window?.makeFirstResponder(rowsView) }

    public var highlightedIndex: Int? { rowsView.highlighted }

    /// 执行第几行的命令（回车、点击、读屏的按下）。
    public func runRow(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        onPick(rows[index].command)
    }
}

/// 自己画的行：留出图标的位置，标题一行粗体，说明按宽度换行。键盘、鼠标、读屏都在这里。
final class NewListRowsView: NSView {
    var rows: [NewListMenuRow] = [] { didSet { layoutRows() } }
    var highlighted: Int? { didSet { if highlighted != oldValue { needsDisplay = true } } }
    var onPick: ((Int) -> Void)?
    var onCancel: (() -> Void)?

    static let titleFont = NSFont.boldSystemFont(ofSize: 13)
    static let detailFont = NSFont.systemFont(ofSize: 12)
    /// 面板边到行、行之间的空隙；行里文字的上下边距；图标和文字的位置。
    static let inset: CGFloat = 5
    static let padding = NSEdgeInsets(top: 6, left: 10, bottom: 8, right: 10)
    static let iconSize: CGFloat = 15
    static let textX: CGFloat = 10 + iconSize + 8
    static let titleGap: CGFloat = 2
    static let text = NSColor(white: 0.96, alpha: 1)
    static let dimText = NSColor(white: 0.66, alpha: 1)

    private var rects: [NSRect] = []
    private var pressed: Int?
    private var elements: [RowElement] = []

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize.width != frame.width
        super.setFrameSize(newSize)
        if changed { layoutRows() }
    }

    var contentHeight: CGFloat { (rects.last?.maxY ?? 0) + Self.inset }

    func rowRect(_ index: Int) -> NSRect { rects[index] }

    private var detailWidth: CGFloat { max(40, bounds.width - 2 * Self.inset - Self.textX - Self.padding.right) }

    private func detailHeight(_ detail: String) -> CGFloat {
        let box = NSAttributedString(string: detail, attributes: [.font: Self.detailFont])
            .boundingRect(with: NSSize(width: detailWidth, height: .greatestFiniteMagnitude),
                          options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(box.height)
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) }

    /// 说明折成几行（测试用）。
    func detailLineCount(_ index: Int) -> Int {
        Int((detailHeight(rows[index].detail) / Self.lineHeight(Self.detailFont)).rounded())
    }

    private func layoutRows() {
        var y = Self.inset
        rects = rows.map { row in
            let h = Self.padding.top + Self.lineHeight(Self.titleFont) + Self.titleGap + detailHeight(row.detail) + Self.padding.bottom
            defer { y += h }
            return NSRect(x: Self.inset, y: y, width: bounds.width - 2 * Self.inset, height: h)
        }
        elements = rows.indices.map { i in
            let element = RowElement()
            element.index = i
            element.owner = self
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(.menuItem)
            element.setAccessibilityLabel(rows[i].title)
            element.setAccessibilityHelp(rows[i].detail)
            element.setAccessibilityFrameInParentSpace(rects[i])
            return element
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        AnchoredPanel.darkBackground.setFill()
        bounds.fill()
        for (i, row) in rows.enumerated() {
            let r = rects[i]
            guard r.intersects(dirtyRect) else { continue }
            let on = i == highlighted
            if on {
                Self.resolve(Theme.pickerSelection).setFill()
                NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            }
            let titleTop = r.minY + Self.padding.top
            let titleHeight = Self.lineHeight(Self.titleFont)
            let iconRect = NSRect(x: r.minX + Self.padding.left, y: titleTop + (titleHeight - Self.iconSize) / 2,
                                  width: Self.iconSize, height: Self.iconSize)
            drawIcon(row.icon, in: iconRect, color: on ? .white : row.icon.color(in: .sidebar))
            let x = r.minX + Self.textX
            NSAttributedString(string: row.title, attributes: [.font: Self.titleFont, .foregroundColor: on ? NSColor.white : Self.text])
                .draw(at: NSPoint(x: x, y: titleTop))
            let detail = NSRect(x: x, y: titleTop + titleHeight + Self.titleGap, width: detailWidth, height: detailHeight(row.detail))
            NSAttributedString(string: row.detail, attributes: [
                .font: Self.detailFont, .foregroundColor: on ? NSColor.white.withAlphaComponent(0.85) : Self.dimText,
            ]).draw(with: detail, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }

    /// 侧边栏的图标（灰色，高亮时白色）：项目是进度饼（画四分之一，像 Things 菜单里那个），领域是立方体。
    private func drawIcon(_ icon: ListIcon, in rect: NSRect, color: NSColor) {
        let image: NSImage = if icon == .project {
            NSImage(size: rect.size, flipped: false) { r in
                ProgressPie.draw(fraction: 0.25, color: Self.resolve(color), in: r)
                return true
            }
        } else {
            icon.symbol?.image(size: rect.width, tint: color) ?? NSImage()
        }
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// 按当前的绘制外观（面板是深色）解析动态颜色。
    private static func resolve(_ color: NSColor) -> NSColor {
        var out = color
        NSAppearance.currentDrawing().performAsCurrentDrawingAppearance { out = color.usingColorSpace(.sRGB) ?? color }
        return out
    }

    // MARK: 键盘

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: move(1)
        case 126: move(-1)
        case 36, 76, 49: if let highlighted { onPick?(highlighted) }
        case 53: onCancel?()
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    private func move(_ step: Int) {
        guard !rows.isEmpty else { return }
        highlighted = min(max((highlighted ?? -1) + step, 0), rows.count - 1)
    }

    // MARK: 鼠标

    private func row(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        return rects.firstIndex { $0.contains(point) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        if let i = row(at: event) { highlighted = i }
    }

    override func mouseDown(with event: NSEvent) {
        pressed = row(at: event)
        if let pressed { highlighted = pressed }
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        if let i = row(at: event), i == pressed { onPick?(i) }
    }

    // MARK: 读屏：一个菜单，每行一个菜单项，读标题和说明

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .menu }
    override func accessibilityChildren() -> [Any]? { elements }

    final class RowElement: NSAccessibilityElement {
        var index = 0
        weak var owner: NewListRowsView?

        override func accessibilityPerformPress() -> Bool {
            guard let owner else { return false }
            owner.onPick?(index)
            return true
        }
    }
}
