// NSTableView 列表：原生拖拽排序、多选、键盘导航、行内展开（行高动画）。
// 规则都在 TaskListModel 里，这里只负责把模型画出来、把用户操作翻译成模型调用。

import AppKit
import SwiftUI

/// 拖拽时放进剪贴板的自定义类型（design.md §4.10）。
public extension NSPasteboard.PasteboardType {
    static let daybookIDs = NSPasteboard.PasteboardType("app.daybook.ids")
}

/// 在 SwiftUI 里使用的任务列表。
public struct TaskListView: NSViewControllerRepresentable {
    @Binding var model: TaskListModel
    var onMove: (MoveResult) -> Void

    public init(model: Binding<TaskListModel>, onMove: @escaping (MoveResult) -> Void = { _ in }) {
        _model = model
        self.onMove = onMove
    }

    public func makeNSViewController(context: Context) -> TaskListController {
        TaskListController(model: model, onModelChange: { model = $0 }, onMove: onMove)
    }

    public func updateNSViewController(_ controller: TaskListController, context: Context) {
        controller.apply(model)
    }
}

@MainActor
public final class TaskListController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private var model: TaskListModel
    private let onModelChange: (TaskListModel) -> Void
    private let onMove: (MoveResult) -> Void
    private let table = NSTableView()

    init(model: TaskListModel, onModelChange: @escaping (TaskListModel) -> Void, onMove: @escaping (MoveResult) -> Void) {
        self.model = model
        self.onModelChange = onModelChange
        self.onMove = onMove
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        let column = NSTableColumn(identifier: .init("task"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .inset
        table.allowsMultipleSelection = true
        table.usesAutomaticRowHeights = false
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([.daybookIDs])
        table.draggingDestinationFeedbackStyle = .gap
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.doubleAction = #selector(toggleExpanded)
        table.target = self

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        view = scroll
    }

    func apply(_ newModel: TaskListModel) {
        guard newModel.rows != model.rows || newModel.expandedID != model.expandedID else { return }
        model = newModel
        table.reloadData()
    }

    // MARK: 数据

    public func numberOfRows(in tableView: NSTableView) -> Int { model.rows.count }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        model.height(ofRowAt: row)
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("TaskRow")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? TaskRowView) ?? TaskRowView(identifier: id)
        let item = model.rows[row]
        cell.configure(title: item.title, expanded: item.id == model.expandedID)
        return cell
    }

    // MARK: 展开

    /// 双击或回车展开；再次触发或展开别的行时收起（ui-design.md §5.2）。
    @objc func toggleExpanded() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard row >= 0 else { return }
        let id = model.rows[row].id
        let previous = model.expandedID.flatMap { old in model.rows.firstIndex { $0.id == old } }
        if model.expandedID == id { model.collapse() } else { model.expand(id) }

        var changed = IndexSet(integer: row)
        if let previous { changed.insert(previous) }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            table.noteHeightOfRows(withIndexesChanged: changed)
        }
        table.reloadData(forRowIndexes: changed, columnIndexes: [0])
        onModelChange(model)
    }

    public override func keyDown(with event: NSEvent) {
        // Return 展开，Esc 收起；其余交给 NSTableView（方向键、⇧ 扩展选择、⌘A）
        switch event.keyCode {
        case 36, 76: toggleExpanded()
        case 53 where model.expandedID != nil: toggleExpanded()
        default: super.keyDown(with: event)
        }
    }

    // MARK: 拖拽排序

    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(model.rows[row].id, forType: .daybookIDs)
        return item
    }

    public func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                          proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        // 只允许插在行与行之间，不允许"放到某一行上"
        if op == .on { tableView.setDropRow(row, dropOperation: .above) }
        return .move
    }

    public func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                          dropOperation: NSTableView.DropOperation) -> Bool {
        let ids = (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: .daybookIDs) }
        guard !ids.isEmpty else { return false }
        let result = model.move(ids: ids, toIndex: row)
        tableView.reloadData()
        // 移动后保持选中这批行，焦点不丢（ui-design.md §9 第 3 条）
        let selected = IndexSet(result.ids.compactMap { id in model.rows.firstIndex { $0.id == id } })
        tableView.selectRowIndexes(selected, byExtendingSelection: false)
        onModelChange(model)
        onMove(result)
        return true
    }
}

/// 一行：标题 + 展开时的占位卡片。A1 只验证尺寸和动画，卡片内容在 B3 实现。
final class TaskRowView: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let card = NSTextField(labelWithString: "备注、清单、日期芯片（B3 实现）")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        title.lineBreakMode = .byTruncatingTail
        card.textColor = .secondaryLabelColor
        for view in [title, card] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            card.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            card.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
        ])
        textField = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(title text: String, expanded: Bool) {
        title.stringValue = text
        card.isHidden = !expanded
        setAccessibilityLabel(text)
        setAccessibilityExpanded(expanded)
    }
}
