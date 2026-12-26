// 快速添加面板（design.md §4.5、ui-design.md §5.5）。启动时创建一次，之后只显示 / 隐藏。
// 非激活浮动面板：成为 key 接收键盘输入，但不激活本应用、不切走用户当前的应用。
//
// N19 照 Things 的 Quick Entry 排（docs/things-reference/quick-entry-mac-user.png、move-mac-quickentry-sheet.jpg）：
// - 上面一张卡片：复选框 + 「新待办」标题、「备注」，右下角日历、标签、清单、旗子四个图标；设了的值在卡片里显示成
//   卡片同样的日期行、标签胶囊和清单行（QuickEntryFieldsView）；
// - 下面一条底栏：左边目标按钮「收件箱」（点了打开移动菜单），右边灰色「取消」、蓝色「保存」。Things 没有提示行，去掉了。
// 输入中识别的日期片段以 accent 底色高亮，点一下高亮就按纯文本保留（UX10）；标题下面一行"→ 周五 · 提醒 20:00"预览。
// 用 When 图标明确选了日期时，选的赢：标题按原文保存，不再识别（预览行写明）。
// 按键照 Things（N20，支持文章 2249437）：回车（标题里）、⌘回车（哪里都行）、「保存」保存并关闭；
// Esc、「取消」关掉并丢弃写的东西，不问；开着时再按全局快捷键保存并关闭。
// ⌘S、⇧⌘A、⇧⌘T、⇧⌘C、⇧⌘D、⇧⌘M 和主窗口一样打开 When、When 的「添加提醒」、标签、清单、截止日、移动
// （Things：主窗口的快捷键在 Quick Entry 里都能用）。没有重复：Things 3.1.1 在 Quick Entry 里禁用了它（N28）。
// 标题上面的那一条拖动面板（Things 3.23.4、3.26，N28）。
// N21：点到面板外面（别的应用、桌面、Errand 的主窗口）或别的应用拿走了键盘，就和 Esc 一样关掉并丢弃（PopupStack，
// 窗口型：点击照常传下去）。面板上开着的选择器、目标菜单是它的上层：用它们、点面板本身都不关面板。
//
// 本模块不依赖核心：预览、创建和选择器由调用方注入（应用里接核心的 parse_date、QuickEntry 和卡片的选择器）。

import AppKit
import ErrandCommands
import ErrandList
import ErrandStore

/// 无边框面板默认不能成为 key，输入框就拿不到键盘；这里显式允许。⌘回车在这里截住：
/// 输入框的字段编辑器不把它当作命令发给代理。
final class QuickAddPanelWindow: NSPanel {
    var onCommandReturn: (() -> Bool)?
    /// 面板里的快捷键（⌘S、⇧⌘A、⇧⌘T、⇧⌘C、⇧⌘D、⇧⌘M）：返回 true 表示处理了。
    var onShortcut: ((NSEvent) -> Bool)?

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
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 36 || event.keyCode == 76, // Return / keypad Enter
           flags == .command, onCommandReturn?() == true {
            return true
        }
        if onShortcut?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// 清单项、日期行按钮上的 Esc 落到窗口：和标题里的 Esc 一样关掉并丢弃。
    var onCancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onCancel?() }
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
    public var cancel = "取消"
    public var save = "保存"
    /// 只设了 When、标签等、没写标题就保存（N19）。
    public var needsTitle = "写个标题再保存"
    /// 明确选了 When 时，标题里识别出的日期不再用（预览行）。
    public var whenWins = "已选计划日期，标题按原文保存"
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
    /// 卡片里文字的左边（复选框右边，Things 的标题、备注、清单都从这里开始）。
    static let textLeading: CGFloat = 40
    static let footerHeight: CGFloat = 40

    let panel: QuickAddPanelWindow
    /// 卡片（白底，跟着外观走）和底栏（浅灰）。
    let card = ThemedBackgroundView(color: Theme.bg)
    let footer = ThemedBackgroundView(color: Theme.sidebar)
    /// 标题前的空复选框（Things 的 Quick Entry 一样，只是样子，不能点）。
    let checkbox = NSImageView()
    let field = NSTextField()
    let notes = MarkdownNotesView()
    private let notesScroll = NSScrollView()
    private var notesHeight: NSLayoutConstraint!
    let previewLabel = NSTextField(labelWithString: "")
    let errorLabel = NSTextField(labelWithString: "")
    /// 自动填充读不到时的一行说明（权限不够等），在预览的位置。
    let hintLabel = NSTextField(labelWithString: "")
    /// 右下角四个图标和设过的值（N19）。
    public let fields = QuickEntryFieldsView()
    /// 底栏：「取消」（= Esc，丢弃）、「保存」（= 回车）。
    let cancelButton = FooterButton(fill: Theme.filterPill, text: Theme.onFilterPill)
    let saveButton = FooterButton(fill: Theme.pickerSelection, text: Theme.onAccent)
    /// 左下角的目标按钮「收件箱」（I2，Things 的 Quick Entry）：点了由调用方打开移动菜单；
    /// 没有设置 `onChooseDestination` 时不显示。
    public let destinationButton = NSButton()
    public var onChooseDestination: ((NSButton) -> Void)? {
        didSet { destinationButton.isHidden = onChooseDestination == nil }
    }
    /// 图标、日期行、标签行、快捷键：调用方打开卡片用的选择器（When、标签、截止日），挂在 `anchor` 下面。
    /// 选好后调 `setWhen`、`setTags`、`setDeadline`。没设时图标点了不做什么。
    public var onPick: ((QuickAddPick, NSView) -> Void)?
    /// 计划日期、截止日按哪一天显示（「今天」「周五 12月25日」「还剩 6 天」）。
    public var today: () -> LocalDay = { LocalDay.today() }
    private var autofillHint: String?
    private var state = QuickAddState()
    /// 开着时在 PopupStack 里的登记（N21）。
    private var popup: PopupStack.Entry?
    /// 测试换成自己的栈。
    var popupStack = PopupStack.shared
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
    public var draft: QuickAddDraft { state.draft }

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
        panel.onCommandReturn = { [weak self] in self?.saveAndClose() ?? false }
        panel.onShortcut = { [weak self] in self?.shortcut($0) ?? false }
        panel.onCancel = { [weak self] in self?.cancelClicked() }
        // 高亮不是真链接（真链接没人接时会交给系统，弹出「没有应用能打开 errand-revert:」）；
        // 点击在面板这里按字符位置判断。
        panel.onClickHighlight = { [weak self] editor, index in
            guard let self, editor === self.field.currentEditor(),
                  self.current?.spans.contains(where: { NSLocationInRange(index, $0) }) == true else { return false }
            self.revertHighlight(at: index)
            return true
        }
        panel.setAccessibilityLabel(texts.placeholder)
        build()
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

    private func build() {
        let root = ThemedBackgroundView(color: Theme.bg)
        root.wantsLayer = true
        root.layer?.cornerRadius = 10
        root.layer?.masksToBounds = true

        checkbox.image = NSImage(systemSymbolName: "square", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .light))
        checkbox.contentTintColor = Theme.controlBorder
        checkbox.setAccessibilityElement(false)

        field.placeholderString = texts.placeholder
        field.font = Theme.Font.body
        field.textColor = Theme.fg
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.allowsEditingTextAttributes = true
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = self
        field.setAccessibilityIdentifier("quickadd.title")

        // 备注和卡片里的备注同一个编辑器（Markdown 边写边渲染）、同一个淡一档的颜色。
        notes.markdownStyle = MarkdownStyle(font: Theme.Font.meta, color: Theme.fg2)
        notes.insertionPointColor = Theme.fg
        notes.drawsBackground = false
        notes.placeholderText = texts.notes
        notes.textContainer?.lineFragmentPadding = 0
        notes.textContainerInset = NSSize(width: 0, height: 0)
        notes.isVerticallyResizable = true
        notes.textContainer?.widthTracksTextView = true
        notes.autoresizingMask = [.width]
        notes.delegate = self
        notes.onCommandReturn = { [weak self] in _ = self?.saveAndClose() }
        notes.setAccessibilityIdentifier("quickadd.notes")
        notes.setAccessibilityLabel(texts.notes)
        notesScroll.documentView = notes
        notesScroll.drawsBackground = false
        notesScroll.hasVerticalScroller = true
        notesScroll.autohidesScrollers = true
        notesHeight = notesScroll.heightAnchor.constraint(equalToConstant: Self.notesLine)

        previewLabel.font = Theme.Font.meta
        previewLabel.textColor = Theme.fg2
        previewLabel.lineBreakMode = .byTruncatingTail
        previewLabel.setAccessibilityIdentifier("quickadd.preview")
        previewLabel.isHidden = true
        errorLabel.textColor = .systemRed
        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.isHidden = true
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = Theme.fg2
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.isHidden = true

        fields.onRequest = { [weak self] command, anchor in self?.request(command, from: anchor) }
        fields.onRemoveWhen = { [weak self] in self?.setWhen(nil, reminder: nil) }
        fields.onRemoveDeadline = { [weak self] in self?.setDeadline(nil) }
        fields.onChecklistChange = { [weak self] items in self?.state.setChecklist(items) }
        fields.onLeaveChecklist = { [weak self] in
            guard let self else { return }
            panel.makeFirstResponder(notes)
        }
        fields.onHeightChange = { [weak self] in self?.resize() }

        let texts = NSStackView(views: [previewLabel, errorLabel, hintLabel])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        texts.detachesHiddenViews = true
        let dragStrip = WindowDragStrip()
        for view in [checkbox, field, notesScroll, texts, fields, dragStrip] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(view)
        }

        destinationButton.bezelStyle = .regularSquare
        destinationButton.isBordered = false
        destinationButton.imagePosition = .imageLeading
        destinationButton.imageHugsTitle = true
        destinationButton.image = ListIcon.inbox.image(size: 14, place: .content)
        destinationButton.font = .systemFont(ofSize: 13)
        destinationButton.contentTintColor = Theme.fg
        destinationButton.target = self
        destinationButton.action = #selector(destinationClicked)
        destinationButton.setAccessibilityIdentifier("quickadd.destination")
        destinationButton.isHidden = true
        // 「取消」灰色、「保存」蓝色（Things 的两个圆角按钮）。自己画：非激活面板常常不是 key（别的应用在前台），
        // 系统默认按钮的蓝色只在 key 窗口里画。「保存」也是回车键（默认按钮）。
        cancelButton.title = self.texts.cancel
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.setAccessibilityIdentifier("quickadd.cancel")
        saveButton.title = self.texts.save
        saveButton.keyEquivalent = "\r"
        saveButton.target = self
        saveButton.action = #selector(saveClicked)
        saveButton.setAccessibilityIdentifier("quickadd.save")
        let buttons = NSStackView(views: [cancelButton, saveButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        for view in [destinationButton, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            footer.addSubview(view)
        }
        let rule = ThemedBackgroundView(color: Theme.line)
        for view in [card, rule, footer] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }

        let lead = Self.textLeading
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: root.topAnchor),
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rule.topAnchor.constraint(equalTo: card.bottomAnchor),
            rule.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rule.heightAnchor.constraint(equalToConstant: 1),
            footer.topAnchor.constraint(equalTo: rule.bottomAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: Self.footerHeight),

            dragStrip.topAnchor.constraint(equalTo: card.topAnchor),
            dragStrip.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            dragStrip.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            dragStrip.bottomAnchor.constraint(equalTo: field.topAnchor),

            checkbox.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            checkbox.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            checkbox.widthAnchor.constraint(equalToConstant: 15),
            checkbox.heightAnchor.constraint(equalToConstant: 15),
            field.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            field.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: lead),
            field.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            notesScroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 6),
            notesScroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: lead + 2),
            notesScroll.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            notesHeight,
            texts.topAnchor.constraint(equalTo: notesScroll.bottomAnchor, constant: 4),
            texts.leadingAnchor.constraint(equalTo: notesScroll.leadingAnchor),
            texts.trailingAnchor.constraint(lessThanOrEqualTo: field.trailingAnchor),
            fields.topAnchor.constraint(equalTo: texts.bottomAnchor, constant: 8),
            fields.leadingAnchor.constraint(equalTo: notesScroll.leadingAnchor),
            fields.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            fields.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),

            destinationButton.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: lead - 6),
            destinationButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            buttons.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -10),
            buttons.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        ])
        panel.contentView = root
        refreshFields(fillChecklist: true)
        resize()
    }

    /// 备注一行的高度；最多显示 maxNotesLines 行，再多在框里滚动。
    static let notesLine: CGFloat = 17
    static let maxNotesLines = 6

    /// 内容变了（备注换行、清单多一项、标签换行）：面板按内容的高度改大小，上边不动。
    private func resize() {
        guard let root = panel.contentView, notesHeight != nil else { return }
        let width = Self.width - 2 - Self.textLeading - 18
        let used = MarkdownNotesView.height(of: notes.string, width: width,
                                            style: MarkdownStyle(font: Theme.Font.meta, color: Theme.fg2))
        notesHeight.constant = min(max(used, Self.notesLine), CGFloat(Self.maxNotesLines) * Self.notesLine)
        root.layoutSubtreeIfNeeded()
        let height = ceil(root.fittingSize.height)
        guard abs(panel.frame.height - height) > 0.5 else { return }
        var frame = panel.frame
        frame.origin.y += frame.height - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
    }

    /// 全局快捷键。面板开着时再按：保存这一条并关掉（Things）。
    public func requestShow(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !isOpen else { return saveFromHotKey() }
        requestedAt = time
        autofillHint = nil
        apply(state.requestShow(at: time))
    }

    /// 自动填充（⌃⌥Space）：以读到的内容打开。`hint` 是读不到时的一行说明。开着时再按和上面一样。
    public func requestShow(prefill: QuickAddDraft, hint: String?,
                            at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !isOpen else { return saveFromHotKey() }
        requestedAt = time
        autofillHint = hint
        apply(state.requestShow(at: time, prefill: prefill))
    }

    private var isOpen: Bool {
        switch state.phase {
        case .opening, .editing: true
        case .hidden, .creating: false
        }
    }

    private func saveFromHotKey() {
        syncDraft()
        apply(state.requestShow(at: ProcessInfo.processInfo.systemUptime))
    }

    /// Esc、「取消」：关掉并丢弃。
    public func cancel() {
        apply(state.cancel())
    }

    /// 目标按钮上的字（列表名）、图标和读屏标签。
    public func setDestination(title: String, spoken: String, icon: NSImage? = nil) {
        destinationButton.title = title
        if let icon { destinationButton.image = icon }
        destinationButton.setAccessibilityLabel(spoken)
    }

    // MARK: - N19：When、标签、清单、截止日

    /// 选择器选好了 When（nil 是清除）。`reminder` 是「添加提醒」那一步的时刻。
    public func setWhen(_ when: When?, reminder: String?) {
        // 「随时」在快速添加里就是没有计划日期（收件箱或项目的默认），不显示成一行。
        state.setWhen(when == .anytime ? nil : when, reminder: reminder)
        refreshFields()
        refreshPreview()
    }

    public func setDeadline(_ day: LocalDay?) {
        state.setDeadline(day)
        refreshFields()
    }

    public func setTags(_ tags: [QuickAddTag]) {
        state.setTags(tags)
        refreshFields()
    }

    /// 清单图标、⇧⌘C：在最后加一项并聚焦。
    public func addChecklistItem() {
        fields.addChecklistItem()
    }

    /// `fillChecklist`：换了一份草稿（显示、清空），清单行按草稿重填；平时清单行就是输入的地方，不从草稿回填。
    private func refreshFields(fillChecklist: Bool = false) {
        let d = state.draft
        fields.show(when: d.when, reminder: d.reminder, deadline: d.deadline, tags: d.tags.map(\.title),
                    checklist: fillChecklist ? d.checklist : nil, today: today())
    }

    private func request(_ command: String, from anchor: NSView) {
        let pick: QuickAddPick? = switch command {
        case "when.jump_start": .when
        case "reminder.set": .reminder
        case "tags.edit": .tags
        case "deadline.set": .deadline
        case "checklist.add": nil
        default: nil
        }
        guard let pick else { return addChecklistItem() }
        onPick?(pick, fields.anchor(for: command))
    }

    /// 面板里的快捷键：和主窗口同一组键（MacKeymap）打开 When、提醒（When 的那一步）、标签、清单、截止日、移动（⇧⌘M，目标按钮的菜单）。
    /// 输入法组字时不管。
    private func shortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let press = KeyPress(event),
              !((panel.firstResponder as? NSTextView)?.hasMarkedText() ?? false),
              let id = MacKeymap.standard.commandID(for: KeyChord(press.key, press.modifiers))
        else { return false }
        switch id {
        case "when.jump_start", "reminder.set", "tags.edit", "checklist.add", "deadline.set":
            request(id, from: fields.anchor(for: id))
            return true
        case "todo.move" where onChooseDestination != nil:
            destinationClicked()
            return true
        default:
            return false
        }
    }

    @objc private func destinationClicked() { onChooseDestination?(destinationButton) }

    /// 「取消」：和 Esc 一样关掉并丢弃。
    @objc private func cancelClicked() {
        apply(state.cancel())
    }

    /// 「保存」：和回车一样保存并关闭。
    @objc private func saveClicked() {
        syncDraft()
        if case .opening = state.phase { _ = state.didFocusInput(at: ProcessInfo.processInfo.systemUptime) }
        apply(state.submit())
    }

    /// ⌘回车：保存并关闭（Things）。没在编辑时返回 false，让按键照常传下去。
    @discardableResult
    public func saveAndClose() -> Bool {
        // 看面板里是不是真的在输入（焦点在标题、备注或清单），不看状态机：面板没成为 key 窗口时状态可能还停在 opening。
        let responder = panel.firstResponder
        let typing = responder === field.currentEditor() || responder === notes || fields.ownsEditor(responder)
        guard state.phase == .editing || (typing && panel.isVisible) else { return false }
        syncDraft()
        if case .opening = state.phase { _ = state.didFocusInput(at: ProcessInfo.processInfo.systemUptime) }
        apply(state.submit())
        return true
    }

    /// 撤回字符位置 `index` 所在的高亮片段（UTF-16 下标）。
    public func revertHighlight(at index: Int) {
        guard let range = current?.spans.first(where: { NSLocationInRange(index, $0) }) else { return }
        let text = (field.stringValue as NSString).substring(with: range)
        state.revert(text)
        refreshPreview()
    }

    // MARK: - NSTextFieldDelegate / NSTextViewDelegate

    public func controlTextDidChange(_ obj: Notification) {
        syncDraft()
        errorLabel.isHidden = true
        refreshPreview()
    }

    public func textDidChange(_ notification: Notification) {
        syncDraft()
        resize()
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

    /// 备注框里的命令：Esc 和标题一样关掉并丢弃；回车照常换行（备注可以多行）。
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
            present(draft)
            position()
            panel.orderFrontRegardless()
            panel.makeKey()
            panel.makeFirstResponder(field)
            checkFocus()
        case .hide:
            unregisterPopup()
            panel.orderOut(nil)
            // 存好了或丢掉了：面板里的字、清单行、设的值都跟着清空，下次打开是空的。
            fill(state.draft)
            onHide?()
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
            resize()
        case .needsTitle:
            errorLabel.stringValue = texts.needsTitle
            errorLabel.isHidden = false
            panel.makeFirstResponder(field)
            resize()
        }
    }

    /// 显示前：填入草稿，登记成弹出层（测试里不上屏的显示也走这里）。
    private func present(_ draft: QuickAddDraft) {
        fill(draft)
        errorLabel.isHidden = true
        registerPopup()
    }

    /// 点外面、别的应用拿走键盘：和 Esc 一样关掉并丢弃（N21，用户的决定）。
    private func registerPopup() {
        unregisterPopup()
        popup = popupStack.open(windows: [panel], kind: .window, over: nil) { [weak self] _ in
            guard let self else { return }
            popup = nil
            apply(state.cancel())
        }
    }

    private func unregisterPopup() {
        guard let popup else { return }
        self.popup = nil
        popupStack.remove(popup)
    }

    private func syncDraft() {
        fields.settleChecklistDrag()
        state.edit(title: field.stringValue, notes: notes.string)
        state.setChecklist(fields.checklist)
    }

    private func fill(_ draft: QuickAddDraft) {
        field.stringValue = draft.title
        notes.string = draft.notes
        refreshFields(fillChecklist: true)
        refreshPreview()
        hintLabel.stringValue = autofillHint ?? ""
        hintLabel.isHidden = autofillHint == nil
        resize()
    }

    /// 重新解析并高亮：识别片段用 accent 底色（可点，撤回），无效日期加红色下划线并在预览里说明。
    /// 用 When 图标明确选了日期时，选的赢：标题不再识别（核心也不再解析），不高亮，预览行写明。
    private func refreshPreview() {
        let text = field.stringValue
        let explicit = state.draft.when != nil
        current = text.isEmpty || explicit ? nil : preview(text, state.draft.ignored)
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: field.font ?? Theme.Font.body, .foregroundColor: Theme.fg,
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
        if explicit, !text.isEmpty, preview(text, state.draft.ignored)?.spans.isEmpty == false {
            lines.append(texts.whenWins)
        }
        previewLabel.stringValue = lines.joined(separator: "  ·  ")
        let hidden = lines.isEmpty
        if previewLabel.isHidden != hidden {
            previewLabel.isHidden = hidden
            resize()
        }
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

/// 面板的上边：标题上面的空白，按住拖动整个面板。焦点留在正在打字的地方。
/// 自己跟踪鼠标，不用 `performDrag`：N28 试跑时（macOS 27，屏幕上有一个系统授权框）用它拖，松手后系统把面板挪到了
/// 屏幕右边，原因没查清；自己跟踪就停在松手的地方。
final class WindowDragStrip: NSView {
    /// 指针在屏幕上的位置（测试换掉）。
    static var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    /// 按下时指针离窗口左下角多远。
    private var grab = NSPoint.zero

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        beginDrag(at: Self.pointer())
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            drag(to: Self.pointer())
            if next.type == .leftMouseUp { return }
        }
    }

    func beginDrag(at point: NSPoint) {
        guard let origin = window?.frame.origin else { return }
        grab = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
    }

    /// 上边不进菜单栏：进去就抓不到了。
    func drag(to point: NSPoint) {
        guard let window else { return }
        var origin = NSPoint(x: point.x - grab.x, y: point.y - grab.y)
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) {
            origin.y = min(origin.y, screen.visibleFrame.maxY - window.frame.height)
        }
        window.setFrameOrigin(origin)
    }
}

/// 底栏的「取消」「保存」（Things 的 Quick Entry：灰底白字、蓝底白字的圆角按钮），颜色是 Theme 的 token，按当时的外观画。
final class FooterButton: NSButton {
    private let fill: NSColor
    private let text: NSColor

    init(fill: NSColor, text: NSColor) {
        self.fill = fill
        self.text = text
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryPushIn)
        font = .systemFont(ofSize: 13, weight: .semibold)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 96),
            heightAnchor.constraint(equalToConstant: 26),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let color = isHighlighted ? fill.blended(withFraction: 0.2, of: .black) ?? fill : fill
        color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: font ?? .systemFont(ofSize: 13), .foregroundColor: text]
        let size = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
                                 withAttributes: attrs)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// 面板要调用方打开的选择器（N19）：和卡片里同一个 Jump Start、标签面板、截止日面板。
/// `reminder` 是停在「添加提醒」那一步的 Jump Start（⇧⌘A，N28）。
public enum QuickAddPick: Equatable, Sendable { case when, reminder, tags, deadline }

#if DEBUG
extension QuickAddPanelController {
    /// 应用层测试：面板窗口和标题输入框（真实按键路径要用到）。
    public var windowForTesting: NSPanel { panel }
    public var titleFieldForTesting: NSTextField { field }

    /// 测试用：不把面板放上屏幕，直接进入编辑态（避免单测抢走用户的键盘焦点）。
    func beginEditingOffscreenForTesting() {
        if case .show(let draft) = state.requestShow(at: 0) { present(draft) }
        _ = state.didFocusInput(at: 0)
    }

    /// 测试用：再次唤起（填入草稿），但不上屏。
    func showOffscreenForTesting() {
        autofillHint = nil
        if case .show(let draft) = state.requestShow(at: 0) { present(draft) }
        _ = state.didFocusInput(at: 0)
    }

    /// 测试用：面板开着时再按快捷键（保存并关闭），不上屏。
    func requestShowAgainOffscreenForTesting() {
        saveFromHotKey()
    }

    /// 测试用：自动填充的唤起，不上屏。
    func showOffscreenForTesting(prefill: QuickAddDraft, hint: String?) {
        autofillHint = hint
        if case .show(let draft) = state.requestShow(at: 0, prefill: prefill) { present(draft) }
        _ = state.didFocusInput(at: 0)
    }

    var autofillHintForTesting: String? { autofillHint }

    var phaseForTesting: QuickAddState.Phase { state.phase }
    var popupForTesting: PopupStack.Entry? { popup }
    var highlightedRangesForTesting: [NSRange] { highlighted }
    var rejectedRangesForTesting: [NSRange] { rejected }
}
#endif
