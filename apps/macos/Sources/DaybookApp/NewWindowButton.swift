// 窗口右上角的 New Window 按钮（M2，Things：project-completed-mac-dark.png 右上角两个叠着的灰色方块）。
// 点它开一个显示今天的新窗口（同 ⌃⌘N，文章 2803580「Open Today in a new window」）；⌥ 点开当前这个列表。
// 图标用 SF Symbol square.on.square，灰色，不用 Things 的图。放在标题栏的视图上（和红绿灯、Slim Mode 的列表名同一层），
// 侧边栏收起时位置不变。

import AppKit
import DaybookCommands
import DaybookList

final class NewWindowButton: NSButton {
    /// 图标离窗口右边、标题栏中线的位置（Things 的按钮和红绿灯在同一条中线上）。
    static let trailingInset: CGFloat = 12

    init(localizer: Localizer) {
        super.init(frame: .zero)
        isBordered = false
        image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: localizer["window.new_button.accessibility"])?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        imagePosition = .imageOnly
        contentTintColor = Theme.fg2
        toolTip = localizer["window.new_button.tooltip"]
        setAccessibilityLabel(localizer["window.new_button.accessibility"])
        setButtonType(.momentaryChange)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }
    override var mouseDownCanMoveWindow: Bool { false }
}
