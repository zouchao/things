// 快速查找面板（ui-design §5.13、UI 的 B4 §6 第 3 条）：⌘F、工具栏放大镜或在列表里直接打字打开。
// 规则（分组、请求序号、组字）都在 B4 的 QuickFindModel / QuickFindController，这里只画和转交按键。

import AppKit
import ErrandCommands
import ErrandList
import ErrandQuickFind

@MainActor
public final class QuickFindPanelController: NSViewController, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate,
    AnchoredPanelContent {
    public let controller: QuickFindController
    private let localizer: Localizer
    private let field = QuickFindField()
    private let table = NSTableView()
    private var refresh: Timer?
    /// 关闭时（Esc、跳转、点到外面）通知窗口。
    public var onClose: (() -> Void)?

    public init(controller: QuickFindController, localizer: Localizer) {
        self.controller = controller
        self.localizer = localizer
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// ⌘Return：在新窗口打开选中的结果（M2，Things）。组字时交给输入法。
    func commandReturn() -> Bool {
        let composing = (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        guard controller.returnPressed(composing: composing, inNewWindow: true) else { return false }
        onClose?()
        return true
    }

    public override func loadView() {
        field.onCommandReturn = { [weak self] in self?.commandReturn() ?? false }
        field.placeholderString = localizer["quickfind.placeholder"]
        field.stringValue = controller.model.query
        field.delegate = self
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.setAccessibilityLabel(localizer["quickfind.placeholder"])
        let column = NSTableColumn(identifier: .init("item"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 24
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let stack = NSStackView(views: [field, scroll])
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        stack.spacing = 8
        view = stack
        view.frame = NSRect(x: 0, y: 0, width: 420, height: 360)
        preferredContentSize = view.frame.size
    }

    public func focusInitialResponder() {
        // Errand.app 里面板一成为 key，系统就把焦点给了输入框、全选了打的字（N34）：不再聚焦一次，只把光标放到末尾。
        if field.currentEditor() == nil { view.window?.makeFirstResponder(field) }
        guard let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
        editor.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        focusInitialResponder()
        reload()
        // 搜索结果异步到达：短周期轮询模型变化（结果表很小，开销可以忽略）。
        refresh = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    public override func viewWillDisappear() {
        super.viewWillDisappear()
        refresh?.invalidate()
        refresh = nil
    }

    private var rows: [Row] = []

    private enum Row: Equatable {
        case header(String)
        case item(Int, QuickFindModel.Item)
    }

    private func reload() {
        var next: [Row] = []
        var index = 0
        for section in controller.model.sections where !section.items.isEmpty {
            if section.kind != .continueSearch { next.append(.header(section.title)) }
            for item in section.items {
                next.append(.item(index, item))
                index += 1
            }
        }
        guard next != rows || selectedRow != table.selectedRow else { return }
        rows = next
        table.reloadData()
        if let row = selectedRow { table.selectRowIndexes([row], byExtendingSelection: false); table.scrollRowToVisible(row) }
    }

    private var selectedRow: Int? {
        rows.firstIndex { if case .item(let i, _) = $0 { i == controller.model.selectedIndex } else { false } }
    }

    // MARK: 输入

    public func controlTextDidChange(_ obj: Notification) {
        let composing = (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        controller.textDidChange(field.stringValue, composing: composing)
        reload()
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let composing = textView.hasMarkedText()
        switch selector {
        case #selector(NSResponder.moveUp(_:)) where !composing:
            controller.moveSelection(by: -1)
        case #selector(NSResponder.moveDown(_:)) where !composing:
            controller.moveSelection(by: 1)
        case #selector(NSResponder.insertNewline(_:)):
            guard controller.returnPressed(composing: composing) else { return false }
            onClose?()
        case #selector(NSResponder.cancelOperation(_:)) where !composing:
            controller.close()
            onClose?()
        default:
            return false
        }
        reload()
        return true
    }

    @objc private func clicked() {
        guard rows.indices.contains(table.clickedRow), case .item(let i, _) = rows[table.clickedRow] else { return }
        controller.moveSelection(by: i - controller.model.selectedIndex)
        let newWindow = NSApp.currentEvent?.modifierFlags.contains(.command) ?? false
        if controller.returnPressed(composing: false, inNewWindow: newWindow) { onClose?() }
    }

    // MARK: 表格

    public func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .item = rows[row] { return true }
        return false
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let label: NSTextField
        switch rows[row] {
        case .header(let title):
            label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
        case .item(_, let item):
            let text = item.shortcut.map { "\(item.title)    \($0)" } ?? item.title
            label = NSTextField(labelWithString: text)
            label.lineBreakMode = .byTruncatingTail
            if let icon = Self.icon(for: item.destination) {
                let view = ListIconView(size: ListIcon.sidebarSize, place: .content)
                view.icon = icon
                return Self.row(view, label)
            }
            // 设置：灰色的齿轮（Things 的 Quick Find）。
            if item.destination == .quickJump(.settings) {
                let gear = NSImageView(image: NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: nil) ?? NSImage())
                gear.contentTintColor = Theme.fg2
                gear.widthAnchor.constraint(equalToConstant: ListIcon.sidebarSize).isActive = true
                return Self.row(gear, label)
            }
        }
        return label
    }

    /// 列表、领域、项目的结果带上彩色图标（I1）；平时不在侧边栏里的列表、某一天也是（N34，Things 一样）；标签、任务没有。
    static func icon(for destination: QuickFindDestination) -> ListIcon? {
        switch destination {
        case .list(let kind): ListIcon(kind)
        case .quickJump(let jump): ListIcon(rawValue: jump.rawValue)
        case .day: .day
        case .area: .area
        case .project: .project
        default: nil
        }
    }

    private static func row(_ icon: NSImageView, _ label: NSTextField) -> NSView {
        let row = NSStackView(views: [icon, label])
        row.orientation = .horizontal
        row.spacing = 6
        return row
    }

    var tableForTesting: NSTableView { table }
    var fieldForTesting: NSTextField { field }
}

/// 查找框：⌘Return 不是换行，字段编辑器收不到，在按键等价的阶段截住它。
final class QuickFindField: NSTextField {
    var onCommandReturn: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           currentEditor() != nil, onCommandReturn?() == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
