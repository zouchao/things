// N4：分组标题原地起名、改名（Things：⇧⌘N 新建的分组标题就在列表里，占位「New Heading」，直接打字）。
// - 新建：模型里放一行占位的分组标题（TaskListModel.insertPendingHeading），在这一行里输入；回车才经
//   createHeadingAt 写进库（一次撤销），空名字回车或 Esc 去掉这一行，什么都不写。
// - 改名：双击分组标题、··· 的「重命名」，在那一行里改；空名字、Esc 保留原名。

import AppKit
import ErrandStore

/// 正在编辑的分组标题：`new` 是还没入库的那一行，`rename` 是已有分组（带原名）。
enum HeadingEditing: Equatable {
    case new
    case rename(id: String, original: String)

    var rowHeadingID: String {
        switch self {
        case .new: TaskListModel.pendingHeadingID
        case .rename(let id, _): id
        }
    }
}

extension TaskListController: NSTextFieldDelegate {
    /// ⇧⌘N：在选中的最后一项下面（没有选中时在最后）新建；`withSelection`（⌥⇧⌘N）：选中的任务放进新分组。
    public func beginNewHeading(withSelection: Bool = false) {
        guard case .project = currentView, store is HeadingCreating else { return }
        let selection = self.selection
        if withSelection, selection.isEmpty { return }
        finishHeadingEditing(commit: true)
        updateModel { $0.insertPendingHeading(anchor: selection.last, selection: withSelection ? selection : nil) }
        headingEditing = .new
        restoreHeadingEditor(selectAll: true)
    }

    /// 双击分组标题、··· 的「重命名」：在那一行里改名，全选原名。
    public func beginRenamingHeading(_ id: String) {
        guard id != TaskListModel.pendingHeadingID,
              let row = modelForTesting.rows.first(where: { $0.headingID == id }) else { return }
        finishHeadingEditing(commit: true)
        headingEditing = .rename(id: id, original: row.title)
        restoreHeadingEditor(selectAll: true)
    }

    /// 把输入框放回正在编辑的那一行（开始编辑时，以及重载重建单元格之后）。
    /// `text`：重载前输入框里的字（重建的单元格只有库里的名字）。
    func restoreHeadingEditor(selectAll: Bool = false, text: String? = nil) {
        guard let editing = headingEditing, let (cell, _) = headingCell(editing.rowHeadingID) else { return }
        cell.beginEditing(placeholder: L10n["heading.new_placeholder"], delegate: self)
        tableForTesting.scrollRowToVisible(tableForTesting.row(for: cell))
        guard cell.label.currentEditor() == nil else { return }
        view.window?.makeFirstResponder(cell.label)
        // 字段编辑器默认画白底：去掉，看起来就是那一行的标题。
        (cell.label.currentEditor() as? NSTextView)?.drawsBackground = false
        if let text { cell.label.stringValue = text }
        if selectAll { cell.label.currentEditor()?.selectAll(nil) }
    }

    private func headingCell(_ id: String) -> (HeadingHeaderView, Int)? {
        guard let row = modelForTesting.rows.firstIndex(where: { $0.headingID == id }),
              let cell = tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? HeadingHeaderView
        else { return nil }
        return (cell, row)
    }

    /// 回车、离开：提交；Esc：放弃。新建时空名字等于放弃；改名时空名字保留原名。
    func finishHeadingEditing(commit: Bool) {
        guard let editing = headingEditing else { return }
        headingEditing = nil
        let cell = headingCell(editing.rowHeadingID)?.0
        let title = (cell?.label.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let cell {
            if cell.label.currentEditor() != nil { view.window?.makeFirstResponder(tableForTesting) }
            cell.endEditing()
        }
        switch editing {
        case .new:
            let pending = modelForTesting.pendingHeading
            updateModel { $0.removePendingHeading(); return nil }
            guard commit, !title.isEmpty, let pending, case .project(let project) = currentView,
                  let creator = store as? HeadingCreating else { return }
            do {
                try creator.createHeading(title, in: project, before: pending.before, moving: pending.moving)
            } catch {
                onError?(error)
            }
            refresh()
        case .rename(let id, let original):
            cell?.label.stringValue = original
            guard commit, !title.isEmpty, title != original, let organizer = store as? ListOrganizing else { return }
            do { try organizer.renameHeading(id, to: title) } catch { onError?(error) }
            refresh()
        }
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        // 重载重建单元格时输入框也会失去焦点：那不是离开，refresh 之后会还原。
        guard headingEditing != nil, !reloadingCard,
              (obj.object as? NSTextField)?.delegate === self else { return }
        finishHeadingEditing(commit: true)
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard headingEditing != nil, !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            finishHeadingEditing(commit: true)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            finishHeadingEditing(commit: false)
            return true
        default:
            return false
        }
    }

    var headingEditorForTesting: NSTextField? {
        guard let editing = headingEditing, let cell = headingCell(editing.rowHeadingID)?.0,
              cell.label.currentEditor() != nil else { return nil }
        return cell.label
    }

    /// 测试：双击第 `row` 行。
    func doubleClick(row: Int) {
        guard modelForTesting.rows.indices.contains(row) else { return }
        if let heading = modelForTesting.rows[row].headingID { beginRenamingHeading(heading) }
    }
}
