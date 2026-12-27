// 项目的进度饼图（H2，sidebar-project-mac.png、list-someday.jpg）：细圆圈，已完成的份额从 12 点钟方向顺时针填满。
// 份额是真实进度：已完成 / (已完成 + 未完成) 的任务，不含已取消、回收的（T07；核心的 project_open / project_completed）。
// 颜色看位置（K3）：侧边栏灰色（Theme.pie），内容区蓝色（Theme.projectContent），某天里休眠的项目行灰色。
// 某天的项目圈是虚线（L3，someday-dashed-mac-dark.png、list-someday.jpg），和某天任务的虚线复选框一样。

import AppKit
import ErrandStore

public final class ProgressPie: NSView {
    /// 0…1，已完成 / (已完成 + 未完成)。
    public var fraction: Double = 0 { didSet { needsDisplay = true } }
    public var color: NSColor = Theme.pie { didSet { needsDisplay = true } }
    /// 某天的项目（L3）：圈画虚线。
    public var isDashed = false { didSet { needsDisplay = true } }
    /// 项目已完成（L2，project-completed-mac-dark.png）：实心圆里一个白勾，颜色同 `color`。
    public var isClosed = false { didSet { needsDisplay = true } }

    public static func fraction(open: Int, done: Int) -> Double {
        ProjectProgress(open: open, done: done).fraction
    }

    public override var intrinsicContentSize: NSSize { NSSize(width: 14, height: 14) }
    public override var isFlipped: Bool { false }
    /// 只画不接点击：项目行和标题上的点击由下面的复选框、按钮接（L2）。
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override func draw(_ dirtyRect: NSRect) {
        let side = min(bounds.width, bounds.height)
        let rect = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        var resolved = color
        effectiveAppearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) ?? color }
        // 优先级（L3）：完成的勾 > 虚线（某天）> 实线饼。重复项目的蓝色循环箭头（L4）由调用的地方代替整个饼。
        if isClosed { Self.drawClosed(color: resolved, in: rect) } else { Self.draw(fraction: fraction, color: resolved, in: rect, dashed: isDashed) }
    }

    /// 已完成的项目：实心圆 + 白色对勾。
    nonisolated public static func drawClosed(color: NSColor, in square: NSRect) {
        let rect = square.insetBy(dx: 0.5, dy: 0.5)
        (color.usingColorSpace(.sRGB) ?? color).setFill()
        NSBezierPath(ovalIn: rect).fill()
        let tick = NSBezierPath()
        let w = rect.width
        tick.move(to: NSPoint(x: rect.minX + w * 0.28, y: rect.minY + w * 0.52))
        tick.line(to: NSPoint(x: rect.minX + w * 0.44, y: rect.minY + w * 0.34))
        tick.line(to: NSPoint(x: rect.minX + w * 0.73, y: rect.minY + w * 0.67))
        tick.lineWidth = max(1.4, w * 0.11)
        tick.lineCapStyle = .round
        tick.lineJoinStyle = .round
        NSColor.white.setStroke()
        tick.stroke()
    }

    /// 圈的虚线样式：短划 + 空隙（14pt 的圈上约 12 段，像 Things）；实线为空。
    static func ringDash(dashed: Bool) -> [CGFloat] { dashed ? [2.2, 1.6] : [] }

    /// 在 `rect` 里画一个饼（视图和移动菜单这种自己画行的地方共用）。颜色按当前的绘制外观解析。
    public static func draw(fraction: Double, color: NSColor, in square: NSRect, dashed: Bool = false) {
        let rect = square.insetBy(dx: 1, dy: 1)
        let resolved = color.usingColorSpace(.sRGB) ?? color
        resolved.setStroke()
        let ring = NSBezierPath(ovalIn: rect)
        ring.lineWidth = 1.2
        let dash = ringDash(dashed: dashed)
        if !dash.isEmpty { ring.setLineDash(dash, count: dash.count, phase: 0) }
        ring.stroke()
        let value = min(max(fraction, 0), 1)
        guard value > 0 else { return }
        resolved.setFill()
        let inner = rect.insetBy(dx: 2, dy: 2)
        if value >= 1 {
            NSBezierPath(ovalIn: inner).fill()
            return
        }
        let center = NSPoint(x: inner.midX, y: inner.midY)
        let slice = NSBezierPath()
        slice.move(to: center)
        slice.appendArc(withCenter: center, radius: inner.width / 2, startAngle: 90, endAngle: 90 - 360 * value, clockwise: true)
        slice.close()
        slice.fill()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
