// 备注编辑器（J2、T30）：卡片里的备注和项目标题下面的项目备注共用。Things 的「Writing Notes」：
// - 边写边渲染 Markdown，语法字符留着；存的仍是 `string`（纯文本）。
// - Return 续列表（空的一项结束），列表符号前按 Space 或 ⌘] 缩进、⌘[ 退回。
// - Markdown 快捷键（⌘B、⌃⌘1…、⌘K 勾任务）：备注有焦点时归它（TextShortcutHandling），其余时候照旧是列表命令。
// - 代码里关掉智能引号、破折号；在文本中查找（⇧⌘F）只查这一条（NSTextFinder 的查找栏）。
// - 输入法组字时不渲染、不改字（组字的那段保持输入法的样式），上屏后再渲染。

import AppKit
import ErrandCommands

public class MarkdownNotesView: NSTextView, TextShortcutHandling {
    public var onCommandReturn: (() -> Void)?
    /// 粘贴带列表符号的多行文本时转为清单项（ui-design §5.19），返回 true 表示已处理。代码块里不转。
    public var onPaste: ((String) -> Bool)?
    /// 粘贴读的剪贴板（测试换成私有的）。
    public var pasteboard = NSPasteboard.general
    /// 空的时候显示的灰色提示（Things 的「Notes」）。
    public var placeholderText = "" { didSet { needsDisplay = true } }
    /// 渲染的基础字体和颜色。
    public var markdownStyle = MarkdownStyle(font: Theme.Font.meta, color: Theme.fg2) { didSet { restyle() } }

    /// 用户在右键菜单「替换」里自己选的智能引号、破折号：离开代码时还原成它。
    private var userQuotes = false
    private var userDashes = false
    private var inCode = false

    public override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        setUp()
    }

    public convenience init() {
        self.init(frame: .zero)
    }

    public override init(frame frameRect: NSRect) {
        let storage = NSTextStorage()
        let layout = MarkdownLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: frameRect.width, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        ownedStorage = storage
        super.init(frame: frameRect, textContainer: container)
        // 和 init(frame:) 自己建的一样能长高（这个初始化方法把最大尺寸定成初始框）
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        setUp()
    }

    /// TextKit 1 的一套，排版器换成画整块代码底的 MarkdownLayoutManager（K1）。自己建的文本视图不持有
    /// 文字存储（存储持有排版器、排版器持有容器），所以这里留着它。
    private var ownedStorage: NSTextStorage?

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func setUp() {
        isRichText = false
        allowsUndo = true
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        isAutomaticLinkDetectionEnabled = false // 链接由渲染统一识别（[文字](网址) 和裸网址）
        linkTextAttributes = [.foregroundColor: Theme.accent, .cursor: NSCursor.pointingHand]
        userQuotes = isAutomaticQuoteSubstitutionEnabled
        userDashes = isAutomaticDashSubstitutionEnabled
    }

    /// 是不是 Markdown 备注（菜单和快捷键只在它身上可用）。
    public static func isMarkdownTarget(_ responder: NSResponder?) -> Bool { responder is MarkdownNotesView }

    /// 换掉全部文字（来自数据源），并渲染。
    public func setMarkdown(_ text: String) {
        guard string != text else { return }
        string = text
        restyle()
    }

    /// 按现在的文字重新设属性。组字时不动。
    public func restyle() {
        guard let storage = textStorage, !hasMarkedText() else { return }
        let selection = selectedRanges
        MarkdownStyler.apply(to: storage, style: markdownStyle)
        typingAttributes = markdownStyle.base
        selectedRanges = selection
        updateSubstitutions()
    }

    // MARK: 画占位文字

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholderText.isEmpty else { return }
        let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0),
                             y: textContainerInset.height)
        (placeholderText as NSString).draw(at: origin, withAttributes: [
            .font: markdownStyle.font, .foregroundColor: Theme.textPlaceholder,
        ])
    }

    public override func didChangeText() {
        restyle()
        super.didChangeText()
        needsDisplay = true
    }

    // MARK: 编辑

    /// 应用一次编辑：经 shouldChangeText，撤销是一步。
    @discardableResult
    func perform(_ edit: MarkdownEdit?) -> Bool {
        guard let edit, !hasMarkedText(), shouldChangeText(in: edit.range, replacementString: edit.replacement) else {
            return false
        }
        textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
        setSelectedRange(edit.selection)
        didChangeText()
        undoManager?.setActionName("Markdown")
        return true
    }

    public func perform(_ action: MarkdownAction) -> Bool {
        perform(MarkdownEditing.apply(action, to: string, selection: selectedRange()))
    }

    public func performTextShortcut(_ chord: KeyChord) -> Bool {
        guard isEditable, !hasMarkedText() else { return false }
        if let action = MarkdownAction(chord: chord) {
            // 没有可改的（比如顶格时 ⌘[）也吞掉这个键：备注里它不是列表命令
            _ = perform(action)
            return true
        }
        if let find = TextFindAction(chord: chord) {
            let item = NSMenuItem()
            item.tag = find.finderAction.rawValue
            performTextFinderAction(item)
            return true
        }
        return false
    }

    @objc func markdownMenuAction(_ sender: NSMenuItem) {
        guard let id = sender.identifier?.rawValue, id.hasPrefix("markdown."),
              let action = MarkdownAction(id: String(id.dropFirst("markdown.".count))) else { return }
        _ = perform(action)
    }

    public override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == CommandMenuBuilder.markdownMenuAction { return isEditable }
        return super.validateMenuItem(item)
    }

    public override func insertNewline(_ sender: Any?) {
        if perform(MarkdownEditing.newline(string, selection: selectedRange())) { return }
        super.insertNewline(sender)
    }

    public override func insertText(_ string: Any, replacementRange: NSRange) {
        if (string as? String) == " ", !hasMarkedText(), replacementRange.location == NSNotFound || replacementRange.length == 0,
           perform(MarkdownEditing.space(self.string, selection: selectedRange())) {
            return
        }
        super.insertText(string, replacementRange: replacementRange)
    }

    /// 代码里粘贴的是代码：不转清单项，引号、破折号原样（Things）。备注是纯文本：插入剪贴板的文字，撤销是一步。
    public override func paste(_ sender: Any?) {
        guard let text = pasteboard.string(forType: .string) else { return }
        if !MarkdownStyler.isInCode(string, at: selectedRange().location), onPaste?(text) == true { return }
        let range = selectedRange()
        guard shouldChangeText(in: range, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: range, with: text)
        setSelectedRange(NSRange(location: range.location + (text as NSString).length, length: 0))
        didChangeText()
    }

    public override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.keyCode == 36 || event.keyCode == 76, !hasMarkedText() {
            onCommandReturn?()
            return
        }
        super.keyDown(with: event)
    }

    // MARK: 代码里关掉智能标点

    public override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting flag: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: flag)
        updateSubstitutions()
    }

    /// 选区变了：光标进了代码就关掉智能引号、破折号，出来再按用户的选择打开。
    func didChangeSelection() { updateSubstitutions() }

    public override func toggleAutomaticQuoteSubstitution(_ sender: Any?) {
        super.toggleAutomaticQuoteSubstitution(sender)
        if !inCode { userQuotes = isAutomaticQuoteSubstitutionEnabled }
    }

    public override func toggleAutomaticDashSubstitution(_ sender: Any?) {
        super.toggleAutomaticDashSubstitution(sender)
        if !inCode { userDashes = isAutomaticDashSubstitutionEnabled }
    }

    private func updateSubstitutions() {
        let code = MarkdownStyler.isInCode(string, at: selectedRange().location)
        if code, !inCode {
            userQuotes = isAutomaticQuoteSubstitutionEnabled
            userDashes = isAutomaticDashSubstitutionEnabled
        }
        inCode = code
        super.isAutomaticQuoteSubstitutionEnabled = code ? false : userQuotes
        super.isAutomaticDashSubstitutionEnabled = code ? false : userDashes
    }

    public override var isAutomaticQuoteSubstitutionEnabled: Bool {
        get { super.isAutomaticQuoteSubstitutionEnabled }
        set {
            if !inCode { userQuotes = newValue }
            super.isAutomaticQuoteSubstitutionEnabled = newValue
        }
    }

    public override var isAutomaticDashSubstitutionEnabled: Bool {
        get { super.isAutomaticDashSubstitutionEnabled }
        set {
            if !inCode { userDashes = newValue }
            super.isAutomaticDashSubstitutionEnabled = newValue
        }
    }

    // MARK: 右键菜单

    /// 系统的右键菜单（拼写和语法、替换…）前面加上 Markdown 子菜单（Things）。
    public override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let item = CommandMenuBuilder.markdownMenu(localizer: L10n.current, target: self)
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    /// 同样的文字按渲染后的样子排版要多高（宽 `width`）。卡片的行高、项目备注框的高度都用它。
    public static func height(of text: String, width: CGFloat, style: MarkdownStyle) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return 0 }
        let storage = NSTextStorage(attributedString: MarkdownStyler.attributed(text, style: style))
        let layout = MarkdownLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        var used = layout.usedRect(for: container).height
        // 末尾是空行时，NSTextView 还会多排一行给光标
        if text.hasSuffix("\n") { used = max(used, layout.extraLineFragmentRect.maxY) }
        // 最后一行下面的行距 TextKit 不算进去：补上，每一行都一样高，打第二行字时也正好长一行。
        return ceil(used + MarkdownStyle.lineSpacing)
    }
}
