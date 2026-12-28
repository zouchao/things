// F2：列表标题下的标签筛选条，照 Things 3（docs/things-reference/list-anytime-tag-filter.jpg）：
// 「全部」在最前，然后是这一页用到的标签（按标签窗口的顺序）。
// - 选中的项：实心灰胶囊、白字、半粗；其余：普通灰字，没有边框，悬停才出一圈描边，指针是手形；
// - N44：可以选中几个（Things 文章 2803581「hold down ⌘ Cmd as you click more tags」，交集）。
//   普通点按只按这一个，⌘-点按加选 / 取消这一个；选中的都留在条上；··· 菜单里按住 ⌘ 的那一项是加选；
// - 长标签名截成「…」（最多 10 个字、90pt）；
// - 宽度放不下时，剩下的收进末尾的 ···，点开是菜单，选一项就按它筛选；选中的标签总留在条上；
// - 颜色都是 Theme 的动态颜色，在 draw 里按当前外观解析，切深色 / 浅色自动跟上。

import AppKit
import ErrandList
import ErrandStore

/// 筛选条上的一项：自己画胶囊和文字，`title` 保留完整名字给 VoiceOver 和提示。
@MainActor
final class TagPillButton: NSButton {
    enum Chrome: Equatable { case none, outline, filled }

    /// 点得到的高度；画出来的胶囊矮一点（Things 约 20）。
    static let height: CGFloat = 24
    static let pillHeight: CGFloat = 20
    static let padding: CGFloat = 8
    static let maxCharacters = 10
    static let maxTextWidth: CGFloat = 90
    static var font: NSFont { NSFont.systemFont(ofSize: 13, weight: .semibold) }
    static var plainFont: NSFont { NSFont.systemFont(ofSize: 13, weight: .medium) }

    /// 参数是「按住 ⌘ 点的」（N44 的加选）。
    private var handler: ((Bool) -> Void)?
    /// 画出来的文字（可能截断）；`title` 是完整的名字。
    private(set) var displayTitle = ""
    var isSelectedPill = false {
        didSet { state = isSelectedPill ? .on : .off; needsDisplay = true }
    }
    private var isHovering = false { didSet { needsDisplay = true } }

    var chrome: Chrome { isSelectedPill ? .filled : isHovering ? .outline : .none }

    init(title: String, display: String? = nil, handler: @escaping (Bool) -> Void) {
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        self.handler = handler
        target = self
        action = #selector(fire)
        setTitle(title, display: display)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func setTitle(_ full: String, display: String? = nil) {
        title = full
        displayTitle = display ?? Self.truncated(full)
        toolTip = displayTitle == full ? nil : full
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    /// 超过 10 个字或 90pt 就截断，末尾加「…」。
    static func truncated(_ s: String) -> String {
        func width(_ t: String) -> CGFloat { (t as NSString).size(withAttributes: [.font: font]).width }
        if s.count <= maxCharacters, width(s) <= maxTextWidth { return s }
        var head = String(s.prefix(maxCharacters - 1))
        while !head.isEmpty, width(head.trimmingCharacters(in: .whitespaces) + "…") > maxTextWidth { head.removeLast() }
        return head.trimmingCharacters(in: .whitespaces) + "…"
    }

    override var intrinsicContentSize: NSSize {
        let w = (displayTitle as NSString).size(withAttributes: [.font: Self.font]).width
        return NSSize(width: ceil(min(w, Self.maxTextWidth)) + 2 * Self.padding, height: Self.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5 + (Self.height - Self.pillHeight) / 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        switch chrome {
        case .filled:
            Theme.filterPill.setFill()
            path.fill()
        case .outline:
            Theme.filterPillOutline.setStroke()
            path.lineWidth = 1
            path.stroke()
        case .none:
            break
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: isSelectedPill ? Self.font : Self.plainFont,
            .foregroundColor: isSelectedPill ? Theme.onFilterPill : Theme.fg2,
            .paragraphStyle: style,
        ]
        let text = displayTitle as NSString
        let h = text.size(withAttributes: attrs).height
        text.draw(in: NSRect(x: Self.padding - 2, y: (bounds.height - h) / 2, width: bounds.width - 2 * Self.padding + 4, height: h),
                  withAttributes: attrs)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func isAccessibilitySelected() -> Bool { isSelectedPill }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    @objc private func fire() { handler?(Self.commandIsDown) }

    /// 这一下是不是按住 ⌘ 点的。菜单项发动作时没有 currentEvent，由菜单自己说明。
    private static var commandIsDown: Bool {
        NSApp.currentEvent?.modifierFlags.contains(.command) ?? false
    }

    /// 直接发动作（测试、菜单用）：`additive` 相当于按住 ⌘ 点。
    func click(additive: Bool) { handler?(additive) }
}

/// 标签筛选条：「全部」+ 标签 + 放不下时的 ···。
@MainActor
final class TagFilterBar: NSView {
    static let height = TagPillButton.height
    static let spacing: CGFloat = 5

    /// 一次点按：「全部」、只按这一个、或 ⌘-点按加选 / 取消这一个（N44）。
    var onPick: ((TagFilterPick) -> Void)?
    /// 「全部」+ 每个标签，顺序同条上；放不下的那些 isHidden。
    private(set) var pills: [TagPillButton] = []
    let moreButton: TagPillButton
    private(set) var hiddenTags: [TagInfo] = []
    private var tags: [TagInfo] = []
    private var selected: [String] = []
    private let allTitle: String

    init(allTitle: String, moreTitle: String) {
        self.allTitle = allTitle
        moreButton = TagPillButton(title: moreTitle, display: "···") { _ in }
        super.init(frame: .zero)
        moreButton.target = self
        moreButton.action = #selector(showMore)
        moreButton.toolTip = moreTitle
        addSubview(moreButton)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func update(tags: [TagInfo], selected: [String]) {
        let ids = tags.map(\.id), titles = tags.map(\.title)
        if ids != self.tags.map(\.id) || titles != self.tags.map(\.title) || pills.isEmpty {
            pills.forEach { $0.removeFromSuperview() }
            pills = [TagPillButton(title: allTitle) { [weak self] _ in self?.onPick?(.all) }]
                + tags.map { tag in
                    TagPillButton(title: tag.title) { [weak self] additive in
                        self?.onPick?(.tag(tag.id, additive: additive))
                    }
                }
            pills.forEach { addSubview($0) }
        }
        self.tags = tags
        self.selected = selected
        for (i, pill) in pills.enumerated() {
            pill.isSelectedPill = i == 0 ? selected.isEmpty : selected.contains(tags[i - 1].id)
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override var intrinsicContentSize: NSSize {
        let widths = pills.map(\.intrinsicContentSize.width)
        return NSSize(width: widths.reduce(0, +) + Self.spacing * CGFloat(max(0, widths.count - 1)), height: Self.height)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let available = bounds.width
        let widths = pills.map(\.intrinsicContentSize.width)
        func total(_ indices: [Int]) -> CGFloat {
            indices.map { widths[$0] }.reduce(0, +) + Self.spacing * CGFloat(max(0, indices.count - 1))
        }
        var shown = Array(pills.indices)
        let overflow = total(shown) > available
        if overflow {
            let room = available - moreButton.intrinsicContentSize.width - Self.spacing
            // 「全部」和选中的那几个总在（N44 可以有几个）；剩下的按顺序放，放得下才放。
            shown = [0] + pills.indices.dropFirst().filter { pills[$0].isSelectedPill }
            for i in pills.indices.dropFirst() where !shown.contains(i) && total(shown + [i]) <= room {
                shown.append(i)
            }
            shown.sort()
        }
        var x: CGFloat = 0
        for (i, pill) in pills.enumerated() {
            pill.isHidden = !shown.contains(i)
            guard !pill.isHidden else { continue }
            pill.frame = NSRect(x: x, y: (bounds.height - Self.height) / 2, width: widths[i], height: Self.height)
            x += widths[i] + Self.spacing
        }
        moreButton.isHidden = !overflow
        moreButton.frame = NSRect(x: x, y: (bounds.height - Self.height) / 2,
                                  width: moreButton.intrinsicContentSize.width, height: Self.height)
        hiddenTags = overflow ? pills.indices.dropFirst().filter { !shown.contains($0) }.map { tags[$0 - 1] } : []
    }

    /// ··· 的菜单：放不下的标签，选一项就只按它筛选；按住 ⌘ 时换成加选 / 取消那一项（N44）。
    /// 每个标签一对菜单项，⌘ 的那一项是 isAlternate，平时不显示——这是 Errand 自己的做法，
    /// Things 只说了条上 ⌘-点按，没说 ··· 菜单。
    func overflowMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for tag in hiddenTags {
            let item = NSMenuItem(title: tag.title, action: #selector(chooseHidden(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tag.id
            item.state = selected.contains(tag.id) ? .on : .off
            // 普通项不带修饰键：默认的 ⌘ 会和下面那一项一样，菜单就弹不出来了。
            item.keyEquivalentModifierMask = []
            menu.addItem(item)
            let additive = NSMenuItem(title: tag.title, action: #selector(addHidden(_:)), keyEquivalent: "")
            additive.target = self
            additive.representedObject = tag.id
            additive.state = item.state
            additive.isAlternate = true
            additive.keyEquivalentModifierMask = .command
            menu.addItem(additive)
        }
        return menu
    }

    @objc private func chooseHidden(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        onPick?(.tag(id, additive: false))
    }

    @objc private func addHidden(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        onPick?(.tag(id, additive: true))
    }

    @objc private func showMore() {
        overflowMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: moreButton.bounds.height + 2), in: moreButton)
    }
}
