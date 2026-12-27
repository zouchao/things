// 弹窗都是没有箭头的圆角小面板（J3 的 Jump Start 面板，L4 推广到全部）：照 Things 3 的 Mac 版
// （move-and-dates-mac-detail.jpg、natural-language-mac-sheet.jpg、move-mac-basics-sheet.jpg）。
// 不是 NSPopover（它总带一个箭头）。
// - 挂在锚点（选中的行、按钮、列表名）正下方：行里左边和标题对齐，按钮、列表名左边对齐，没有锚点时居中；
//   下面放不下时贴在锚点上面；侧边栏底栏的「+ 新建列表」菜单（N14）反过来，在按钮上面，放不下才到下面；
// - 发起它的窗口的子窗口：跟着窗口移动；能成为 key，打字直接进面板里的输入框；
// - Esc 关闭（内容自己处理，或落到面板上）；点到别处（面板不再是 key）就关，不写任何东西；
// - N21：登记在 PopupStack 里：点到面板外面（同一窗口的别处、别的窗口、别的应用）就关，这一下不传给下面的控件；
//   打开一个面板，别的面板、卡片的下拉列表（和不是它下层的快速添加）都关掉，任何时候只有一个开着；
// - 非激活面板（N21）：快速添加开着、Errand 不在前台时，挂在快速添加上的选择器也能拿 key，
//   点它不激活 Errand、不把主窗口带到前面；
// - N23：显示时先排到前面再拿 key，打开的过程里不会丢 key 把自己关掉；
// - 面板的大小跟着内容的 preferredContentSize（打字后只剩几行建议，矮下去）。

import AppKit

/// 面板里的内容在显示后把焦点放到哪里（输入框）。子窗口里 viewDidAppear 不一定来，面板显示后调用。
@MainActor
public protocol AnchoredPanelContent: AnyObject {
    func focusInitialResponder()
}

@MainActor
public final class AnchoredPanel: NSPanel {
    public private(set) var controller: NSViewController?
    private let container = NSView()
    private let material = NSVisualEffectView()
    private var sizeObservation: NSKeyValueObservation?
    private var anchor: (() -> NSRect?)?
    /// 面板关掉时（不再是 key：点了别处；或 Esc 落到面板上）调用一次：发起者据此收尾，不写任何东西。
    public var onClose: (() -> Void)?
    /// 在 PopupStack 里的登记；开着时才有。
    private var popup: PopupStack.Entry?
    private let stack: PopupStack

    /// 左边和行里的标题对齐。
    public static let titleInset: CGFloat = ListMetrics.text
    /// 面板离窗口边的最小距离。
    public static let margin: CGFloat = 8
    public static let cornerRadius: CGFloat = 9
    /// 快速查找的圆角大得多（quickfind-mac-poster.jpg，N38）。
    public static let standardCornerRadius: CGFloat = 18
    /// Jump Start、移动菜单的深色底（MoveMenuListView、SuggestionRowsView 同一个颜色）。
    public static let darkBackground = NSColor(srgbRed: 0.17, green: 0.18, blue: 0.20, alpha: 0.97)

    public init(stack: PopupStack = .shared) {
        self.stack = stack
        super.init(contentRect: NSRect(x: 0, y: 0, width: 240, height: 200), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        container.wantsLayer = true
        container.layer?.masksToBounds = true
        material.material = .popover
        material.state = .active
        material.blendingMode = .behindWindow
        material.autoresizingMask = [.width, .height]
        container.addSubview(material)
        contentView = container
        NotificationCenter.default.addObserver(self, selector: #selector(didResignKeyWindow), name: NSWindow.didResignKeyNotification,
                                               object: self)
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    /// 面板的左边放在哪：行里标题的位置、锚点正中，或和锚点左边对齐（按钮、列表名）。
    /// `above`：左边对齐，放在锚点上面（窗口底部的按钮，N14）。
    public enum Placement: Sendable { case underRow, centered, leftAligned, above }

    /// `above` 时面板下边和锚点上边的距离。
    public static let aboveGap: CGFloat = 4

    /// 深色（Jump Start、截止日、移动菜单、导航、标签、重复对话框，Things 浅色外观下也是深色）或跟着系统外观（查找）。
    public enum Style: Sendable { case dark, standard }

    /// 面板不出哪个范围：发起它的窗口（主窗口），或屏幕（快速添加的面板很矮，菜单要伸到它外面）。
    public enum Bounds: Sendable { case window, screen }

    public private(set) var placement = Placement.underRow
    public private(set) var style = Style.dark
    private var bounds = Bounds.window

    /// 在 `parent` 上显示 `controller`；`anchor` 是锚点在屏幕上的矩形（每次重新排版时再取，行滚动了也贴着）。
    public func show(_ controller: NSViewController, in parent: NSWindow, placement: Placement, style: Style = .dark,
                     within bounds: Bounds = .window, anchor: @escaping () -> NSRect?) {
        hide()
        self.controller = controller
        self.anchor = anchor
        self.placement = placement
        self.style = style
        self.bounds = bounds
        // 子窗口不继承父窗口的外观：跟着发起它的窗口（窗口外观设成浅色、深色时也对）。
        appearance = parent.appearance
        container.appearance = style == .dark ? NSAppearance(named: .darkAqua) : nil
        material.isHidden = style == .dark
        container.layer?.cornerRadius = style == .dark ? Self.cornerRadius : Self.standardCornerRadius
        container.layer?.backgroundColor = style == .dark ? Self.darkBackground.cgColor : nil
        material.frame = container.bounds
        container.addSubview(controller.view)
        sizeObservation = controller.observe(\.preferredContentSize, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.reposition() }
        }
        // 快速添加是浮动面板：子面板至少和它同一层，才不会被它挡住。
        level = max(parent.level, .normal)
        // 发起它的窗口是快速添加时挂在它上面（用选择器不关快速添加）；否则关掉别的一切。
        popup = stack.open(windows: [self], kind: .popover, over: stack.entry(owning: parent)) { [weak self] _ in
            self?.close(nil)
        }
        parent.addChildWindow(self, ordered: .above)
        reposition()
        // 先排到前面，再拿 key（N23）。makeKeyAndOrderFront 反过来：先拿 key 再排窗口，父窗口还没上屏时 AppKit 会把它
        // 一起排出来并把 key 交给它，面板刚打开就「丢了 key」把自己关掉。
        orderFront(nil)
        makeKey()
        (controller as? AnchoredPanelContent)?.focusInitialResponder()
    }

    /// 按内容的大小重新挂在锚点下面。
    public func reposition() {
        guard let controller, let parent, let rect = anchor?() else { return }
        let size = controller.preferredContentSize
        controller.view.frame = NSRect(origin: .zero, size: size)
        let area = bounds == .screen ? (parent.screen ?? NSScreen.main)?.visibleFrame ?? parent.frame : parent.frame
        let frame = Self.frame(size: size, anchor: rect, in: area, placement: placement)
        setFrame(frame, display: true)
        material.frame = container.bounds
    }

    /// 面板放在哪里（屏幕坐标）：优先放在锚点下面（面板上边贴着锚点下边），放不下就贴着锚点上边；左右不出窗口。
    /// `above` 反过来：优先在锚点上面，放不下才挂到下面。
    public static func frame(size: NSSize, anchor rect: NSRect, in window: NSRect, placement: Placement) -> NSRect {
        let bounds = window.insetBy(dx: margin, dy: margin)
        var x = switch placement {
        case .underRow: rect.minX + titleInset
        case .centered: rect.midX - size.width / 2
        case .leftAligned, .above: rect.minX
        }
        x = max(bounds.minX, min(x, bounds.maxX - size.width))
        if placement == .above {
            var y = rect.maxY + aboveGap
            if y + size.height > bounds.maxY, rect.minY - size.height >= bounds.minY { y = rect.minY - size.height }
            return NSRect(x: x, y: max(bounds.minY, min(y, bounds.maxY - size.height)), width: size.width, height: size.height)
        }
        var y = rect.minY - size.height
        if y < bounds.minY, rect.maxY + size.height <= bounds.maxY { y = rect.maxY }
        return NSRect(x: x, y: max(y, bounds.minY), width: size.width, height: size.height)
    }

    public func hide() {
        if let popup {
            self.popup = nil
            stack.remove(popup)
        }
        onClose = nil
        sizeObservation = nil
        anchor = nil
        controller?.view.removeFromSuperview()
        controller = nil
        // 焦点回发起它的窗口（列表、快速添加的输入框），像关掉弹窗一样。
        let owner = parent
        let wasKey = isKeyWindow
        owner?.removeChildWindow(self)
        orderOut(nil)
        if wasKey { owner?.makeKey() }
    }

    /// Esc 没被内容处理（焦点在表格、按钮上）：关掉，不写。
    public override func cancelOperation(_ sender: Any?) { close(nil) }

    @objc private func didResignKeyWindow() { close(nil) }

    private func close(_: Any?) {
        guard controller != nil else { return }
        let close = onClose
        onClose = nil
        if let close { close() } else { hide() }
    }
}
