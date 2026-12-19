// 命令 ID → 动作：菜单、快捷键（CommandRouter）和底部工具栏都走这里（ui-design §7 规则 1、UI07）。
// 列表能做的交给 TaskListController.perform；排期、截止日、撤销、⇧⌘Y 直接对选中项发数据源命令；
// 导航、弹窗、设置交给窗口（AppWindowActions）。目录里每条已启用的命令都必须在这里有去处，
// 测试 `testEveryEnabledCatalogCommandIsHandled` 逐条检查。

import DaybookCommands
import DaybookCoreStore
import DaybookList
import DaybookStore
import AppKit
import Foundation

/// 窗口层动作：需要视图、弹窗或确认框的部分。
@MainActor
public protocol AppWindowActions: AnyObject {
    var currentView: ViewID { get }
    func show(_ view: ViewID)
    /// ⌃⌥⌘↑ / ⌃⌥⌘↓。
    func moveSidebarSelection(by delta: Int)
    func openQuickFind(typing: String?)
    func showShortcutHelp()
    func showSettings()
    func toggleToolbar()
    /// ⇧⌘M 以外的入口（工具栏的"移动"按钮）也走这里。
    func showMove(_ ids: [TaskID])
    /// 选日期（Jump Start 的 M1 简化版：今天/今晚/明天/某天/随时与日期选择器）。
    func pickWhen(for ids: [TaskID])
    func pickDeadline(for ids: [TaskID])
    /// 删除项目前显示影响数量（UX07）；返回 true 表示用户确认。
    func confirmDelete(items: Int, headings: Int) -> Bool
    /// 原归属不存在：让用户选新归属（UX08）；nil 表示取消。
    func chooseRestoreTarget(for ids: [TaskID]) -> RestoreTarget?
    /// 开始日晚于截止日（§2.2：提示冲突，两个值都保留）。
    func warnDateConflict(_ conflict: DateConflict, title: String)
    func report(_ error: Error)
    /// 新建项目、领域后进入标题编辑：M1 用一个输入框代替。
    func askTitle(prompt: String) -> String?
    /// RepeatPicker（⇧⌘R，§5.7）：设置或修改一项的重复。
    func pickRepeat(for id: TaskID)
    /// 停止重复前说明模板将转为普通项（§5.7）；返回 true 表示确认。
    func confirmStopRepeat() -> Bool
}

public extension AppWindowActions {
    func pickRepeat(for id: TaskID) {}
    func confirmStopRepeat() -> Bool { true }
}

@MainActor
public final class AppCommandHandler {
    public let store: CoreTaskStore
    public weak var window: AppWindowActions?
    public var list: () -> TaskListController?
    /// ⌘V 读取的剪贴板；测试换成私有剪贴板。
    public var pasteboard: NSPasteboard = .general
    /// 快速添加（全局面板）；应用启动后设置。
    public var showQuickAdd: (() -> Void)?

    public init(store: CoreTaskStore, window: AppWindowActions?, list: @escaping () -> TaskListController?) {
        self.store = store
        self.window = window
        self.list = list
    }

    /// 导航命令对应的系统视图（⌘1…⌘7）。
    static let navigation: [String: ViewID] = [
        "nav.inbox": .inbox, "nav.today": .today, "nav.upcoming": .upcoming, "nav.anytime": .anytime,
        "nav.someday": .someday, "nav.logbook": .logbook, "nav.trash": .trash,
    ]

    /// 直接对选中项发数据源命令的批量排期类命令。
    static let scheduling: Set<String> = [
        "when.today", "when.evening", "when.anytime", "when.someday",
        "when.next_day", "when.prev_day", "when.next_week", "when.prev_week",
        "deadline.next_day", "deadline.prev_day", "deadline.next_week", "deadline.prev_week", "deadline.clear",
    ]

    /// 没有键位、由别的入口触发的命令：菜单项也能用，行为同入口。
    static let indirect: Set<String> = ["todo.reorder", "when.set"]

    /// 这条命令有没有去处（不看当前能不能用）。
    public func handles(_ id: String) -> Bool {
        TaskListController.commandIDs.contains(id) || Self.navigation[id] != nil || Self.scheduling.contains(id)
            || Self.indirect.contains(id) || Self.direct.contains(id) || Self.repeating.contains(id)
    }

    /// 重复（C1）：⇧⌘R 和卡片、行菜单里的模板操作。
    static let repeating: Set<String> = [
        "repeat.set", "repeat.edit", "repeat.pause", "repeat.resume", "repeat.stop",
        "repeat.create_next", "repeat.skip", "repeat.complete_occurrence",
    ]

    static let direct: Set<String> = [
        "edit.undo", "edit.redo", "todo.log_completed", "todo.reopen", "todo.restore", "todo.duplicate",
        "project.create", "area.create", "heading.create", "heading.create_from_selection",
        "when.jump_start", "deadline.set", "nav.quick_find", "nav.reveal", "nav.enter", "nav.back",
        "nav.sidebar_prev", "nav.sidebar_next", "window.toggle_toolbar", "app.settings", "help.shortcuts",
        "edit.paste", "quick_add.show",
    ]

    /// 执行一条命令。
    public func perform(_ id: String) {
        do {
            try run(id)
        } catch {
            window?.report(error)
        }
    }

    private var selection: [TaskID] { list()?.selection ?? [] }

    private func run(_ id: String) throws {
        if let view = Self.navigation[id] {
            window?.show(view)
            return
        }
        if Self.scheduling.contains(id) {
            try schedule(id, selection)
            return
        }
        if Self.repeating.contains(id) {
            try repeating(id, selection)
            return
        }
        switch id {
        case "todo.delete":
            try delete(selection)
        case _ where TaskListController.commandIDs.contains(id):
            if id == "todo.move" {
                let ids = selection
                if !ids.isEmpty { window?.showMove(ids) }
            } else {
                list()?.perform(commandID: id)
            }
        case "edit.undo": try store.undo()
        case "edit.redo": try store.redo()
        case "todo.log_completed": try store.archiveCompleted()
        case "todo.reopen": try store.setStatus(selection, .open)
        case "todo.restore": try restore(selection)
        case "todo.duplicate":
            // M1：复制标题和备注，放在原行下面；清单和标签随 M2。
            for row in try selection.map(store.task) {
                let view = window?.currentView ?? .inbox
                _ = try store.create(title: row.title, notes: row.notes, in: view.allowsCreate ? view : .inbox, after: row.id)
            }
        case "project.create":
            guard let title = window?.askTitle(prompt: "project.create") else { return }
            let area: String? = if case .area(let a) = window?.currentView { a } else { nil }
            window?.show(.project(try store.createProject(title, area: area)))
        case "area.create":
            guard let title = window?.askTitle(prompt: "area.create") else { return }
            window?.show(.area(try store.createArea(title)))
        case "heading.create":
            guard case .project(let p) = window?.currentView, let title = window?.askTitle(prompt: "heading.create") else { return }
            try store.createHeading(title, in: p)
        case "heading.create_from_selection":
            guard case .project(let p) = window?.currentView, !selection.isEmpty,
                  let title = window?.askTitle(prompt: "heading.create") else { return }
            let ids = selection
            let heading = try store.createHeading(title, in: p)
            try store.move(ids, toHeading: heading)
        case "when.jump_start", "when.set":
            if !selection.isEmpty { window?.pickWhen(for: selection) }
        case "deadline.set":
            if !selection.isEmpty { window?.pickDeadline(for: selection) }
        case "todo.reorder":
            break // 只由拖放触发（B2 §5），键盘用 todo.move_up/down
        case "nav.quick_find": window?.openQuickFind(typing: nil)
        case "nav.reveal":
            // ⌘L：在所属列表中显示选中的任务。
            guard let first = selection.first else { return }
            let row = try store.task(first)
            let home: ViewID = switch row.container {
            case .project(let p): .project(p)
            case .area(let a): .area(a)
            case .none: row.when == .inbox ? .inbox : (row.isInToday ? .today : .anytime)
            }
            window?.show(home)
            list()?.selectIDs([first])
        case "nav.enter":
            // 选中行是项目时进入项目（⌘→；Return 在项目行上同样进入，见 B4 §3 第 2 条）。
            guard let first = selection.first, (try? store.task(first))?.isProject == true else { return }
            window?.show(.project(first))
        case "nav.back":
            if case .project = window?.currentView { window?.show(.anytime) }
        case "nav.sidebar_prev": window?.moveSidebarSelection(by: -1)
        case "nav.sidebar_next": window?.moveSidebarSelection(by: 1)
        case "window.toggle_toolbar": window?.toggleToolbar()
        case "app.settings": window?.showSettings()
        case "help.shortcuts": window?.showShortcutHelp()
        case "edit.paste": try paste()
        case "quick_add.show": showQuickAdd?()
        default:
            break
        }
    }

    private func schedule(_ id: String, _ ids: [TaskID]) throws {
        guard !ids.isEmpty else { return }
        let today = store.today
        switch id {
        case "when.today": try store.setWhen(ids, .on(today, evening: false))
        case "when.evening": try store.setWhen(ids, .on(today, evening: true))
        case "when.anytime": try store.setWhen(ids, .anytime)
        case "when.someday": try store.setWhen(ids, .someday)
        case "when.next_day": try store.shiftWhen(ids, days: 1)
        case "when.prev_day": try store.shiftWhen(ids, days: -1)
        case "when.next_week": try store.shiftWhen(ids, days: 7)
        case "when.prev_week": try store.shiftWhen(ids, days: -7)
        case "deadline.next_day": try store.shiftDeadline(ids, days: 1)
        case "deadline.prev_day": try store.shiftDeadline(ids, days: -1)
        case "deadline.next_week": try store.shiftDeadline(ids, days: 7)
        case "deadline.prev_week": try store.shiftDeadline(ids, days: -7)
        case "deadline.clear": try store.setDeadline(ids, nil)
        default: break
        }
        warnConflicts(ids)
    }

    /// 重复命令。暂停、恢复、停止可以批量；其余只作用于第一项（§2.4：不批量改规则）。
    /// 选中的预测行（`模板ID@期次`）按它的模板和期次处理。
    private func repeating(_ id: String, _ ids: [TaskID]) throws {
        guard let first = ids.first else { return }
        let rows = try ids.map(row)
        let targets = rows.map { $0.repeatBadge?.templateID ?? $0.id }
        switch id {
        case "repeat.set", "repeat.edit":
            window?.pickRepeat(for: targets[0])
        case "repeat.pause": try store.pauseRepeat(targets)
        case "repeat.resume": try store.resumeRepeat(targets)
        case "repeat.stop":
            guard window?.confirmStopRepeat() ?? true else { return }
            try store.stopRepeat(targets)
        case "repeat.create_next": try store.createNextOccurrence(targets[0])
        case "repeat.skip", "repeat.complete_occurrence":
            guard let day = rows[0].repeatBadge?.occurrence else { return }
            if id == "repeat.skip" {
                try store.skipOccurrence(targets[0], on: day)
            } else {
                _ = try store.completeOccurrence(targets[0], on: day)
            }
        default: _ = first
        }
    }

    /// 选中行的当前值；预测行没有对应的任务，从列表结果里取。
    private func row(_ id: TaskID) throws -> TaskRow {
        if let (template, day) = CoreTaskStore.forecastKey(id) {
            var row = try store.task(template)
            row.repeatBadge = .forecast(templateID: template, occurrence: day)
            return row
        }
        return try store.task(id)
    }

    /// 排期或截止日改完后，开始日晚于截止日的逐个提示（B2 §8 第 2 条）。
    public func warnConflicts(_ ids: [TaskID]) {
        for id in ids {
            guard let row = try? store.task(id), let conflict = row.dateConflict else { continue }
            window?.warnDateConflict(conflict, title: row.title)
        }
    }

    /// ⌘V（T26 前半句）：剪贴板文字每行一个任务，归属当前列表，放在选中行下面；一个撤销组。
    /// 粘贴出来的行被选中，⌘Z 一次全部撤回。
    private func paste() throws {
        guard let text = pasteboard.string(forType: .string), let view = window?.currentView, view.allowsCreate else { return }
        let ids = try store.paste(text, in: view, after: selection.last)
        if !ids.isEmpty { list()?.selectIDs(Set(ids)) }
    }

    /// 删除：含项目时先说明影响数量，取消不写入（UX07）。
    private func delete(_ ids: [TaskID]) throws {
        guard !ids.isEmpty else { return }
        if try ids.contains(where: { try store.task($0).isProject }) {
            let preview = try store.deletePreview(ids)
            guard window?.confirmDelete(items: preview.items, headings: preview.headings) == true else { return }
        }
        list()?.perform(commandID: "todo.delete")
    }

    /// 放回原处；原归属不存在时让用户选（UX08），取消就什么都不做。
    private func restore(_ ids: [TaskID]) throws {
        guard !ids.isEmpty else { return }
        do {
            try store.restore(ids, to: nil)
        } catch let error as StoreError where error.code == "restore_target_missing" {
            guard let target = window?.chooseRestoreTarget(for: ids) else { return }
            try store.restore(ids, to: target)
        }
    }
}
