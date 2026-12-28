// 卡片里的清单项（ui-design §5.2，对照 Things 3）：圆形复选框的左边和备注文字对齐，文字跟在圆后面，
// 每项下面一条很淡的分隔线，悬停时右端有拖动把手。颜色全部来自 Theme，在 draw 里按当时的外观解析（不存 cgColor）。

import AppKit

/// 清单项的复选框（checklist-done-mac.png）：没勾是 2pt 强调色圆环，勾上只剩一个灰色的 ✓（没有圆）。
/// 圆 12pt，热区是整个按钮（至少 24×24，WCAG 2.5.8）。状态由数据决定：点击只发 action，不自己翻转。
final class ChecklistCheckbox: NSButton {
    static let diameter: CGFloat = 12
    static let lineWidth: CGFloat = 1.75

    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            needsDisplay = true
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .noImage
        focusRingType = .default
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24)) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 24) }

    /// 画圆的位置（居中）。
    var circleRect: NSRect {
        let d = Self.diameter
        return NSRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isOn else {
            Self.drawRing(in: circleRect, color: Theme.accent)
            return
        }
        Self.drawTick(in: circleRect, flipped: isFlipped)
    }

    /// 勾占圆的位置，比圆略窄，颜色和勾掉的文字一样。按圆的直径缩放（打印的小一号）。
    static func drawTick(in r: NSRect, flipped: Bool) {
        let k = r.width / diameter
        let check = NSBezierPath()
        let y = { (fromBottom: CGFloat) in flipped ? r.maxY - fromBottom * k : r.minY + fromBottom * k }
        check.move(to: NSPoint(x: r.minX + 1 * k, y: y(6)))
        check.line(to: NSPoint(x: r.minX + 4.5 * k, y: y(2)))
        check.line(to: NSPoint(x: r.maxX - 0.5 * k, y: y(10.5)))
        check.lineWidth = 1.6 * k
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        Theme.textCompleted.setStroke()
        check.stroke()
    }

    /// 圆环（描边在圆内，外沿就是 rect）。
    static func drawRing(in rect: NSRect, color: NSColor, lineWidth: CGFloat = ChecklistCheckbox.lineWidth) {
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
        ring.lineWidth = lineWidth
        color.setStroke()
        ring.stroke()
    }

    override func drawFocusRingMask() { NSBezierPath(ovalIn: circleRect.insetBy(dx: -1, dy: -1)).fill() }
    override var focusRingMaskBounds: NSRect { circleRect.insetBy(dx: -1, dy: -1) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // 读屏：复选框，值 0 / 1，标签是清单项的标题（由卡片设置）。
    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    override func accessibilityValue() -> Any? { isOn ? 1 : 0 }
}

/// 一行清单：左边一栏放圆形复选框（正在新建的那一项画空心圆），右边输入框，悬停时右端出现拖动把手 ☰，
/// 底下一条淡线（从圆的左边到右边）。圆的左边和备注文字对齐（Things 一样），文字紧跟在圆后面。
final class ChecklistRowView: NSView {
    /// 复选框那一栏的宽度。
    static let gutter: CGFloat = 24
    /// 圆离这一栏左边的距离：清单栈往左挪这么多，圆的左边就和备注文字对齐。
    static let circleInset: CGFloat = (gutter - ChecklistCheckbox.diameter) / 2
    /// NSTextField 的文字离它自己 frame 左边的距离（单元格的内边距）。
    static let fieldTextInset: CGFloat = 2
    /// 文字离这一行左边的距离。
    static let textInset: CGFloat = gutter + fieldTextInset
    static let separatorAlpha: CGFloat = 0.7
    static let handleWidth: CGFloat = 16

    let box: ChecklistCheckbox?
    let field: NSTextField
    /// 拖动把手（卡片里已存在的项、快速添加的项有；卡片里正在新建的那一格没有）。
    let handle: ChecklistDragHandle?
    var drawsSeparator = true { didSet { needsDisplay = true } }
    /// 第一项上面也有一条线（checklist-done-mac.png）。
    var drawsTopSeparator = false { didSet { needsDisplay = true } }
    private(set) var isHovering = false
    /// 拖动中（N5）：这一行离它在清单栈里的位置往下挪了多少（往上为负）。只挪画出来的样子（图层的位移），
    /// 清单栈的排版、卡片高度都不变；松手、取消后回到 0。
    private(set) var dragOffset: CGFloat = 0
    /// 被拖着的那一项：浮在别的项上面（不透明底和淡阴影），不变淡。
    var isLifted = false {
        didSet {
            guard isLifted != oldValue else { return }
            layer?.zPosition = isLifted ? 1 : 0
            layer?.shadowOpacity = isLifted ? 0.18 : 0
            needsDisplay = true
        }
    }

    /// `movable`：没有复选框也能拖（快速添加的项，N28）。
    init(box: ChecklistCheckbox?, field: NSTextField, movable: Bool = false) {
        self.box = box
        self.field = field
        handle = box != nil || movable ? ChecklistDragHandle() : nil
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowRadius = 4
        layer?.shadowOffset = CGSize(width: 0, height: -1)
        for view in [box, field, handle].compactMap({ $0 }) as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        var constraints = [
            heightAnchor.constraint(equalToConstant: TaskListModel.checklistRowHeight),
            // 输入框的对齐矩形比 frame 窄（左右各缩进 alignmentRectInsets）：让 frame 从这一栏右边开始。
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.gutter + field.alignmentRectInsets.left),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ]
        if let box {
            constraints += [
                box.leadingAnchor.constraint(equalTo: leadingAnchor),
                box.centerYAnchor.constraint(equalTo: centerYAnchor),
                box.widthAnchor.constraint(equalToConstant: Self.gutter),
                box.heightAnchor.constraint(equalToConstant: Self.gutter),
            ]
        }
        if let handle {
            handle.isHidden = true
            constraints += [
                handle.trailingAnchor.constraint(equalTo: trailingAnchor),
                handle.centerYAnchor.constraint(equalTo: centerYAnchor),
                handle.widthAnchor.constraint(equalToConstant: Self.handleWidth),
                handle.heightAnchor.constraint(equalToConstant: Self.gutter),
                field.trailingAnchor.constraint(equalTo: handle.leadingAnchor, constant: -4),
            ]
        } else {
            constraints.append(field.trailingAnchor.constraint(equalTo: trailingAnchor))
        }
        NSLayoutConstraint.activate(constraints)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// 悬停：把手出现（Things 一样，平时不显示）。
    func setHovering(_ hovering: Bool) {
        isHovering = hovering
        handle?.isHidden = !hovering
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard handle != nil else { return }
        // 快速添加（没有复选框的行）开着时 Errand 多半不是前台应用：悬停也要认。
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .inVisibleRect,
                                                               box == nil ? .activeAlways : .activeInActiveApp],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    /// 圆的位置（和复选框里的圆一样）。新建那一格在这里画空心圆。
    var circleRect: NSRect {
        let d = ChecklistCheckbox.diameter
        return NSRect(x: Self.circleInset, y: (bounds.height - d) / 2, width: d, height: d)
    }

    /// 分隔线：1 像素高，贴着底边。
    var separatorRect: NSRect {
        let h = 1 / (window?.backingScaleFactor ?? 1)
        return NSRect(x: Self.circleInset, y: isFlipped ? bounds.height - h : 0, width: max(0, bounds.width - Self.circleInset), height: h)
    }

    /// 第一项上面的那一条。
    private var topSeparatorRect: NSRect {
        var r = separatorRect
        r.origin.y = isFlipped ? 0 : bounds.height - r.height
        return r
    }

    var separatorColor: NSColor { Theme.line.withAlphaComponent(Self.separatorAlpha) }

    /// 挪到 `offset`；`animated` 时 0.2 秒缓入缓出滑过去（和表格拖动时让开的行一样）。
    func setDragOffset(_ offset: CGFloat, animated: Bool) {
        dragOffset = offset
        guard let layer else { return }
        let to = dragTransform
        if animated {
            let slide = CABasicAnimation(keyPath: "transform")
            slide.fromValue = layer.presentation()?.transform ?? layer.transform
            slide.toValue = to
            slide.duration = ChecklistDragLayout.duration
            slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(slide, forKey: "checklistDrag")
        } else {
            layer.removeAnimation(forKey: "checklistDrag")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = to
        CATransaction.commit()
    }

    /// 图层在清单栈的图层里：栈不翻转时 y 朝上，往下挪是负的。
    private var dragTransform: CATransform3D {
        CATransform3DMakeTranslation(0, superview?.isFlipped == true ? dragOffset : -dragOffset, 0)
    }

    // AppKit 重新排版时会重设图层的几何，位移要再放回去。
    override func layout() {
        super.layout()
        if dragOffset != 0, let layer, !CATransform3DEqualToTransform(layer.transform, dragTransform) {
            layer.transform = dragTransform
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isLifted {
            // 不透明底盖住让开的行；深色下阴影看不出来，再加一圈很淡的线。
            let lift = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
            Theme.bg.setFill()
            lift.fill()
            Theme.line.setStroke()
            lift.lineWidth = 1
            lift.stroke()
        }
        if box == nil {
            // 正在新建的那一项：空心圆，比真的复选框淡。
            ChecklistCheckbox.drawRing(in: circleRect, color: Theme.controlBorder.withAlphaComponent(0.45))
        }
        separatorColor.setFill()
        if drawsTopSeparator { topSeparatorRect.fill() }
        if drawsSeparator { separatorRect.fill() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// 点在复选框、文字、把手之间的空隙：落在这一行上，按下不做什么（不让表格当成选中或拖动整行）。
    override func mouseDown(with event: NSEvent) {}

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }
}

extension NSView {
    /// 这个视图所在的清单行（自己或祖先），不在清单里是 nil。
    var enclosingChecklistRow: ChecklistRowView? {
        var view: NSView? = self
        while let v = view {
            if let row = v as? ChecklistRowView { return row }
            view = v.superview
        }
        return nil
    }
}

/// 拖动清单项的位置计算（N5）：被拖的项从第 `from` 格出发、跟着指针挪了 `translation`（往下为正，不出清单的两头），
/// 过了半格就换落点 `target`；出发格和落点之间的项各让开一格，空出落点。只算数，不碰视图，测试直接驱动。
struct ChecklistDragLayout {
    /// 让开、落下、回原位的动画时长（和 NSTableView 拖动时让开的行差不多）。
    static let duration: TimeInterval = 0.2

    let count: Int
    let from: Int
    let rowHeight: CGFloat
    private(set) var translation: CGFloat = 0

    init(count: Int, from: Int, rowHeight: CGFloat) {
        self.count = count
        self.from = from
        self.rowHeight = rowHeight
    }

    /// 指针离按下的地方往下 `dy`。
    mutating func drag(by dy: CGFloat) {
        translation = min(max(dy, -CGFloat(from) * rowHeight), CGFloat(count - 1 - from) * rowHeight)
    }

    /// 松手会落在第几格（按移动后的顺序）。
    var target: Int {
        let slots = (translation / rowHeight).rounded(.toNearestOrAwayFromZero)
        return min(max(from + Int(slots), 0), count - 1)
    }

    /// 第 `i` 格的项现在往下挪多少：被拖的项跟着指针，落点和出发格之间的项让开一格。
    func offset(of i: Int) -> CGFloat {
        if i == from { return translation }
        if from < i, i <= target { return -rowHeight }
        if target <= i, i < from { return rowHeight }
        return 0
    }

    /// 落下时被拖的项要去的位置（正好在空出的那一格）。
    var landingOffset: CGFloat { CGFloat(target - from) * rowHeight }
}

/// 拖动清单项（N5），卡片和快速添加（N28）共用：被拖的项抬起来跟着指针走，别的项滑开，松手落进空出的那一格，
/// 动画走完才换顺序；Esc、在 `area` 外面松手全部回原位。只管清单栈里的行视图，新顺序交给 `end` 的 `drop`。
/// 位置都是清单栈的坐标（ChecklistDragHandle 给的）。
@MainActor
final class ChecklistDrag {
    /// 「减少动态效果」打开时直接挪到位、不播动画。测试里换掉。
    static var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private let stack: NSStackView
    /// 在这个视图里松手才算数（卡片、快速添加的面板）。
    private let area: () -> NSView?
    /// 按下时指针的 y、位置计算、按下时清单栈里的行（含卡片正在新建的那一格，它也让位）。
    private var current: (startY: CGFloat, layout: ChecklistDragLayout, rows: [ChecklistRowView])?
    /// 松手了、落下的动画还没走完：走完（或 `settle`）时执行一次。
    private var landing: (() -> Void)?
    private var generation = 0

    init(stack: NSStackView, area: @escaping () -> NSView?) {
        self.stack = stack
        self.area = area
    }

    /// 拖动中，或者松手后落下、回原位的动画还没走完。
    var isActive: Bool { current != nil }

    private var animates: Bool { !Self.reducesMotion() }

    /// 按住 ☰：这一项抬起来（不变淡），之后跟着指针走。
    func begin(_ row: ChecklistRowView, at point: NSPoint) {
        settle()
        let rows = stack.arrangedSubviews.compactMap { $0 as? ChecklistRowView }
        guard let from = rows.firstIndex(where: { $0 === row }) else { return }
        generation += 1
        current = (point.y, ChecklistDragLayout(count: rows.count, from: from, rowHeight: TaskListModel.checklistRowHeight), rows)
        row.isLifted = true
    }

    /// 拖动中：被拖的项跟着指针（不出清单的两头），别的项滑开，在落点空出一格。
    func move(to point: NSPoint) {
        guard var drag = current else { return }
        drag.layout.drag(by: stack.isFlipped ? point.y - drag.startY : drag.startY - point.y)
        current = drag
        for (i, row) in drag.rows.enumerated() {
            let offset = drag.layout.offset(of: i)
            guard offset != row.dragOffset else { continue }
            row.setDragOffset(offset, animated: i != drag.layout.from && animates)
        }
    }

    /// 松手：落进空位，然后把新顺序的行和被拖的那一行交给 `drop`（顺序没变也交，由调用方比较）；在 `area` 外面松手和 Esc 一样取消。
    func end(at point: NSPoint, drop: @escaping (_ order: [ChecklistRowView], _ moved: ChecklistRowView) -> Void) {
        guard current != nil else { return }
        guard let area = area(), area.bounds.contains(area.convert(point, from: stack)) else { return cancel() }
        move(to: point)
        guard let drag = current else { return }
        var order = drag.rows
        order.insert(order.remove(at: drag.layout.from), at: drag.layout.target)
        let moved = drag.rows[drag.layout.from]
        landing = { drop(order, moved) }
        if animates { moved.setDragOffset(drag.layout.landingOffset, animated: true) }
        settleAfterAnimation()
    }

    /// Esc、在外面松手：全部回到原位，不换顺序。
    func cancel() {
        guard let drag = current else { return }
        for row in drag.rows where row.dragOffset != 0 { row.setDragOffset(0, animated: animates) }
        settleAfterAnimation()
    }

    /// 不等动画，立刻收尾：松过手的换好顺序；还没松手的放回原位。
    func settle() {
        let drop = landing
        reset()
        drop?()
    }

    /// 所有行回到排版的位置（不动画），放下被拖的项；松过手的也不换顺序（清单要整个重填时）。
    /// 紧接着换顺序会重排清单栈，中间不会闪一下。
    func reset() {
        landing = nil
        guard let drag = current else { return }
        current = nil
        for row in drag.rows {
            row.setDragOffset(0, animated: false)
            row.isLifted = false
        }
    }

    private func settleAfterAnimation() {
        guard animates else { return settle() }
        let generation = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + ChecklistDragLayout.duration) { [weak self] in
            guard let self, self.generation == generation, current != nil else { return }
            settle()
        }
    }
}
