// N35：交给 NSPrintOperation 的视图：一页纸接一页纸从上往下排。系统打印面板里换了纸张、方向或缩放，
// AppKit 会重新问有几页，这时按新的纸重新分页。

import AppKit

public final class PrintPagesView: NSView {
    private let document: PrintDocument
    private let options: PrintOptions
    private var scale: CGFloat
    private var layout: PrintLayout

    private init(document: PrintDocument, options: PrintOptions, printInfo: NSPrintInfo) {
        self.document = document
        self.options = options
        scale = printInfo.scalingFactor
        layout = PrintLayout(document: document, options: options, pageSize: printInfo.paperSize, scale: scale)
        super.init(frame: .zero)
        appearance = NSAppearance(named: .aqua)
        fit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    public override var isFlipped: Bool { true }

    /// 一次打印：去向、要不要显示面板由调用的地方定。
    public static func operation(for document: PrintDocument, options: PrintOptions, printInfo: NSPrintInfo) -> NSPrintOperation {
        let info = printInfo.copy() as! NSPrintInfo
        // 页边距在 PrintLayout 里（页眉、页脚也是它画的）：一页就是整张纸。
        info.topMargin = 0
        info.bottomMargin = 0
        info.leftMargin = 0
        info.rightMargin = 0
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        let view = PrintPagesView(document: document, options: options, printInfo: info)
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = document.title
        operation.printPanel.options.formUnion([.showsPaperSize, .showsOrientation, .showsScaling])
        return operation
    }

    private func fit() {
        setFrameSize(NSSize(width: layout.pageSize.width, height: layout.pageSize.height * CGFloat(layout.pageCount)))
    }

    public override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        if let info = NSPrintOperation.current?.printInfo {
            // 自己分页的视图，AppKit 不替它缩放：缩放也在这里算进去。
            if info.paperSize != layout.pageSize || info.scalingFactor != scale {
                scale = info.scalingFactor
                layout = PrintLayout(document: document, options: options, pageSize: info.paperSize, scale: scale)
                fit()
            }
        }
        range.pointee = NSRange(location: 1, length: layout.pageCount)
        return true
    }

    public override func rectForPage(_ page: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(page - 1) * layout.pageSize.height, width: layout.pageSize.width, height: layout.pageSize.height)
    }

    /// 一页就是整张纸，从纸角开始放；AppKit 默认从打印机印得到的那个角开始，整页会往右下偏。
    public override func locationOfPrintRect(_ rect: NSRect) -> NSPoint { .zero }

    public override func draw(_ dirtyRect: NSRect) {
        for n in 0..<layout.pageCount where rectForPage(n + 1).intersects(dirtyRect) {
            layout.draw(page: n, at: rectForPage(n + 1).origin)
        }
    }
}

/// 打印窗口里的预览：每一页一张白纸，上下排开，跟着窗口的宽度缩放。
public final class PrintPreviewView: NSView {
    public var layout: PrintLayout {
        didSet {
            fit()
            needsDisplay = true
        }
    }

    static let gap: CGFloat = 16

    public init(layout: PrintLayout) {
        self.layout = layout
        super.init(frame: .zero)
        appearance = NSAppearance(named: .aqua)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    public override var isFlipped: Bool { true }

    private var scale: CGFloat { max(bounds.width - 2 * Self.gap, 50) / layout.pageSize.width }

    private func pageRect(_ n: Int) -> NSRect {
        let height = layout.pageSize.height * scale
        return NSRect(x: Self.gap, y: Self.gap + CGFloat(n) * (height + Self.gap), width: layout.pageSize.width * scale, height: height)
    }

    /// 宽度跟着滚动区，高度跟着页数。
    public func fit() {
        guard let clip = superview as? NSClipView else { return }
        setFrameSize(NSSize(width: clip.bounds.width, height: frame.height))
        setFrameSize(NSSize(width: clip.bounds.width, height: pageRect(layout.pageCount).minY))
    }

    public override func draw(_ dirtyRect: NSRect) {
        for n in 0..<layout.pageCount where pageRect(n).insetBy(dx: -8, dy: -8).intersects(dirtyRect) {
            let rect = pageRect(n)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 5
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
            shadow.set()
            NSColor.white.setFill()
            rect.fill()
            NSGraphicsContext.restoreGraphicsState()

            NSGraphicsContext.saveGraphicsState()
            rect.clip()
            let transform = NSAffineTransform()
            transform.translateX(by: rect.minX, yBy: rect.minY)
            transform.scale(by: scale)
            transform.concat()
            layout.draw(page: n)
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}
