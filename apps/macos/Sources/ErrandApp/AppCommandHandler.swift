// 命令 ID → 动作：菜单、快捷键（CommandRouter）和底部工具栏都走这里（ui-design §7 规则 1、UI07）。
// 列表能做的交给 TaskListController.perform；排期、截止日、撤销、⇧⌘Y 直接对选中项发数据源命令；
// 导航、弹窗、设置交给窗口（AppWindowActions）。目录里每条已启用的命令都必须在这里有去处，
// 测试 `testEveryEnabledCatalogCommandIsHandled` 逐条检查。

import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandSidebar
import ErrandStore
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
    /// ⇧⌘A（K2）：Jump Start 停在「添加提醒」那一步，打时间设日期 + 提醒（Things 没有单独的提醒对话框）。
    func pickWhen(for ids: [TaskID], reminder: Bool)
    /// 删除项目前显示影响数量（UX07）；返回 true 表示用户确认。
    func confirmDelete(items: Int, headings: Int) -> Bool
    /// 原归属不存在：让用户选新归属（UX08）；nil 表示取消。
    func chooseRestoreTarget(for ids: [TaskID]) -> RestoreTarget?
    /// 开始日晚于截止日（§2.2：提示冲突，两个值都保留）。
    func warnDateConflict(_ conflict: DateConflict, title: String)
    func report(_ error: Error)
    /// 新建项目、领域（N4，不弹窗）：侧边栏在它的位置放一行，在那一行里起名；回车才建，空名字、Esc 什么都不留。
    func beginNewList(_ draft: SidebarModel.Draft)
    /// RepeatPicker（⇧⌘R，§5.7）：设置或修改一项的重复。
    func pickRepeat(for id: TaskID)
    /// 停止重复前说明模板将转为普通项（§5.7）；返回 true 表示确认。
    func confirmStopRepeat() -> Bool
    /// 固定日程的重复任务挪到日程里没有的日子（N27）：仅此一次还是更新规则；nil 是取消。
    func confirmReschedule(_ question: RescheduleQuestion) -> RescheduleAnswer?
    /// 文件 › 新建重复任务（I4）：新建一项并打开重复对话框。
    func newRepeatingToDo()
    /// 领域的重命名（光标放进标题）、删除（先确认），L2。
    func renameArea(_ id: String)
    func deleteArea(_ id: String)

    // MARK: C3

    /// 关闭仍有未关闭子项的项目（requirements §2.3 末尾）：外层 nil 表示「取消操作」，什么都不改。
    func confirmClose(remaining: Int) -> RemainingChoice??
    /// 清空垃圾箱前确认；返回 true 表示永久删除。
    func confirmEmptyTrash(items: Int, headings: Int) -> Bool
    /// ⌘/：Slim Mode（ui-design §5.17）。
    func toggleSidebar()
    /// ⇧⌘O：导航弹窗。
    func openNavigation()
    /// ⇧⌘T：编辑选中项的标签（UX09 的混合态在弹窗里）。
    func editTags(for ids: [TaskID])
    /// ⌃⌘T：标签窗口。
    func showTagsWindow()
    /// 继续搜索的结果页（T20）。
    func showSearchResults(_ query: String)
    /// 再开一个窗口显示这个列表（M2：⌃⌘N 是今天，⌘↩ 是选中的项目）。
    func openInNewWindow(_ view: ViewID)
    /// 显示简介（N26）：一项的创建、修改、完成时间。
    func showInfo(for id: TaskID)
    /// ⌘P（N35）：打印窗口，印当前的列表或打开着的搜索结果页。
    func showPrint()
}

public extension AppWindowActions {
    func pickRepeat(for id: TaskID) {}
    func pickWhen(for ids: [TaskID], reminder: Bool) { pickWhen(for: ids) }
    func confirmStopRepeat() -> Bool { true }
    func confirmReschedule(_ question: RescheduleQuestion) -> RescheduleAnswer? { .exception }
    func newRepeatingToDo() {}
    func renameArea(_ id: String) {}
    func deleteArea(_ id: String) {}
    func beginNewList(_ draft: SidebarModel.Draft) {}
    func confirmClose(remaining: Int) -> RemainingChoice?? { .some(nil) }
    func confirmEmptyTrash(items: Int, headings: Int) -> Bool { false }
    func toggleSidebar() {}
    func openNavigation() {}
    func editTags(for ids: [TaskID]) {}
    func showTagsWindow() {}
    func showSearchResults(_ query: String) {}
    func openInNewWindow(_ view: ViewID) {}
    func showInfo(for id: TaskID) {}
    func showPrint() {}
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
    /// ⌃⌥Space 的菜单入口：快速添加并自动填充（C5）。
    public var showAutofill: (() -> Void)?

    public init(store: CoreTaskStore, window: AppWindowActions?, list: @escaping () -> TaskListController?) {
        self.store = store
        self.window = window
        self.list = list
    }

    /// 导航命令对应的列表：系统视图（⌘1…⌘7）和平时不在侧边栏里的那几个（N29，显示 › 前往）。
    static let navigation: [String: ViewID] = [
        "nav.inbox": .inbox, "nav.today": .today, "nav.upcoming": .upcoming, "nav.anytime": .anytime,
        "nav.someday": .someday, "nav.logbook": .logbook, "nav.trash": .trash,
        "nav.tomorrow": .tomorrow, "nav.deadlines": .deadlines, "nav.repeating": .repeating,
        "nav.all_projects": .allProjects, "nav.logged_projects": .loggedProjects, "nav.notes": .notes,
    ]

    /// 「前往」里一项的图标（N34）：它打开的列表的图标，内容区的颜色（和标题、Quick Find 一样）。
    static func icon(for command: String) -> NSImage? {
        navigation[command].flatMap(ListIcon.init)?.image(size: ListIcon.sidebarSize, place: .content)
    }

    /// 直接对选中项发数据源命令的批量排期类命令。
    static let scheduling: Set<String> = [
        "when.today", "when.evening", "when.anytime", "when.someday",
        "when.next_day", "when.prev_day", "when.next_week", "when.prev_week",
        "deadline.next_day", "deadline.prev_day", "deadline.next_week", "deadline.prev_week", "deadline.clear",
    ]

    /// 没有键位、由别的入口触发的命令：菜单项也能用，行为同入口。
    /// 清单项的编辑在卡片里（复选框、输入框、拖动），分组标题的操作在标题的 ··· 菜单和拖动，
    /// 标签的增删改在标签窗口（C3）：菜单项打开对应的地方。
    static let indirect: Set<String> = [
        "todo.reorder", "when.set", "repeat.reschedule",
        "checklist.edit", "checklist.toggle", "checklist.delete", "checklist.reorder",
        "heading.reorder", "heading.rename", "heading.archive", "heading.restore", "heading.convert", "heading.move",
        "area.reorder", "project.reorder",
        "tag.create", "tag.rename", "tag.set_parent", "tag.set_shortcut", "tag.delete",
        // N43：入口在快捷指令里（Delete Items › Delete Immediately、Edit Items 的两个日期属性），
        // 应用自己没有对应的菜单项或键位（Things 也没有），所以按键分派到这里什么都不做。
        "todo.delete_forever", "todo.set_completion_date", "todo.set_creation_date",
    ]

    /// 这条命令有没有去处（不看当前能不能用）。
    public func handles(_ id: String) -> Bool {
        TaskListController.commandIDs.contains(id) || Self.navigation[id] != nil || Self.scheduling.contains(id)
            || Self.indirect.contains(id) || Self.direct.contains(id) || Self.repeating.contains(id)
    }

    /// 重复（C1）：⇧⌘R 和卡片、行菜单里的模板操作。
    static let repeating: Set<String> = [
        "repeat.set", "repeat.edit", "repeat.pause", "repeat.resume", "repeat.stop",
        "repeat.create_next", "repeat.skip", "repeat.complete_occurrence", "repeat.new_todo",
    ]

    static let direct: Set<String> = [
        "edit.undo", "edit.redo", "todo.log_completed", "todo.reopen", "todo.restore", "todo.duplicate",
        "trash.empty", "window.toggle_sidebar", "nav.popover", "view.toggle_later", "tags.edit", "tags.window",
        "tags.toggle", "tags.clear", "tags.filter", "tags.clear_filter", "checklist.add", "search.continue",
        "project.create", "area.create", "heading.create", "heading.create_from_selection",
        "area.rename", "area.delete", "project.duplicate",
        "when.jump_start", "deadline.set", "nav.quick_find", "nav.reveal", "nav.enter", "nav.back",
        "nav.sidebar_prev", "nav.sidebar_next", "window.toggle_toolbar", "app.settings", "help.shortcuts",
        "edit.paste", "quick_add.show", "reminder.set", "reminder.clear", "repeat.materialise",
        "edit.copy", "todo.move_copied_here", "quick_add.autofill", "todo.remove_from_project", "todo.convert",
        "todo.convert_to_note", "note.convert_to_todo",
        "window.new", "window.print", "nav.open_in_new_window", "todo.get_info", "edit.copy_link",
        "edit.copy_text", "edit.copy_json",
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
        case "edit.undo", "edit.redo":
            // 「已移出」「已转换」说的是上一步：撤销以后就不对了。
            list()?.dismissMovedOut()
            if id == "edit.undo" { try store.undo() } else { try store.redo() }
        case "todo.log_completed": try store.archiveCompleted()
        case "todo.reopen": try store.setStatus(selection, .open)
        case "todo.restore": try restore(selection)
        case "todo.duplicate":
            // ⌘D（L2，Things）：每项复制一份放在下面，带清单、备注、标签和日期，一个撤销组；副本被选中。
            let ids = selection.filter { CoreTaskStore.forecastKey($0) == nil }
            guard !ids.isEmpty, let first = try store.duplicate(ids) else { return }
            if ids.count == 1 { list()?.selectIDs([first]) }
        case "area.rename", "area.delete":
            // 领域标题的 ···、侧边栏领域的右键菜单（L2）：作用于当前打开的领域。
            guard case .area(let a) = window?.currentView else { return }
            if id == "area.rename" { window?.renameArea(a) } else { window?.deleteArea(a) }
        case "project.duplicate":
            // 项目 ··· 的「复制项目」（L2）：当前打开的项目，或选中的那个项目行。
            let target: String? = if case .project(let p) = window?.currentView { p }
                else { selection.first.flatMap { (try? store.task($0))?.isProject == true ? $0 : nil } }
            guard let target else { return }
            window?.show(.project(try store.duplicateProject(target)))
        case "project.create":
            // 放进当前的领域，或当前项目所在的领域（N4）；名字在侧边栏那一行里起。
            let area: String? = switch window?.currentView {
            case .area(let a): a
            case .project(let p): (try? store.task(p)).flatMap { if case .area(let a) = $0.container { a } else { nil } }
            default: nil
            }
            window?.beginNewList(.project(area: area))
        case "area.create":
            window?.beginNewList(.area)
        case "heading.create", "heading.create_from_selection":
            // 在列表里插入一行、原地起名（N4，Things 的 New Heading）：回车才建，⌥⇧⌘N 把选中的任务放进去。
            guard case .project = window?.currentView else { return }
            list()?.beginNewHeading(withSelection: id == "heading.create_from_selection")
        case "when.jump_start", "when.set":
            // 打开的那张卡片：在卡片里原地编辑（I3，Things）；收起的行、多选：在选中的行下面弹出。
            if list()?.editDateInOpenCard(.when) == true { break }
            if !selection.isEmpty { window?.pickWhen(for: selection) }
        case "deadline.set":
            if list()?.editDateInOpenCard(.deadline) == true { break }
            if !selection.isEmpty { window?.pickDeadline(for: selection) }
        case "reminder.set":
            // 预测行没有任务：提醒随规则（RepeatPicker），这里只对真实的项。
            // K2：打开的卡片在卡片里的日期输入框编辑，收起的行在行下面弹 Jump Start，都停在「添加提醒」那一步。
            let ids = selection.filter { CoreTaskStore.forecastKey($0) == nil }
            if ids == selection, list()?.editDateInOpenCard(.when, addingReminder: true) == true { break }
            if !ids.isEmpty { window?.pickWhen(for: ids, reminder: true) }
        case "reminder.clear":
            let ids = selection.filter { CoreTaskStore.forecastKey($0) == nil }
            if !ids.isEmpty { try store.clearReminder(ids) }
        case "repeat.materialise":
            break // 点击预测期次的通知时由 ReminderService 发出，作用于那一期，不作用于选中项
        case "repeat.reschedule":
            break // 改日期时在询问框里选「更新规则」（N27，`redate`）
        case "todo.reorder":
            break // 只由拖放触发（B2 §5），键盘用 todo.move_up/down
        case "checklist.edit", "checklist.toggle", "checklist.delete", "checklist.reorder":
            // 清单的操作在打开的卡片里：菜单项把焦点放到清单（没有打开的卡片时什么都不做）。
            list()?.addChecklistToOpenCard()
        case "todo.convert":
            // 行菜单和「项目」菜单的「转换为项目…」（N12，Things）：清单项变成里面的任务，然后打开这个项目。
            // 几个一起（N33）：没有哪一个该打开，留在原来的列表。
            let ids = selection
            if ids.count > 1 {
                try list()?.convert(ids) { try store.convertToProjects(ids) }
                break
            }
            guard let id = ids.first, CoreTaskStore.forecastKey(id) == nil else { return }
            let title = try store.task(id).title
            try store.convertToProjects([id])
            window?.show(.project(id))
            list()?.announce(L10n.format("announce.converted", title))
        case "todo.convert_to_note", "note.convert_to_todo":
            // N31（Things 的 Convert to Note）：同一行原地变，几个一起是一个撤销组。
            let ids = selection
            guard let first = ids.first else { return }
            let toNote = id == "todo.convert_to_note"
            let text = ids.count == 1
                ? L10n.format(toNote ? "announce.converted_to_note" : "announce.converted_to_todo", try store.task(first).title)
                : L10n.format(toNote ? "announce.converted_to_notes" : "announce.converted_to_todos", ids.count)
            try list()?.convertInPlace(ids, announcing: text) {
                if toNote { try store.convertToNote(ids) } else { try store.convertToTodo(ids) }
            }
        case "todo.remove_from_project":
            // 行的右键菜单「从项目中移除」（I2，Things）：移动菜单的「无项目」，计划日期不变。
            let ids = selection.filter { CoreTaskStore.forecastKey($0) == nil }
            if !ids.isEmpty { list()?.move(ids, toTarget: .noProject) }
        case "heading.reorder", "heading.rename", "heading.archive", "heading.restore", "heading.convert", "heading.move":
            break // 分组标题行的 ··· 菜单和拖动（ui-design §5.16），作用于那个分组，不作用于选中的任务
        case "area.reorder", "project.reorder":
            break // 只在侧边栏里拖动（N6）
        case "tag.create", "tag.rename", "tag.set_parent", "tag.set_shortcut", "tag.delete":
            window?.showTagsWindow()
        case "trash.empty": try emptyTrash()
        case "window.toggle_sidebar": window?.toggleSidebar()
        case "nav.popover": window?.openNavigation()
        case "view.toggle_later": list()?.toggleLater()
        case "tags.edit":
            // 打开的那张卡片：在卡片里编辑标签（H3，Things）；多选或没有打开的卡片：批量的标签编辑。
            if list()?.editTagsInOpenCard() == true { break }
            if !selection.isEmpty { window?.editTags(for: selection) }
        case "tags.clear":
            // ⌃⌫（Errand 自己的，Things 没有这个键）：去掉选中行的全部标签，一个撤销组。
            let ids = selection.filter { CoreTaskStore.forecastKey($0) == nil }
            var tags: [String] = []
            for id in ids { for tag in try store.task(id).tagIDs where !tags.contains(tag) { tags.append(tag) } }
            if !tags.isEmpty { try store.editTags(ids, add: [], remove: tags) }
        case "tags.window": window?.showTagsWindow()
        case "tags.toggle", "tags.filter":
            break // ⌃ / ⌃⌥ + 标签自己的快捷键：由 toggleTag(shortcut:) / filterTag(shortcut:) 处理
        case "tags.clear_filter":
            // Esc：有标签筛选时退出筛选，否则照旧收起卡片（Esc 原本的去处）。
            if list()?.header.selectedTags.isEmpty == false { list()?.setTagFilters([]) } else { list()?.collapseCard() }
        case "checklist.add": list()?.addChecklistToOpenCard()
        case "search.continue": break // 快速查找的最后一行，带着查询调 continueSearch(_:)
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
        case "window.new":
            // ⌃⌘N：新窗口显示今天（Things：Open Today in a new window）。
            window?.openInNewWindow(.today)
        case "window.print": window?.showPrint()
        case "nav.open_in_new_window":
            // ⌘↩ 在选中的项目行上（Things）：在新窗口打开这个项目；别的行什么都不做。
            if let project = list()?.selectedProject { window?.openInNewWindow(project) }
        case "nav.sidebar_prev": window?.moveSidebarSelection(by: -1)
        case "nav.sidebar_next": window?.moveSidebarSelection(by: 1)
        case "window.toggle_toolbar": window?.toggleToolbar()
        case "app.settings": window?.showSettings()
        case "help.shortcuts": window?.showShortcutHelp()
        case "edit.paste": try paste()
        case "edit.copy": try copy()
        case "edit.copy_text": try copyAs { try store.copyAsText($0, deadlineLabel: L10n["copy_as.deadline"]) }
        case "edit.copy_json": try copyAs(store.copyAsJSON)
        case "edit.copy_link": copyLinks(itemTargets.map(DeepLink.show(taskID:)))
        case "todo.get_info":
            guard itemTargets.count == 1 else { return }
            window?.showInfo(for: itemTargets[0])
        case "todo.move_copied_here": try moveCopiedHere()
        case "quick_add.show": showQuickAdd?()
        case "quick_add.autofill": showAutofill?()
        default:
            break
        }
    }

    private func schedule(_ id: String, _ ids: [TaskID]) throws {
        guard !ids.isEmpty else { return }
        let today = store.today
        switch id {
        case "when.today": try redate(ids, .when(.on(today, evening: false)))
        case "when.evening": try redate(ids, .when(.on(today, evening: true)))
        case "when.anytime": try redate(ids, .when(.anytime))
        case "when.someday": try redate(ids, .when(.someday))
        case "when.next_day": try redate(ids, .step(days: 1))
        case "when.prev_day": try redate(ids, .step(days: -1))
        case "when.next_week": try redate(ids, .step(days: 7))
        case "when.prev_week": try redate(ids, .step(days: -7))
        case "deadline.next_day": try store.shiftDeadline(ids, days: 1)
        case "deadline.prev_day": try store.shiftDeadline(ids, days: -1)
        case "deadline.next_week": try store.shiftDeadline(ids, days: 7)
        case "deadline.prev_week": try store.shiftDeadline(ids, days: -7)
        case "deadline.clear": try store.setDeadline(ids, nil)
        default: break
        }
        if id.hasPrefix("deadline.") { warnConflicts(ids) }
    }

    // MARK: 改计划日期（N27）

    /// 改计划日期的每个入口都到这里：命令、Jump Start、卡片、计划里拖动、拖到侧边栏。
    /// 固定日程的重复任务挪到日程里没有的日子先问（Things 3.23）；取消什么都不写，返回 nil。
    /// 返回改好以后的行：预测行换成落实的副本，或更新规则以后的那一期。
    @discardableResult
    func redate(_ ids: [TaskID], _ to: RedateTarget) throws -> [TaskID]? {
        let question = try store.rescheduleQuestion(ids, to)
        var answer = RescheduleAnswer.exception
        if let question {
            guard let chosen = window?.confirmReschedule(question) else { return nil }
            answer = chosen
        }
        let list = list()
        let (selected, expanded) = (list?.selection ?? [], list?.modelForApp.expandedID)
        let made = answer == .updateRule ? try store.updateRule(ids, to) : try store.redate(ids, to)
        let moved = { (id: TaskID) -> TaskID in
            guard ids.contains(id), let (template, day) = CoreTaskStore.forecastKey(id) else { return id }
            if answer == .updateRule, let question, question.templateID == template {
                return made ?? "\(template)@\(question.occurrenceAfter)"
            }
            let copies = (try? self.store.repeatCopies(of: template)) ?? []
            return copies.first { $0.repeatBadge?.occurrence == day }?.id ?? id
        }
        // 选中和打开的卡片跟着走：这一行换了 ID，重查时会被当成别的行。
        if selected.contains(where: { moved($0) != $0 }) {
            list?.selectIDs(Set(selected.map(moved)))
            if let expanded, moved(expanded) != expanded { list?.expandCard(moved(expanded)) }
        }
        let result = ids.map(moved)
        warnConflicts(result)
        return result
    }

    /// 拖放改日期。要问的等放下结束再问（拖放还没收尾时不能开模态框），取消时列表重查，那一行回到原处。
    /// 返回是否已经改好。
    func redateDropped(_ ids: [TaskID], _ to: RedateTarget) -> Bool {
        do {
            guard try store.rescheduleQuestion(ids, to) != nil else { return try redate(ids, to) != nil }
        } catch {
            window?.report(error)
            list()?.reloadPage()
            return false
        }
        // 不用主队列：在它的任务里开模态框，框开着的时候主队列就停了。
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated { self?.finishDrop(ids, to) }
        }
        return false
    }

    private func finishDrop(_ ids: [TaskID], _ to: RedateTarget) {
        do {
            if let moved = try redate(ids, to) { list()?.announceMoved(moved) } else { list()?.reloadPage() }
        } catch {
            window?.report(error)
            list()?.reloadPage()
        }
    }

    /// 重复命令。暂停、恢复、停止可以批量；其余只作用于第一项（§2.4：不批量改规则）。
    /// 选中的预测行（`模板ID@期次`）按它的模板和期次处理。
    private func repeating(_ id: String, _ ids: [TaskID]) throws {
        if id == "repeat.new_todo" {
            window?.newRepeatingToDo()
            return
        }
        guard let first = ids.first else { return }
        let rows = try ids.map(store.row(of:))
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

    // MARK: ⌘C / ⌥⌘V（C5，T26 / T08）

    /// ⌘C：选中项按列表顺序写成纯文本（一行一个标题，项目用它的标题），另加 `app.errand.ids` 带上 ID。
    /// 文本框里的 ⌘C 不到这里（分派器交给文本框）。用 ⌘V 粘贴这段文字是新建（C2），⌥⌘V 才是移动。
    private func copy() throws {
        let ids = selection.filter { CoreTaskStore.forecastKey($0) == nil }
        guard !ids.isEmpty else { return }
        let rows = try ids.map { ($0, try store.task($0).title) }
        Self.writeCopied(rows, to: pasteboard)
        list()?.announce(rows.count > 1 ? L10n.format("announce.copied_many", rows.count) : L10n["announce.copied"])
    }

    /// 拷贝链接、显示简介作用于谁（N26）：选中项（计划里的预测行还没有自己的任务，算它的模板），
    /// 没有选中项时是打开的项目。
    private var itemTargets: [TaskID] {
        var ids: [TaskID] = []
        for id in selection.map({ CoreTaskStore.forecastKey($0)?.0 ?? $0 }) where !ids.contains(id) { ids.append(id) }
        if ids.isEmpty, case .project(let project) = window?.currentView { return [project] }
        return ids
    }

    /// 拷贝链接（N26，Things 的 Share › Copy Link）：`errand://show?id=…`，几项时每行一个。
    func copyLinks(_ links: [URL]) {
        writeText(links.map(\.absoluteString).joined(separator: "\n"), count: links.count)
    }

    /// 拷贝为纯文本、JSON（N30，Things 3.26 的 Copy As）：选中项按列表顺序，没有选中项时是打开的项目。
    /// 计划里的预测行照原样交给核心：每一期写它自己的日子。卡片里还没存的字先存。
    private func copyAs(_ write: ([TaskID]) throws -> String) throws {
        list()?.commitDraft()
        let ids = selection.isEmpty ? itemTargets : selection
        writeText(try write(ids), count: ids.count)
    }

    /// 拷贝整个列表（N37，侧边栏和 ··· 里的共享 ›）：里面的每一项，按显示的顺序；项目是它自己。
    func copyList(_ view: ViewID, asJSON: Bool) {
        do {
            guard let list = list() else { return }
            list.commitDraft()
            let ids = try list.items(in: view)
            let text = asJSON ? try store.copyAsJSON(ids) : try store.copyAsText(ids, deadlineLabel: L10n["copy_as.deadline"])
            writeText(text, count: ids.count)
        } catch {
            window?.report(error)
        }
    }

    private func writeText(_ text: String, count: Int) {
        guard count > 0 else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        list()?.announce(count > 1 ? L10n.format("announce.copied_many", count) : L10n["announce.copied"])
    }

    /// 写入剪贴板：一个纯文本项（全部标题）+ 每个任务一个 `app.errand.ids` 项（与拖拽同一种类型）。
    static func writeCopied(_ rows: [(TaskID, String)], to board: NSPasteboard) {
        board.clearContents()
        let text = NSPasteboardItem()
        text.setString(rows.map(\.1).joined(separator: "\n"), forType: .string)
        text.setString(rows.map(\.0).joined(separator: "\n"), forType: .errandIDs)
        board.writeObjects([text])
    }

    /// 剪贴板里 ⌘C 拷贝的任务 ID（按拷贝时的顺序）；没有为空。
    static func copiedIDs(on board: NSPasteboard) -> [TaskID] {
        (board.pasteboardItems ?? []).compactMap { $0.string(forType: .errandIDs) }
            .flatMap { $0.split(separator: "\n").map(String.init) }
    }

    /// ⌥⌘V：把拷贝的任务移到当前列表，和「移动…」同一条核心路径、一次撤销；选中跟着移过来的项。
    /// 已经不存在（永久删除）的 ID 忽略。日志、垃圾箱、计划、过滤视图不接收（分派器同样置灰）。
    private func moveCopiedHere() throws {
        // 和分派器同一条规则：垃圾箱虽然是移动目标（拖进去就是删除），⌥⌘V 不往里放。
        guard let view = window?.currentView, Self.takesCopiedItems(view) else { return }
        let ids = Self.copiedIDs(on: pasteboard).filter { (try? store.task($0)) != nil }
        guard !ids.isEmpty else { return }
        // 明天、某一天的页（N34）：移进来就是改成这一天。
        if let day = view.day(today: store.today) {
            guard let moved = try redate(ids, .when(.on(day, evening: false))) else { return }
            list()?.selectIDs(Set(moved))
            list()?.announceMoved(moved)
            return
        }
        guard let destination = MoveDestination(view) else { return }
        if let list = list() {
            list.move(ids, to: destination)
            list.selectIDs(Set(ids))
        } else {
            try store.move(ids, to: destination)
        }
    }

    /// ⌥⌘V 能放进的列表：收件箱、今天、明天和某一天的页、随时、某天、项目、领域。
    static func takesCopiedItems(_ view: ViewID) -> Bool {
        switch view {
        case .inbox, .today, .tomorrow, .day, .anytime, .someday, .project, .area: true
        case .upcoming, .logbook, .trash, .heading, .tag, .repeating, .deadlines, .allProjects, .loggedProjects, .notes, .items, .jira, .teams, .calendar: false
        }
    }

    /// 剪贴板里有没有 ⌘C 拷贝的 Errand 任务（FocusContext 用它决定 ⌥⌘V 是否可用）。
    public var pasteboardHasCopiedItems: Bool {
        pasteboard.availableType(from: [.errandIDs]) != nil
    }

    /// 关闭前询问剩余子项（requirements §2.3 末尾）：列表的 ⌘K、⌥⌘K 和复选框都走这里。
    /// 没有剩余子项时直接关闭；用户取消就什么都不写。批量只问一次，按合计数量。
    public func confirmClose(_ ids: [TaskID], _ status: TaskStatus) {
        do {
            let remaining = try store.openChildren(ids)
            if remaining == 0 {
                try store.close(ids, status, remaining: nil)
                return
            }
            guard let answer = window?.confirmClose(remaining: remaining), let choice = answer else { return }
            try store.close(ids, status, remaining: choice)
        } catch {
            window?.report(error)
        }
    }

    /// 清空垃圾箱：先确认数量，不可撤销。
    private func emptyTrash() throws {
        let preview = try store.emptyTrashPreview()
        guard preview.items + preview.headings > 0 else { return }
        guard window?.confirmEmptyTrash(items: preview.items, headings: preview.headings) == true else { return }
        try store.emptyTrash()
    }

    /// ⌃ + 标签快捷键：开关选中项的这个标签。没有这个快捷键的标签时返回 false，按键交给别人。
    @discardableResult
    public func toggleTag(shortcut: String) -> Bool {
        guard let tag = (try? store.tags())?.first(where: { $0.shortcut == shortcut.lowercased() }) else { return false }
        let ids = selection
        guard !ids.isEmpty else { return true }
        do { try store.toggleTag(tag.id, on: ids) } catch { window?.report(error) }
        return true
    }

    /// ⌃⌥ + 标签快捷键：按这个标签筛选当前列表。
    @discardableResult
    public func filterTag(shortcut: String) -> Bool {
        guard let tag = (try? store.tags())?.first(where: { $0.shortcut == shortcut.lowercased() }) else { return false }
        list()?.setTagFilter(tag.id)
        return true
    }

    /// 快速查找的「继续搜索」：打开结果页（T20）。
    public func continueSearch(_ query: String) {
        window?.showSearchResults(query)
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
