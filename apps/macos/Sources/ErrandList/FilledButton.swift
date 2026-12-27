// 实心按钮，颜色是 Theme 的 token，按当时的外观画：快速添加底栏的「取消」「保存」（Things 的 Quick Entry：
// 灰底白字、蓝底白字），日志上面的「已完成项移入日志」（Things 的 Log Now，N39）。

import AppKit

public final class FilledButton: NSButton {
    private let fill: NSColor
    private let text: NSColor
    private let radius: CGFloat
    private static let padding: CGFloat = 12

    /// `size.width` 是 0 时跟着文字宽。
    public init(fill: NSColor, text: NSColor, size: NSSize, radius: CGFloat) {
        self.fill = fill
        self.text = text
        self.radius = radius
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryPushIn)
        font = .systemFont(ofSize: 13, weight: .semibold)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: size.height).isActive = true
        if size.width > 0 { widthAnchor.constraint(equalToConstant: size.width).isActive = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private var attributes: [NSAttributedString.Key: Any] { [.font: font ?? .systemFont(ofSize: 13), .foregroundColor: text] }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: ceil((title as NSString).size(withAttributes: attributes).width) + 2 * Self.padding, height: NSView.noIntrinsicMetric)
    }

    public override func draw(_ dirtyRect: NSRect) {
        let color = isHighlighted ? fill.blended(withFraction: 0.2, of: .black) ?? fill : fill
        color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
                                 withAttributes: attributes)
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
