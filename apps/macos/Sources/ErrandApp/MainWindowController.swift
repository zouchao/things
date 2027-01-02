// 主窗口（ui-design §3、UI01）：侧边栏 + 列表 + 底部工具栏。窗口控制器负责：
// - 把 B4 的 FocusContext 填好（第一响应者、选中数、最上层弹窗、组字），CommandRouter 据此分派；
// - 窗口尺寸只交给 AppKit 的自动保存；侧边栏的收起、展开只交给分栏视图（窄窗口自动收起、变宽自动展开，
//   菜单 显示 ▸ 显示边栏 随时找回）。以前四套机制同时决定尺寸、互相打架，窗口总以最小尺寸打开、侧边栏丢失；
// - 主列表最大 720 居中，但不限制窗口本身能拉多宽；
// - 点到列表外（侧边栏、工具栏、空白处）时收起卡片并提交（B3 §7 第 8 条）；
// - 弹窗：快速查找、移动、标签、重复、日期、导航都是没有箭头的面板（J3 的 Jump Start，L4 推广到全部：AnchoredPanel）；确认框是 NSAlert。
// - 多窗口（M2）：右上角的 New Window 按钮、⌘ 点项目和领域、⌘↩ 都经 onNewWindow 交给应用再开一个窗口；
//   多开的窗口（releasesOnClose）关了就退订数据源、释放自己。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandIntents
import ErrandList
import ErrandPlatform
import ErrandQuickFind
import ErrandSidebar
import ErrandStore

@MainActor
public final class MainWindowController: NSWindowController, NSWindowDelegate, AppWindowActions {
    public let store: CoreTaskStore
    public let sidebar: SidebarController
    public let list: TaskListController
    public let localizer: Localizer
    public let dispatcher: KeyDispatcher
    private let content = ContentViewController()
    private let toolbar = BottomToolbarView()
    let headerBar: ListHeaderBar
    /// 列表顶上的「图标 + 列表名」（I1）。
    let titleView = ListTitleView()
    /// Slim Mode 时标题栏正中的「列表名 ⌃⌄」（K1）。
    let slimTitle = SlimTitleButton()
    /// 项目标题下面的 When、截止日、标签各一行（N15，Things）；领域只有标签行，别的列表不占高度。
    let headerFields = ProjectHeaderFields()
    /// 项目标题下面的备注（J2），在 headerFields 下面；别的列表藏起来、不占高度。
    let projectNotes: ProjectNotesView
    private var tagsWindow: TagsWindowController?
    private var split: NSSplitViewController!
    private var popoverKind: PopoverKind?
    public private(set) var quickFind: QuickFindController!
    /// 打开设置、帮助面板：交给 AppDelegate（它持有这些窗口）。
    public var onSettings: (() -> Void)?
    public var onShortcutHelp: (() -> Void)?
    /// 提醒（C4）：对账与权限请求；应用启动后设置。
    public var reminders: ReminderService?
    public var onReminderSettings: (() -> Void)?
    let reminderBanner: ReminderBanner
    /// 用户点了「知道了」时的状态：同样的未覆盖数量不再提示，错过汇总只显示一次。
    private var dismissedReminderStatus: ReminderStatus?
    public var handler: AppCommandHandler!
    /// 窗口右上角的 New Window 按钮（M2）。
    let newWindowButton: NewWindowButton
    /// 再开一个窗口显示这个列表（应用持有全部窗口）；返回新窗口，好在里面继续定位。
    public var onNewWindow: ((ViewID) -> MainWindowController?)?
    /// 成为 key 窗口、关掉（只有多开的窗口会真的关）：应用据此决定命令交给谁、什么时候放掉它。
    public var onBecomeKey: ((MainWindowController) -> Void)?
    public var onClose: ((MainWindowController) -> Void)?
    /// N2：移动、缩放、换列表、收起侧边栏、拖侧边栏边缘：应用（合并后）存窗口布局。
    public var onLayoutChange: ((MainWindowController) -> Void)?
    /// 第一个窗口关了只是隐藏：布局里不再有它。
    public var onHide: (() -> Void)?
    /// 关了就释放（多开的窗口）；第一个窗口关了只隐藏。
    private let releasesOnClose: Bool
    private var token: UInt64?

    public static let defaultContentSize = NSSize(width: 960, height: 640)

    /// `frameAutosaveName` 为 nil 时不记忆窗口尺寸和侧边栏状态：冒烟测试用它。
    /// 冒烟测试和正式应用共用 bundle ID，也就共用偏好；记下测试时的尺寸会留给用户。
    public init(store: CoreTaskStore, localizer: Localizer, dispatcher: KeyDispatcher, defaults: UserDefaults = .standard,
                frameAutosaveName: String? = "ErrandMain", releasesOnClose: Bool = false) {
        self.store = store
        self.localizer = localizer
        self.dispatcher = dispatcher
        self.releasesOnClose = releasesOnClose
        newWindowButton = NewWindowButton(localizer: localizer)
        headerBar = ListHeaderBar(localizer: localizer)
        projectNotes = ProjectNotesView(store: store)
        reminderBanner = ReminderBanner(localizer: localizer)
        sidebar = SidebarController(store: store, defaults: defaults)
        list = TaskListController(store: store, view: .today)
        let window = ErrandWindow(contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
                                   styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                   backing: .buffered, defer: false)
        window.title = ErrandApplication.name
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 560, height: 420) // ui-design §3
        window.isReleasedWhenClosed = false
        // N2：重启后的主窗口只由 Errand 按核心里的布局建（ErrandApplication.restoreWindows），系统的窗口恢复不参与。
        window.isRestorable = false
        super.init(window: window)
        window.delegate = self
        window.onFirstResponderChange = { [weak self] responder in self?.firstResponderChanged(responder) }

        handler = AppCommandHandler(store: store, window: self, list: { [weak self] in self?.list })
        quickFind = QuickFindController(
            localizer: localizer,
            search: { [store] query in
                // 核心句柄内部有锁，可以在后台调用，不阻塞主线程（B4 §6 第 1 条）。
                let hits = try await Task.detached { try store.search(query) }.value
                // 最多 8 条任务和几个分组标题：所在的项目或领域名逐条读。
                return await MainActor.run {
                    hits.compactMap { hit in
                        TaskHit.Kind(rawValue: hit.kind).map { kind in
                            let container: String? = switch kind {
                            case .todo, .note: (try? store.task(hit.id))?.containerTitle
                            case .heading: hit.projectID.flatMap { try? store.task($0).title }
                            case .area, .project, .tag: nil
                            }
                            return TaskHit(id: hit.id, kind: kind, title: hit.title, isOpen: !hit.isDone, inTitle: hit.inTitle,
                                           projectID: hit.projectID, container: container)
                        }
                    }
                }
            },
            typedDay: { [store, localizer] text in
                switch try? store.dayPage(text) {
                case .today: .today
                case .tomorrow: .tomorrow
                case .day(let day): .page(day.description, title: RowFormat.listTitle(.day(day), today: store.today, in: localizer))
                default: nil
                }
            },
            // N73：外部来源关掉（或这个窗口没接它）时，它那一页在快速查找里不出现。
            isJumpAvailable: { [weak self] jump in
                switch jump {
                case .jira: self?.list.jira?.isEnabled ?? false
                case .teams: self?.list.teams?.isEnabled ?? false
                case .calendar: self?.list.appleCalendar?.isEnabled ?? false
                default: true
                }
            },
            jump: { [weak self] destination in self?.jump(destination) },
            jumpInNewWindow: { [weak self] destination in self?.onNewWindow?(.today)?.jump(destination) })

        content.list = list
        content.toolbar = toolbar
        content.header = headerBar
        content.titleView = titleView
        content.projectNotes = projectNotes
        content.headerFields = headerFields
        headerFields.onWhen = { [weak self] row in self?.editCurrentList(from: row) { self?.pickWhen(for: $0, anchor: $1) } }
        headerFields.onDeadline = { [weak self] row in
            self?.editCurrentList(from: row) { self?.pickDeadline(for: $0, anchor: $1) }
        }
        headerFields.onClearDeadline = { [weak self] in self?.changeCurrentList { try $0.setDeadline($1, nil) } }
        headerFields.onApplyTag = { [weak self] tag in self?.changeCurrentList { try $0.editTags($1, add: [tag], remove: []) } }
        headerFields.onCreateTag = { [weak self] name in self?.changeCurrentList { try $0.createTag(name, on: $1) } }
        headerFields.onRemoveTag = { [weak self] tag in self?.changeCurrentList { try $0.editTags($1, add: [], remove: [tag]) } }
        headerFields.onReturnFocus = { [weak self] in self.map { _ = $0.window?.makeFirstResponder($0.list.tableForFocus) } }
        // ⇧⌘T：光标在项目、领域的标题里时跳到标签行（Things：文章 2785159）。键位表里 tags.edit 的那个键。
        titleView.onShortcut = { [weak self] press in
            guard let self, dispatcher.keymap.binding(for: "tags.edit")?.chords.contains(KeyChord(press.key, press.modifiers)) == true
            else { return false }
            headerFields.beginTagEditing()
            return true
        }
        projectNotes.onError = { [weak self] in self?.report($0) }
        projectNotes.onOpenLink = { [weak self] url, flags in self?.openLink(url, modifiers: flags) ?? false }
        content.banner = reminderBanner
        reminderBanner.onSettings = { [weak self] in self?.onReminderSettings?() }
        reminderBanner.onDismiss = { [weak self] in
            guard let self else { return }
            self.dismissedReminderStatus = self.reminders?.status
            self.reminderBanner.show(nil)
        }
        list.onRedate = { [weak self] ids, to in self?.redate(ids, to) != nil }
        list.onRedateDropped = { [weak self] ids, to in self?.handler.redateDropped(ids, to) ?? true }
        sidebar.onRedateDropped = { [weak self] ids, to in _ = self?.handler.redateDropped(ids, to) }
        list.onConfirmClose = { [weak self] ids, status in self?.handler.confirmClose(ids, status) }
        list.onConfirmRemaining = { [weak self] n in self?.confirmClose(remaining: n) ?? .none }
        list.onHeaderChange = { [weak self] _ in self?.refreshHeader() }
        slimTitle.target = self
        slimTitle.action = #selector(slimTitleClicked)
        newWindowButton.target = self
        newWindowButton.action = #selector(newWindowButtonClicked)
        headerBar.onFilter = { [weak self] pick in self?.list.pickTagFilter(pick) }
        headerBar.onRestoreHeading = { [weak self] id in self?.list.restoreArchivedHeading(id) }
        headerBar.onEmptyTrash = { [weak self] in self?.handler.perform("trash.empty") }
        headerBar.onSearch = { [weak self] text in self?.list.setExternalFilter(text) }
        toolbar.onPress = { [weak self] id in self?.handler.perform(id) }

        split = NSSplitViewController()
        let side = NSSplitViewItem(sidebarWithViewController: sidebar)
        side.minimumThickness = 200
        side.maximumThickness = 320
        side.canCollapse = true
        split.addSplitViewItem(side)
        split.addSplitViewItem(NSSplitViewItem(viewController: content))
        if let frameAutosaveName { split.splitView.autosaveName = "\(frameAutosaveName).split" }
        window.contentViewController = split
        // 标题栏透明、内容铺满：按钮放在标题栏的视图上（和红绿灯同一层），点击不会被当成拖窗口。
        if let titlebar = window.standardWindowButton(.closeButton)?.superview {
            slimTitle.translatesAutoresizingMaskIntoConstraints = false
            titlebar.addSubview(slimTitle)
            newWindowButton.translatesAutoresizingMaskIntoConstraints = false
            titlebar.addSubview(newWindowButton)
            NSLayoutConstraint.activate([
                slimTitle.centerXAnchor.constraint(equalTo: titlebar.centerXAnchor),
                slimTitle.centerYAnchor.constraint(equalTo: titlebar.centerYAnchor),
                newWindowButton.trailingAnchor.constraint(equalTo: titlebar.trailingAnchor, constant: -NewWindowButton.trailingInset),
                newWindowButton.centerYAnchor.constraint(equalTo: titlebar.centerYAnchor),
            ])
        }
        // 装内容视图时窗口会按内容调整尺寸，所以先定回默认尺寸，再恢复上次记下的尺寸。
        // 注意 setFrameAutosaveName 只登记名字、之后自动保存，不会恢复尺寸；恢复要靠 setFrameUsingName。
        // 先恢复、后登记：先登记的话，上面这些调整会立刻写进偏好，把上次的尺寸覆盖掉。
        window.setContentSize(Self.defaultContentSize)
        let restored = frameAutosaveName.map { window.setFrameUsingName($0) } ?? false
        if !restored { window.center() }
        if let frameAutosaveName { window.setFrameAutosaveName(frameAutosaveName) }

        sidebar.onSelect = { [weak self] view in
            self?.list.show(view); self?.refreshToolbar(); self?.refreshHeader()
            if let self { self.onLayoutChange?(self) }
        }
        sidebar.onOpenInNewWindow = { [weak self] view in _ = self?.onNewWindow?(view) }
        sidebar.select(.today)
        list.onRequestMove = { [weak self] ids in self?.showMove(ids) }
        list.onMoveHeading = { [weak self] id, button in self?.showMoveHeading(id, from: button) }
        titleView.onMore = { [weak self] button in
            self?.moreMenu(from: button)?.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
        }
        titleView.onTogglePie = { [weak self] in self?.toggleProject() }
        titleView.onRename = { [weak self] title in self?.renameCurrentList(title) }
        // 卡片右下角的日期、标签、截止日图标：和菜单、快捷键同一条命令。
        list.onRequestCommand = { [weak self] id in self?.handler.perform(id) }
        list.onError = { [weak self] in self?.report($0) }
        list.onSelectionChange = { [weak self] in self?.refreshToolbar() }
        list.onOpenTemplate = { [weak self] id in self?.revealTemplate(id) }
        list.onOpenList = { [weak self] view in self?.show(view) }
        // 撤销「转换为项目」（N12）：它又是任务了，回到它所在的列表并选中它；整个没了的项目、领域、标签、分组（N33）去随时。
        list.onListGone = { [weak self] view in
            guard let self else { return }
            if case .project(let id) = view, (try? self.store.task(id)) != nil { self.handlerReveal(id) } else { self.show(.anytime) }
        }
        list.onDayCame = { [weak self] in self?.show(.today) }
        list.onOpenInNewWindow = { [weak self] view in _ = self?.onNewWindow?(view) }
        list.onRevealInNewWindow = { [weak self] id in self?.onNewWindow?(.today)?.reveal(id) }
        list.onAskSiri = { ids in SiriDonation.askSiri(about: ids) }
        list.onOpenLink = { [weak self] url, flags in self?.openLink(url, modifiers: flags) ?? false }
        list.onRevealCopy = { [weak self] id in self?.handlerReveal(id) }
        // I2 的行菜单：每一项和菜单栏用同一套可用条件（I4：副本、重复项目里的任务的「重复…」置灰）。
        list.keymap = dispatcher.keymap
        list.isCommandEnabled = { [weak self] id in
            guard let self else { return true }
            return self.dispatcher.disabledReason(for: id, in: self.focusContext) == nil
        }
        // I3：卡片里的日期输入框下面挂嵌入的 Jump Start（深色），选完写进库。
        list.makeInlineDatePicker = { [weak self] ids, mode, close in
            guard let self else { return DatePickerController(localizer: .system, mode: .when, today: .today()) { _ in } }
            let picker = mode == .when ? self.makeWhenPicker(for: ids, embedded: true, close: close)
                : self.makeDeadlinePicker(for: ids, embedded: true, close: close)
            _ = picker.view
            return picker
        }
        sidebar.onError = { [weak self] in self?.report($0) }
        // 侧边栏底栏：新建项目 / 新建领域 / 设置，走同一条命令。
        sidebar.onCommand = { [weak self] id in self?.handler.perform(id) }
        sidebar.onEditAreaTags = { [weak self] area in self?.editTags(for: [area]) }
        sidebar.onRenameArea = { [weak self] area in self?.renameArea(area) }
        sidebar.onDeleteArea = { [weak self] area in self?.deleteArea(area) }
        sidebar.onShowInfo = { [weak self] project in self?.showInfo(for: project) }
        sidebar.makeShareMenu = { [weak self] view in self?.shareMenu(of: view) ?? NSMenu() }
        sidebar.onCreate = { [weak self] draft, title in self?.createList(draft, title: title) }
        sidebar.onRename = { [weak self] view, title in self?.renameList(view, to: title) }
        token = store.subscribe { [weak self] _ in self?.refreshToolbar() }
        refreshToolbar()
        NotificationCenter.default.addObserver(self, selector: #selector(splitDidResize(_:)),
                                               name: NSSplitView.didResizeSubviewsNotification, object: split.splitView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: 焦点上下文（B4 §6 第 3 条）

    public var focusContext: FocusContext {
        let responder = window?.firstResponder
        let listFocused = (responder as? NSView).map { $0.isDescendant(of: list.view) } ?? false
        var context = FocusContext(view: listKind, selectionCount: list.selection.count, listFocused: listFocused,
                                   isTextEditing: InputMethodState.isTextEditing(responder),
                                   isComposing: InputMethodState.isComposing(responder), popover: popoverKind,
                                   pasteboardHasItems: handler?.pasteboardHasCopiedItems ?? false)
        context.repeatUnavailable = repeatUnavailable(for: list.selection)
        context.selectionIsAllTemplates = !list.selection.isEmpty
            && list.selection.allSatisfy { CoreTaskStore.forecastKey($0) != nil || (try? store.task($0))?.repeatBadge?.isTemplate == true }
        context.canConvertToNote = selectionIsOpenPlainToDos
        context.canConvertToProject = context.canConvertToNote && !isRepeatingProject
        context.selectionIsAllNotes = !list.selection.isEmpty && list.selectedRows.count == list.selection.count
            && list.selectedRows.allSatisfy(\.isNote)
        context.hasNothingToPrint = if let page = searchPage { page.model.rows.isEmpty } else {
            list.hasNoRowsToPrint && !projectNotes.hasText
        }
        return context
    }

    /// 选中的全是未关闭、不在垃圾箱、不重复的任务：能转换为笔记（N31）；不在重复项目里的还能转换为项目（N12、N33）。
    /// 核心同样的规则。垃圾箱里的行只在垃圾箱里选得中，重复项目里的任务只在那个项目里。看列表已有的行，不逐个查库：
    /// 行菜单每一项都要问一遍，全选时可能有上千行。
    private var selectionIsOpenPlainToDos: Bool {
        let rows = list.selectedRows
        return !rows.isEmpty && rows.count == list.selection.count && currentView != .trash
            && rows.allSatisfy { !$0.isProject && !$0.isNote && $0.status == .open && $0.repeatBadge == nil }
    }

    /// 选中项为什么不能设重复（Things：副本已经有模板；重复项目里的任务不能单独重复）；nil 表示可以。
    public func repeatUnavailable(for ids: [TaskID]) -> RepeatUnavailable? {
        guard let id = ids.first else { return nil }
        if CoreTaskStore.forecastKey(id) != nil { return .repeatCopy }
        guard let row = try? store.task(id) else { return nil }
        if row.repeatBadge?.isCopy == true { return .repeatCopy }
        if case .project(let p) = row.container, (try? store.task(p))?.repeatBadge?.isTemplate == true {
            return .insideRepeatingProject
        }
        return nil
    }

    var listKind: ListKind {
        switch currentView {
        case .inbox: .inbox
        case .today: .today
        case .upcoming: .upcoming
        case .anytime: .anytime
        case .someday: .someday
        case .logbook: .logbook
        case .trash: .trash
        case .project, .heading: .project
        case .area: .area
        case .tomorrow, .day: .day
        // Jira（N51）、Teams／日历（N65）也是只读过滤视图：不能新建、不能粘贴、不能往里拖。
        case .tag, .repeating, .deadlines, .allProjects, .loggedProjects, .notes, .items, .jira, .teams, .calendar: .filtered
        }
    }

    // MARK: 第一响应者：点到列表外收起卡片（B3 §7 第 8 条）

    private func firstResponderChanged(_ responder: NSResponder?) {
        guard list.isViewLoaded, let view = responder as? NSView else { return }
        // 弹窗（Jump Start 的输入框等）拿到焦点时，AppKit 也经主窗口登记一次：那不是点到列表外，
        // 卡片要留着——弹窗正挂在卡片的图标上（E2）。
        guard view.window == nil || view.window === window else { return }
        if !view.isDescendant(of: list.view) { list.collapseCard() }
    }

    // MARK: 侧边栏（ui-design §3）

    public var isSidebarCollapsed: Bool { split.splitViewItems.first?.isCollapsed ?? true }

    /// 显示 / 隐藏边栏。转给分栏视图的原生动作，菜单 显示 ▸ 显示边栏 也走这里，侧边栏总能找回来。
    @IBAction public func toggleSidebar(_ sender: Any?) {
        split.toggleSidebar(sender)
        refreshHeader()
        onLayoutChange?(self)
    }

    // MARK: 窗口布局（N2）

    /// 侧边栏宽度（收起时是上次展开的宽度）。
    public var sidebarWidth: CGFloat {
        guard let side = split.splitViewItems.first else { return 0 }
        return side.isCollapsed ? lastSidebarWidth : side.viewController.view.frame.width
    }

    private var lastSidebarWidth: CGFloat = 220

    /// 恢复侧边栏宽度：限在分栏视图允许的范围里。
    public func setSidebarWidth(_ width: CGFloat) {
        guard let side = split.splitViewItems.first else { return }
        let clamped = min(max(width, side.minimumThickness), side.maximumThickness)
        lastSidebarWidth = clamped
        guard !side.isCollapsed else { return }
        split.splitView.setPosition(clamped, ofDividerAt: 0)
        split.splitView.layoutSubtreeIfNeeded()
    }

    /// 收起或展开侧边栏，不动画（恢复布局时用）。
    public func setSidebarHidden(_ hidden: Bool) {
        guard let side = split.splitViewItems.first, side.isCollapsed != hidden else { return }
        side.isCollapsed = hidden
        refreshHeader()
    }

    /// 这个窗口现在的布局：列表、位置大小、屏幕、Slim Mode、侧边栏宽度。
    public var savedWindow: SavedWindow? {
        guard let window else { return nil }
        let screen = (window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue
        return SavedWindow(view: currentView, frame: window.frame, screen: screen, sidebarHidden: isSidebarCollapsed,
                           sidebarWidth: Double(sidebarWidth))
    }

    public func windowDidMove(_ notification: Notification) { onLayoutChange?(self) }
    public func windowDidResize(_ notification: Notification) { onLayoutChange?(self) }

    /// 拖侧边栏边缘（NSSplitView 的通知；分栏视图控制器本身是分栏视图的代理，不能换）。
    @objc private func splitDidResize(_ notification: Notification) {
        if let side = split.splitViewItems.first, !side.isCollapsed {
            lastSidebarWidth = side.viewController.view.frame.width
        }
        onLayoutChange?(self)
    }

    /// 关窗口（红色按钮、⌘W）只是隐藏（requirements §2.3a）：列表和侧边栏继续跟着数据源，
    /// 重新打开时就是同一个、内容最新的窗口。卡片里的修改先提交。窗口尺寸由 AppKit 自动保存（移动、
    /// 调整时就写），隐藏不影响。真正销毁只在退出时，由应用关库。
    /// 多开的窗口（M2）真的关掉，由 windowWillClose 放掉。
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        list.commitDraft()
        projectNotes.commit()
        closePopover()
        if releasesOnClose { return true }
        sender.orderOut(nil)
        onHide?()
        return false
    }

    public func windowWillClose(_ notification: Notification) {
        projectNotes.commit()
        projectNotes.detach()
        list.detach()
        sidebar.detach()
        if let token { store.unsubscribe(token) }
        token = nil
        tagsWindow?.detach()
        tagsWindow?.close()
        tagsWindow = nil
        printWindow?.close()
        onClose?(self)
    }

    public func windowDidBecomeKey(_ notification: Notification) { onBecomeKey?(self) }

    // MARK: 多窗口（M2）

    /// 右上角的按钮：点它开一个显示今天的新窗口（同 ⌃⌘N），⌥ 点开当前这个列表（Things）。
    @objc private func newWindowButtonClicked() {
        newWindowButtonPressed(modifiers: NSApp.currentEvent?.modifierFlags ?? [])
    }

    func newWindowButtonPressed(modifiers: NSEvent.ModifierFlags) {
        _ = onNewWindow?(modifiers.contains(.option) ? currentView : .today)
    }

    public func openInNewWindow(_ view: ViewID) { _ = onNewWindow?(view) }

    /// 备注里的链接（M2）：`errand://` 在 Errand 里打开，按着 ⌘ 时在新窗口（Things 的 Things URL 一样）；
    /// 别的链接返回 false，照旧交给默认程序。
    public func openLink(_ url: URL, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard DeepLink.isOurs(url) else { return false }
        let target = modifiers.contains(.command) ? onNewWindow?(.today) : self
        do {
            switch try store.openURL(url.absoluteString) {
            case .created(let id), .showItem(let id): target?.reveal(id)
            case .showView(let view): target?.show(view)
            }
        } catch { report(error) }
        return true
    }

    // MARK: AppWindowActions

    public var currentView: ViewID { list.currentView ?? .today }

    public func show(_ view: ViewID) {
        // 换列表时日期面板、简介（N26）挂着的那一行不在了（J3）。
        if popoverKind == .jumpStart || popoverKind == .deadline || popoverKind == .info { closePopover() }
        sidebar.select(view)
        if list.currentView != view { list.show(view) }
        window?.makeFirstResponder(list.tableForFocus)
        refreshToolbar()
        refreshHeader()
        onLayoutChange?(self)
    }

    public func moveSidebarSelection(by delta: Int) {
        let views = sidebar.items.map(\.view)
        guard let i = views.firstIndex(of: currentView) else { return }
        let next = min(max(i + delta, 0), views.count - 1)
        show(views[next])
    }

    public func openQuickFind(typing: String?) {
        closePopover()
        quickFind.open(typing: typing)
        let panel = QuickFindPanelController(controller: quickFind, localizer: localizer)
        // 回车跳转之后才通知关闭：继续搜索这时已经换上了结果页（N9），只关还是查找面板的那一个。
        panel.onClose = { [weak self, weak panel] in
            guard let self, let panel, self.panel.controller === panel else { return }
            self.closePopover()
        }
        present(panel, kind: .quickFind)
    }

    public func showShortcutHelp() { onShortcutHelp?() }
    public func showSettings() { onSettings?() }

    public func toggleToolbar() {
        toolbar.isHidden.toggle()
    }

    /// ⇧⌘M、→ 工具栏按钮、卡片的移动按钮、行的右键菜单（I2，Things 的移动菜单）：深色菜单挂在选中的行
    /// （或发起它的按钮）下面，当前所在的地方打勾。选了就移，移出当前列表时原位置出现「已移出」。
    public func showMove(_ ids: [TaskID]) {
        let ids = ids.filter { CoreTaskStore.forecastKey($0) == nil }
        guard !ids.isEmpty, let model = moveMenuModel(subject: .todos, current: commonTarget(of: ids)) else { return }
        closePopover()
        let menu = MoveMenuController(model: model, onPick: { [weak self] target in
            guard let self else { return }
            self.closePopover()
            // 新建项目后留在原来的列表（Things 一样）：新项目出现在侧边栏，原位置是「已移出」。
            self.list.move(ids, toTarget: target)
        }, onCancel: { [weak self] in self?.closePopover() })
        presentMoveMenu(menu, kind: .move)
    }

    /// 选中的项都在同一个地方时打勾；不在同一个地方不打勾（Things 一样）。
    private func commonTarget(of ids: [TaskID]) -> MoveTarget? {
        let targets = Set(ids.compactMap { (try? store.task($0)).map(MoveTarget.current(of:)) })
        return targets.count == 1 ? targets.first : nil
    }

    /// 移动菜单的行：侧边栏的领域和项目，搜索时还有每个项目里没归档的分组标题。
    func moveMenuModel(subject: MoveSubject, current: MoveTarget?) -> MoveMenuModel? {
        guard let snapshot = try? store.sidebar() else { return nil }
        let headings = subject == .project ? [] : snapshot.projects.flatMap { p in
            ((try? store.headings(in: p.id)) ?? []).filter { !$0.isArchived }
                .map { MoveMenuModel.Heading(id: $0.id, projectID: p.id, title: $0.title) }
        }
        return MoveMenuModel(snapshot: snapshot, headings: headings, subject: subject, current: current)
    }

    private func presentMoveMenu(_ menu: MoveMenuController, kind: PopoverKind, anchor: PopoverAnchor? = nil) {
        _ = menu.view
        present(menu, kind: kind, anchor: anchor)
    }

    var moveMenuForTesting: MoveMenuController? { panel.controller as? MoveMenuController }

    /// 分组 ··· 菜单的「移动」（I2）：只列项目，当前项目打勾；选了就把分组连同任务移过去。
    func showMoveHeading(_ id: String, from button: NSView?) {
        guard case .project(let project) = currentView,
              let model = moveMenuModel(subject: .heading, current: .project(project)) else { return }
        closePopover()
        let menu = MoveMenuController(model: model, onPick: { [weak self] target in
            guard let self else { return }
            self.closePopover()
            guard case .project(let to) = target, to != project else { return }
            do { try self.store.moveHeading(id, toProject: to) } catch { self.report(error) }
        }, onCancel: { [weak self] in self?.closePopover() })
        presentMoveMenu(menu, kind: .move, anchor: button.map { PopoverAnchor(view: $0, rect: $0.bounds) })
    }

    /// 标题后面的 ···：项目、领域、标签各有一份（测试直接读它：popUp 是模态的菜单跟踪，会卡住测试）；别的列表没有。
    func moreMenu(from button: NSView) -> NSMenu? {
        switch currentView {
        case .project: projectMenu(from: button)
        case .area: areaMenu(from: button)
        // 特殊列表（N44）和标签页一样：只有共享 ›（拷贝这几项、拷贝链接）。
        case .tag, .items: addShare(to: NSMenu())
        default: nil
        }
    }

    /// 一个列表的共享 ›：拷贝、拷贝为 JSON（N37，Things 能共享整个列表）、拷贝链接（N30）。空列表没有可拷贝的，只能拷贝链接。
    private func shareMenu(of view: ViewID) -> NSMenu {
        let menu = NSMenu(title: localizer["menu.row.share"])
        menu.autoenablesItems = false
        let isEmpty = ((try? list.items(in: view)) ?? []).isEmpty
        for (title, asJSON) in [("command.edit.copy", false), ("command.edit.copy_json", true)] {
            let item = ClosureMenuItem(title: localizer[title]) { [weak self] in self?.handler.copyList(view, asJSON: asJSON) }
            item.isEnabled = !isEmpty
            menu.addItem(item)
        }
        menu.addItem(ClosureMenuItem(title: localizer["command.edit.copy_link"]) { [weak self] in
            self?.handler.copyLinks([DeepLink.show(view)])
        })
        return menu
    }

    /// 标题后面 ··· 里的共享 ›。标签只有这一项（Things 的标签列表也在 ··· 里共享）。
    private func addShare(to menu: NSMenu) -> NSMenu {
        let share = NSMenuItem(title: localizer["menu.row.share"], action: nil, keyEquivalent: "")
        share.submenu = shareMenu(of: currentView)
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(share)
        return menu
    }

    /// 项目标题后面的 ···（I2，Things 的项目菜单）：完成项目、计划、标签、截止日期、移动、重复、复制项目（L2）、删除项目、共享（N37）。
    /// 都作用于这个项目本身，走和任务一样的弹窗与命令。
    func projectMenu(from button: NSView) -> NSMenu? {
        guard case .project(let id) = currentView else { return nil }
        let menu = NSMenu()
        let entries: [(String, () -> Void)] = [
            (localizer["menu.project.complete"], { [weak self] in self?.handler.confirmClose([id], .completed) }),
            (localizer["menu.row.when"], { [weak self] in self?.pickWhen(for: [id]) }),
            (localizer["menu.row.tags"], { [weak self] in self?.headerFields.beginTagEditing() }),
            (localizer["menu.row.deadline"], { [weak self] in self?.pickDeadline(for: [id]) }),
            (localizer["project.menu.move"], { [weak self] in self?.showMoveProject(id, from: button) }),
            (localizer["menu.row.repeat"], { [weak self] in self?.pickRepeat(for: id) }),
            (localizer["menu.project.duplicate"], { [weak self] in self?.duplicateProject(id) }),
            (localizer["menu.project.delete"], { [weak self] in self?.deleteProject(id) }),
        ]
        for (i, (title, action)) in entries.enumerated() {
            if i == 4 || i == 6 { menu.addItem(.separator()) }
            menu.addItem(ClosureMenuItem(title: title, handler: action))
        }
        return addShare(to: menu)
    }

    /// 领域标题后面的 ···（K4、L2，Things）：标签…、重命名、删除领域…、共享（N30）。领域是长期的，没有完成和取消。
    func areaMenu(from button: NSView?) -> NSMenu? {
        guard case .area(let id) = currentView else { return nil }
        let menu = NSMenu()
        // 在标题下面那一行里打字（Things 的 Add Tags，N29）。
        menu.addItem(ClosureMenuItem(title: localizer["menu.row.tags"]) { [weak self] in self?.headerFields.beginTagEditing() })
        menu.addItem(ClosureMenuItem(title: localizer["menu.area.rename"]) { [weak self] in self?.renameArea(id) })
        menu.addItem(ClosureMenuItem(title: localizer["menu.area.delete"]) { [weak self] in self?.deleteArea(id) })
        return addShare(to: menu)
    }

    /// 「重命名」（N4）：在侧边栏那一行里原地改；侧边栏收起时（Slim Mode）打开领域，改大标题。
    public func renameArea(_ id: String) {
        if !isSidebarCollapsed, sidebar.beginRenaming(.area(id)) { return }
        if currentView != .area(id) { show(.area(id)) }
        titleView.beginRenaming()
    }

    /// 新建项目、领域（N4）：侧边栏放一行起名。侧边栏收起时先展开（Things 的新列表也出现在侧边栏）。
    public func beginNewList(_ draft: SidebarModel.Draft) {
        if isSidebarCollapsed { toggleSidebar(nil) }
        sidebar.beginCreating(draft)
    }

    /// 名字回车后才写进库（一次撤销），然后打开它。
    private func createList(_ draft: SidebarModel.Draft, title: String) {
        do {
            switch draft {
            case .project(let area): show(.project(try store.createProject(title, area: area)))
            case .area: show(.area(try store.createArea(title)))
            }
        } catch { report(error) }
    }

    /// 侧边栏里改的名字（N4）：和标题原地改名同一条命令。
    private func renameList(_ view: ViewID, to title: String) {
        do {
            switch view {
            case .area(let id): try store.renameArea(id, to: title)
            case .project(let id): try store.edit(id, title: title, notes: nil)
            default: return
            }
        } catch { report(error) }
        refreshHeader()
    }

    /// 删除领域（L2）：先确认里面有多少项进垃圾箱，取消什么都不改；打开着它的窗口回到随时（`list.onListGone`）。一次撤销全部回来。
    public func deleteArea(_ id: String) {
        do {
            let title = (try store.sidebar()).areas.first { $0.id == id }?.title ?? ""
            let preview = try store.deletePreview([id])
            guard confirmDeleteArea(title: title, items: preview.items) else { return }
            try store.deleteArea(id)
        } catch { report(error) }
    }

    private func confirmDeleteArea(title: String, items: Int) -> Bool {
        if let confirmDeleteOverride { return confirmDeleteOverride(items, 0) }
        let alert = NSAlert()
        alert.messageText = String(format: localizer["alert.delete_area"], title)
        alert.informativeText = String(format: localizer["alert.delete_area_info"], items)
        alert.addButton(withTitle: localizer["command.todo.delete"])
        alert.addButton(withTitle: localizer["settings.cancel"])
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// 标题原地改名（L2）：领域走 area.rename，项目改自己的标题。
    private func renameCurrentList(_ title: String) {
        do {
            switch currentView {
            case .area(let id): try store.renameArea(id, to: title)
            case .project(let id): try store.edit(id, title: title, notes: nil)
            default: return
            }
        } catch { report(error) }
        refreshHeader()
    }

    /// 项目标题前的圆环（L2，Things）：打开的项目走和复选框一样的完成（有未完成的任务先问），已完成的重开。
    private func toggleProject() {
        guard case .project(let id) = currentView, let row = try? store.task(id) else { return }
        if row.status == .open {
            handler.confirmClose([id], .completed)
        } else {
            do { try store.setStatus([id], .open) } catch { report(error) }
        }
        refreshHeader()
    }

    /// 「复制项目」（L2，Things 的模板做法）：打开副本。副本的日期照旧（模板在某天，副本也在某天）。
    private func duplicateProject(_ id: String) {
        do { show(.project(try store.duplicateProject(id))) } catch { report(error) }
    }

    /// 项目的「移动」：无领域和各个领域（Things 一样），当前领域打勾。
    func showMoveProject(_ id: String, from button: NSView?) {
        let area = (try? store.task(id)).flatMap { row -> MoveTarget? in
            if case .area(let a) = row.container { .area(a) } else { .noProject }
        }
        guard let model = moveMenuModel(subject: .project, current: area) else { return }
        closePopover()
        let menu = MoveMenuController(model: model, onPick: { [weak self] target in
            guard let self else { return }
            self.closePopover()
            do { try self.store.move([id], toTarget: target) } catch { self.report(error) }
            self.refreshHeader()
        }, onCancel: { [weak self] in self?.closePopover() })
        presentMoveMenu(menu, kind: .move, anchor: button.map { PopoverAnchor(view: $0, rect: $0.bounds) })
    }

    private func deleteProject(_ id: String) {
        do {
            let preview = try store.deletePreview([id])
            guard confirmDelete(items: preview.items, headings: preview.headings) else { return }
            try store.delete([id])
            show(.anytime)
        } catch { report(error) }
    }

    public func pickWhen(for ids: [TaskID]) { pickWhen(for: ids, reminder: false) }

    /// `reminder`：⇧⌘A（K2），Jump Start 停在「添加提醒」那一步，打时间设日期 + 提醒。
    public func pickWhen(for ids: [TaskID], reminder: Bool) { pickWhen(for: ids, reminder: reminder, anchor: nil) }

    /// `anchor`：挂在这个视图下面、左边对齐（项目表头的 When 行，N15）；nil 照常挂在选中的行或列表顶部。
    func pickWhen(for ids: [TaskID], reminder: Bool = false, anchor: PopoverAnchor?) {
        let picker = makeWhenPicker(for: ids, reminder: reminder)
        _ = picker.view
        present(picker, kind: .jumpStart, anchor: anchor)
    }

    /// Jump Start 弹窗：选择经 apply(_:toWhenOf:) 写进库。已有计划日期（不是收件箱 / 随时）时多一行「清除」。
    /// 打字后换成建议行（I3）。`embedded`：放进卡片日期输入框的下拉列表（`close` 结束卡片里的编辑）。
    /// `reminder`：打开在「添加提醒」那一步；一项时它已有的提醒和日期给弹窗（那一行写「提醒 09:00」，时间落在那一天）。
    func makeWhenPicker(for ids: [TaskID], embedded: Bool = false, reminder: Bool = false,
                        close: (() -> Void)? = nil) -> DatePickerController {
        let rows = ids.compactMap { try? store.row(of: $0) }
        let hasDate = rows.contains { row in
            switch row.when {
            case .on, .someday: true
            default: false
            }
        }
        let single = rows.count == 1 ? rows.first : nil
        let day: String? = switch single?.when {
        case .on(let d, true)? where d <= store.today: "tonight"
        // 今天（或更早）的项：时间照常给今天、明天、后天；以后的项落在那一天。
        case .on(let d, _)?: d > store.today ? d.description : nil
        default: nil
        }
        return DatePickerController(localizer: localizer, mode: .when, today: store.today, hasDate: hasDate,
                                    preview: { [store] in try? store.parseDate($0) },
                                    suggest: { [store] in store.dateCandidates($0, deadline: false) },
                                    embedded: embedded, offersReminder: !rows.allSatisfy(\.isNote) || rows.isEmpty,
                                    reminder: single?.reminderTime, reminderDay: day,
                                    addingReminder: reminder) { [weak self] choice in
            guard let self else { return }
            if let close { close() } else { self.closePopover() }
            guard let choice else { return }
            self.apply(choice, toWhenOf: ids)
        }
    }

    /// Jump Start 的选择：按钮和日历走 setWhen；输入框的文字交给核心的 JumpStart（同一个日期解析，带时间时同时设提醒）。
    /// 第一次设提醒时请求通知权限（用户操作之后，不在启动时）。
    func apply(_ choice: DatePickerController.Choice, toWhenOf ids: [TaskID]) {
        let to: RedateTarget
        switch choice {
        case .when(let when): to = .when(when)
        case .text(let text): to = .text(text)
        // 建议行：规范文字交给核心的 Jump Start（带时间时同时设提醒），一次撤销。
        case .suggestion(let c): to = .text(c.text)
        case .deadline: return
        }
        guard let moved = redate(ids, to) else { return }
        if moved.contains(where: { (try? store.row(of: $0))?.reminderTime != nil }),
           reminders?.status.permission == .notDetermined {
            reminders?.requestPermission()
        }
    }

    /// 改计划日期（N27：重复任务可能先问）。取消或出错返回 nil，出错时报给用户。
    private func redate(_ ids: [TaskID], _ to: RedateTarget) -> [TaskID]? {
        do {
            return try handler.redate(ids, to)
        } catch {
            report(error)
            return nil
        }
    }

    /// 对账状态：未覆盖时在列表上方提示数量与最早时刻；错过的汇总一次（design.md §4.6）。
    func showReminderStatus(_ status: ReminderStatus) {
        let today = store.today
        if status.missed > 0 {
            reminderBanner.show(ReminderBannerText.missed(count: status.missed, earliest: status.earliestMissed, today: today))
            return
        }
        guard status.needsAttention, let gap = status.gap else {
            reminderBanner.show(nil)
            return
        }
        if let dismissed = dismissedReminderStatus, dismissed.gap == gap, dismissed.uncovered == status.uncovered,
           dismissed.earliestUncovered == status.earliestUncovered {
            return
        }
        reminderBanner.show(ReminderBannerText.uncovered(count: status.uncovered, earliest: status.earliestUncovered,
                                                         reason: gap.rawValue, today: today))
    }

    public func pickDeadline(for ids: [TaskID]) { pickDeadline(for: ids, anchor: nil) }

    func pickDeadline(for ids: [TaskID], anchor: PopoverAnchor?) {
        let picker = makeDeadlinePicker(for: ids)
        _ = picker.view
        present(picker, kind: .deadline, anchor: anchor)
    }

    /// 截止日弹窗：输入框（I3）、月历 + 已有截止日期时的「清除」。打字后是建议行，不带时间。
    func makeDeadlinePicker(for ids: [TaskID], embedded: Bool = false, close: (() -> Void)? = nil) -> DatePickerController {
        let hasDate = ids.contains { (try? store.task($0))?.deadline != nil }
        return DatePickerController(localizer: localizer, mode: .deadline, today: store.today, hasDate: hasDate,
                                    suggest: { [store] in store.dateCandidates($0, deadline: true) },
                                    embedded: embedded) { [weak self] choice in
            guard let self else { return }
            if let close { close() } else { self.closePopover() }
            guard case .deadline(let day)? = choice else { return }
            do {
                try self.store.setDeadline(ids, day)
                self.handler.warnConflicts(ids)
            } catch { self.report(error) }
        }
    }

    /// ⇧⌘R：没有重复时设置，已有时修改（Things 的 Repeat 对话框）。创建下一份、暂停、恢复、停止在模板卡片的
    /// 规则菜单里（I4）。`onCancel`：新建重复任务时取消对话框，要把刚建的空任务撤掉。
    public func pickRepeat(for id: TaskID) { pickRepeat(for: id, onCancel: nil) }

    func pickRepeat(for id: TaskID, onCancel: (() -> Void)?) {
        let existing = try? store.repeatRule(id)
        let picker = RepeatPickerController(localizer: localizer, store: store, existing: existing) { [weak self] result in
            guard let self else { return }
            self.closePopover()
            guard let result else {
                self.onRepeatSet = nil
                onCancel?()
                return
            }
            do {
                switch result {
                case .set(let setting):
                    if existing == nil { try self.store.setRepeat(id, setting) } else { try self.store.editRepeat(id, setting) }
                    let after = self.onRepeatSet
                    self.onRepeatSet = nil
                    after?()
                case .remove:
                    if self.confirmStopRepeat() { try self.store.stopRepeat([id]) }
                }
            } catch { self.report(error) }
        }
        lastRepeatPicker = picker
        present(picker, kind: .repeatPicker)
    }

    /// 最近打开的 RepeatPicker（测试读它的控件）。
    private(set) weak var lastRepeatPicker: RepeatPickerController?

    /// 停止前说明：模板转普通项，已生成的副本保留（§5.7）。
    public func confirmStopRepeat() -> Bool {
        if let confirmStopOverride { return confirmStopOverride() }
        let alert = NSAlert()
        alert.messageText = localizer["repeat.stop_confirm"]
        alert.addButton(withTitle: localizer["command.repeat.stop"])
        alert.addButton(withTitle: localizer["settings.cancel"])
        return alert.runModal() == .alertFirstButtonReturn
    }

    public func confirmReschedule(_ question: RescheduleQuestion) -> RescheduleAnswer? {
        if let rescheduleOverride { return rescheduleOverride(question) }
        return OrganizeAlerts.rescheduleAnswer(OrganizeAlerts.reschedule(question, localizer: localizer).runModal())
    }

    public func confirmDelete(items: Int, headings: Int) -> Bool {
        if let confirmDeleteOverride { return confirmDeleteOverride(items, headings) }
        let alert = NSAlert()
        alert.messageText = String(format: localizer["alert.delete_project"], items, headings)
        alert.addButton(withTitle: localizer["command.todo.delete"])
        alert.addButton(withTitle: localizer["settings.cancel"])
        return alert.runModal() == .alertFirstButtonReturn
    }

    public func chooseRestoreTarget(for ids: [TaskID]) -> RestoreTarget? {
        // UX08：可选无项目、收件箱或任一现有项目、领域；取消仍在垃圾箱。
        OrganizeAlerts.chooseRestoreTarget(snapshot: (try? store.sidebar()) ?? SidebarSnapshot(counts: [:], projects: [], areas: []),
                                           localizer: localizer)
    }

    // MARK: C3

    public func confirmClose(remaining: Int) -> RemainingChoice?? {
        if let confirmCloseOverride { return confirmCloseOverride(remaining) }
        return OrganizeAlerts.confirmClose(remaining: remaining, localizer: localizer)
    }

    public func confirmEmptyTrash(items: Int, headings: Int) -> Bool {
        OrganizeAlerts.confirmEmptyTrash(items: items, headings: headings, localizer: localizer)
    }

    /// ⌘/：Slim Mode（§5.17）。收起、展开交给分栏视图（窄窗口它也会自动收起），与菜单 显示 ▸ 显示边栏 同一个动作。
    public func toggleSidebar() {
        toggleSidebar(nil)
    }

    /// 侧边栏看不见（Slim Mode 或窄窗口）：标题栏正中出现「列表名 ⌃⌄」。
    var sidebarHidden: Bool { isSidebarCollapsed }

    @objc private func slimTitleClicked() { openNavigation() }

    /// ⇧⌘O 或点标题栏的列表名：导航弹窗（复用移动弹窗组件，§5.15/§5.17）。和 Things 的移动菜单一样是没有箭头的面板，
    /// 挂在列表名正下方、左边对齐：Slim Mode 时是标题栏的列表名，否则是大标题。
    public func openNavigation() {
        guard let snapshot = try? store.sidebar() else { return }
        closePopover()
        let targets = NavigationTargets.targets(snapshot)
        let model = QuickMoveModel(targets: targets.map {
            QuickMoveModel.Target(destination: Self.navDestination($0.0), title: $0.1, depth: $0.2)
        }, count: 0)
        let nav = QuickMoveController(model: model, title: localizer["nav.popover.placeholder"], ids: [],
                                      onConfirm: { [weak self] _, destination in
                                          self?.closePopover()
                                          if let view = targets.first(where: { Self.navDestination($0.0) == destination })?.0 {
                                              self?.show(view)
                                          }
                                      }, onCancel: { [weak self] in self?.closePopover() })
        nav.preferredContentSize = NSSize(width: 260, height: 320)
        let title: NSView = sidebarHidden && !slimTitle.isHidden ? slimTitle : titleView.label
        present(nav, kind: .navigation, anchor: PopoverAnchor(view: title, rect: title.bounds))
    }

    /// 导航弹窗用 MoveDestination 做行的身份；计划、日志等不是移动目标，另行编码。
    static func navDestination(_ view: ViewID) -> MoveDestination {
        switch view {
        case .inbox: .inbox
        case .today: .today
        case .anytime: .anytime
        case .someday: .someday
        case .trash: .trash
        case .project(let id): .project(id)
        case .area(let id): .area(id)
        default: .project("\u{0}\(view)")
        }
    }

    /// 标签面板（M1）：⇧⌘T、行的右键、多选、分组、侧边栏领域的「标签…」（打开着的项目、领域在标题下面打字，N29）。
    /// 和卡片的标签输入一样是深色的，混合态由核心算（UX09）；点一行立即写库，一次一个撤销（Things 没有「应用」按钮）。
    public func editTags(for ids: [TaskID]) {
        guard let tags = try? store.tags(), let states = try? store.tagStates(ids) else { return }
        closePopover()
        let picker = TagPickerController(model: TagPickerModel(tags: tags, states: states), perform: { [weak self] action in
            guard let self else { return }
            do {
                switch action {
                case .set(let tag, true): try store.editTags(ids, add: [tag], remove: [])
                case .set(let tag, false): try store.editTags(ids, add: [], remove: [tag])
                case .create(let name): try store.createTag(name, on: ids)
                }
            } catch { report(error) }
            refreshHeader()
        }, reload: { [store] in
            guard let tags = try? store.tags(), let states = try? store.tagStates(ids) else { return nil }
            return (tags, states)
        }, onCancel: { [weak self] in self?.closePopover() })
        present(picker, kind: .tags)
    }

    /// 表头的一行被点了（N15）：对当前的项目或领域打开面板，挂在那一行下面。
    private func editCurrentList(from row: NSView, _ open: ([TaskID], PopoverAnchor) -> Void) {
        guard let id = currentListID else { return }
        open([id], PopoverAnchor(view: row, rect: row.bounds))
    }

    /// 表头里直接改当前的项目或领域（N29：× 和标签行），一次一个撤销；完了刷新表头（失败时也是）。
    private func changeCurrentList(_ change: (CoreTaskStore, [TaskID]) throws -> Void) {
        guard let id = currentListID else { return }
        do { try change(store, [id]) } catch { report(error) }
        refreshHeader()
    }

    private var currentListID: String? {
        switch currentView {
        case .project(let id), .area(let id): id
        default: nil
        }
    }

    /// ⌃⌘T：标签窗口。
    public func showTagsWindow() {
        if tagsWindow == nil { tagsWindow = makeTagsWindow() }
        tagsWindow?.showWindow(nil)
    }

    func makeTagsWindow() -> TagsWindowController {
        let tags = TagsWindowController(store: store, localizer: localizer, dispatcher: dispatcher)
        tags.onError = { [weak self] in self?.report($0) }
        tags.onCopyLink = { [weak self] tag in self?.handler.copyLinks([DeepLink.show(.tag(tag))]) }
        return tags
    }

    /// 继续搜索结果页（T20）：标题、备注、清单、项目、标签和日志，不含垃圾箱。页上的查找框改了就重查（N9）。
    public func showSearchResults(_ query: String) {
        closePopover()
        let all = (try? store.tags()) ?? []
        // 顶上的标签筛选条（K4，Things：继续搜索，再按标签筛选）：标签含从领域、项目继承的。
        let load: (String, [String]) -> SearchPageModel = { [store, localizer] query, tags in
            let blank = query.trimmingCharacters(in: .whitespaces).isEmpty
            let page = blank ? (tags: [], results: []) : (try? store.searchPage(query, tags: tags)) ?? (tags: [], results: [])
            var model = SearchPageModel(query: query, results: page.results, localizer: localizer, today: store.today,
                                        task: { try? store.task($0) })
            model.tags = page.tags.compactMap { id in all.first { $0.id == id } }
            model.selectedTags = tags
            return model
        }
        let page = SearchResultsController(model: load(query, []), localizer: localizer, reload: load) { [weak self] hit in
            self?.closePopover()
            self?.open(hit)
        }
        page.onCancel = { [weak self] in self?.closePopover() }
        page.onShortcut = { [weak self] press in
            guard let self, dispatcher.keymap.binding(for: "window.print")?.chords.contains(KeyChord(press.key, press.modifiers)) == true
            else { return false }
            if dispatcher.disabledReason(for: "window.print", in: focusContext) == nil { handler.perform("window.print") } else { NSSound.beep() }
            return true
        }
        present(page, kind: .quickFind)
    }

    /// 打开着的搜索结果页。
    private var searchPage: SearchResultsController? { panel.controller as? SearchResultsController }

    // MARK: 打印（N35）

    private(set) var printWindow: PrintWindowController?
    /// 点了打印窗口的「打印…」以后做什么；测试换成存文件，不出现系统面板、不碰打印机。
    var printRunner: PrintWindowController.Runner = PrintWindowController.runWithPanel

    /// ⌘P：先存下正在打的字，再开打印窗口。
    public func showPrint() {
        list.commitDraft()
        projectNotes.commit()
        do {
            var selection = Set<TaskID>()
            let document: PrintDocument
            if let page = searchPage {
                document = searchDocument(page.model)
            } else {
                guard let current = try list.printDocument(title: currentTitle, listTags: currentListTags(in: (try? store.tags()) ?? []).map(\.title))
                else { return }
                document = current
                selection = Set(list.selection)
            }
            // 结果页不再是 key 就会自己关掉：要印的内容已经取好了。
            closePopover()
            printWindow?.close()
            let next = PrintWindowController(document: document, selection: selection, localizer: localizer,
                                             run: { [weak self] in self?.printRunner($0, $1, $2) })
            next.onClose = { [weak self] in self?.printWindow = nil }
            printWindow = next
            next.window?.center()
            next.showWindow(nil)
        } catch {
            report(error)
        }
    }

    private func searchDocument(_ model: SearchPageModel) -> PrintDocument {
        let hits = model.rows.map { row in
            let hit = row.result
            return PrintDocument.Hit(title: hit.title, kind: hit.kind, isLogged: hit.isLogged,
                                     task: ["todo", "note", "project"].contains(hit.kind) ? try? store.task(hit.id) : nil)
        }
        let titles = Dictionary(((try? store.tags()) ?? []).map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let filter = model.selectedTags.compactMap { titles[$0] }
        return .search(title: String(format: localizer["search.results_title"], model.query), hits: hits, today: store.today, tagTitles: titles,
                       filter: filter.isEmpty ? nil : filter.joined(separator: " + "),
                       checklist: { [store] in (try? store.checklist(of: $0)) ?? [] })
    }

    private func open(_ hit: SearchResult) {
        switch hit.kind {
        case "project": show(.project(hit.id))
        case "area": show(.area(hit.id))
        case "heading": if let p = hit.projectID { show(.project(p)) }
        case "tag": show(.tag(hit.id))
        default:
            if hit.isLogged, hit.kind == "note" {
                // 笔记自己没有完成状态，不进日志（N31）：打开它所在的项目。
                if let p = hit.projectID { show(.project(p)) }
            } else {
                handlerReveal(hit.id)
            }
            // Things（continuesearch-mac-open-hit.png）：打开的是任务卡片，命中的备注、清单行就在眼前（N9）。
            if list.selection == [hit.id] { list.expandCard(hit.id) }
        }
    }

    func refreshHeader() {
        let title = currentTitle
        titleView.update(view: currentView, title: title, progress: currentProgress, closed: currentProjectClosed,
                         repeating: isRepeatingProject, dashed: currentIsSomedayProject)
        refreshHeaderFields()
        projectNotes.show(currentView)
        slimTitle.update(title: title)
        slimTitle.isHidden = !sidebarHidden
        // 页内筛选框（N65）：只有三个外部页有。
        headerBar.update(header: list.header, isTrash: currentView == .trash, afterNotes: !projectNotes.isHidden, tagNames: [:],
                         search: currentView.isExternalPage ? list.externalFilter : nil)
    }

    /// 标题下面的几行（N15）：项目的 When、截止日、标签，领域只有标签。
    private func refreshHeaderFields() {
        let project: TaskRow? = if case .project(let id) = currentView { try? store.task(id) } else { nil }
        let all = (try? store.tags()) ?? []
        // 已完成的项目不会再提醒（和卡片一样）。
        headerFields.update(list: currentView, when: project?.when, reminder: project?.status == .open ? project?.reminderTime : nil,
                            deadline: project?.deadline, tags: currentListTags(in: all), allTags: all, today: store.today,
                            notesFollow: project != nil)
    }

    /// 领域、项目自己的标签（K4），按标签窗口的顺序；别的视图为空。
    private func currentListTags(in all: [TagInfo]) -> [TagInfo] {
        let ids: [String]
        switch currentView {
        case .area(let id): ids = (try? store.sidebar().areas.first { $0.id == id }?.tagIDs) ?? []
        case .project(let id): ids = (try? store.task(id).tagIDs) ?? []
        default: return []
        }
        return ids.compactMap { id in all.first { $0.id == id } }
    }

    /// 项目标题旁饼图的份额；其他视图为 nil。取项目自己那一行（K3）：某天、以后开始的项目不在侧边栏里，
    /// 以前从侧边栏找不到就是空饼。
    private var currentIsSomedayProject: Bool {
        guard case .project(let id) = currentView else { return false }
        return (try? store.task(id))?.when == .someday
    }

    /// 当前列表是重复项目的模板（L4：标题用蓝色循环箭头）。
    private var isRepeatingProject: Bool {
        guard case .project(let id) = currentView else { return false }
        return (try? store.task(id))?.repeatBadge?.isTemplate == true
    }

    private var currentProgress: Double? {
        guard case .project(let id) = currentView else { return nil }
        return (try? store.task(id))?.projectProgress?.fraction ?? 0
    }

    /// 当前项目已完成或取消（L2）：标题前是实心勾。
    private var currentProjectClosed: Bool {
        guard case .project(let id) = currentView else { return false }
        return (try? store.task(id))?.status != .open
    }

    private var currentTitle: String {
        switch currentView {
        case .project, .area, .heading, .tag: (try? store.query(currentView).title) ?? ""
        default: RowFormat.listTitle(currentView, today: store.today, in: localizer)
        }
    }

    public func warnDateConflict(_ conflict: DateConflict, title: String) {
        let alert = NSAlert()
        alert.messageText = String(format: localizer["alert.start_after_deadline"], title.isEmpty ? localizer["row.untitled"] : title,
                                   conflict.start.description, conflict.deadline.description)
        alert.informativeText = localizer["alert.start_after_deadline.kept"]
        alert.alertStyle = .informational
        alert.runModal()
    }

    public func report(_ error: Error) {
        let code = (error as? StoreError)?.code ?? "unknown"
        // 空白新建没有入库不是错误（UX01）。
        guard code != "unchanged" else { return }
        lastReportedErrorForTesting = code
        NSLog("errand: %@ (%@)", String(describing: error), code)
        let key = "error.\(code)"
        let text = localizer[key] == key ? localizer["error.unknown"] : localizer[key]
        if code == "nothing_to_undo" || code == "nothing_to_redo" {
            NSSound.beep()
            return
        }
        let alert = NSAlert()
        alert.messageText = text
        alert.alertStyle = .warning
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    // MARK: 快速查找跳转

    private func jump(_ destination: QuickFindDestination) {
        switch destination {
        case .list(let kind):
            if let view = ViewID(key: kind.rawValue) { show(view) }
        case .project(let id): show(.project(id))
        case .area(let id): show(.area(id))
        case .heading(let heading, let project):
            show(.project(project))
            list.scrollToHeading(heading)
        case .todo(let id):
            handlerReveal(id)
        case .quickJump(let jump):
            switch jump {
            case .settings: showSettings()
            case .tomorrow: show(.tomorrow)
            case .notes: show(.notes)
            case .allProjects: show(.allProjects)
            case .loggedProjects: show(.loggedProjects)
            case .deadlines: show(.deadlines)
            case .repeating: show(.repeating)
            // N65：外部源不占侧边栏，入口就是这三项。
            case .jira: show(.jira)
            case .teams: show(.teams)
            case .calendar: show(.calendar)
            }
        case .day(let day): if let day = LocalDay(day) { show(.day(day)) }
        case .tag(let id): show(.tag(id))
        case .continueSearch(let query): handler.continueSearch(query)
        }
    }

    /// 不属于项目和领域的任务在哪个系统视图里：收件箱、今天、计划（开始日在以后）、某天，其余随时。
    static func home(of row: TaskRow, today: LocalDay) -> ViewID {
        switch row.when {
        case .inbox: .inbox
        case .someday: .someday
        case .on(let day, _) where day > today: .upcoming
        default: row.isInToday ? .today : .anytime
        }
    }

    /// 副本的「这是重复任务的一份副本」：模板在「重复」列表里（Things），在那里选中它。
    private func revealTemplate(_ id: TaskID) {
        show(.repeating)
        list.selectIDs([id])
    }

    /// 显示简介（N26，Things 的 Get Info）：挂在选中的行下面；打开的项目挂在大标题下面，侧边栏的项目挂在它那一行下面。
    public func showInfo(for id: TaskID) {
        list.commitDraft()
        do {
            let dialog = ItemInfoController(info: try store.itemInfo(id), localizer: localizer) { [weak self] in self?.closePopover() }
            let anchor: PopoverAnchor? = if list.selection.contains(where: { $0 == id || CoreTaskStore.forecastKey($0)?.0 == id }) { nil }
                else if currentView == .project(id) { PopoverAnchor(view: titleView.label, rect: titleView.label.bounds) }
                else { sidebar.anchorRect(of: .project(id)).map { PopoverAnchor(view: $0.0, rect: $0.1) } }
            present(dialog, kind: .info, anchor: anchor)
        } catch { report(error) }
    }

    func openForTesting(_ hit: SearchResult) { open(hit) }
    func jumpForTesting(_ destination: QuickFindDestination) { jump(destination) }

    /// 文件 › 新建重复任务（Things 的 File › New Repeating To-Do）：在当前列表（不能新建时在随时）新建一项，
    /// 选中它并打开重复对话框。取消对话框就把它撤掉；好了之后打开卡片、选中标题，好改名。
    public func newRepeatingToDo() {
        let view: ViewID = currentView.allowsCreate && currentView != .upcoming ? currentView : .anytime
        do {
            let id = try store.create(title: localizer["repeat.new_todo_title"], notes: "", in: view, after: nil)
            if currentView != view { show(view) }
            list.selectIDs([id])
            pickRepeat(for: id, onCancel: { [weak self] in
                guard let self else { return }
                if self.store.history.undoCommandID == "todo.create" { try? self.store.undo() }
            })
            onRepeatSet = { [weak self] in
                guard let self else { return }
                if self.currentView != .repeating, (try? self.store.task(id))?.repeatBadge?.isTemplate == true {
                    self.show(.repeating)
                }
                self.list.selectIDs([id])
                self.list.expandCard(id)
                self.list.selectTitleInOpenCard()
            }
        } catch { report(error) }
    }

    /// 新建重复任务好了之后做的事（只用一次）。
    private var onRepeatSet: (() -> Void)?

    /// 测试：停止重复的确认框直接给答案。
    var confirmStopOverride: (() -> Bool)?
    /// 测试用：代替改重复任务日期的询问框（N27）。
    var rescheduleOverride: ((RescheduleQuestion) -> RescheduleAnswer?)?
    /// 测试用：代替删除、关闭项目的询问框（L2）。
    var confirmDeleteOverride: ((Int, Int) -> Bool)?
    var confirmCloseOverride: ((Int) -> RemainingChoice??)?

    /// 链接、通知、外部新建指向的那一项：项目打开它（Things 的 `show?id=`：「Navigate into project」），
    /// 任务在它所在的列表里选中。垃圾箱里的项目在垃圾箱里选中。
    /// 特殊列表（N44，Things 的 Show Items 传多项）：把这几项按给定顺序放进一页。单项还是 `reveal`。
    public func showItems(_ ids: [TaskID]) {
        guard !ids.isEmpty else { return }
        show(.items(ids))
    }

    public func reveal(_ id: TaskID) {
        if let info = try? store.itemInfo(id), info.isProject, info.trashedAt == nil { show(.project(id)) } else { handlerReveal(id) }
    }

    private func handlerReveal(_ id: TaskID) {
        guard let row = try? store.task(id), let info = try? store.itemInfo(id) else { return }
        // 垃圾箱、日志里的项（N26）不在它的项目、领域里显示；随项目进了垃圾箱的任务自己没有行，选中那个项目。
        let home: ViewID
        if info.trashedAt != nil {
            home = .trash
        } else if case .project(let p) = row.container, (try? store.itemInfo(p))?.trashedAt != nil {
            return handlerReveal(p)
        } else if info.loggedAt != nil {
            home = .logbook
        } else {
            home = switch row.container {
            case .project(let p): .project(p)
            case .area(let a): .area(a)
            // 没有归属的模板只在「重复」列表里。
            case .none: row.repeatBadge?.isTemplate == true ? .repeating : Self.home(of: row, today: store.today)
            }
        }
        show(home)
        // 在日志还没显示的那几页里时先显示出来（N39）；被标签筛选或「隐藏以后的项」挡着时也是（Things 也展开 Later Items 再定位）；
        // 只展开这个列表，「隐藏以后的项」的设置不动（N30）。
        var isHidden: Bool { !list.bringIn([id]) }
        if isHidden { list.setTagFilters([]) }
        if isHidden, list.header.isHidingLater { list.showLaterHere() }
        list.selectIDs([id])
    }

    // MARK: 弹窗

    private func present(_ controller: NSViewController, kind: PopoverKind, anchor fixed: PopoverAnchor? = nil) {
        closePopover()
        guard let window else { return }
        let anchor = fixed ?? popoverAnchor(for: kind)
        lastPopoverAnchor = anchor
        // 所有弹窗都是没有箭头的面板（J3 的 Jump Start，L4 推广到全部，Things 一样）：挂在行、按钮或列表名正下方。
        let placement: AnchoredPanel.Placement = fixed != nil ? .leftAligned
            : anchor.view === list.tableForFocus ? .underRow : .centered
        // Jump Start、截止日、移动菜单、导航、标签、重复、简介对话框是深色的（Things 浅色外观下也是，M1）；查找跟着系统外观。
        let style: AnchoredPanel.Style = [.jumpStart, .deadline, .move, .navigation, .tags, .repeatPicker, .info].contains(kind) ? .dark : .standard
        panel.show(controller, in: window, placement: placement, style: style) { [weak view = anchor.view] in
            guard let view, let window = view.window else { return nil }
            return window.convertToScreen(view.convert(anchor.rect, to: nil))
        }
        panel.onClose = { [weak self] in self?.closePopover() }
        popoverKind = kind
    }

    struct PopoverAnchor {
        let view: NSView
        let rect: NSRect
    }

    /// 弹窗挂在哪里（E2，像 Things 3）：卡片图标发出的挂在图标下面，有选中项的挂在第一个选中的行下面
    /// （打开的卡片挂在它的日期或图标上），都由列表算；否则在列表顶部正中，导航也在那里。快速查找在窗口上部正中。
    /// 面板优先放在锚点下面，放不下时贴在上面（AnchoredPanel）。
    private func popoverAnchor(for kind: PopoverKind) -> PopoverAnchor {
        let command: String? = switch kind {
        case .jumpStart: "when.jump_start"
        case .deadline: "deadline.set"
        case .repeatPicker: "repeat.set"
        case .tags: "tags.edit"
        case .move: "todo.move"
        case .info: "todo.get_info"
        case .quickFind, .navigation: nil
        }
        if let command, let (view, rect) = list.anchorRect(for: command) {
            return PopoverAnchor(view: view, rect: rect)
        }
        // 快速查找在窗口正中（不是列表正中），上边离窗口顶 42（quickfind-mac-poster.jpg）。
        if kind == .quickFind, let content = window?.contentView {
            return PopoverAnchor(view: content, rect: NSRect(x: content.bounds.midX - 1, y: content.bounds.maxY - 42, width: 2, height: 2))
        }
        let top = list.view
        return PopoverAnchor(view: top, rect: NSRect(x: top.bounds.midX - 1, y: top.bounds.maxY - 40, width: 2, height: 2))
    }

    private var lastPopoverAnchor: PopoverAnchor?
    var lastPopoverAnchorForTesting: PopoverAnchor? { lastPopoverAnchor }

    private func closePopover() {
        panel.hide()
        popoverKind = nil
    }

    /// 弹窗：没有箭头的面板，整个窗口共用一个（J3、L4）。
    private let panel = AnchoredPanel()

    var isPopoverOpenForTesting: PopoverKind? { popoverKind }
    /// 最近一次报给用户的错误码（测试看有没有弹出错误）。
    private(set) var lastReportedErrorForTesting: String?
    var panelForTesting: AnchoredPanel? { panel.controller == nil ? nil : panel }
    var datePanelForTesting: NSPanel? { panelForTesting }
    var popoverControllerForTesting: NSViewController? { panel.controller }

    // MARK: 底部工具栏（ui-design §5.12）

    func refreshToolbar() {
        toolbar.update(BottomToolbar(dispatcher: dispatcher).buttons(in: focusContext, localizer: localizer))
    }

    var toolbarForTesting: BottomToolbarView { toolbar }
}

/// 第一响应者变化时通知窗口控制器。
final class ErrandWindow: NSWindow {
    var onFirstResponderChange: ((NSResponder?) -> Void)?

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let ok = super.makeFirstResponder(responder)
        if ok { onFirstResponderChange?(firstResponder) }
        return ok
    }
}

/// 列表 + 底部工具栏；列表内容最大 720 宽，更宽时居中（ui-design §3）。各段的空照 Things 量（N38）。
final class ContentViewController: NSViewController {
    var list: TaskListController!
    var toolbar: BottomToolbarView!
    var header: ListHeaderBar!
    var titleView: ListTitleView!
    var projectNotes: ProjectNotesView!
    var headerFields: ProjectHeaderFields!
    var banner: ReminderBanner!
    private var notesHeight: NSLayoutConstraint?
    private var fieldsHeight: NSLayoutConstraint?

    override func loadView() {
        // 背景跟着深色 / 浅色切换（固定的 cgColor 在切外观后不会变，深色模式下外围会留白）。
        let root = ThemedBackgroundView(color: Theme.bg)
        let listView = list.view
        addChild(list)
        listView.translatesAutoresizingMaskIntoConstraints = false
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        header.translatesAutoresizingMaskIntoConstraints = false
        titleView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(titleView)
        headerFields.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(headerFields)
        projectNotes.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(projectNotes)
        root.addSubview(header)
        banner.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(banner)
        root.addSubview(listView)
        root.addSubview(toolbar)
        // 列表在内容区里有最大宽度、居中；内容区本身随窗口变宽。
        // 以前"列表宽 = 内容区宽"是高优先级（750），和必需的最大宽度（当时 720）合起来，就把内容区钉死在 720，
        // 窗口最宽只能到 720 + 侧边栏 320 = 1040，再也拉不宽。现在"列表宽 = 内容区宽"只是低优先级的偏好，
        // 左右边距约束保证列表在内容区里：窗口更宽时列表停在最大宽度居中，内容区照样变宽。
        let fill = listView.widthAnchor.constraint(equalTo: root.widthAnchor)
        fill.priority = .defaultLow
        NSLayoutConstraint.activate([
            titleView.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 24),
            titleView.leadingAnchor.constraint(equalTo: listView.leadingAnchor),
            titleView.trailingAnchor.constraint(equalTo: listView.trailingAnchor),
            titleView.heightAnchor.constraint(equalToConstant: ListTitleView.height),
            headerFields.topAnchor.constraint(equalTo: titleView.bottomAnchor, constant: 3),
            headerFields.leadingAnchor.constraint(equalTo: listView.leadingAnchor),
            headerFields.trailingAnchor.constraint(equalTo: listView.trailingAnchor),
            projectNotes.topAnchor.constraint(equalTo: headerFields.bottomAnchor),
            projectNotes.leadingAnchor.constraint(equalTo: listView.leadingAnchor),
            projectNotes.trailingAnchor.constraint(equalTo: listView.trailingAnchor),
            header.topAnchor.constraint(equalTo: projectNotes.bottomAnchor),
            header.leadingAnchor.constraint(equalTo: listView.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: listView.trailingAnchor),
            banner.topAnchor.constraint(equalTo: header.bottomAnchor),
            banner.leadingAnchor.constraint(equalTo: listView.leadingAnchor, constant: ListMetrics.leading),
            banner.trailingAnchor.constraint(equalTo: listView.trailingAnchor, constant: -ListMetrics.trailing),
            listView.topAnchor.constraint(equalTo: banner.bottomAnchor),
            listView.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            listView.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor),
            listView.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor),
            listView.widthAnchor.constraint(lessThanOrEqualToConstant: ListMetrics.maxWidth),
            fill,
            listView.bottomAnchor.constraint(equalTo: toolbar.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: SidebarController.barHeight),
        ])
        let height = projectNotes.heightAnchor.constraint(equalToConstant: 0)
        height.isActive = true
        notesHeight = height
        // 项目备注跟着行数长（Things）；排出来的高度变了才改约束，避免布局里反复失效。
        projectNotes.onHeightChange = { [weak self] in
            guard let self, let notes = self.projectNotes, let c = self.notesHeight else { return }
            let h = notes.fittingHeight
            if abs(c.constant - h) > 0.5 { c.constant = h }
        }
        let fields = headerFields.heightAnchor.constraint(equalToConstant: 0)
        fields.isActive = true
        fieldsHeight = fields
        headerFields.onHeightChange = { [weak self] in
            guard let self, let fields = self.headerFields, let c = self.fieldsHeight else { return }
            let h = fields.fittingHeight
            if abs(c.constant - h) > 0.5 { c.constant = h }
        }
        view = root
    }
}

/// 底部工具栏：按钮来自 B4 的 BottomToolbar（同一套可用条件）；置灰的按钮保留位置。
final class BottomToolbarView: NSView {
    var onPress: ((String) -> Void)?
    private let stack = NSStackView()
    private(set) var buttons: [BottomToolbar.Button] = []
    /// 一个按钮占这一栏的几分之几：Things 的按钮间隔跟着窗口变宽（list-today.jpg、headings-project-mac.jpg 都是 13.7%）。
    private static let share: CGFloat = 0.137

    static let symbols: [String: String] = [
        "todo.create": "plus", "heading.create": "text.badge.plus", "when.jump_start": "calendar",
        "todo.move": "arrow.right", "nav.quick_find": "magnifyingglass",
    ]

    init() {
        super.init(frame: .zero)
        stack.orientation = .horizontal
        stack.spacing = 0
        // 上面一条细线，和侧边栏底栏的那条连成一条。
        let separator = NSBox()
        separator.boxType = .separator
        for view in [separator, stack] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func update(_ buttons: [BottomToolbar.Button]) {
        guard buttons != self.buttons else { return }
        self.buttons = buttons
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for b in buttons {
            // When 是 Things 的日历（J1，模板图，和其他按钮一样的灰）；其他按钮 Things 没给符号。
            let image = b.commandID == "when.jump_start" ? ThingsSymbol.when.template(size: 17)
                : NSImage(systemSymbolName: Self.symbols[b.commandID] ?? "circle", accessibilityDescription: b.tooltip)
            let button = NSButton(image: image ?? NSImage(), target: self, action: #selector(pressed(_:)))
            button.isBordered = false
            button.identifier = NSUserInterfaceItemIdentifier(b.commandID)
            button.isEnabled = b.isEnabled
            button.toolTip = b.disabledReason.map { "\(b.tooltip) — \($0)" } ?? b.tooltip
            button.setAccessibilityLabel(b.tooltip)
            stack.addArrangedSubview(button)
            button.widthAnchor.constraint(equalTo: widthAnchor, multiplier: Self.share).isActive = true
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }
    }

    @objc private func pressed(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue { onPress?(id) }
    }
}
