// J3：收起的行上的日期面板（⌘S / ⇧⌘D、行的右键菜单「计划…」「截止日期…」），照 Things 3 的 Mac 版
// （move-and-dates-mac-detail.jpg、natural-language-mac-sheet.jpg）：没有箭头的深色小面板，挂在选中的行正下方，
// 左边和标题对齐；下面放不下时贴在行的上面。不是 NSPopover（它总带一个箭头）。K1：导航弹窗也用它，挂在列表名下面、左边对齐。
// - 主窗口的子窗口：跟着窗口移动；能成为 key，打字直接进自然语言输入框；
// - Esc 关闭不写、回车选（DatePickerController 自己处理）；点到别处（面板不再是 key）就关；
// - 面板的大小跟着内容（打字后只剩几行建议，矮下去）。

import AppKit
import DaybookList
import DaybookSidebar

@MainActor
final class DatePanel: NSPanel {
    private(set) var controller: NSViewController?
    private let container = NSView()
    private var sizeObservation: NSKeyValueObservation?
    private var anchor: (() -> NSRect?)?
    /// 面板不再是 key（点了别处）时调用一次：窗口控制器据此关掉，不写任何东西。
    var onResignKey: (() -> Void)?

    /// 左边和行里的标题对齐（复选框 + 间距）。
    static let titleInset: CGFloat = 26
    /// 面板离窗口边的最小距离。
    static let margin: CGFloat = 8

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 240, height: 200), styleMask: [.borderless],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        // Jump Start、截止日在 Things 里是深色的（浅色外观下也是，I3）。
        container.appearance = NSAppearance(named: .darkAqua)
        container.wantsLayer = true
        container.layer?.backgroundColor = SuggestionRowsView.background.cgColor
        container.layer?.cornerRadius = 9
        container.layer?.masksToBounds = true
        contentView = container
        NotificationCenter.default.addObserver(self, selector: #selector(didResignKeyWindow), name: NSWindow.didResignKeyNotification,
                                               object: self)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 面板的左边放在哪：行里标题的位置、锚点正中，或和锚点左边对齐（导航弹窗挂在列表名下面，K1）。
    enum Placement { case underRow, centered, leftAligned }

    /// 在 `parent` 上显示 `controller`；`anchor` 是行（或回退位置、列表名）在屏幕上的矩形。
    func show(_ controller: NSViewController, in parent: NSWindow, placement: Placement, anchor: @escaping () -> NSRect?) {
        hide()
        self.controller = controller
        self.anchor = anchor
        self.placement = placement
        container.addSubview(controller.view)
        sizeObservation = controller.observe(\.preferredContentSize, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.reposition() }
        }
        parent.addChildWindow(self, ordered: .above)
        reposition()
        makeKeyAndOrderFront(nil)
        if let picker = controller as? DatePickerController { picker.focusInitialResponder() }
        if let nav = controller as? QuickMoveController { nav.focusField() }
    }

    private var placement = Placement.underRow

    /// 按内容的大小重新挂在行下面。
    func reposition() {
        guard let controller, let parent, let rect = anchor?() else { return }
        let size = controller.preferredContentSize
        controller.view.frame = NSRect(origin: .zero, size: size)
        let bounds = parent.frame.insetBy(dx: Self.margin, dy: Self.margin)
        var x = switch placement {
        case .underRow: rect.minX + Self.titleInset
        case .centered: rect.midX - size.width / 2
        case .leftAligned: rect.minX
        }
        x = max(bounds.minX, min(x, bounds.maxX - size.width))
        // 优先放在下面：面板的上边贴着行的下边；放不下就贴着行的上边。
        var y = rect.minY - size.height
        if y < bounds.minY, rect.maxY + size.height <= bounds.maxY { y = rect.maxY }
        setFrame(NSRect(x: x, y: max(y, bounds.minY), width: size.width, height: size.height), display: true)
    }

    func hide() {
        onResignKey = nil
        sizeObservation = nil
        anchor = nil
        controller?.view.removeFromSuperview()
        controller = nil
        // 焦点回主窗口（列表），像关掉弹窗一样。
        let owner = parent
        let wasKey = isKeyWindow
        owner?.removeChildWindow(self)
        orderOut(nil)
        if wasKey { owner?.makeKey() }
    }

    @objc private func didResignKeyWindow() {
        guard controller != nil else { return }
        let close = onResignKey
        onResignKey = nil
        close?()
    }
}
