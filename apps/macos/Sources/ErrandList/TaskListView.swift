// NSTableView 列表：原生拖拽排序、多选、键盘导航、行内展开卡片。
// 规则都在 TaskListModel 里，这里只负责把模型画出来、把用户操作翻译成模型调用和数据源命令。
//
// 两种用法：
// - A1 的验证用法：传入一个模型，移动结果交给 onMove，不接数据源。
// - B3：接一个 TaskStore，显示其中一个列表；命令写进数据源，收到变更通知后重查当前列表。

import AppKit
import ErrandCommands
import ErrandStore
import SwiftUI

/// 拖拽时放进剪贴板的自定义类型（design.md §4.10）。
public extension NSPasteboard.PasteboardType {
    static let errandIDs = NSPasteboard.PasteboardType("app.errand.ids")
}

/// 在 SwiftUI 里使用的任务列表（A1 用法）。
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

/// 列表用的 NSTableView。快捷键不在这里处理：主菜单的 CommandRouter 按焦点上下文分派
/// （ui-design §7 规则 1），再以命令 ID 调 `TaskListController.perform(commandID:)`，一个键只有一处处理。
/// 路由器不认领的键（↑↓ 移动选中、Esc）照常走 AppKit 的响应链：Esc 是标准的 cancelOperation，收起卡片。
final class TaskTableView: NSTableView, TextShortcutHandling {
    weak var owner: TaskListController?
    /// 测试用：模拟一次点击落在第几行（NSTableView 的 clickedRow 只读）。
    var clickedRowForTesting: Int?

    override var clickedRow: Int { clickedRowForTesting ?? super.clickedRow }

    override func cancelOperation(_ sender: Any?) {
        owner?.collapseCard()
    }

    /// 选中「显示更多」那一行时的回车、空格（N39）：先归它，不是「打开」「在下面新建」。
    func performTextShortcut(_ chord: KeyChord) -> Bool {
        guard let owner, owner.modelForApp.selectsMoreItems, chord == KeyChord(.return) || chord == KeyChord(.space) else { return false }
        owner.showMoreItems()
        return true
    }

    /// 打开的卡片里的清单行（L1）：按下交给这一行（把手自己跟踪拖动排序、复选框、文字），
    /// 表格不把它当成选中或拖动整行的开始。
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if let view = responder as? NSView, view.enclosingChecklistRow != nil { return true }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    override func canDragRows(with rowIndexes: IndexSet, at mouseDownPoint: NSPoint) -> Bool {
        if let hit = hitTestSubviews(mouseDownPoint), hit.enclosingChecklistRow != nil { return false }
        return super.canDragRows(with: rowIndexes, at: mouseDownPoint)
    }

    /// 表格坐标里的点落在哪个子视图上（NSTableView 自己的 hitTest 返回表格）。
    private func hitTestSubviews(_ point: NSPoint) -> NSView? {
        let row = row(at: point)
        guard row >= 0, let rowView = rowView(atRow: row, makeIfNecessary: false) else { return nil }
        return rowView.hitTest(rowView.superview.map { convert(point, to: $0) } ?? point)
    }

    /// 右键、⌃-点按一行（I2）：先选中它（点在已选中的多行里就保留多选），再弹出 Things 的行菜单。
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        return owner?.contextMenu(forRow: row)
    }
}

@MainActor
public final class TaskListController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, TaskCardDelegate {
    private var model: TaskListModel {
        didSet {
            // 收起时丢掉了空白新任务的那一行：表格同步删掉，行数始终和模型一致（12-21 崩溃：表格多出一行，
            // 点击时 shouldSelectRow 越界）。只在表格确实比模型多一行时删，整表重载的路径不受影响。
            guard let dropped = model.droppedRow else { return }
            model.dropDroppedRow()
            if table.numberOfRows == model.rows.count + 1, dropped < table.numberOfRows {
                table.removeRows(at: IndexSet(integer: dropped), withAnimation: [])
            }
        }
    }
    private let onModelChange: (TaskListModel) -> Void
    private let onMove: (MoveResult) -> Void
    private let table = TaskTableView()

    let store: TaskStore?
    private var token: UInt64?
    var tasks: [TaskID: TaskRow] = [:]
    /// 正在应用模型里的选择，期间的选择变化回调不是用户操作。
    private var applyingSelection = false
    /// 拖动时要高亮的目标分组（计划视图拖拽改期、拖入今晚）。
    private var dropSection: TaskSection.Kind?
    /// 随时里点过「显示另外 N 项」的分组（`TaskSection.id`），本次会话有效。
    private(set) var expandedGroups: Set<String> = []
    /// 日志一页显示多少项（N39）。没有来源写过 Things 一次显示几项；100 项大约是五六屏。
    public static let itemsPerPage = 100
    /// 日志显示到第几页；换列表、换标签筛选时回到第一页。
    private var pages = 1
    /// 日志里所有的项（加了标签筛选），按显示的顺序，包括还没显示的；别的列表是空的。
    private var pagedIDs: [TaskID] = []
    private var draftTimer: Task<Void, Never>?
    /// 组字期间到达、推迟了的重载（数据变更通知）：组字结束后补上。
    private var reloadDeferred = false

    public private(set) var currentView: ViewID?
    /// ⇧⌘M 或卡片上的移动按钮：由外层打开移动弹窗。
    public var onRequestMove: (([TaskID]) -> Void)?
    public var onError: ((Error) -> Void)?
    /// 选中变化：窗口据此刷新工具栏按钮的可用状态。
    public var onSelectionChange: (() -> Void)?
    /// 卡片右下角的图标请求一条命令（when.jump_start、tags.edit、deadline.set）：窗口交给命令处理器。
    public var onRequestCommand: ((String) -> Void)?
    /// 展开的卡片里正在新建（还没入库）的清单项插在哪一项后面；nil 是没有在新建。重载后单元格按它还原，换卡片时清掉。
    var checklistPending: String??
    /// 「所有项目」里回车、双击一个项目（K3），分组的今天里点了领域、项目标题（K4）：窗口打开这个列表。
    public var onOpenList: ((ViewID) -> Void)?
    /// 打开着的项目、领域、标签或分组不在了（撤销新建、重做删除、在别处删掉；N12：撤销「转换为项目」，它变回任务）：
    /// 窗口换到别的列表（N33）。没有设置时照常报「找不到」。
    public var onListGone: ((ViewID) -> Void)?
    /// 同上但在新窗口（M2，Things）：⌘ 点分组标题、⌘ 双击项目行。
    public var onOpenInNewWindow: ((ViewID) -> Void)?
    /// 共享 › 的「问问 Siri」（N41）：窗口把选中项捐给 Siri。没设时这一项置灰。
    public var onAskSiri: (([TaskID]) -> Void)?
    /// 卡片备注里点了链接：返回 true 表示窗口处理了（`errand://`），否则交给默认程序（M2）。
    public var onOpenLink: ((URL, NSEvent.ModifierFlags) -> Bool)?
    /// 行菜单里按着 ⌥ 点「在项目中显示」（文章 2803580）：在新窗口里打开它的项目或领域并选中它。
    public var onRevealInNewWindow: ((TaskID) -> Void)?
    /// 项目分组标题的进度（K3）：每次重查时从侧边栏和这一页里的项目行取，标题的饼图用。
    private var headerProgress: [String: ProjectProgress] = [:]
    /// 副本卡片里点「打开模板」：窗口跳到模板所在的列表并选中它（C1）。
    public var onOpenTemplate: ((TaskID) -> Void)?
    /// 模板规则菜单的「显示上一份」：在所属列表里选中这份副本（I4）。
    public var onRevealCopy: ((TaskID) -> Void)?
    /// 行菜单项能不能用（窗口按命令目录和焦点上下文算，和菜单栏一致）；没设时都能用。
    public var isCommandEnabled: ((String) -> Bool)?
    /// 最近一次给读屏的播报，测试用来确认移动后播报了新位置。
    public private(set) var lastAnnouncement: String?
    /// 停输多久后自动保存卡片里的修改（T03：300ms）。
    public var draftSaveDelay: Duration = .milliseconds(300)
    /// 改计划日期（N27）：应用层查是不是要先问「仅此一次 / 更新规则」，再发命令。没有设置时直接改（列表演示和测试）。
    /// 返回是否已经改好；取消、出错是 false。
    public var onRedate: (([TaskID], RedateTarget) -> Bool)?
    /// 同上，拖放时用：要问的等放下结束再问，先返回 false。
    public var onRedateDropped: (([TaskID], RedateTarget) -> Bool)?
    /// 开着的是某一天的页，而那一天到了（N34，过了零点）：窗口换到今天。
    public var onDayCame: (() -> Void)?
    /// 日历事件（N45）：应用启动后设置。今天、明天、某一天、计划里显示；只读，不入库。
    /// 事件变了（Calendar.app 里改了、设置里换了日历、过了零点）就重查当前列表。
    public var calendar: CalendarEventsProviding? {
        didSet {
            if let token = calendarToken { oldValue?.unsubscribe(token) }
            calendarToken = calendar?.subscribe { [weak self] in self?.refresh() }
            // 接上日历时列表已经开着（应用启动时就是这样）：这一下也算「打开了按天显示的列表」。
            if let currentView, Self.showsEvents(currentView) { calendar?.dayListOpened() }
            refresh()
        }
    }
    private var calendarToken: UInt64?
    /// Jira 工单（N51）：应用启动后设置。只在「Jira」这一页显示；只读，不入库、不算计数。
    /// 取数回来（或出错保留缓存）就重查当前列表。
    public var jira: JiraIssuesProviding? {
        didSet {
            if let token = jiraToken { oldValue?.unsubscribe(token) }
            jiraToken = jira?.subscribe { [weak self] in self?.refresh() }
            if currentView == .jira { jira?.listOpened() }
            refresh()
        }
    }
    private var jiraToken: UInt64?
    /// Teams 会议（N65）：搜索里「Teams」那一页的数据源。和 `calendar` 分开——那个是合并源，
    /// 供今天／计划／某一天用；这一页只要 Teams 那一侧。只读，不入库、不算计数。
    public var teams: CalendarEventsProviding? {
        didSet {
            if let token = teamsToken { oldValue?.unsubscribe(token) }
            teamsToken = teams?.subscribe { [weak self] in self?.refresh() }
            if currentView == .teams { teams?.dayListOpened() }
            refresh()
        }
    }
    private var teamsToken: UInt64?
    /// Apple 日历（N65）：搜索里「日历」那一页的数据源（不含 Teams 会议）。
    public var appleCalendar: CalendarEventsProviding? {
        didSet {
            if let token = appleCalendarToken { oldValue?.unsubscribe(token) }
            appleCalendarToken = appleCalendar?.subscribe { [weak self] in self?.refresh() }
            if currentView == .calendar { appleCalendar?.dayListOpened() }
            refresh()
        }
    }
    private var appleCalendarToken: UInt64?
    /// 三个外部页的页内筛选（N65）：按标题客户端过滤，折叠和快速查找共用 TextMatch。换列表就清空。
    public private(set) var externalFilter = ""
    /// 完成或取消选中项（requirements §2.3 末尾）：应用层查剩余子项、必要时询问，再发关闭命令。
    /// 没有设置时直接改状态（B3 的列表演示和测试）。
    public var onConfirmClose: (([TaskID], TaskStatus) -> Void)?
    /// 列表头部变化（标签筛选条、以后的项、已归档的分组）：窗口据此重画头部。
    public var onHeaderChange: ((ListHeader) -> Void)?
    /// 分组 ··· 菜单的「移动」（I2）：窗口打开只列项目的移动菜单，挂在给出的 ··· 按钮下面。
    public var onMoveHeading: ((String, NSView?) -> Void)?
    /// 正在原地起名、改名的分组标题（N4，见 TaskListHeadingEditing.swift）：重载后按它还原输入框。
    var headingEditing: HeadingEditing?
    /// 归档还有未关闭任务的分组：给出数量，外层 nil 取消（与关闭项目同一套询问）。
    public var onConfirmRemaining: ((Int) -> RemainingChoice??)?
    /// 当前列表的头部状态（C3，见 TaskListOrganize.swift）。
    public internal(set) var header = ListHeader()
    /// 筛选中的标签（N44 可以有几个，交集）；空数组是「全部」。
    var tagFilters: [String] = []
    /// 链接、快速查找定位到以后的项时，只在打开的这个列表里展开（N30）；全局的「隐藏以后的项」不动，换列表就收起。
    var showsLaterHere = false
    var headingInfo: [HeadingInfo] = []
    var checklistItems: [ChecklistItem] = []
    /// `checklistItems` 是哪一行的清单；与 `model.expandedID` 不同就必须重读。
    var checklistOwner: TaskID?
    /// 库里的全部标签（按标签窗口的顺序），卡片里的标签输入框从这里挑（H3）。每次重查时更新。
    var allTags: [TagInfo] = []
    /// 正在卡片里编辑标签的那一行（H3）：重载后输入框、焦点、下拉列表按它还原；收起、换卡片时清掉。
    private(set) var tagEditingID: TaskID?
    /// 重查、重载期间输入框会暂时失去焦点：这不是「点了别处」，不结束编辑。
    private(set) var reloadingCard = false
    /// 标签输入框下面的下拉列表，整个列表共用一个。
    private lazy var tagPanel = TagSuggestionPanel()
    /// 正在卡片里编辑日期的那一行和哪个日期（I3）：重载后输入框、焦点、下拉列表按它还原；收起、换卡片时清掉。
    private(set) var dateEditing: (id: TaskID, mode: DateFieldMode)?
    /// 日期输入框下面的下拉列表（I3）。
    private lazy var datePanel = DateDropdownPanel()
    private var datePicker: InlineDatePicker?
    /// 卡片里编辑日期、标签时在 PopupStack 里的登记（N21）：点到输入框和下拉列表外面就结束编辑（卡片不收起），
    /// 这一下不传下去；打开别的弹窗时也结束。
    private var cardPopup: PopupStack.Entry?
    /// 测试换成自己的栈。
    var popupStack = PopupStack.shared
    /// 下拉列表里的日期选择：应用层给（DatePickerController 的嵌入模式）。参数是这些项、哪个日期，
    /// 以及选完或 Esc 之后要调的结束回调。没有设置时卡片里的图标照旧发命令（弹窗）。
    public var makeInlineDatePicker: ((_ ids: [TaskID], _ mode: DateFieldMode, _ close: @escaping () -> Void) -> InlineDatePicker)?
    /// 「1 项已移出收件箱 [好]」（I2）：文字和它在行里的位置（移走的第一行原来的下标）。重载后照样放回去；
    /// 点「好」、过几秒、下一个操作、换列表时去掉。
    private var movedOut: (title: String, index: Int)?
    private var movedOutTimer: Task<Void, Never>?
    /// 「已移出」自己消失前停留多久（Things 的视频里大约 4 秒）。
    public var movedOutDuration: Duration = .seconds(4)
    /// 立即移入日志时，勾上的行停留多久再淡出收起（L4，Things 大约 1 秒）。测试注入短的。
    public var logDelay: Duration = .seconds(1)
    private var leavingTimer: Task<Void, Never>?
    /// 降低动态效果（系统设置）：到时间直接移走，不淡出、不收起。测试可替换。
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// 测试：离开的行被移走时调用，参数是有没有动画。
    var onRowsLeaveForTesting: ((Bool) -> Void)?
    /// 测试：离开时表格一次删掉了哪些行（由小到大）、有没有动画；重载时不调用。
    struct LeaveRemoval: Equatable { let indexes: [Int]; let animated: Bool }
    var onLeaveRemovalForTesting: ((LeaveRemoval) -> Void)?

    init(model: TaskListModel, onModelChange: @escaping (TaskListModel) -> Void, onMove: @escaping (MoveResult) -> Void) {
        self.model = model
        self.onModelChange = onModelChange
        self.onMove = onMove
        store = nil
        super.init(nibName: nil, bundle: nil)
    }

    public init(store: TaskStore, view: ViewID) {
        self.store = store
        model = TaskListModel(rows: [])
        onModelChange = { _ in }
        onMove = { _ in }
        super.init(nibName: nil, bundle: nil)
        token = store.subscribe { [weak self] change in self?.storeDidChange(change) }
        show(view)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// 窗口关闭时取消订阅（design.md §2.1）。
    public func detach() {
        commitDraft()
        if let token { store?.unsubscribe(token) }
        token = nil
        if let calendarToken { calendar?.unsubscribe(calendarToken) }
        calendarToken = nil
        if let jiraToken { jira?.unsubscribe(jiraToken) }
        jiraToken = nil
        if let teamsToken { teams?.unsubscribe(teamsToken) }
        teamsToken = nil
        if let appleCalendarToken { appleCalendar?.unsubscribe(appleCalendarToken) }
        appleCalendarToken = nil
    }

    /// 页内筛选改了（N65）：重查这一页。只有三个外部页读它，别的列表一个字节没动。
    public func setExternalFilter(_ text: String) {
        guard text != externalFilter else { return }
        externalFilter = text
        refresh()
    }

    public override func loadView() {
        let column = NSTableColumn(identifier: .init("task"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = Theme.bg
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.usesAutomaticRowHeights = false
        table.dataSource = self
        table.delegate = self
        table.owner = self
        table.registerForDraggedTypes([.errandIDs, .errandHeading])
        table.draggingDestinationFeedbackStyle = .gap
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.doubleAction = #selector(toggleExpanded)
        table.target = self
        table.setAccessibilityLabel(currentView.map(title(of:)) ?? L10n["list.tasks"])

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.bg
        view = scroll
    }

    /// A1 用法：外部替换模型。
    func apply(_ newModel: TaskListModel) {
        guard newModel.rows != model.rows || newModel.expandedID != model.expandedID else { return }
        model = newModel
        table.reloadData()
    }

    // MARK: 数据源

    /// 切换到另一个列表。切换前先提交卡片里的修改，提交到原任务（UX02）。
    public func show(_ view: ViewID) {
        commitDraft()
        dismissMovedOut(reload: false)
        leavingTimer?.cancel()
        leavingTimer = nil
        _ = model.finishLeaving()
        model.collapse()
        model.select([])
        syncCardChecklist()
        if currentView != view { tagFilters = []; showsLaterHere = false; pages = 1; externalFilter = "" }
        currentView = view
        openSources(for: view)
        _ = self.view
        table.setAccessibilityLabel(title(of: view))
        refresh(opening: true)
        table.scrollRowToVisible(0)
    }

    /// `opening`：刚换到这个列表。打开一个不存在的列表要报错；开着的时候没了就离开它。
    func refresh(opening: Bool = false) {
        guard let store, let currentView else { return }
        reloadDeferred = false
        if !opening, case .day(let day) = currentView, day <= store.today, let onDayCame { return onDayCame() }
        do {
            let (result, tagTitles) = try loadPage(currentView, store: store)
            var fresh = Dictionary(result.rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            // 等着离开的行（L4）：重查结果里已经没有，留着它关闭后的样子（复选框、菜单照常读到它）。
            for row in model.leaving where fresh[row.id] == nil {
                guard var closed = tasks[row.id] else { continue }
                closed.status = row.status
                fresh[row.id] = closed
            }
            tasks = fresh
            headerProgress = Self.progress(store: store, result: result)
            // 重载会重建正在编辑的单元格：先记下光标所在字段和选区，重建后原样还回去。
            // 正在编辑标签时（H3）还回标签输入框，光标在末尾，下拉列表跟着新的标签走。
            let editingTags = tagEditingID != nil && tagEditingID == model.expandedID && isEditingInCard
            let editingDate = dateEditing != nil && dateEditing?.id == model.expandedID && isEditingInCard
            let caret = editingTags || editingDate ? nil : editingCaret()
            let later = TaskListModel.LaterItems(hidden: header.isHidingLater, count: header.laterCount)
            let isLogbook = currentView == .logbook
            pagedIDs = isLogbook ? result.rows.map(\.id) : []
            // 选中的、打开着的行被新归档的项挤到下一页时，跟着多显示一页。
            pages = max(pages, pages(for: model.selectedIDs))
            let next = TaskListModel(result: result, today: store.today, tagTitles: tagTitles, expandedGroups: expandedGroups,
                                     later: later, limit: isLogbook ? pages * Self.itemsPerPage : nil,
                                     offersLogNow: isLogbook && hasUnlogged,
                                     calendar: calendarPagePresentation(result, today: store.today),
                                     jira: jiraPresentation(),
                                     teams: teamsPresentation(),
                                     externalFilter: externalFilter)
            if let edit = model.replace(with: next) { submit(edit) }
            if let movedOut { model.insertNotice(movedOut.title, at: movedOut.index) }
            reloadingCard = true
            defer { reloadingCard = false }
            reloadCardChecklist()
            let headingText = headingEditorForTesting?.stringValue
            reloadPreservingScroll()
            if headingEditing != nil { restoreHeadingEditor(text: headingText) }
            if editingTags, model.expandedID == tagEditingID {
                focusTagField()
            } else if editingDate, let editing = dateEditing, model.expandedID == editing.id {
                focusDateField()
            } else if let caret, let row = expandedRowIndex {
                focusCard(row: row, restoring: caret)
            }
        } catch {
            if !opening, let onListGone, (error as? StoreError)?.code == "not_found" { return onListGone(currentView) }
            onError?(error)
        }
    }

    /// 显示日历事件的列表（N45）：今天、计划，以及按天显示的明天和某一天。
    static func showsEvents(_ view: ViewID) -> Bool {
        switch view {
        case .today, .upcoming, .tomorrow, .day: true
        default: false
        }
    }

    /// 这次重查要显示的事件：按天问日历要，跨天的事件在覆盖到的每一天各出现一次。
    private func calendarPresentation(_ result: ViewResult, today: LocalDay) -> CalendarPresentation {
        guard let calendar, let view = currentView, Self.showsEvents(view) else { return CalendarPresentation() }
        let days: [LocalDay]
        switch view {
        case .today: days = [today]
        // 计划按天显示的是明天起的七天（核心 UPCOMING_DAYS）：只有事件、没有任务的那一天也要问。
        case .upcoming: days = (1...7).map { today.adding(days: $0) }
        default: days = [view.day(today: today) ?? today]
        }
        var presentation = CalendarPresentation()
        for day in days { presentation.events[day] = calendar.events(on: day) }
        return presentation
    }

    /// 这次重查要显示的工单：只有「Jira」这一页问服务要（同步读缓存，网络绝不阻塞主线程）。
    /// 没接来源就是「还没打开」：这一页给引导去设置的空态，不是一片白。
    private func jiraPresentation() -> JiraPresentation {
        guard currentView == .jira else { return JiraPresentation() }
        return JiraPresentation(issues: jira?.issues() ?? [], isEnabled: jira?.isEnabled ?? false)
    }

    /// 这次重查要显示的 Teams 会议：只有「Teams」这一页问来源要，窗口照 ExternalEventWindow。
    private func teamsPresentation() -> TeamsPresentation {
        guard currentView == .teams, let store else { return TeamsPresentation(isEnabled: false) }
        guard let teams else { return TeamsPresentation(isEnabled: false) }
        var presentation = TeamsPresentation(isEnabled: teams.isEnabled)
        for day in ExternalEventWindow.days(today: store.today) { presentation.events[day] = teams.events(on: day) }
        return presentation
    }

    /// 搜索里「日历」这一页要显示的事件：同一个窗口，只问 Apple 那一侧。
    /// 今天／计划／某一天照旧走 calendarPresentation（合并源）。
    private func calendarPagePresentation(_ result: ViewResult, today: LocalDay) -> CalendarPresentation {
        guard currentView == .calendar else { return calendarPresentation(result, today: today) }
        guard let appleCalendar else { return CalendarPresentation(isEnabled: false) }
        var presentation = CalendarPresentation(isEnabled: appleCalendar.isEnabled)
        for day in ExternalEventWindow.days(today: today) { presentation.events[day] = appleCalendar.events(on: day) }
        return presentation
    }

    /// 打开这一页时通知哪个来源：三个外部页各自一个，按天显示的列表走合并源
    /// （第一次打开时请求日历权限，只一次；功能关着或已经决定过的不请求）。
    private func openSources(for view: ViewID) {
        switch view {
        case .jira: jira?.listOpened()
        case .teams: teams?.dayListOpened()
        case .calendar: appleCalendar?.dayListOpened()
        default: if Self.showsEvents(view) { calendar?.dayListOpened() }
        }
    }

    /// 点一行事件交给谁（N65）：Teams 页交给 Teams（joinUrl／webLink），日历页交给 Apple 日历，
    /// 别的列表交给合并源（它按 calendarID 路由）。
    private func eventOpener(for view: ViewID?) -> CalendarEventsProviding? {
        switch view {
        case .teams: teams
        case .calendar: appleCalendar
        default: calendar
        }
    }

    private func storeDidChange(_ change: StoreChange) {
        // 标签视图、筛选后的列表：没有自己的 ChangeSet 视图键，任何提交都重查（标签可能刚打上）。
        // 「有截止日期」（N17）、某一天的页、「笔记」和「已归档项目」（N34）也是：改动的可能是一个还不在这页上的项；
        // 跨年时「已归档项目」的月份标题要补上年份。
        let filtered = !tagFilters.isEmpty || { switch currentView { case .tag, .deadlines, .day, .notes, .loggedProjects: true; default: false } }()
        guard let currentView, filtered || change.views.contains(currentView)
            || !change.ids.isDisjoint(with: tasks.keys)
            // 别的列表里完成、重开了一项：日志里的行没变，上面的按钮可能该出现或消失（N39）。
            || (currentView == .logbook && hasUnlogged != model.rows.contains { $0.kind == .logNow }) else { return }
        // 重载会重建正在编辑的单元格、把草稿写回输入框：组字期间这样做会打断输入法，没上屏的拼音变成字母留在框里。
        // 推迟到组字结束：上屏后的停输保存、收起、切列表都会经 commitDraft 补上。
        if isComposingInCard {
            reloadDeferred = true
            return
        }
        refresh()
    }

    /// 组字已经结束、之前推迟了重载：现在补上。
    private func reloadIfDeferred() {
        guard reloadDeferred, !isComposingInCard else { return }
        reloadDeferred = false
        refresh()
    }

    private func run(_ command: () throws -> Void) {
        do {
            try command()
        } catch {
            // 失败时数据源没有改动；重查一次，撤回界面上的乐观移动
            onError?(error)
            refresh()
        }
    }

    // MARK: NSTableView

    public func numberOfRows(in tableView: NSTableView) -> Int { model.rows.count }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        model.height(ofRowAt: row)
    }

    public func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { false }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        // 项目分组标题也能选中（G2，Things 一样）：选中后 ⌘N 在这个分组的最前面新建。
        // 「显示更多」也能（N39）：↓ 走到它，再按回车或空格。
        model.rows[row].kind == .task || model.rows[row].headingID != nil || model.rows[row].isMoreItems
    }

    /// 分组的今天里一个领域、项目标题打开哪个列表；别的标题为 nil（随时、某天的分组标题照旧不能点）。
    static func list(opening section: TaskSection.Kind, in view: ViewID?) -> ViewID? {
        guard view == .today else { return nil }
        switch section {
        case .container(.area, let id, _), .eveningGroup(.area, let id, _): return .area(id)
        case .container(.project, let id, _), .eveningGroup(.project, let id, _): return .project(id)
        default: return nil
        }
    }

    /// 测试与键盘用：打开第 `row` 行标题对应的列表；按着 ⌘ 时在新窗口打开（M2）。
    /// 按着 ⌘ 时随时、某天里的领域、项目标题也能打开（Things：⌘ 点项目或领域的标题）。
    public func openHeader(at row: Int, modifiers: NSEvent.ModifierFlags = []) {
        guard model.rows.indices.contains(row), model.rows[row].kind == .header else { return }
        let section = model.rows[row].section
        if modifiers.contains(.command), let list = Self.container(of: section) {
            onOpenInNewWindow?(list)
        } else if let list = Self.list(opening: section, in: currentView) {
            onOpenList?(list)
        }
    }

    /// 领域、项目分组标题对应的列表（任何视图里）。
    static func container(of section: TaskSection.Kind) -> ViewID? {
        switch section {
        case .container(.area, let id, _), .eveningGroup(.area, let id, _): .area(id)
        case .container(.project, let id, _), .eveningGroup(.project, let id, _): .project(id)
        default: nil
        }
    }

    /// 选中的那一行是项目时，它的项目视图（⌘↩ 在新窗口打开，M2）。
    public var selectedProject: ViewID? {
        guard model.orderedSelection.count == 1, let id = model.orderedSelection.first,
              tasks[id]?.isProject == true else { return nil }
        return .project(id)
    }

    /// 点了「显示另外 N 项」：这个分组在本次会话里一直展开（切走再回来也是）。
    public func showMore(_ section: TaskSection.Kind) {
        expandedGroups.insert(TaskSection(kind: section, rows: []).id)
        refresh()
    }

    private var hasUnlogged: Bool { (try? (store as? LogModeReading)?.hasUnlogged()) ?? false }

    /// 日志最下面的「显示更多」（N39）：再显示一页。选中的是那一行时，接着选中新出来的第一项。
    public func showMoreItems() {
        let next = model.selectsMoreItems ? pagedIDs.dropFirst(pages * Self.itemsPerPage).first : nil
        pages += 1
        refresh()
        if let next { selectIDs([next]) }
    }

    func resetPages() { pages = 1 }

    /// 要显示几页才看得到这些项；都不在这个列表里时是 0。
    private func pages(for ids: Set<TaskID>) -> Int {
        guard !ids.isEmpty, let last = pagedIDs.lastIndex(where: ids.contains) else { return 0 }
        return last / Self.itemsPerPage + 1
    }

    /// 这一项在还没显示的几页里时，把它显示出来（N39）。返回它现在在不在列表里；被标签筛掉了的不在。
    @discardableResult
    public func bringIn(_ ids: Set<TaskID>) -> Bool {
        let needed = pages(for: ids)
        if needed > pages {
            pages = needed
            refresh()
        }
        return model.rows.contains { ids.contains($0.id) }
    }

    /// 开关（L3）的展开状态记在同一个集合里，本次会话有效。
    func flipGroup(_ id: String) {
        if expandedGroups.remove(id) == nil { expandedGroups.insert(id) }
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = TaskTableRowView()
        rowView.isEvent = model.rows[row].kind == .event
        rowView.isCard = model.rows[row].id == model.expandedID
        rowView.spaceBelow = model.spaceBelow(rowAt: row)
        return rowView
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = model.rows[row]
        // 项目里的分组标题带 ··· 菜单（新建任务、重命名、归档、转为项目）：先于通用标题判断（G2）。
        if item.kind == .header, case .heading(let headingID, _) = item.section {
            return headingHeaderView(item, id: headingID, tableView: tableView)
        }
        if item.kind == .header {
            let id = NSUserInterfaceItemIdentifier("SectionHeader")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? SectionHeaderView) ?? SectionHeaderView(identifier: id)
            let today = store?.today ?? LocalDay.today()
            cell.configure(SectionHeaderView.style(for: item.section, title: item.title, today: today, view: currentView),
                           spoken: RowFormat.spokenHeader(of: item.section, title: item.title, today: today, count: item.sectionCount),
                           isDropTarget: dropSection == item.section, progress: projectProgress(of: item.section))
            let section = item.section
            cell.onClick = Self.list(opening: section, in: currentView) != nil || Self.container(of: section) != nil ? { [weak self] in
                guard let self, let row = self.model.rows.firstIndex(where: { $0.kind == .header && $0.section == section }) else { return }
                self.openHeader(at: row, modifiers: NSApp.currentEvent?.modifierFlags ?? [])
            } : nil
            return cell
        }
        if item.kind == .event {
            let id = NSUserInterfaceItemIdentifier("CalendarEvent")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? CalendarEventView) ?? CalendarEventView(identifier: id)
            cell.configure(item)
            cell.onOpen = { [weak self] in
                guard let self, let event = item.event else { return }
                self.eventOpener(for: self.currentView)?.open(event)
            }
            return cell
        }
        if item.kind == .jira {
            let id = NSUserInterfaceItemIdentifier("JiraIssue")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? JiraIssueView) ?? JiraIssueView(identifier: id)
            cell.configure(item)
            cell.onOpen = { [weak self] in
                guard let issue = item.jira else { return }
                self?.jira?.open(issue)
            }
            return cell
        }
        if item.kind == .notice {
            // 三个外部页（Jira／Teams／日历）的空态是一句说明，没有「好」按钮（不是「移出列表」那种提示条）。
            if currentView?.isExternalPage == true {
                let id = NSUserInterfaceItemIdentifier("JiraEmpty")
                let cell = (tableView.makeView(withIdentifier: id, owner: self) as? JiraEmptyView) ?? JiraEmptyView(identifier: id)
                cell.configure(title: item.title)
                return cell
            }
            let id = NSUserInterfaceItemIdentifier("MovedOut")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? MovedOutView) ?? MovedOutView(identifier: id)
            cell.configure(title: item.title)
            cell.onOK = { [weak self] in self?.dismissMovedOut() }
            return cell
        }
        if item.kind == .logNow {
            let id = NSUserInterfaceItemIdentifier("LogNow")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? LogNowView) ?? LogNowView(identifier: id)
            cell.configure(title: item.title, help: L10n["list.log_now_help"])
            cell.onPress = { [weak self] in self?.onRequestCommand?("todo.log_completed") }
            return cell
        }
        if item.isMoreItems {
            let id = NSUserInterfaceItemIdentifier("ShowMore")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? ShowMoreView) ?? ShowMoreView(identifier: id)
            cell.configure(title: item.title, spoken: L10n.format("list.more_items_spoken", item.hiddenCount))
            cell.onPress = { [weak self] in self?.showMoreItems() }
            return cell
        }
        if item.kind == .more {
            let id = NSUserInterfaceItemIdentifier("ShowMore")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? ShowMoreView) ?? ShowMoreView(identifier: id)
            let group = model.rows.first { $0.kind == .header && $0.section == item.section }?.title ?? ""
            cell.configure(title: item.title, spoken: L10n.format("list.show_more_spoken", group, item.hiddenCount))
            cell.onPress = { [weak self] in self?.showMore(item.section) }
            return cell
        }
        if item.kind == .toggle {
            let id = NSUserInterfaceItemIdentifier("ShowMore")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? ShowMoreView) ?? ShowMoreView(identifier: id)
            cell.configure(title: item.title, spoken: item.title)
            cell.onPress = { [weak self] in self?.toggle(item) }
            return cell
        }
        let id = NSUserInterfaceItemIdentifier("TaskRow")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? TaskCellView) ?? TaskCellView(identifier: id)
        cell.delegate = self
        cell.tagEditor.choices = allTags
        cell.tagEditor.panel = tagPanel
        cell.notesView.onCommandReturn = { [weak self, weak cell] in
            guard let self, let cell else { return }
            self.cardDidRequestClose(cell.rowID)
        }
        let expanded = item.id == model.expandedID
        if expanded { configureRuleMenu(in: cell, id: item.id) }
        cell.configure(item, task: tasks[item.id], expanded: expanded, draft: expanded ? model.draft : nil,
                       today: store?.today ?? LocalDay.today())
        if expanded { configureChecklist(in: cell) }
        cell.setTagEditing(expanded && tagEditingID == item.id)
        cell.setDateEditing(expanded && dateEditing?.id == item.id ? dateEditing?.mode : nil)
        wireDateField(cell)
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        guard !applyingSelection else { return }
        let ids = Set(table.selectedRowIndexes.compactMap { $0 < model.rows.count ? model.rows[$0].id : nil })
        let wasExpanded = model.expandedID
        // 选中别的行或多选：收起卡片并提交修改（UX02）
        if let edit = model.select(ids) { submit(edit) }
        syncCardChecklist()
        if wasExpanded != nil, model.expandedID == nil { noteExpansionChanged(wasExpanded) }
        // 多选划过「显示更多」（N39）：只留任务。
        if ids.count > 1, ids.contains(TaskListModel.Row.moreItemsID) { applySelection() }
        onModelChange(model)
        onSelectionChange?()
    }

    // MARK: 展开

    private var expandedRowIndex: Int? {
        model.expandedID.flatMap { id in model.rows.firstIndex { $0.id == id } }
    }

    private var isEditingInCard: Bool {
        guard let responder = view.window?.firstResponder as? NSView, let row = expandedRowIndex,
              let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) else { return false }
        return responder.isDescendant(of: cell)
    }

    /// 卡片里的标题或备注正在用输入法组字（有没上屏的组合文字）。
    private var isComposingInCard: Bool {
        isEditingInCard && ((view.window?.firstResponder as? NSTextView)?.hasMarkedText() ?? false)
    }

    /// 项目分组标题的饼图份额；别的分组 nil。
    func projectProgress(of section: TaskSection.Kind) -> Double? {
        let id: String
        switch section {
        case .container(.project, let pid, _), .eveningGroup(.project, let pid, _): id = pid
        default: return nil
        }
        return (headerProgress[id] ?? ProjectProgress(open: 0, done: 0)).fraction
    }

    /// 侧边栏里的项目（随时的分组）加上这一页里的项目行（某天里休眠的项目）：同一个口径（不含已取消）。
    static func progress(store: TaskStore, result: ViewResult) -> [String: ProjectProgress] {
        let hasProjectGroups = result.sections.contains {
            switch $0.kind {
            case .container(.project, _, _), .eveningGroup(.project, _, _): true
            default: false
            }
        }
        var out: [String: ProjectProgress] = [:]
        if hasProjectGroups, let side = try? store.sidebar() {
            for p in side.projects { out[p.id] = p.progress }
        }
        for row in result.rows { if let p = row.projectProgress { out[row.id] = p } }
        return out
    }

    /// 只列项目的列表（所有项目、已归档项目，K3）：回车、双击打开项目，不展开卡片。
    private var listsProjects: Bool { currentView == .allProjects || currentView == .loggedProjects }

    /// 双击或回车展开；再次触发时收起（ui-design.md §5.2）。
    @objc func toggleExpanded() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        // 双击分组标题（N4）：原地改名。
        if row >= 0, row < model.rows.count, let heading = model.rows[row].headingID {
            beginRenamingHeading(heading)
            return
        }
        if row >= 0, row < model.rows.count, model.rows[row].isMoreItems { return showMoreItems() }
        // 双击的第一下可能已经把这一行移出了列表（勾选完成、删除、移动），第二下的双击动作还带着原来的行号：
        // 用户遇到的崩溃（Index out of range）就是这里。行号必须在当前模型的范围内。
        guard row >= 0, row < model.rows.count, model.rows[row].kind == .task else { return }
        let id = model.rows[row].id
        // ⌘ 双击项目行：在新窗口打开（M2，Things）。
        if NSApp.currentEvent?.modifierFlags.contains(.command) == true, tasks[id]?.isProject == true, let onOpenInNewWindow {
            onOpenInNewWindow(.project(id))
            return
        }
        if listsProjects {
            onOpenList?(.project(id))
            return
        }
        if model.expandedID == id {
            collapseCard()
        } else {
            expandCard(id)
        }
    }

    public func expandCard(_ id: TaskID) {
        guard !listsProjects, let row = model.rows.firstIndex(where: { $0.id == id }) else { return }
        let previous = model.expandedID
        if let edit = model.expand(id) { submit(edit) }
        reloadCardChecklist()
        noteExpansionChanged(previous, id)
        applySelection()
        focusCard(row: row)
        onModelChange(model)
    }

    /// 打开的卡片：选中整个标题（新建重复任务之后好直接改名）。
    public func selectTitleInOpenCard() {
        guard let id = model.expandedID, let cell = cellView(id) else { return }
        view.window?.makeFirstResponder(cell.titleField)
        cell.titleField.currentEditor()?.selectAll(nil)
    }

    public func collapseCard() {
        let previous = model.expandedID
        guard previous != nil else { return }
        draftTimer?.cancel()
        if let edit = model.collapse() { submit(edit) }
        syncCardChecklist()
        // 新任务第一次入库就在这一步（回车、点到别处，没等到停输保存时）：submit 把占位 ID 换成了真实 ID，
        // 按收起前的 ID 找不到这一行，它就不会被重新配置，单元格停在卡片状态——一行既没有标题也没有复选框。
        // 所以按当前的 ID 刷新：adopt 保留了这一行，入库后它就是现在选中的那行。
        noteExpansionChanged(model.rows.contains { $0.id == previous } ? previous : model.selectedIDs.first)
        applySelection()
        // 焦点回到原行（§9）
        view.window?.makeFirstResponder(table)
        onModelChange(model)
    }

    /// 展开 / 收起只改这一两行的高度，滚动位置不变（UI04）。
    private func noteExpansionChanged(_ ids: String?...) {
        let indexes = IndexSet(ids.compactMap { id in id.flatMap { id in model.rows.firstIndex { $0.id == id } } })
        guard !indexes.isEmpty else { return }
        let clip = (view as? NSScrollView)?.contentView
        let origin = clip?.bounds.origin
        // 先重新配置单元格、再动画改高度。反过来的话，重载时新建的单元格已经是新高度，
        // 行视图接着从旧高度缩过去，单元格按自动缩放跟着缩同样多：收起时 32 − 108 被压成 0，
        // 那一行有单元格却没有高度，什么都不画——用户看到的空白行。
        table.reloadData(forRowIndexes: indexes, columnIndexes: [0])
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduceMotion() ? 0 : 0.18
            table.noteHeightOfRows(withIndexesChanged: indexes)
        }
        for row in indexes {
            (table.rowView(atRow: row, makeIfNecessary: false) as? TaskTableRowView)?.isCard = model.rows[row].id == model.expandedID
        }
        if let clip, let origin, clip.bounds.origin != origin {
            clip.scroll(to: origin)
            (view as? NSScrollView)?.reflectScrolledClipView(clip)
        }
    }

    private func focusCard(row: Int) {
        guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView else { return }
        view.window?.makeFirstResponder(cell.titleField)
    }

    /// 卡片里正在编辑的字段和选区。
    private struct Caret {
        let inNotes: Bool
        let selection: NSRange
    }

    private func editingCaret() -> Caret? {
        guard isEditingInCard, let editor = view.window?.firstResponder as? NSTextView else { return nil }
        let inTitle = editor.delegate is NSTextField
        return Caret(inNotes: !inTitle, selection: editor.selectedRange())
    }

    /// 重建后把焦点和选区还给原来的字段。makeFirstResponder 对文本框会全选内容，
    /// 用户接着打字就会把已输入的整段覆盖掉，所以要把选区设回原样。
    private func focusCard(row: Int, restoring caret: Caret) {
        guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView else { return }
        view.window?.makeFirstResponder(caret.inNotes ? cell.notesView : cell.titleField)
        guard let editor = (caret.inNotes ? cell.notesView : cell.titleField.currentEditor()) as? NSTextView else { return }
        let length = (editor.string as NSString).length
        let location = min(caret.selection.location, length)
        editor.setSelectedRange(NSRange(location: location, length: min(caret.selection.length, length - location)))
    }

    /// 数据重载时保持滚动位置和选择。
    private func reloadPreservingScroll() {
        let clip = (view as? NSScrollView)?.contentView
        let origin = clip?.bounds.origin
        table.reloadData()
        applySelection()
        if let clip, let origin { clip.scroll(to: origin) }
    }

    private func applySelection() {
        applyingSelection = true
        defer { applyingSelection = false }
        let indexes = IndexSet(model.rows.indices.filter { i in
            model.selectedIDs.contains(model.rows[i].id) || (model.selectedHeading.map { model.rows[i].headingID == $0 } ?? false)
                || (model.selectsMoreItems && model.rows[i].isMoreItems)
        })
        table.selectRowIndexes(indexes, byExtendingSelection: false)
    }

    // MARK: 卡片输入

    func card(_ id: TaskID, didChangeTitle title: String) {
        guard model.draft?.id == id else { return }
        model.updateDraft(title: title, notes: nil)
        scheduleDraftSave()
    }

    func card(_ id: TaskID, didChangeNotes notes: String) {
        guard model.draft?.id == id else { return }
        model.updateDraft(title: nil, notes: notes)
        // 备注多了一行（或少了一行）：卡片跟着变高
        noteNotesHeightChanged()
        scheduleDraftSave()
    }

    /// 按展开卡片的备注（草稿）和现在的宽度重算备注框的高度；返回是否变了。
    @discardableResult
    func measureNotes() -> Bool {
        guard let id = model.expandedID else {
            defer { model.expandedNotesHeight = nil }
            return model.expandedNotesHeight != nil
        }
        let notes = model.draft?.notes ?? model.rows.first { $0.id == id }?.notes ?? ""
        let width = table.tableColumns.first.map(\.width).flatMap { $0 > 0 ? $0 : nil } ?? table.bounds.width
        let height = TaskCellView.notesHeight(for: notes, cellWidth: width)
        guard model.expandedNotesHeight != height else { return false }
        model.expandedNotesHeight = height
        return true
    }

    /// 备注框的高度变了（打字、改窗口宽度）：只改展开那一行的高度，不重建单元格（光标留在原处）。
    func noteNotesHeightChanged() {
        guard measureNotes(), let row = expandedRowIndex else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            table.noteHeightOfRows(withIndexesChanged: [row])
        }
    }

    public func tableViewColumnDidResize(_ notification: Notification) {
        noteNotesHeightChanged()
        updateCardHeight()
    }

    /// 卡片里的行数（清单、日期、标签）可能变了：重算高度。和备注一样不动画，打字时卡片立刻跟上（单元格高度 == 行高）。
    func updateCardHeight() {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            setChecklistRows(checklistItems.count)
        }
    }

    func cardDidRequestClose(_ id: TaskID) {
        guard model.expandedID == id else { return }
        collapseCard()
    }

    func card(_ id: TaskID, didToggleStatus alternate: Bool) {
        let ids = model.selectedIDs.contains(id) ? model.orderedSelection : [id]
        toggleStatus(ids, cancel: alternate)
    }

    func card(_ id: TaskID, didRemoveChip chip: TaskCellView.Chip) {
        guard let store else { return }
        run {
            switch chip {
            // 清除排期回随时（§2.2），不回收件箱
            case .when: if let onRedate { _ = onRedate([id], .when(.anytime)) } else { try store.setWhen([id], .anytime) }
            case .deadline: try store.setDeadline([id], nil)
            case .reminder: try (store as? ReminderEditing)?.clearReminder([id])
            }
        }
    }

    /// 模板卡片的规则行（I4，Things）：文字是规则的描述，菜单是修改规则…、创建下一份、显示上一份、暂停 / 恢复、停止。
    /// 菜单项发和菜单栏同一条命令（作用于选中的这张卡片）。
    private func configureRuleMenu(in cell: TaskCellView, id: TaskID) {
        guard let reader = store as? RepeatReading, tasks[id]?.repeatBadge?.isTemplate == true else {
            cell.ruleText = nil
            cell.ruleMenuProvider = nil
            return
        }
        let today = store?.today ?? LocalDay.today()
        cell.ruleText = {
            guard let rule = try? reader.repeatRule(id) else { return nil }
            let text = RepeatPickerModel(today: today, setting: rule.setting, until: rule.until, count: rule.remaining).summary
            return rule.state == .paused ? L10n.format("repeat.rule_paused", text) : text
        }
        cell.ruleMenuProvider = { [weak self] in self?.ruleMenu(for: id, reader: reader) }
    }

    func ruleMenu(for id: TaskID, reader: RepeatReading) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let rule = try? reader.repeatRule(id)
        let previous = (try? reader.repeatCopies(of: id))?.last
        func add(_ key: String, enabled: Bool = true, _ action: @escaping () -> Void) {
            let item = RuleMenuItem(title: L10n[key], action: action)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        let command: (String) -> () -> Void = { id in { [weak self] in self?.onRequestCommand?(id) } }
        add("repeat.menu.edit", command("repeat.edit"))
        add("repeat.menu.create_next", enabled: rule?.state != .stopped, command("repeat.create_next"))
        add("repeat.menu.show_previous", enabled: previous != nil) { [weak self] in
            if let previous { self?.onRevealCopy?(previous.id) }
        }
        menu.addItem(.separator())
        if rule?.state == .paused {
            add("repeat.menu.resume", command("repeat.resume"))
        } else {
            add("repeat.menu.pause", command("repeat.pause"))
        }
        add("repeat.menu.stop", command("repeat.stop"))
        return menu
    }

    func cardDidRequestTemplate(_ id: TaskID) {
        guard let template = tasks[id]?.repeatBadge?.templateID else { return }
        onOpenTemplate?(template)
    }

    func cardDidRequestMove(_ id: TaskID) {
        lastCommandSource = cell(of: id).map { ("todo.move", $0.moveButton) }
        defer { lastCommandSource = nil }
        requestMove()
    }

    /// 卡片右下角的日期、标签、截止日图标和日期行：选中这一项，发和菜单同一条命令（窗口层处理）。
    /// 命令执行期间记下按下的是哪个图标或哪一行，弹窗据此挂在它下面（anchorRect(for:)）。
    func card(_ id: TaskID, didRequestCommand command: String, from source: NSView) {
        guard model.expandedID == id else { return }
        commitDraft()
        lastCommandSource = (command, source)
        defer { lastCommandSource = nil }
        onRequestCommand?(command)
    }

    // MARK: 悬停的日历（K2）

    /// 正在拖动行：悬停的日历不出现。
    private var isDragging = false
    var draggingForTesting: Bool {
        get { isDragging }
        set { isDragging = newValue }
    }

    func rowCanShowHoverDate(_ id: TaskID) -> Bool {
        guard !isDragging, currentView != .logbook, currentView != .trash, !TaskListModel.isPendingID(id) else { return false }
        return model.rows.contains { $0.id == id && $0.kind == .task }
    }

    /// 选中这一行（点的不在已选中的多行里时），发 ⌘S 同一条命令；面板挂在这一行下面。
    func rowDidRequestWhen(_ id: TaskID, from source: NSView) {
        guard rowCanShowHoverDate(id) else { return }
        if model.orderedSelection != [id] { selectIDs([id]) }
        onRequestCommand?("when.jump_start")
    }

    // MARK: 弹窗的位置（E2）

    /// 正在执行的、由卡片图标发出的命令和那个图标。命令返回后清掉：之后从键盘来的同一命令挂在选中项上。
    public private(set) var lastCommandSource: (command: String, view: NSView)?

    /// 命令的弹窗该挂在哪里，像 Things 一样挂在发起它的地方，矩形在返回的视图（表格）坐标里：
    /// 卡片图标发出的 → 那个图标；有打开的卡片 → 卡片里对应的日期芯片或图标；有选中项 → 第一个选中的行。
    /// 先把那一行滚进可见区域。没有选中项时返回 nil（窗口挂在列表顶部）。
    public func anchorRect(for command: String) -> (NSView, NSRect)? {
        if let source = lastCommandSource, source.command == command, !source.view.isHiddenOrHasHiddenAncestor,
           source.view.isDescendant(of: table) {
            return visible(source.view)
        }
        guard let first = model.orderedSelection.first, let row = model.rows.firstIndex(where: { $0.id == first }) else { return nil }
        table.scrollRowToVisible(row)
        if model.expandedID == first, let cell = cell(of: first),
           let view = cell.anchorView(for: command), !view.isHiddenOrHasHiddenAncestor {
            return visible(view)
        }
        return (table, table.rect(ofRow: row))
    }

    private func cell(of id: TaskID) -> TaskCellView? {
        guard let row = model.rows.firstIndex(where: { $0.id == id }) else { return nil }
        return table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TaskCellView
    }

    private func visible(_ view: NSView) -> (NSView, NSRect) {
        view.superview?.layoutSubtreeIfNeeded()
        let rect = view.convert(view.bounds, to: table)
        table.scrollToVisible(rect)
        return (table, rect)
    }

    // MARK: 卡片里的标签（H3）

    /// 图标、标签行、胶囊：在卡片里编辑标签。数据源不能改标签时（旧替身）照旧发 tags.edit。
    func card(_ id: TaskID, didRequestTagEditingSelecting index: Int?, from source: NSView) {
        guard model.expandedID == id else { return }
        guard store is TagEditing, !TaskListModel.isPendingID(id) else {
            card(id, didRequestCommand: "tags.edit", from: source)
            return
        }
        beginTagEditing(selecting: index)
    }

    /// ⇧⌘T：选中的正是打开的那张卡片时在卡片里编辑标签，返回 true；否则（多选、没有打开的卡片）返回 false，
    /// 由窗口打开批量的标签编辑。
    @discardableResult
    public func editTagsInOpenCard() -> Bool {
        guard let id = model.expandedID, model.orderedSelection == [id], store is TagEditing,
              !TaskListModel.isPendingID(id) else { return false }
        beginTagEditing(selecting: nil)
        return true
    }

    private func beginTagEditing(selecting index: Int?) {
        commitDraft()
        if dateEditing != nil { endDateEditing() }
        tagEditingID = model.expandedID
        registerCardPopup { [weak self] in [self?.expandedCell?.tagInput, self?.expandedCell?.cardTagRow].compactMap { $0 } }
        updateCardHeight()
        focusTagField()
        expandedCell?.cardTagRow.selectedIndex = index
    }

    /// 标签输入框重新拿到焦点，光标在末尾，下拉列表更新。
    private func focusTagField() {
        guard let cell = expandedCell else { return }
        cell.setTagEditing(true)
        cell.layoutSubtreeIfNeeded()
        cell.tagEditor.focus()
    }

    func cardDidEndTagEditing(_ id: TaskID, focusList: Bool) {
        guard !reloadingCard, tagEditingID == id else { return }
        endTagEditing()
        // Esc：焦点回到列表，卡片还开着（再按一次 Esc 收起）。点了别处：焦点已经在那里了。
        if focusList { view.window?.makeFirstResponder(table) }
    }

    private func endTagEditing() {
        guard tagEditingID != nil else { return }
        tagEditingID = nil
        unregisterCardPopup()
        tagPanel.hide()
        expandedCell?.setTagEditing(false)
        updateCardHeight()
    }

    func card(_ id: TaskID, didApplyTag tag: String) {
        editTags { try $0.editTags([id], add: [tag], remove: []) }
    }

    func card(_ id: TaskID, didCreateTag title: String) {
        editTags { try $0.createTag(title, on: [id]) }
    }

    func card(_ id: TaskID, didRemoveTag tag: String) {
        editTags { try $0.editTags([id], add: [], remove: [tag]) }
    }

    /// 写库会同步重查、重载这张卡片（refresh 还原输入框和焦点）；失败时也回到输入框。
    private func editTags(_ command: (TagEditing) throws -> Void) {
        guard let editor = store as? TagEditing else { return }
        commitDraft()
        run { try command(editor) }
        if tagEditingID != nil, tagEditingID == model.expandedID { focusTagField() }
    }

    var tagPanelForTesting: TagSuggestionPanel { tagPanel }

    // MARK: 卡片里的日期（I3）

    /// 日历图标、旗子、日期行：在卡片里原地编辑日期。没有内嵌的日期选择（应用层没给）时返回 false，照旧发命令。
    func card(_ id: TaskID, didRequestDateEditing mode: DateFieldMode, from source: NSView) -> Bool {
        guard model.expandedID == id, !TaskListModel.isPendingID(id), makeInlineDatePicker != nil else { return false }
        beginDateEditing(mode)
        return true
    }

    /// ⌘S / ⇧⌘D：选中的正是打开的那张卡片时在卡片里编辑日期，返回 true；否则（多选、收起的行）返回 false，
    /// 由窗口在选中的行下面弹出 Jump Start（E2 的位置）。
    @discardableResult
    /// `addingReminder`：⇧⌘A（K2），下拉列表停在「添加提醒」那一步。
    public func editDateInOpenCard(_ mode: DateFieldMode, addingReminder: Bool = false) -> Bool {
        guard let id = model.expandedID, model.orderedSelection == [id], makeInlineDatePicker != nil,
              !TaskListModel.isPendingID(id) else { return false }
        beginDateEditing(mode)
        if addingReminder, mode == .when {
            datePicker?.pickReminder()
            if let cell = expandedCell { datePanel.reposition(below: cell.dateInput) }
        }
        return true
    }

    private func beginDateEditing(_ mode: DateFieldMode) {
        guard let id = model.expandedID, let make = makeInlineDatePicker else { return }
        commitDraft()
        if tagEditingID != nil { endTagEditing() }
        let previous = dateEditing
        dateEditing = (id, mode)
        registerCardPopup { [weak self] in [self?.expandedCell?.dateInput].compactMap { $0 } }
        if previous?.id != id || previous?.mode != mode {
            datePanel.hide()
            datePicker = make([id], mode) { [weak self] in self?.cardDidEndDateEditing(id, focusList: true) }
        }
        // 换输入框（计划 → 截止日期）会让原来那个失去焦点：这不是「点了别处」。
        reloadingCard = true
        defer { reloadingCard = false }
        expandedCell?.setDateEditing(nil)
        focusDateField()
    }

    /// 日期输入框重新拿到焦点，下拉列表挂在它下面。
    private func focusDateField() {
        guard let cell = expandedCell, let editing = dateEditing, let picker = datePicker else { return }
        cell.setDateEditing(editing.mode)
        wireDateField(cell)
        cell.layoutSubtreeIfNeeded()
        view.window?.layoutIfNeeded()
        let field = cell.dateInput.field
        if field.currentEditor() == nil || view.window?.firstResponder !== field.currentEditor() { cell.dateInput.focus() }
        picker.setText(field.stringValue)
        datePanel.show(picker, below: cell.dateInput)
    }

    private func wireDateField(_ cell: TaskCellView) {
        let id = cell.rowID
        cell.dateInput.onChange = { [weak self, weak cell] text in
            guard let self, let cell, let picker = datePicker else { return }
            picker.setText(text)
            datePanel.reposition(below: cell.dateInput)
        }
        cell.dateInput.onCommand = { [weak self, weak cell] selector in
            guard let self, let cell, let picker = datePicker else { return false }
            let handled = picker.perform(selector)
            if handled, dateEditing != nil { datePanel.reposition(below: cell.dateInput) }
            return handled
        }
        cell.dateInput.onCancel = { [weak self] in self?.cardDidEndDateEditing(id, focusList: true) }
        cell.dateInput.onEnd = { [weak self] in self?.cardDidEndDateEditing(id, focusList: false) }
    }

    /// 选完、Esc、✕（`focusList`：焦点回列表，卡片不收起）或点了别处。
    func cardDidEndDateEditing(_ id: TaskID, focusList: Bool) {
        guard !reloadingCard, dateEditing?.id == id else { return }
        endDateEditing()
        if focusList { view.window?.makeFirstResponder(table) }
    }

    private func endDateEditing() {
        guard dateEditing != nil else { return }
        dateEditing = nil
        unregisterCardPopup()
        datePicker = nil
        datePanel.hide()
        expandedCell?.setDateEditing(nil)
    }

    /// 卡片里的日期、标签编辑登记成弹出层：输入框（`inputs`：日期输入框；标签输入框和胶囊那一行）和两个下拉列表算在里面。
    private func registerCardPopup(_ inputs: @escaping () -> [NSView]) {
        guard cardPopup == nil else { return }
        let dropdowns: [NSWindow] = [datePanel, tagPanel]
        cardPopup = popupStack.open(windows: dropdowns, kind: .popover, takesKey: false, over: nil, contains: { window, point in
            if dropdowns.contains(where: { $0 === window }) { return true }
            return inputs().contains { $0.window === window && !$0.isHidden && $0.convert($0.bounds, to: nil).contains(point) }
        }) { [weak self] _ in
            guard let self else { return }
            cardPopup = nil
            // 点了别处：结束编辑，卡片不收起；这一下被吞掉了，焦点回列表（和 Esc 一样）。
            if let id = dateEditing?.id { cardDidEndDateEditing(id, focusList: true) }
            if let id = tagEditingID { cardDidEndTagEditing(id, focusList: true) }
        }
    }

    private func unregisterCardPopup() {
        guard let cardPopup, dateEditing == nil, tagEditingID == nil else { return }
        self.cardPopup = nil
        popupStack.remove(cardPopup)
    }

    var cardPopupForTesting: PopupStack.Entry? { cardPopup }

    var datePanelForTesting: NSWindow? { datePanel.picker == nil ? nil : datePanel }
    public var dateDropdownForTesting: AnyObject? { datePicker }

    /// 清单图标：新建第一项并聚焦。
    func cardDidRequestChecklist(_ id: TaskID) {
        guard model.expandedID == id else { return }
        addChecklistToOpenCard()
    }

    /// 停输 300ms 自动保存（T03）；切列表、多选、收起会更早提交，之后这里取到的是空修改。
    private func scheduleDraftSave() {
        draftTimer?.cancel()
        let delay = draftSaveDelay
        draftTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.commitDraft()
        }
    }

    /// 立即提交卡片里未保存的修改。
    public func commitDraft() {
        draftTimer?.cancel()
        if let edit = model.saveDraft() { submit(edit) }
        reloadIfDeferred()
    }

    private func submit(_ edit: TaskEdit) {
        guard let store, let currentView else { return }
        do {
            if edit.isNew {
                // 第一次有内容才入库（UX01：空白新建不存、不占撤销）。
                let id = if edit.isNote, let store = store as? NoteCreating {
                    try store.createNote(title: edit.title ?? "", notes: edit.notes ?? "", in: currentView, after: edit.after)
                } else {
                    try store.create(title: edit.title ?? "", notes: edit.notes ?? "", in: currentView, after: edit.after)
                }
                // 正在编辑的单元格还带着占位 ID：组字期间重载推迟了、或变更通知晚到时它不会被重建，
                // 之后的输入按占位 ID 交来会被当成别的行丢掉（上屏的字不进草稿）。先记下它，入库后换成真实 ID。
                let editing = cell(of: edit.id)
                // create 会同步发出变更通知，重查可能已把真实行带进表格，同一任务就有占位行和真实行两行。
                // adopt 保留用户正在编辑的占位行、删掉重复的真实行。只告诉表格删了那一行：
                // 不能 reloadData——它会重建正在编辑的单元格，打断输入、把已输入的文字整段选中。
                // 行数变了又不告诉表格，表格会按旧行数排版，读到不存在的行就越界崩溃。
                if let removed = model.adopt(pending: edit.id, as: id) {
                    table.removeRows(at: IndexSet(integer: removed), withAnimation: [])
                }
                if editing?.rowID == edit.id { editing?.rowID = id }
            } else {
                try store.edit(edit.id, title: edit.title, notes: edit.notes)
            }
        } catch {
            onError?(error)
        }
    }

    // MARK: 键盘

    /// 列表能执行的命令目录 ID（core/fixtures/commands/catalog.json）。按键由 B4 的 CommandRouter
    /// 分派，以命令 ID 调 `perform`；列表自己不再拦截快捷键。
    public static let commandIDs: Set<String> = [
        "todo.create", "todo.create_below", "note.create", "todo.open", "todo.save_close", "todo.complete", "todo.cancel",
        "todo.delete", "todo.move", "todo.move_up", "todo.move_down", "todo.move_top", "todo.move_bottom",
        "select.first", "select.last", "select.extend_up", "select.extend_down", "select.extend_top",
        "select.extend_bottom", "select.all",
    ]

    /// 按命令 ID 执行。返回 false 表示这个列表不处理该命令。
    @discardableResult
    public func perform(commandID: String) -> Bool {
        dismissMovedOut()
        switch commandID {
        case "todo.create", "todo.create_below": createTask()
        case "note.create": if store is NoteCreating { createTask(note: true) }
        case "todo.open": toggleExpanded()
        case "todo.save_close": collapseCard()
        case "todo.complete": toggleStatus(model.orderedSelection, cancel: false)
        case "todo.cancel": toggleStatus(model.orderedSelection, cancel: true)
        case "todo.delete": deleteSelection()
        case "todo.move": requestMove()
        case "todo.move_up": nudgeSelection(by: -1)
        case "todo.move_down": nudgeSelection(by: 1)
        case "todo.move_top": moveSelectionToEdge(top: true)
        case "todo.move_bottom": moveSelectionToEdge(top: false)
        case "select.first": selectEdge(top: true, extend: false)
        case "select.last": selectEdge(top: false, extend: false)
        case "select.extend_up": extendSelection(by: -1)
        case "select.extend_down": extendSelection(by: 1)
        case "select.extend_top": selectEdge(top: true, extend: true)
        case "select.extend_bottom": selectEdge(top: false, extend: true)
        case "select.all": selectIDs(Set(model.taskRows.map(\.id)))
        default: return false
        }
        return true
    }

    /// 选中的任务，按列表顺序（批量命令用）。
    public var selection: [TaskID] { model.orderedSelection }

    /// 选中的项目分组标题（G2）；选中的是任务或什么都没选时为 nil。
    public var selectedHeading: String? { model.selectedHeading }

    /// 选中一个分组标题（读屏、测试和 ··· 菜单的「新建任务」用）。
    public func selectHeading(_ id: String) {
        guard let row = model.rows.first(where: { $0.headingID == id }) else { return }
        selectIDs([row.id])
    }

    /// 选中这些行（"在所属列表中显示"、快速查找跳到任务）。
    public func selectIDs(_ ids: Set<TaskID>) {
        bringIn(ids)
        if let edit = model.select(ids) { submit(edit) }
        syncCardChecklist()
        applySelection()
        if let first = model.rows.firstIndex(where: { ids.contains($0.id) }) { table.scrollRowToVisible(first) }
        onModelChange(model)
    }

    /// ⌥↑ / ⌥↓ 选第一项 / 最后一项；⌥⇧↑ / ⌥⇧↓ 从当前选中扩展到顶部 / 底部。
    private func selectEdge(top: Bool, extend: Bool) {
        let ids = model.taskRows.map(\.id)
        guard let edge = top ? ids.first : ids.last else { return }
        guard extend, let anchor = (top ? model.orderedSelection.last : model.orderedSelection.first),
              let from = ids.firstIndex(of: anchor), let to = ids.firstIndex(of: edge) else {
            selectIDs([edge])
            return
        }
        selectIDs(Set(ids[min(from, to)...max(from, to)]))
    }

    /// ⇧↑ / ⇧↓：向上 / 向下多选一行。
    private func extendSelection(by delta: Int) {
        let ids = model.taskRows.map(\.id)
        let selected = model.orderedSelection
        guard let first = selected.first.flatMap(ids.firstIndex(of:)),
              let last = selected.last.flatMap(ids.firstIndex(of:)) else {
            if let start = delta < 0 ? ids.last : ids.first { selectIDs([start]) }
            return
        }
        let next = delta < 0 ? first - 1 : last + 1
        guard ids.indices.contains(next) else { return }
        selectIDs(Set(selected).union([ids[next]]))
    }

    /// ⌘↑ / ⌘↓（UI06、UX11）。
    public func nudgeSelection(by direction: Int) {
        let ids = model.orderedSelection
        guard !ids.isEmpty, currentView?.allowsManualOrder ?? true else { return }
        commitDraft()
        var probe = model
        guard let moved = probe.nudge(ids, by: direction), acceptsReorder(ids, into: moved.section) else { return }
        model = probe
        finishMove(moved)
    }

    /// ⌥⌘↑ / ⌥⌘↓。
    public func moveSelectionToEdge(top: Bool) {
        let ids = model.orderedSelection
        guard !ids.isEmpty, currentView?.allowsManualOrder ?? true else { return }
        commitDraft()
        var probe = model
        guard let moved = probe.moveToEdge(ids, top: top), acceptsReorder(ids, into: moved.section) else { return }
        model = probe
        finishMove(moved)
    }

    /// 领域页的「计划」「某天」组（N8）：Things 的计划按日子排，拖进去不会设日期，所以不接受；
    /// 组里的行也不能拖出来变成现在的项（改日期用 When）。别的分组照旧。
    func acceptsReorder(_ ids: [TaskID], into section: TaskSection.Kind) -> Bool {
        guard !TaskListModel.isLaterSection(section) else { return false }
        // 重复的下一期没有对应的任务，在一天里没有顺序可排（N34）；改日子在计划里拖，或用 When。
        guard store.map({ currentView?.day(today: $0.today) }) ?? nil == nil
            || !ids.contains(where: { tasks[$0]?.repeatBadge?.isForecast == true }) else { return false }
        return !model.rows.contains { $0.kind == .task && ids.contains($0.id) && TaskListModel.isLaterSection($0.section) }
    }

    /// 拖到 `toIndex`（NSTableView 的放置位置）接不接受（测试也用它）。
    func acceptsReorder(_ ids: [TaskID], toIndex: Int) -> Bool {
        acceptsReorder(ids, into: model.section(forDropAt: toIndex))
    }

    /// 拖拽和键盘共用的收尾：写进数据源，选中原行，焦点不丢，播报新位置。
    private func finishMove(_ result: MoveResult) {
        table.reloadData()
        applySelection()
        if let first = result.ids.first, let row = model.rows.firstIndex(where: { $0.id == first }) {
            table.scrollRowToVisible(row)
        }
        onModelChange(model)
        onMove(result)
        if let store, currentView == .upcoming, let day = result.section.plannedDay(today: store.today), let onRedateDropped {
            // 要问的（N27）：答了以后再播报。
            guard onRedateDropped(result.ids, .when(.on(day, evening: false))) else { return }
        } else if let store, let currentView {
            run { try store.move(result.ids, in: currentView, to: result.section, after: result.after, before: result.before) }
        }
        announceMoved(result.ids)
    }

    /// 播报移动后的位置。
    public func announceMoved(_ ids: [TaskID]) {
        guard let first = ids.first, let text = model.positionDescription(of: first) else { return }
        announce(ids.count > 1 ? L10n.format("announce.moved_many_at", ids.count, text) : text)
    }

    public func announce(_ text: String) {
        lastAnnouncement = text
        NSAccessibility.post(element: table, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// ⌘K 完成选中项；全部已完成时重开。⌥⌘K 取消（T09 批量完成）。笔记没有完成状态，跳过（N31）。
    public func toggleStatus(_ ids: [TaskID], cancel: Bool) {
        let ids = ids.filter { tasks[$0]?.isNote != true }
        guard let store, !ids.isEmpty else { return }
        commitDraft()
        let target: TaskStatus = cancel ? .canceled : .completed
        let allDone = ids.allSatisfy { tasks[$0]?.status == target }
        // 命令提交后列表立刻重查，预测行会被副本替换：先记下第一行。
        let firstRow = ids.first.flatMap { tasks[$0] }
        // 立即移入日志：勾上的行先留在原处（显示勾和划线），等一会儿再淡出收起（L4，Things）。
        // 等的时候再点一下（重开）：重查结果里又有它，restoreLeaving 就不再让它离开。
        if !allDone, (try? (store as? LogModeReading)?.logMode()) == .immediate {
            model.beginLeaving(ids, as: target)
        }
        if !allDone, let onConfirmClose {
            let revision = (store as? RevisionReporting)?.revision
            onConfirmClose(ids, target)
            // 询问框里选了「取消操作」：什么都没写，也不播报，也不离开。
            if let revision, revision == (store as? RevisionReporting)?.revision {
                _ = model.finishLeaving()
                return
            }
        } else {
            run { try store.setStatus(ids, allDone ? .open : target) }
        }
        if !model.leaving.isEmpty { scheduleLeaving() }
        if let firstRow {
            let title = firstRow.title
            // 计划里勾选副本、预测行：提示提前完成了哪一期（§5.1），可撤销。
            let early = firstRow.repeatBadge?.occurrence.flatMap { day in
                !allDone && !cancel && ids.count == 1 && day > (store.today) ? day : nil
            }
            let text = if let early {
                L10n.format("repeat.completed_early", RowFormat.monthDay(early))
            } else if allDone {
                L10n.format("announce.reopened", title)
            } else if ids.count > 1 {
                L10n.format(cancel ? "announce.canceled_many" : "announce.completed_many", ids.count)
            } else {
                L10n.format(cancel ? "announce.canceled" : "announce.completed", title)
            }
            announce(text)
        }
    }

    /// 等 `logDelay` 后把离开的行移走；再勾一行时从头计时，几行一起走（Things 连着勾几项也是一起收起）。
    private func scheduleLeaving() {
        leavingTimer?.cancel()
        let delay = logDelay
        leavingTimer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.finishLeaving()
        }
    }

    private func finishLeaving() {
        leavingTimer = nil
        let indexes = model.finishLeaving()
        guard !indexes.isEmpty else { return }
        let animated = !reduceMotion()
        onRowsLeaveForTesting?(animated)
        if table.numberOfRows == model.rows.count + indexes.count {
            onLeaveRemovalForTesting?(LeaveRemoval(indexes: indexes.sorted(), animated: animated))
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = animated ? 0.25 : 0
                table.removeRows(at: IndexSet(indexes), withAnimation: animated ? [.effectFade, .slideUp] : [])
            }
            applySelection()
        } else {
            reloadPreservingScroll()
        }
        onSelectionChange?()
    }

    func isLeavingForTesting(_ id: TaskID) -> Bool { model.leaving.contains { $0.id == id } }

    /// ⌫ 删除选中项（移到垃圾箱），选中下一行。
    public func deleteSelection() {
        guard let store, currentView != .trash else { return }
        let ids = model.orderedSelection
        guard !ids.isEmpty else { return }
        commitDraft()
        model.collapse()
        let visible = model.taskRows.map(\.id)
        let last = visible.lastIndex { ids.contains($0) } ?? 0
        let next = visible.dropFirst(last + 1).first { !ids.contains($0) }
            ?? visible.prefix(last).last { !ids.contains($0) }
        model.select(next.map { [$0] } ?? [])
        syncCardChecklist()
        run { try store.delete(ids) }
        applySelection()
        announce(ids.count > 1 ? L10n.format("announce.deleted_many", ids.count) : L10n["announce.deleted"])
    }

    /// ⌘N / Space：新建任务，选中项存在时插在其下方，然后展开卡片编辑标题。`note`：新建笔记（N31）。
    public func createTask(note: Bool = false) {
        guard store != nil, let currentView, currentView.allowsCreate else { return }
        commitDraft()
        let after = model.orderedSelection.last.flatMap { TaskListModel.isPendingID($0) ? nil : $0 }
        if let edit = model.insertPending(after: after, heading: model.selectedHeading, note: note) { submit(edit) }
        syncCardChecklist()
        // 新行还不在数据源里：整表重载，再把焦点放进卡片标题。
        table.reloadData()
        applySelection()
        if let row = expandedRowIndex {
            table.scrollRowToVisible(row)
            focusCard(row: row)
        }
        onModelChange(model)
    }

    /// ⇧⌘M。
    public func requestMove() {
        let ids = model.orderedSelection
        guard !ids.isEmpty else { return }
        commitDraft()
        onRequestMove?(ids)
    }

    /// 移动菜单（I2）选了一个目标：一个命令、一个撤销组。移出了当前列表的项原来的位置上出现「已移出」。
    /// 返回新建的项目 ID（「新建项目“…”」）。
    @discardableResult
    public func move(_ ids: [TaskID], toTarget target: MoveTarget) -> String? {
        guard let store = store as? TargetMoving, !ids.isEmpty else { return nil }
        commitDraft()
        dismissMovedOut(reload: false)
        let index = model.rows.firstIndex { ids.contains($0.id) }
        var created: String?
        run { created = try store.move(ids, toTarget: target) }
        view.window?.makeFirstResponder(table)
        let gone = ids.filter { id in !model.rows.contains { $0.id == id } }
        if let index, !gone.isEmpty, let currentView {
            showMovedOut(count: gone.count, from: currentView, at: index)
        }
        announce(ids.count > 1 ? L10n.format("announce.moved_many", ids.count) : L10n["announce.moved"])
        return created
    }

    private func showMovedOut(count: Int, from view: ViewID, at index: Int) {
        let name = view == .inbox ? L10n["move.moved_out_inbox"] : title(of: view)
        let title = count == 1 ? L10n.format("move.moved_out_one", name) : L10n.format("move.moved_out_many", count, name)
        showNotice(title, at: index)
        announce(title)
    }

    /// 任务转换为笔记，或反过来（N31）：行留在原处、照旧选中。打开的卡片先存好收起：清单会接到备注后面，
    /// 卡片里的旧草稿再存一次就把它盖掉了。
    public func convertInPlace(_ ids: [TaskID], announcing text: String, by command: () throws -> Void) rethrows {
        collapseCard()
        dismissMovedOut()
        try command()
        selectIDs(Set(ids))
        announce(text)
    }

    /// 几个任务转换为项目（N33）：留在这个列表，看得见的新项目选中。有的不再属于这个列表（收件箱、项目里的任务）时，
    /// 原来的位置上说一声它们变成了什么，和移动一样。
    public func convert(_ ids: [TaskID], by command: () throws -> Void) rethrows {
        commitDraft()
        dismissMovedOut()
        let index = model.rows.firstIndex { ids.contains($0.id) }
        try command()
        selectIDs(Set(ids))
        let text = L10n.format("announce.converted_many", ids.count)
        if let index, !Set(ids).isSubset(of: model.rows.map(\.id)) { showNotice(text, at: index) }
        announce(text)
    }

    /// 列表里的一行「…… [好]」：过几秒、下一个操作、换列表时去掉。
    private func showNotice(_ title: String, at index: Int) {
        movedOut = (title, index)
        model.insertNotice(title, at: index)
        reloadPreservingScroll()
        movedOutTimer?.cancel()
        let delay = movedOutDuration
        movedOutTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.dismissMovedOut()
        }
    }

    /// 「好」、过了几秒、下一个操作、换列表：去掉「已移出」。
    public func dismissMovedOut(reload: Bool = true) {
        movedOutTimer?.cancel()
        movedOutTimer = nil
        guard movedOut != nil else { return }
        movedOut = nil
        model.removeNotice()
        if reload { reloadPreservingScroll() }
    }

    /// 行的右键菜单：每一项发一条命令（onRequestCommand），和菜单栏、快捷键是同一条路。
    /// 分组标题行是它 ··· 菜单里的那些（Things 的分组标题右键也是）。
    func contextMenu(forRow row: Int) -> NSMenu? {
        guard row >= 0, row < model.rows.count else { return nil }
        let r = model.rows[row]
        if r.kind == .header, case .heading(let heading, _) = r.section, heading != TaskListModel.pendingHeadingID {
            return headingContextMenu(heading)
        }
        guard r.kind == .task, !TaskListModel.isPendingID(r.id) else { return nil }
        if !model.selectedIDs.contains(r.id) { selectIDs([r.id]) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in contextMenuItems() {
            if item.command == "repeat.set", let sub = repeatSubmenu() {
                // N13，Things 3.23：「Control-click the to-do and choose Repeat → Create Next Copy」。
                // 有子菜单的项旁边画不出快捷键：⇧⌘R 显示在「修改规则…」上（模板上 ⇧⌘R 打开的就是它；Things 3.22.4
                // 「Restored the Shift+Cmd+R shortcut for Repeat > Reschedule」），同一张键位表。
                if let edit = sub.items.first(where: { $0.title == L10n["repeat.menu.edit"] }),
                   let chord = keymap.binding(for: "repeat.set")?.chords.first {
                    edit.keyEquivalent = chord.menuKeyEquivalent
                    edit.keyEquivalentModifierMask = chord.menuModifierMask
                }
                let parent = NSMenuItem(title: L10n["repeat.title"], action: nil, keyEquivalent: "")
                parent.submenu = sub
                menu.addItem(parent)
            } else {
                menu.addItem(menuItem(item))
            }
        }
        return menu
    }

    /// 选中的都是模板或计划里的期次时，行菜单的「重复」是子菜单：一项时和卡片的规则菜单一样，
    /// 几项时只有暂停、恢复、停止（文章：可以一起暂停、恢复、停止，不能一起改规则）。其余情况 nil（照旧「重复…」）。
    private func repeatSubmenu() -> NSMenu? {
        guard let reader = store as? RepeatReading else { return nil }
        let badges = model.orderedSelection.map { tasks[$0]?.repeatBadge }
        guard !badges.isEmpty, badges.allSatisfy({ $0?.isTemplate == true || $0?.isForecast == true }) else { return nil }
        let templates = model.orderedSelection.compactMap { id in tasks[id].map { $0.repeatBadge?.templateID ?? id } }
        if templates.count == 1 { return ruleMenu(for: templates[0], reader: reader) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (key, command) in [("repeat.menu.pause", "repeat.pause"), ("repeat.menu.resume", "repeat.resume"),
                               ("repeat.menu.stop", "repeat.stop")] {
            menu.addItem(RuleMenuItem(title: L10n[key]) { [weak self] in self?.onRequestCommand?(command) })
        }
        return menu
    }

    private func headingContextMenu(_ heading: String) -> NSMenu? {
        let actions = headingActions(heading)
        guard !actions.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in actions {
            let item = NSMenuItem(title: action.title, action: #selector(runHeadingContextAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [heading, action.id]
            menu.addItem(item)
        }
        return menu
    }

    @objc private func runHeadingContextAction(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        performHeadingAction(pair[1], on: pair[0])
    }

    /// 选中项的行菜单项（测试也用它）。
    public func contextMenuItems() -> [RowContextMenu.Item] {
        RowContextMenu.items(for: contextSelection())
    }

    /// 选中的行，数据是列表最近一次查到的。
    public var selectedRows: [TaskRow] { model.orderedSelection.compactMap { tasks[$0] } }

    private func contextSelection() -> RowContextMenu.Selection {
        let rows = selectedRows
        let todos = rows.filter { !$0.isProject }
        var s = RowContextMenu.Selection(count: max(rows.count, 1), projects: rows.count - todos.count)
        s.notes = rows.filter(\.isNote).count
        if todos.contains(where: { if case .project = $0.container { true } else { false } }) {
            s.container = .project
        } else if todos.contains(where: { if case .area = $0.container { true } else { false } }) {
            s.container = .area
        }
        s.revealable = todos.contains { row in
            switch row.container {
            case .project(let p): currentView != .project(p)
            case .area(let a): currentView != .area(a)
            case .none: false
            }
        }
        s.closed = !rows.isEmpty && rows.allSatisfy { $0.status != .open }
        s.trashed = currentView == .trash
        return s
    }

    /// 行菜单右边显示的快捷键：和菜单栏同一张键位表（只显示；按键仍由分派器处理）。
    public var keymap: MacKeymap = .standard

    private func menuItem(_ item: RowContextMenu.Item) -> NSMenuItem {
        if item.isSeparator { return .separator() }
        let menuItem = NSMenuItem(title: item.title, action: #selector(runContextCommand(_:)), keyEquivalent: "")
        menuItem.target = self
        menuItem.representedObject = item.command
        if let command = item.command {
            menuItem.isEnabled = isCommandEnabled?(command) ?? true
            if let binding = keymap.binding(for: command), !binding.isGlobal, let chord = binding.chords.first {
                menuItem.keyEquivalent = chord.menuKeyEquivalent
                menuItem.keyEquivalentModifierMask = chord.menuModifierMask
            }
        }
        switch item.special {
        case .share:
            menuItem.action = nil
            menuItem.submenu = shareMenu(title: item.title)
        case .askSiri:
            menuItem.action = #selector(askSiri(_:))
            menuItem.isEnabled = onAskSiri != nil
        case nil: break
        }
        if !item.submenu.isEmpty {
            let sub = NSMenu(title: item.title)
            sub.autoenablesItems = false
            for child in item.submenu { sub.addItem(self.menuItem(child)) }
            menuItem.submenu = sub
            menuItem.action = nil
        }
        return menuItem
    }

    // MARK: 共享 ›

    /// 发给邮件、信息的文字，和「拷贝为纯文本」是同一段（N30）。
    var shareText: String {
        (try? (store as? ItemCopying)?.copyAsText(model.orderedSelection, deadlineLabel: L10n["copy_as.deadline"])) ?? ""
    }

    /// 系统的共享子菜单：拷贝、拷贝为 JSON（N30，Things 3.26）、拷贝链接（N26，Things 的 Copy Link）、能接纯文本的常用服务（邮件、信息、隔空投送），最后是系统共享面板「更多…」。
    private func shareMenu(title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        // N41：问问 Siri 在最前面，和拷贝、共享服务之间一条分隔线。
        let extras = RowContextMenu.shareExtras
        for extra in extras { menu.addItem(menuItem(extra)) }
        if !extras.isEmpty { menu.addItem(.separator()) }
        for (title, command) in [("command.edit.copy", "edit.copy_text"), ("command.edit.copy_json", "edit.copy_json"),
                                 ("command.edit.copy_link", "edit.copy_link")] {
            menu.addItem(menuItem(RowContextMenu.Item(title: L10n[title], command: command)))
        }
        let text = shareText
        let services: [NSSharingService.Name] = [.composeEmail, .composeMessage, .sendViaAirDrop]
        let available = services.compactMap { NSSharingService(named: $0) }.filter { $0.canPerform(withItems: [text]) }
        if !available.isEmpty { menu.addItem(.separator()) }
        for service in available {
            let item = NSMenuItem(title: service.menuItemTitle, action: #selector(performShare(_:)), keyEquivalent: "")
            item.target = self
            item.image = service.image
            item.representedObject = service
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let more = NSSharingServicePicker(items: [text]).standardShareMenuItem
        more.title = L10n["menu.row.share.more"]
        menu.addItem(more)
        return menu
    }

    @objc private func askSiri(_ sender: NSMenuItem) {
        onAskSiri?(model.orderedSelection)
    }

    @objc private func performShare(_ sender: NSMenuItem) {
        (sender.representedObject as? NSSharingService)?.perform(withItems: [shareText])
    }

    @objc private func runContextCommand(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? String else { return }
        if command == "nav.reveal", NSApp.currentEvent?.modifierFlags.contains(.option) == true,
           let id = model.orderedSelection.first, let onRevealInNewWindow {
            onRevealInNewWindow(id)
            return
        }
        // 弹窗挂在被点的那一行下面（E2：有选中项时挂在第一个选中的行上）。
        onRequestCommand?(command)
    }

    /// 「已移出」那一条的文字；没有时为 nil。
    public var movedOutTitle: String? { model.notice?.title }

    /// 移动弹窗确认后调用：移到另一个列表，焦点回到列表。
    public func move(_ ids: [TaskID], to destination: MoveDestination) {
        guard let store else { return }
        commitDraft()
        var moved = true
        if let when = destination.when(today: store.today), let onRedate {
            moved = onRedate(ids, .when(when))
        } else {
            run { try store.move(ids, to: destination) }
        }
        view.window?.makeFirstResponder(table)
        if moved { announce(ids.count > 1 ? L10n.format("announce.moved_many", ids.count) : L10n["announce.moved"]) }
    }

    // MARK: 拖拽排序

    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        if let writer = headingPasteboardWriter(row: row) { return writer }
        guard row < model.rows.count, model.rows[row].kind == .task else { return nil }
        let item = NSPasteboardItem()
        item.setString(model.rows[row].id, forType: .errandIDs)
        return item
    }

    public func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                          willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        commitDraft()
        isDragging = true
        hideHoverDates()
    }

    private func hideHoverDates() {
        table.enumerateAvailableRowViews { rowView, _ in
            (rowView.view(atColumn: 0) as? TaskCellView)?.setHovered(false)
        }
    }

    public func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                          proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        if let currentView, !currentView.allowsManualOrder, currentView != .upcoming { return [] }
        // 别的窗口拖来的（N3）：项目行不进列表（只能拖到侧边栏的领域上，K4）。
        guard acceptsForeign(info) else { return [] }
        // 只允许插在行与行之间；放到分组标题上等于放进这个分组的顶部
        var target = row
        if op == .on {
            if row < model.rows.count, model.rows[row].kind == .header { target = row + 1 }
            tableView.setDropRow(target, dropOperation: .above)
        }
        let ids = (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: .errandIDs) }
        guard model.rows.isEmpty || acceptsReorder(ids, toIndex: target) else {
            highlightDropSection(nil)
            return []
        }
        highlightDropSection(model.rows.isEmpty ? nil : model.section(forDropAt: target))
        return .move
    }

    public func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                          endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
        highlightDropSection(nil)
    }

    /// 拖动时这个分组是不是放置目标（标题变成强调色）。
    func isDropTarget(_ section: TaskSection.Kind) -> Bool { dropSection == section }

    private func highlightDropSection(_ section: TaskSection.Kind?) {
        let hasHeader = section.map { s in model.rows.contains { $0.kind == .header && $0.section == s } } ?? false
        let next = hasHeader ? section : nil
        guard next != dropSection else { return }
        let changed = IndexSet(model.rows.indices.filter {
            model.rows[$0].kind == .header && (model.rows[$0].section == dropSection || model.rows[$0].section == next)
        })
        dropSection = next
        table.reloadData(forRowIndexes: changed, columnIndexes: [0])
    }

    public func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                          dropOperation: NSTableView.DropOperation) -> Bool {
        highlightDropSection(nil)
        if let heading = info.draggingPasteboard.pasteboardItems?.first?.string(forType: .errandHeading) {
            return dropHeading(heading, atRow: row)
        }
        let ids = (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: .errandIDs) }
        // 别的窗口拖来的任务（N3）先作为行插到放下的位置，再和列表内拖动一样交给数据源：
        // 核心的排序命令把它们收进这个列表（移动菜单、日期命令的效果），一次放下一个撤销组。
        guard acceptsForeign(info), acceptsReorder(ids, toIndex: row) else { return false }
        model.insertRows(foreignRows(ids), at: row)
        let known = Set(model.taskRows.map(\.id))
        let movable = ids.filter(known.contains)
        guard !movable.isEmpty else { return false }
        model.select(Set(movable))
        syncCardChecklist()
        let result = model.move(ids: movable, toIndex: row)
        finishMove(result)
        return true
    }

    private func title(of view: ViewID) -> String {
        (try? store?.query(view).title).flatMap { $0.isEmpty ? nil : $0 } ?? RowFormat.listTitle(view, today: store?.today ?? .today())
    }

    /// 应用层（窗口控制器、测试）读模型。
    public var modelForApp: TaskListModel { model }

    /// 应用层测试：模拟在卡片里打字。
    public func updateDraftForApp(title: String) {
        guard let id = model.draft?.id else { return }
        card(id, didChangeTitle: title)
    }

    /// 切换列表后让键盘焦点落在列表上。
    public var tableForFocus: NSView { table }

    /// 卡片里清单的行数变了：只改展开那一行的高度。
    func setChecklistRows(_ count: Int?) {
        // 没有清单项、也没点过清单图标：不留清单的高度（清单不显示）。
        let n = count.flatMap { checklistRowsToShow($0) }
        let dates = model.expandedID.map { TaskCellView.dateRows(for: tasks[$0]) } ?? 0
        // 换了卡片或收起：标签编辑跟着结束（H3），日期编辑也是（I3）。
        if tagEditingID != nil, tagEditingID != model.expandedID {
            tagEditingID = nil
            tagPanel.hide()
            unregisterCardPopup()
        }
        if let editing = dateEditing, editing.id != model.expandedID {
            dateEditing = nil
            datePicker = nil
            datePanel.hide()
            unregisterCardPopup()
        }
        // 标签行（H1、H3）：展开的那一行有标签时卡片高一行，胶囊换行时每行高一行；编辑时输入框跟在胶囊后面也占位置。
        let titles = model.expandedID.flatMap { id in model.rows.first { $0.id == id }?.tagTitles } ?? []
        let width = table.tableColumns.first.map(\.width).flatMap { $0 > 0 ? $0 : nil } ?? table.bounds.width
        let tags = TaskCellView.tagLines(titles: titles, editing: tagEditingID != nil, cellWidth: width)
        guard model.expandedChecklistRows != n || model.expandedDateRows != dates || model.expandedTagLines != tags else { return }
        model.expandedChecklistRows = n
        model.expandedDateRows = dates
        model.expandedTagLines = tags
        if let row = expandedRowIndex { table.noteHeightOfRows(withIndexesChanged: [row]) }
    }

    // MARK: 测试入口

    var modelForTesting: TaskListModel { model }

    /// 原地编辑分组标题（N4）改模型：改完重载表格、还原选择，卡片要提交的修改照常提交。
    func updateModel(_ change: (inout TaskListModel) -> TaskEdit?) {
        if let edit = change(&model) { submit(edit) }
        syncCardChecklist()
        reloadPreservingScroll()
        onModelChange(model)
        onSelectionChange?()
    }
    var tableForTesting: NSTableView { table }
    /// 应用层测试：现在的行 ID、打开的卡片、某一行的单元格。
    public var rowIDsForTesting: [String] { model.rows.map(\.id) }
    public func contextMenuForTesting(row: Int) -> NSMenu? { contextMenu(forRow: row) }
    public var expandedIDForTesting: TaskID? { model.expandedID }
    func cellView(_ id: TaskID) -> TaskCellView? {
        guard let row = model.rows.firstIndex(where: { $0.id == id }) else { return nil }
        return table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView
    }
    public func cellForTesting(_ id: TaskID) -> CardRepeatProbe? { cellView(id).map(CardRepeatProbe.init) }
}

/// 卡片里弹窗可以挂的地方（E2）。只读卡片已有的视图，不改卡片本身。
extension TaskCellView {
    /// 从键盘或菜单对打开的卡片发命令：日期类挂在日期行上（还没有日期时挂在日历图标上），其余挂在各自的图标上。
    func anchorView(for command: String) -> NSView? {
        let when: NSView = whenRow.isHidden ? addWhenButton : whenRow
        switch command {
        case "when.jump_start", "when.set": return when
        case "deadline.set": return deadlineRow.isHidden ? addDeadlineButton : deadlineRow
        case "reminder.set": return when
        case "repeat.set", "repeat.edit": return repeatChip.isHidden ? when : repeatChip
        case "tags.edit": return cardTagRow.isHidden ? addTagsButton : cardTagRow
        case "todo.move": return moveButton
        default: return nil
        }
    }
}

/// 带闭包的菜单项（规则菜单），省掉每项一个 @objc 方法。
final class RuleMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}

/// 应用层测试看卡片里和重复有关的控件（TaskCellView 不公开）。
@MainActor
public struct CardRepeatProbe {
    let cell: TaskCellView
    public var ruleButton: NSButton { cell.ruleButton }
    public var repeatChip: NSButton { cell.repeatChip }
    public func ruleMenu() -> NSMenu { cell.ruleMenu() }
}
