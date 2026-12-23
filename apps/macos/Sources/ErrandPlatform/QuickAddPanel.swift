// 快速添加面板（design.md §4.5、ui-design.md §5.5）。启动时创建一次，之后只显示 / 隐藏。
// 非激活浮动面板：成为 key 接收键盘输入，但不激活本应用、不切走用户当前的应用。
//
// 屏幕上 1/3 处居中，宽 560：单行标题 + 备注；输入中识别的日期片段以 accent 底色高亮，点一下高亮
// 就按纯文本保留（UX10）；下方显示"→ 周五 · 提醒 20:00"预览。回车保存并关闭，⌘回车保存并继续，
// Esc 隐藏但保留草稿（UX04），「丢弃草稿」才清空。
//
// 本模块不依赖核心：预览和创建由调用方注入（应用里接核心的 parse_date 与 QuickEntry）。

import AppKit

/// 无边框面板默认不能成为 key，输入框就拿不到键盘；这里显式允许。⌘回车在这里截住：
/// 输入框的字段编辑器不把它当作命令发给代理。
final class QuickAddPanelWindow: NSPanel {
    var onCommandReturn: (() -> Bool)?

    /// 点到标题里的一个高亮片段：参数是字符下标，返回 true 表示已处理（撤回这一段），吞掉这次点击。
    var onClickHighlight: ((NSTextView, Int) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, let onClickHighlight,
           let editor = contentView?.hitTest(contentView!.convert(event.locationInWindow, from: nil)) as? NSTextView,
           let manager = editor.layoutManager, let container = editor.textContainer {
            var point = editor.convert(event.locationInWindow, from: nil)
            point.x -= editor.textContainerOrigin.x
            point.y -= editor.textContainerOrigin.y
            var fraction: CGFloat = 0
            let index = manager.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
            if index < (editor.string as NSString).length, onClickHighlight(editor, index) { return }
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 36 || event.keyCode == 76, // Return / keypad Enter
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           onCommandReturn?() == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// 核心对当前输入的解析：识别出的片段、无效片段（UTF-16 范围）和一行预览。
public struct QuickAddPreview: Equatable, Sendable {
    public var spans: [NSRange]
    public var rejected: [NSRange]
    /// "→ 周五 · 提醒 20:00"，由调用方本地化。
    public var summary: String

    public init(spans: [NSRange], rejected: [NSRange], summary: String) {
        self.spans = spans
        self.rejected = rejected
        self.summary = summary
    }
}

/// 面板上的文案；应用从本地化表填，默认值给 Spike 和测试用。
public struct QuickAddTexts: Sendable {
    public var placeholder = "新待办"
    public var notes = "备注"
    public var hint = "回车保存 · ⌘回车保存并继续 · Esc 隐藏"
    public var draftKept = "草稿已保留"
    /// 丢弃按钮的读屏标签与工具提示；按钮上的字是 `discardButton`。
    public var discard = "丢弃草稿"
    public var discardButton = "丢弃"
    public var invalid: @Sendable (String) -> String = { "「\($0)」不是有效日期，会留在标题里" }
    public var saveFailed: @Sendable (String) -> String = { "没有保存：\($0)" }

    public init() {}
}

@MainActor
public final class QuickAddPanelController: NSObject, NSTextFieldDelegate, NSTextViewDelegate {
    /// 一次显示的耗时。`focus`：请求显示 → 面板为 key 且输入框持有字段编辑器（可以接收按键）。
    /// `painted`：请求显示 → 下一轮主线程循环（AppKit 已提交这一帧的绘制）。
    public struct Latency: Sendable {
        public let focus: TimeInterval
        public let painted: TimeInterval
    }

    public static let width: CGFloat = 560

    let panel: QuickAddPanelWindow
    let field = NSTextField()
    let notes = NSTextView()
    let previewLabel = NSTextField(labelWithString: "")
    let errorLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    /// 右下角的「丢弃」（ui-design §5.5）：草稿不为空时才显示。没有快捷键：⌘⌫ 是输入框的删到行首。
    let discardButton = NSButton()
    /// 左下角的目标按钮「收件箱」（I2，Things 的 Quick Entry）：点了由调用方打开移动菜单；
    /// 没有设置 `onChooseDestination` 时不显示。
    public let destinationButton = NSButton()
    public var onChooseDestination: ((NSButton) -> Void)? {
        didSet { destinationButton.isHidden = onChooseDestination == nil }
    }
    /// 自动填充读不到时的一行说明（权限不够等），显示在提示行的位置。
    private var autofillHint: String?
    private var state = QuickAddState()
    private let create: @MainActor (QuickAddDraft) throws -> Void
    private let preview: @MainActor (String, [String]) -> QuickAddPreview?
    private let onLatency: @MainActor (Latency) -> Void
    private let texts: QuickAddTexts
    private var requestedAt: TimeInterval = 0
    private var current: QuickAddPreview?
    /// 隐藏时要把焦点还给的应用（UX04「焦点返回原应用」）。非激活面板本来就不抢激活，这里只是兜底。
    public var onHide: (@MainActor () -> Void)?

    public var isVisible: Bool { panel.isVisible }
    public var hasDraft: Bool { state.hasDraft }

    /// - Parameters:
    ///   - create: 把草稿交给核心；抛错时面板保留输入并显示错误。
    ///   - preview: 每次输入调用一次（核心的 `parse_date`）；nil 表示不显示预览。
    public init(
        create: @escaping @MainActor (QuickAddDraft) throws -> Void,
        preview: @escaping @MainActor (String, [String]) -> QuickAddPreview? = { _, _ in nil },
        texts: QuickAddTexts = QuickAddTexts(),
        onLatency: @escaping @MainActor (Latency) -> Void = { _ in }
    ) {
        self.create = create
        self.preview = preview
        self.texts = texts
        self.onLatency = onLatency
        panel = QuickAddPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 150),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        super.init()

        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        // 在任何桌面、包括别的应用的全屏空间里都能弹出
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.onCommandReturn = { [weak self] in self?.saveAndContinue() ?? false }
        // 高亮不是真链接（真链接没人接时会交给系统，弹出「没有应用能打开 daybook-revert:」）；
        // 点击在面板这里按字符位置判断。
        panel.onClickHighlight = { [weak self] editor, index in
            guard let self, editor === self.field.currentEditor(),
                  self.current?.spans.contains(where: { NSLocationInRange(index, $0) }) == true else { return false }
            self.revertHighlight(at: index)
            return true
        }
        panel.setAccessibilityLabel(texts.placeholder)

        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true

        field.placeholderString = texts.placeholder
        field.font = .systemFont(ofSize: 18)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.allowsEditingTextAttributes = true
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = self
        field.setAccessibilityIdentifier("quickadd.title")

        notes.font = .systemFont(ofSize: 13)
        notes.drawsBackground = false
        notes.isRichText = false
        notes.textColor = .secondaryLabelColor
        notes.delegate = self
        notes.setAccessibilityIdentifier("quickadd.notes")
        notes.setAccessibilityLabel(texts.notes)
        let notesScroll = NSScrollView()
        notesScroll.documentView = notes
        notesScroll.drawsBackground = false
        notesScroll.hasVerticalScroller = true
        notes.autoresizingMask = [.width]
        notesScroll.heightAnchor.constraint(equalToConstant: 40).isActive = true

        previewLabel.font = .systemFont(ofSize: 12)
        previewLabel.textColor = .secondaryLabelColor
        previewLabel.setAccessibilityIdentifier("quickadd.preview")
        errorLabel.textColor = .systemRed
        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.isHidden = true
        hintLabel.stringValue = texts.hint
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hintLabel.lineBreakMode = .byTruncatingTail

        discardButton.title = texts.discardButton
        discardButton.bezelStyle = .inline
        discardButton.controlSize = .small
        discardButton.font = .systemFont(ofSize: 11)
        discardButton.target = self
        discardButton.action = #selector(discardClicked)
        discardButton.toolTip = texts.discard
        discardButton.setAccessibilityLabel(texts.discard)
        discardButton.setAccessibilityIdentifier("quickadd.discard")
        discardButton.isHidden = true
        destinationButton.bezelStyle = .inline
        destinationButton.controlSize = .small
        destinationButton.font = .systemFont(ofSize: 11, weight: .semibold)
        destinationButton.target = self
        destinationButton.action = #selector(destinationClicked)
        destinationButton.setAccessibilityIdentifier("quickadd.destination")
        destinationButton.isHidden = true
        let footer = NSStackView(views: [destinationButton, hintLabel, discardButton])
        footer.orientation = .horizontal
        footer.distribution = .fill

        let stack = NSStackView(views: [field, notesScroll, previewLabel, errorLabel, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 12, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            field.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36),
            notesScroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36),
        ])
        panel.contentView = background

        NotificationCenter.default.addObserver(
            self, selector: #selector(panelDidBecomeKey), name: NSWindow.didBecomeKeyNotification, object: panel
        )
    }

    /// A1 的接口：只有标题、不识别日期。
    public convenience init(
        create: @escaping @MainActor (String) throws -> Void,
        onLatency: @escaping @MainActor (Latency) -> Void = { _ in }
    ) {
        self.init(create: { try create($0.title) }, onLatency: onLatency)
    }

    public func requestShow(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        requestedAt = time
        autofillHint = nil
        apply(state.requestShow(at: time))
    }

    /// 自动填充（⌃⌥Space）：以读到的内容打开；已有草稿时保留草稿。`hint` 是读不到时的一行说明。
    public func requestShow(prefill: QuickAddDraft, hint: String?,
                            at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        requestedAt = time
        autofillHint = hint
        apply(state.requestShow(at: time, prefill: prefill))
    }

    public func cancel() {
        apply(state.cancel())
    }

    /// 明确丢弃草稿（UX04）。面板开着时一并隐藏。
    public func discardDraft() {
        apply(state.discard())
        fill(QuickAddDraft())
    }

    /// 目标按钮上的字（列表名）和读屏标签。
    public func setDestination(title: String, spoken: String) {
        destinationButton.title = title
        destinationButton.setAccessibilityLabel(spoken)
    }

    @objc private func destinationClicked() { onChooseDestination?(destinationButton) }

    @objc private func discardClicked() {
        discardDraft()
    }

    /// ⌘回车：保存并继续。没在编辑时返回 false，让按键照常传下去。
    @discardableResult
    public func saveAndContinue() -> Bool {
        // 看面板里是不是真的在输入（焦点在标题或备注），不看状态机：面板没成为 key 窗口时状态可能还停在 opening。
        let responder = panel.firstResponder
        let typing = responder === field.currentEditor() || responder === notes
        guard state.phase == .editing || (typing && panel.isVisible) else { return false }
        syncDraft()
        apply(state.submit(keepOpen: true))
        return true
    }

    /// 撤回字符位置 `index` 所在的高亮片段（UTF-16 下标）。
    public func revertHighlight(at index: Int) {
        guard let range = current?.spans.first(where: { NSLocationInRange(index, $0) }) else { return }
        let text = (field.stringValue as NSString).substring(with: range)
        state.revert(text)
        refreshPreview()
        refreshDiscard()
    }

    // MARK: - NSTextFieldDelegate / NSTextViewDelegate

    public func controlTextDidChange(_ obj: Notification) {
        syncDraft()
        errorLabel.isHidden = true
        refreshPreview()
    }

    public func textDidChange(_ notification: Notification) {
        syncDraft()
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            syncDraft()
            apply(state.submit())
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            syncDraft()
            apply(state.cancel())
            return true
        default:
            return false
        }
    }

    /// 备注框里的命令：Esc 和标题一样隐藏并保留草稿；回车照常换行（备注可以多行）。
    public func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard textView === notes, selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        syncDraft()
        apply(state.cancel())
        return true
    }

    // MARK: - 状态机副作用

    private func apply(_ effect: QuickAddState.Effect) {
        switch effect {
        case .none:
            break
        case .show(let draft):
            fill(draft)
            errorLabel.isHidden = true
            position()
            panel.orderFrontRegardless()
            panel.makeKey()
            panel.makeFirstResponder(field)
            checkFocus()
        case .refocus:
            panel.makeKey()
            panel.makeFirstResponder(field)
        case .hide:
            panel.orderOut(nil)
            onHide?()
        case .clearForNext:
            fill(QuickAddDraft())
            panel.makeFirstResponder(field)
        case .create(let draft):
            do {
                try create(draft)
                apply(state.didCreate())
            } catch {
                apply(state.didFailToCreate(message: String(describing: error)))
            }
        case .showError(let message):
            errorLabel.stringValue = texts.saveFailed(message)
            errorLabel.isHidden = false
        }
    }

    private func syncDraft() {
        state.edit(title: field.stringValue, notes: notes.string)
        refreshDiscard()
    }

    private func fill(_ draft: QuickAddDraft) {
        field.stringValue = draft.title
        notes.string = draft.notes
        refreshPreview()
        refreshDiscard()
        hintLabel.stringValue = autofillHint ?? texts.hint
        hintLabel.textColor = autofillHint == nil ? .tertiaryLabelColor : .secondaryLabelColor
    }

    private func refreshDiscard() {
        discardButton.isHidden = !state.canDiscard
    }

    /// 重新解析并高亮：识别片段用 accent 底色（可点，撤回），无效日期加红色下划线并在预览里说明。
    private func refreshPreview() {
        let text = field.stringValue
        current = text.isEmpty ? nil : preview(text, state.draft.ignored)
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: field.font ?? .systemFont(ofSize: 18), .foregroundColor: NSColor.labelColor,
        ])
        for range in current?.spans ?? [] where NSMaxRange(range) <= attributed.length {
            attributed.addAttributes([
                .backgroundColor: NSColor.controlAccentColor.withAlphaComponent(0.25),
                .cursor: NSCursor.pointingHand,
            ], range: range)
        }
        for range in current?.rejected ?? [] where NSMaxRange(range) <= attributed.length {
            attributed.addAttributes([
                .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: NSColor.systemRed,
            ], range: range)
        }
        highlighted = current?.spans ?? []
        rejected = current?.rejected ?? []
        // 字段编辑器正在编辑时改它的文本存储，否则改输入框本身；都保留光标位置。
        if let editor = field.currentEditor() as? NSTextView, let storage = editor.textStorage {
            let selection = editor.selectedRanges
            storage.setAttributedString(attributed)
            editor.selectedRanges = selection
            // 不能把字段编辑器的代理换成自己：它的代理必须是输入框，输入框才会把回车、Esc 转给
            // control(_:textView:doCommandBy:)。点高亮由面板按点击位置判断（onClickHighlight）。
        } else {
            field.attributedStringValue = attributed
        }
        var lines: [String] = []
        if let current, !current.summary.isEmpty { lines.append(current.summary) }
        for range in rejected where NSMaxRange(range) <= (text as NSString).length {
            lines.append(texts.invalid((text as NSString).substring(with: range)))
        }
        previewLabel.stringValue = lines.joined(separator: "  ·  ")
        previewLabel.isHidden = lines.isEmpty
    }

    private var highlighted: [NSRange] = []
    private var rejected: [NSRange] = []

    /// 屏幕上 1/3 处居中（ui-design.md §5.5），跟随鼠标所在的屏幕。
    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.maxY - visible.height / 3 - size.height / 2
        ))
    }

    @objc private func panelDidBecomeKey() {
        checkFocus()
    }

    /// 面板成为 key 且输入框持有字段编辑器时，按键就会进到输入框。
    private func checkFocus() {
        guard panel.isKeyWindow, field.currentEditor() != nil,
              let focus = state.didFocusInput(at: ProcessInfo.processInfo.systemUptime)
        else { return }
        let requestedAt = requestedAt
        DispatchQueue.main.async { [onLatency] in
            let painted = ProcessInfo.processInfo.systemUptime - requestedAt
            MainActor.assumeIsolated { onLatency(Latency(focus: focus, painted: painted)) }
        }
    }
}

#if DEBUG
extension QuickAddPanelController {
    /// 应用层测试：面板窗口和标题输入框（真实按键路径要用到）。
    public var windowForTesting: NSPanel { panel }
    public var titleFieldForTesting: NSTextField { field }

    /// 测试用：不把面板放上屏幕，直接进入编辑态（避免单测抢走用户的键盘焦点）。
    func beginEditingOffscreenForTesting() {
        _ = state.requestShow(at: 0)
        _ = state.didFocusInput(at: 0)
    }

    /// 测试用：再次唤起（填入草稿），但不上屏。
    func showOffscreenForTesting() {
        autofillHint = nil
        if case .show(let draft) = state.requestShow(at: 0) { fill(draft) }
        _ = state.didFocusInput(at: 0)
    }

    /// 测试用：自动填充的唤起，不上屏。
    func showOffscreenForTesting(prefill: QuickAddDraft, hint: String?) {
        autofillHint = hint
        if case .show(let draft) = state.requestShow(at: 0, prefill: prefill) { fill(draft) }
        _ = state.didFocusInput(at: 0)
    }

    var autofillHintForTesting: String? { autofillHint }

    var phaseForTesting: QuickAddState.Phase { state.phase }
    var highlightedRangesForTesting: [NSRange] { highlighted }
    var rejectedRangesForTesting: [NSRange] { rejected }
}
#endif
