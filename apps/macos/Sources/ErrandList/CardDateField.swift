// 卡片里的 When / 截止日输入框（I3，照 Things 的 Mac 版：natural-language-mac-sheet.jpg、move-and-dates-mac-detail.jpg）：
// - 点日历图标（或 When 那一行、⌘S），图标原地变成「计划」输入框；点旗子（或截止日那一行、⇧⌘D）变成「截止日期」输入框。
//   和 H3 的标签输入框同一个样子：灰底圆角、前面一个图标、右边一个 ✕；
// - 下面挂一个深色下拉列表：没有字时是 Jump Start 的各行（今天、今晚、月历、某天、添加提醒、清除），一输入换成建议行；
//   下拉列表的内容由应用层给（InlineDatePicker，ErrandApp 的 DatePickerController 嵌入模式），这里只管输入框和挂的位置；
// - Esc、✕、点别处结束编辑，卡片不收起；输入法组字期间的拼音不是输入（G1）。

import AppKit
import ErrandStore

/// 下拉列表里的日期选择（应用层实现）：输入框把已上屏的文字和 ↑↓、回车、Esc 转给它。
@MainActor
public protocol InlineDatePicker: AnyObject {
    var view: NSView { get }
    func setText(_ text: String)
    /// 编辑命令；处理了返回 true。
    func perform(_ selector: Selector) -> Bool
    var preferredContentSize: NSSize { get }
    /// Jump Start 的「添加提醒」那一步（K2）：输入框里打时间。
    func pickReminder()
}

public enum DateFieldMode: Sendable { case when, deadline }

/// 卡片的日期输入框：前面日历或旗子图标，后面 ✕。和 TagInputBox 一样放在右下角图标栏或日期行的位置上。
final class DateInputBox: NSView, NSTextFieldDelegate {
    let field = NSTextField()
    private let icon = NSImageView()
    let clearButton = NSButton()
    private(set) var mode: DateFieldMode = .when
    var onChange: ((String) -> Void)?
    var onCommand: ((Selector) -> Bool)?
    var onEnd: (() -> Void)?
    var onCancel: (() -> Void)?
    static let width: CGFloat = 150

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        field.delegate = self
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Theme.Font.body
        field.textColor = Theme.fg
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        clearButton.isBordered = false
        clearButton.bezelStyle = .regularSquare
        clearButton.imagePosition = .imageOnly
        clearButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L10n["jump_start.clear"])?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        clearButton.contentTintColor = Theme.fg2
        clearButton.target = self
        clearButton.action = #selector(cancel)
        clearButton.setAccessibilityLabel(L10n["close.abort"])
        icon.imageScaling = .scaleProportionallyDown
        for v in [icon, field, clearButton] as [NSView] { addSubview(v) }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.width),
            heightAnchor.constraint(equalToConstant: TaskListModel.dateRowHeight + 2),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ mode: DateFieldMode) {
        self.mode = mode
        // Things 的日历、旗子（J1），灰色。
        let (symbol, key) = mode == .when ? (ThingsSymbol.when, "date_field.when") : (.deadline, "date_field.deadline")
        icon.image = symbol.image(size: 14)
        icon.contentTintColor = Theme.fg2
        field.placeholderString = L10n[key]
        field.setAccessibilityLabel(L10n[key])
        field.stringValue = ""
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 5, y: (bounds.height - 14) / 2, width: 14, height: 14)
        clearButton.frame = NSRect(x: bounds.width - 20, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let h = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(x: 22, y: (bounds.height - h) / 2, width: max(bounds.width - 22 - 22, 10), height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.line.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var isComposing: Bool { (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false }

    /// 字段编辑器默认画一块文本背景：输入框透明，只有光标和字（H3 一样）。
    func focus() {
        window?.makeFirstResponder(field)
        if let editor = field.currentEditor() as? NSTextView {
            editor.drawsBackground = false
            editor.insertionPointColor = Theme.fg
            editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        // 输入法组字期间的拼音不是输入（G1）。
        if isComposing { return }
        onChange?(field.stringValue)
    }

    func controlTextDidEndEditing(_ obj: Notification) { onEnd?() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // 组字期间的回车、Esc、方向键属于输入法。
        if textView.hasMarkedText() { return false }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            onCancel?()
            return true
        }
        // ←→ 在输入框里有字时移动光标；没字时交给月历。
        if [#selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveRight(_:))].contains(selector), !textView.string.isEmpty {
            return false
        }
        return onCommand?(selector) ?? false
    }

    @objc private func cancel() { onCancel?() }
}

/// 输入框下面的深色下拉列表：一个不抢焦点的子窗口，里面放 InlineDatePicker 的视图。
final class DateDropdownPanel: NSPanel {
    private(set) var picker: InlineDatePicker?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 240, height: 200), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(_ picker: InlineDatePicker, below anchor: NSView) {
        if self.picker !== picker {
            self.picker = picker
            contentView = picker.view
        }
        reposition(below: anchor)
    }

    /// 内容变了（打字后变成建议行）或输入框挪了：按内容大小重新挂在输入框下面。
    func reposition(below anchor: NSView) {
        guard let picker, let parent = anchor.window else { return hide() }
        // 按内容的大小（打字后只有几行建议，比 Jump Start 矮），不按视图现在的 frame。
        let size = picker.preferredContentSize
        // 内容刚换：窗口还留着换之前的最小高度，先更新约束，setFrame 才不会被压回旧的大小。
        picker.view.needsUpdateConstraints = true
        updateConstraintsIfNeeded()
        layoutIfNeeded()
        let rect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        // 左边和输入框对齐；放不下时往左挪，不伸出窗口（Things 的下拉列表贴着窗口右边）。
        let x = min(rect.minX, parent.frame.maxX - 8 - size.width)
        setFrame(NSRect(x: max(x, parent.frame.minX + 8), y: rect.minY - 4 - size.height, width: size.width, height: size.height),
                 display: true)
        if self.parent !== parent {
            self.parent?.removeChildWindow(self)
            parent.addChildWindow(self, ordered: .above)
        }
        orderFront(nil)
    }

    func hide() {
        parent?.removeChildWindow(self)
        orderOut(nil)
        picker = nil
        contentView = nil
    }
}
