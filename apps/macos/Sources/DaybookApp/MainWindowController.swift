// 主窗口（ui-design §3、UI01）：侧边栏 + 列表 + 底部工具栏。窗口控制器负责：
// - 把 B4 的 FocusContext 填好（第一响应者、选中数、最上层弹窗、组字），CommandRouter 据此分派；
// - 窗口尺寸只交给 AppKit 的自动保存；侧边栏的收起、展开只交给分栏视图（窄窗口自动收起、变宽自动展开，
//   菜单 显示 ▸ 显示边栏 随时找回）。以前四套机制同时决定尺寸、互相打架，窗口总以最小尺寸打开、侧边栏丢失；
// - 主列表最大 720 居中，但不限制窗口本身能拉多宽；
// - 点到列表外（侧边栏、工具栏、空白处）时收起卡片并提交（B3 §7 第 8 条）；
// - 弹窗：快速查找、移动、Jump Start（M1 简化版）、确认框。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookList
import DaybookQuickFind
import DaybookSidebar
import DaybookStore

@MainActor
public final class MainWindowController: NSWindowController, NSWindowDelegate, AppWindowActions {
    public let store: CoreTaskStore
    public let sidebar: SidebarController
    public let list: TaskListController
    public let localizer: Localizer
    public let dispatcher: KeyDispatcher
    private let content = ContentViewController()
    private let toolbar = BottomToolbarView()
    private var split: NSSplitViewController!
    private var popover: NSPopover?
    private var popoverKind: PopoverKind?
    public private(set) var quickFind: QuickFindController!
    /// 打开设置、帮助面板：交给 AppDelegate（它持有这些窗口）。
    public var onSettings: (() -> Void)?
    public var onShortcutHelp: (() -> Void)?
    public var handler: AppCommandHandler!

    public static let defaultContentSize = NSSize(width: 960, height: 640)

    /// `frameAutosaveName` 为 nil 时不记忆窗口尺寸和侧边栏状态：冒烟测试用它。
    /// 冒烟测试和正式应用共用 bundle ID，也就共用偏好；记下测试时的尺寸会留给用户。
    public init(store: CoreTaskStore, localizer: Localizer, dispatcher: KeyDispatcher, defaults: UserDefaults = .standard,
                frameAutosaveName: String? = "DaybookMain") {
        self.store = store
        self.localizer = localizer
        self.dispatcher = dispatcher
        sidebar = SidebarController(store: store, defaults: defaults)
        list = TaskListController(store: store, view: .today)
        let window = DaybookWindow(contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
                                   styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                   backing: .buffered, defer: false)
        window.title = "Daybook"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 560, height: 420) // ui-design §3
        super.init(window: window)
        window.delegate = self
        window.onFirstResponderChange = { [weak self] responder in self?.firstResponderChanged(responder) }

        handler = AppCommandHandler(store: store, window: self, list: { [weak self] in self?.list })
        quickFind = QuickFindController(
            localizer: localizer,
            search: { [store] query in
                // 核心句柄内部有锁，可以在后台调用，不阻塞主线程（B4 §6 第 1 条）。
                try await Task.detached { try store.search(query) }.value.compactMap { hit in
                    TaskHit.Kind(rawValue: hit.kind).map {
                        TaskHit(id: hit.id, kind: $0, title: hit.title, isOpen: !hit.isDone, inTitle: hit.inTitle,
                                projectID: hit.projectID)
                    }
                }
            },
            jump: { [weak self] destination in self?.jump(destination) })

        content.list = list
        content.toolbar = toolbar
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
        // 装内容视图时窗口会按内容调整尺寸，所以先定回默认尺寸，再恢复上次记下的尺寸。
        // 注意 setFrameAutosaveName 只登记名字、之后自动保存，不会恢复尺寸；恢复要靠 setFrameUsingName。
        // 先恢复、后登记：先登记的话，上面这些调整会立刻写进偏好，把上次的尺寸覆盖掉。
        window.setContentSize(Self.defaultContentSize)
        let restored = frameAutosaveName.map { window.setFrameUsingName($0) } ?? false
        if !restored { window.center() }
        if let frameAutosaveName { window.setFrameAutosaveName(frameAutosaveName) }

        sidebar.onSelect = { [weak self] view in self?.list.show(view); self?.refreshToolbar() }
        sidebar.select(.today)
        list.onRequestMove = { [weak self] ids in self?.showMove(ids) }
        list.onError = { [weak self] in self?.report($0) }
        list.onSelectionChange = { [weak self] in self?.refreshToolbar() }
        list.onOpenTemplate = { [weak self] id in self?.handlerReveal(id) }
        sidebar.onError = { [weak self] in self?.report($0) }
        _ = store.subscribe { [weak self] _ in self?.refreshToolbar() }
        refreshToolbar()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: 焦点上下文（B4 §6 第 3 条）

    public var focusContext: FocusContext {
        let responder = window?.firstResponder
        let listFocused = (responder as? NSView).map { $0.isDescendant(of: list.view) } ?? false
        return FocusContext(view: listKind, selectionCount: list.selection.count, listFocused: listFocused,
                            isTextEditing: InputMethodState.isTextEditing(responder),
                            isComposing: InputMethodState.isComposing(responder), popover: popoverKind)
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
        case .tag: .filtered
        }
    }

    // MARK: 第一响应者：点到列表外收起卡片（B3 §7 第 8 条）

    private func firstResponderChanged(_ responder: NSResponder?) {
        guard list.isViewLoaded, let view = responder as? NSView else { return }
        if !view.isDescendant(of: list.view) { list.collapseCard() }
    }

    // MARK: 侧边栏（ui-design §3）

    public var isSidebarCollapsed: Bool { split.splitViewItems.first?.isCollapsed ?? true }

    /// 显示 / 隐藏边栏。转给分栏视图的原生动作，菜单 显示 ▸ 显示边栏 也走这里，侧边栏总能找回来。
    @IBAction public func toggleSidebar(_ sender: Any?) {
        split.toggleSidebar(sender)
    }

    public func windowWillClose(_ notification: Notification) {
        list.detach()
        sidebar.detach()
    }

    // MARK: AppWindowActions

    public var currentView: ViewID { list.currentView ?? .today }

    public func show(_ view: ViewID) {
        sidebar.select(view)
        if list.currentView != view { list.show(view) }
        window?.makeFirstResponder(list.tableForFocus)
        refreshToolbar()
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
        panel.onClose = { [weak self] in self?.closePopover() }
        present(panel, kind: .quickFind, size: NSSize(width: 420, height: 360))
    }

    public func showShortcutHelp() { onShortcutHelp?() }
    public func showSettings() { onSettings?() }

    public func toggleToolbar() {
        toolbar.isHidden.toggle()
    }

    public func showMove(_ ids: [TaskID]) {
        guard let snapshot = try? store.sidebar() else { return }
        closePopover()
        let move = QuickMoveController(snapshot: snapshot, ids: ids, onConfirm: { [weak self] ids, destination in
            self?.closePopover()
            self?.list.move(ids, to: destination)
        }, onCancel: { [weak self] in self?.closePopover() })
        present(move, kind: .move, size: NSSize(width: 260, height: 300))
    }

    public func pickWhen(for ids: [TaskID]) {
        let picker = DatePickerController(localizer: localizer, mode: .when, today: store.today,
                                          preview: { [store] in try? store.parseDate($0) }) { [weak self] choice in
            guard let self else { return }
            self.closePopover()
            guard let choice else { return }
            self.apply(choice, toWhenOf: ids)
        }
        present(picker, kind: .jumpStart, size: NSSize(width: 300, height: 380))
    }

    /// Jump Start 的选择：按钮和日历走 setWhen；输入框的文字交给核心的 JumpStart（同一个日期解析）。
    func apply(_ choice: DatePickerController.Choice, toWhenOf ids: [TaskID]) {
        do {
            switch choice {
            case .when(let when): try store.setWhen(ids, when)
            case .text(let text): try store.jumpStart(ids, text: text)
            case .deadline: return
            }
            handler.warnConflicts(ids)
        } catch { report(error) }
    }

    public func pickDeadline(for ids: [TaskID]) {
        let picker = DatePickerController(localizer: localizer, mode: .deadline, today: store.today) { [weak self] choice in
            guard let self else { return }
            self.closePopover()
            guard case .deadline(let day)? = choice else { return }
            do {
                try self.store.setDeadline(ids, day)
                self.handler.warnConflicts(ids)
            } catch { self.report(error) }
        }
        present(picker, kind: .deadline, size: NSSize(width: 300, height: 260))
    }

    /// ⇧⌘R：没有重复时设置，已有时修改；模板另可创建下一份、暂停/恢复（§5.7）。
    public func pickRepeat(for id: TaskID) {
        let existing = try? store.repeatRule(id)
        let picker = RepeatPickerController(localizer: localizer, store: store, existing: existing) { [weak self] result in
            guard let self else { return }
            self.closePopover()
            guard let result else { return }
            do {
                switch result {
                case .set(let setting):
                    if existing == nil { try self.store.setRepeat(id, setting) } else { try self.store.editRepeat(id, setting) }
                case .remove:
                    if self.confirmStopRepeat() { try self.store.stopRepeat([id]) }
                case .createNext: try self.store.createNextOccurrence(id)
                case .pause: try self.store.pauseRepeat([id])
                case .resume: try self.store.resumeRepeat([id])
                }
            } catch { self.report(error) }
        }
        present(picker, kind: .repeatPicker, size: NSSize(width: 340, height: 380))
    }

    /// 停止前说明：模板转普通项，已生成的副本保留（§5.7）。
    public func confirmStopRepeat() -> Bool {
        let alert = NSAlert()
        alert.messageText = localizer["repeat.stop_confirm"]
        alert.addButton(withTitle: localizer["command.repeat.stop"])
        alert.addButton(withTitle: localizer["settings.cancel"])
        return alert.runModal() == .alertFirstButtonReturn
    }

    public func confirmDelete(items: Int, headings: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(format: localizer["alert.delete_project"], items, headings)
        alert.addButton(withTitle: localizer["command.todo.delete"])
        alert.addButton(withTitle: localizer["settings.cancel"])
        return alert.runModal() == .alertFirstButtonReturn
    }

    public func chooseRestoreTarget(for ids: [TaskID]) -> RestoreTarget? {
        let alert = NSAlert()
        alert.messageText = localizer["error.restore_target_missing"]
        alert.addButton(withTitle: localizer["restore.no_list"])
        alert.addButton(withTitle: localizer["restore.inbox"])
        alert.addButton(withTitle: localizer["settings.cancel"])
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .noList
        case .alertSecondButtonReturn: return .inbox
        default: return nil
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
        NSLog("daybook: %@ (%@)", String(describing: error), code)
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

    public func askTitle(prompt: String) -> String? {
        let alert = NSAlert()
        alert.messageText = localizer["command.\(prompt)"]
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: localizer["alert.create"])
        alert.addButton(withTitle: localizer["settings.cancel"])
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    // MARK: 快速查找跳转

    private func jump(_ destination: QuickFindDestination) {
        switch destination {
        case .list(let kind):
            if let view = ViewID(key: kind.rawValue) { show(view) }
        case .project(let id): show(.project(id))
        case .area(let id): show(.area(id))
        case .heading(_, let project): show(.project(project))
        case .todo(let id):
            handlerReveal(id)
        case .quickJump(let jump):
            switch jump {
            case .settings: showSettings()
            case .tomorrow: show(.upcoming)
            case .allProjects: show(.anytime)
            case .loggedProjects: show(.logbook)
            case .deadlines, .repeating: show(.upcoming) // 过滤视图随 C3
            }
        case .tag, .continueSearch:
            break // 标签随 T16；继续搜索的结果页随 C3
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

    /// 在所属列表里选中一个任务（快速查找、`daybook://show?id=`、外部新建之后）。
    public func reveal(_ id: TaskID) { handlerReveal(id) }

    private func handlerReveal(_ id: TaskID) {
        guard let row = try? store.task(id) else { return }
        let home: ViewID = switch row.container {
        case .project(let p): .project(p)
        case .area(let a): .area(a)
        case .none: Self.home(of: row, today: store.today)
        }
        show(home)
        list.selectIDs([id])
    }

    // MARK: 弹窗

    private func present(_ controller: NSViewController, kind: PopoverKind, size: NSSize) {
        closePopover()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.contentSize = size
        popover.delegate = PopoverCloser.shared
        PopoverCloser.shared.onClose[ObjectIdentifier(popover)] = { [weak self] in
            if self?.popover === popover { self?.popover = nil; self?.popoverKind = nil }
        }
        let anchor = list.view
        popover.show(relativeTo: NSRect(x: anchor.bounds.midX - 1, y: anchor.bounds.maxY - 40, width: 2, height: 2),
                     of: anchor, preferredEdge: .maxY)
        self.popover = popover
        popoverKind = kind
    }

    private func closePopover() {
        popover?.close()
        popover = nil
        popoverKind = nil
    }

    var isPopoverOpenForTesting: PopoverKind? { popoverKind }

    // MARK: 底部工具栏（ui-design §5.12）

    func refreshToolbar() {
        toolbar.update(BottomToolbar(dispatcher: dispatcher).buttons(in: focusContext, localizer: localizer))
    }

    var toolbarForTesting: BottomToolbarView { toolbar }
}

/// 第一响应者变化时通知窗口控制器。
final class DaybookWindow: NSWindow {
    var onFirstResponderChange: ((NSResponder?) -> Void)?

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let ok = super.makeFirstResponder(responder)
        if ok { onFirstResponderChange?(firstResponder) }
        return ok
    }
}

/// 列表 + 底部工具栏；列表最大 720 宽，更宽时居中（ui-design §3）。
final class ContentViewController: NSViewController {
    var list: TaskListController!
    var toolbar: BottomToolbarView!

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = Theme.bg.cgColor
        let listView = list.view
        addChild(list)
        listView.translatesAutoresizingMaskIntoConstraints = false
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(listView)
        root.addSubview(toolbar)
        // 列表在内容区里最宽 720、居中；内容区本身随窗口变宽。
        // 以前"列表宽 = 内容区宽"是高优先级（750），和必需的"列表 ≤ 720"合起来，就把内容区钉死在 720，
        // 窗口最宽只能到 720 + 侧边栏 320 = 1040，再也拉不宽。现在"列表宽 = 内容区宽"只是低优先级的偏好，
        // 左右边距约束保证列表在内容区里：窗口更宽时列表停在 720 居中，内容区照样变宽。
        let fill = listView.widthAnchor.constraint(equalTo: root.widthAnchor)
        fill.priority = .defaultLow
        NSLayoutConstraint.activate([
            listView.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 8),
            listView.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            listView.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor),
            listView.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor),
            listView.widthAnchor.constraint(lessThanOrEqualToConstant: 720),
            fill,
            listView.bottomAnchor.constraint(equalTo: toolbar.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 40),
        ])
        view = root
    }
}

/// 底部工具栏：按钮来自 B4 的 BottomToolbar（同一套可用条件）；置灰的按钮保留位置。
final class BottomToolbarView: NSView {
    var onPress: ((String) -> Void)?
    private let stack = NSStackView()
    private(set) var buttons: [BottomToolbar.Button] = []

    static let symbols: [String: String] = [
        "todo.create": "plus", "heading.create": "text.badge.plus", "when.jump_start": "calendar",
        "todo.move": "arrow.right", "nav.quick_find": "magnifyingglass",
    ]

    init() {
        super.init(frame: .zero)
        stack.orientation = .horizontal
        stack.spacing = 24
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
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
            let image = NSImage(systemSymbolName: Self.symbols[b.commandID] ?? "circle", accessibilityDescription: b.tooltip)
            let button = NSButton(image: image ?? NSImage(), target: self, action: #selector(pressed(_:)))
            button.isBordered = false
            button.identifier = NSUserInterfaceItemIdentifier(b.commandID)
            button.isEnabled = b.isEnabled
            button.toolTip = b.disabledReason.map { "\(b.tooltip) — \($0)" } ?? b.tooltip
            button.setAccessibilityLabel(b.tooltip)
            stack.addArrangedSubview(button)
        }
    }

    @objc private func pressed(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue { onPress?(id) }
    }
}

/// NSPopover 的 delegate 只能是对象；用一个共享对象把关闭事件转回窗口控制器。
@MainActor
final class PopoverCloser: NSObject, NSPopoverDelegate {
    static let shared = PopoverCloser()
    var onClose: [ObjectIdentifier: () -> Void] = [:]

    func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover else { return }
        onClose.removeValue(forKey: ObjectIdentifier(popover))?()
    }
}
