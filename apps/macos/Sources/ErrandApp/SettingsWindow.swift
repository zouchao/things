// 设置（⌘,，ui-design §5.10）。N64 起是 5 个 tab：常规／快速添加／提醒／集成／高级。
// 「常规」的移入日志、在菜单栏显示图标（C5，requirements §2.3a）；「快速添加」的全局快捷键录制（C2）；
// 「提醒」的通知开关、声音、系统通知权限状态与覆盖情况（C4）、开机时启动（C5）；
// 「高级」的数据位置、备份与恢复。
// 「集成」原来是日历／Jira／Teams 三个独立 tab ＋ 允许外部添加一页，N64 收成四个分组节整页滚动，
// N68 起是 master-detail：左列表（220pt，图标＋名字＋徽章＋启用 switch，底部 ＋/−）选一个集成，
// 右详情就是它的配置 pane（注册表见 IntegrationPlugin.swift）；select(tab:) 仍认旧的四个 key。
// N69：右详情的**配置字段**改成暂存——编辑先入暂存（不写偏好/Keychain、不重估状态），
// 右下「保存」提交**选中那一个**插件的暂存，「撤销」回到上次已保存值，没改动时两个按钮禁用；
// 切走选中行＝丢弃暂存（不静默写盘）。**启用开关仍即时**（左行 switch 和右详情的总开关，N68 行为不变）。
// 各节内容：日历事件（N45）总开关、勾选的日历、系统权限状态；Jira（N51）站点／邮箱／token／JQL；
// Teams（N53）总开关、「登录 Microsoft」、账号/状态行、刷新——登录只由这一节显式触发（F2）；
// 外部添加（C2，design.md §9.1）默认关闭。
// N70：集成页右上多一个「使用教程」入口（右详情顶栏，右边缘 24pt），打开 CLI／errand:// 的用法文档；
// 外部添加那一页只留开关＋安全说明，原来的 monospace cli 示例行搬进文档（开关行为零变化）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandStore

@MainActor
public final class SettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: CoreTaskStore
    private let localizer: Localizer
    private let paths: AppPaths
    public let backups: BackupListModel
    private let table = NSTableView()
    private let logMode = NSPopUpButton()
    private let restoreButton = NSButton()
    private let status = NSTextField(labelWithString: "")
    /// 恢复前的确认框；测试替换成直接回答。
    public var confirm: (String) -> Bool = { text in
        let alert = NSAlert()
        alert.messageText = text
        alert.alertStyle = .warning
        alert.addButton(withTitle: Localizer.system["settings.backup.restore"])
        alert.addButton(withTitle: Localizer.system["settings.cancel"])
        return alert.runModal() == .alertFirstButtonReturn
    }
    public var onError: ((Error) -> Void)?
    private let quickAdd: QuickAddCoordinator?
    let externalAddToggle = NSButton()
    private let hotKeyLabel = NSTextField(labelWithString: "")
    /// C5：快速添加并自动填充的全局快捷键（默认 ⌃⌥Space，可改、可清除）。
    let autofillHotKeyLabel = NSTextField(labelWithString: "")
    /// 正在录制哪一个：快速添加或自动填充。
    private var recordingAutofill = false
    private let hotKeyStatus = NSTextField(wrappingLabelWithString: "")
    private var recorder: Any?
    private var tabs: NSTabViewController?
    /// N68：旧 tab key → 插件 id。select(tab:) 还认这四个 key，落到集成页并选中对应那一行。
    static let integrationPluginIDs = ["settings.tab.calendar": "calendar", "settings.tab.jira": "jira",
                                       "settings.tab.teams": "teams", "settings.external_add.section": "external_add"]
    /// N68：每个集成的配置 pane 只造一次（控件是同一批）。
    private var integrationPanes: [String: NSView] = [:]
    /// 左列表（master）：一行一个已加进面板的集成，底部 ＋/−。
    private let integrationMaster = NSStackView()
    private let integrationRowsStack = NSStackView()
    private let integrationRowsScroll = NSScrollView()
    /// 右详情（detail）：选中那一行的配置 pane，套滚动视图（内容高了靠滚，不横向溢出）。
    private let integrationDetailScroll = NSScrollView()
    let integrationAddButton = NSButton()
    let integrationRemoveButton = NSButton()
    /// ＋ 的候选菜单（目录减去已加）。
    let integrationAddMenu = NSMenu()
    /// N70：集成页右上的「使用教程」——打开 CLI／errand:// 的用法文档（不抢前台、可关）。
    let integrationGuideButton = NSButton()
    /// N70：使用教程窗口，第一次点入口时才建，之后复用同一个。
    private var usageGuide: UsageGuideWindowController?
    var usageGuideForTesting: UsageGuideWindowController? { usageGuide }
    /// N69：右详情底部右侧的「撤销／保存」。作用于**当前选中**那一个插件的暂存，没改动时都禁用。
    let integrationSaveButton = NSButton()
    let integrationRevertButton = NSButton()
    private let integrationFooter = NSStackView()
    /// N69：配置字段的暂存（按插件一份，nil＝没有未保存改动）。启用开关不在这里——它仍即时生效。
    private var jiraDraft: JiraDraft?
    private var teamsClientIDDraft: String?
    private var calendarDraft: Set<String>?
    /// 怎么把 ＋ 的菜单弹出来。NSMenu.popUp 是模态事件循环，测试里换成不弹的替身
    /// （照这个类里 `confirm` 的做法）：菜单内容照样建，只是不进循环。
    var presentIntegrationAddMenu: (NSMenu, NSView) -> Void = { menu, view in
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }
    private var integrationRowViews: [IntegrationRow] = []
    private var selectedIntegration: String?
    /// 左列表一行的四件套：图标＋名字＋徽章＋启用 switch。
    struct IntegrationRow {
        let pluginID: String
        let view: IntegrationRowView
        let icon: NSImageView
        let name: NSTextField
        let badge: NSTextField
        /// 启用开关：真的滑动 switch（NSSwitch），不是勾选框——名字是旁边独立的标签。
        let toggle: NSSwitch
    }
    var integrationRows: [IntegrationRow] { integrationRowViews }

    var selectedIntegrationID: String? { selectedIntegration }
    var integrationMasterForTesting: NSView { integrationMaster }
    var integrationDetailForTesting: NSView { integrationDetailScroll }
    private let reminders: ReminderService?
    /// N51：Jira 只读工单。nil 时这一页只说明功能（列表演示、没有 Jira 的测试）。
    private let jira: JiraService?
    /// API token 存这里（Keychain），**不**进 UserDefaults、不进核心设置表。
    private let secrets: SecretStore
    let jiraEnabled = NSButton()
    let jiraSite = NSTextField()
    let jiraEmail = NSTextField()
    let jiraToken = NSSecureTextField()
    let jiraQuery = NSTextView()
    let jiraVerify = NSButton()
    let jiraStatus = NSTextField(wrappingLabelWithString: "")
    private let jiraQueryScroll = NSScrollView()
    /// N45：日历事件。nil 时这一页只说明功能（列表演示、没有事件库的测试）。
    private let calendar: CalendarService?
    let calendarEnabled = NSButton()
    let calendarPermission = NSTextField(labelWithString: "")
    let calendarAuthorize = NSButton()
    let calendarOpenSystem = NSButton()
    let calendarBlocked = NSTextField(wrappingLabelWithString: "")
    let calendarList = NSStackView()
    let calendarEmpty = NSTextField(wrappingLabelWithString: "")
    private let calendarHeader = NSTextField(labelWithString: "")
    private let calendarScroll = NSScrollView()
    /// N68：集成插件的目录与面板成员（内部注册表）。描述符包装下面这些服务和现有的 pane 构造器，
    /// 服务接线照旧；平台值可注入，所以「windows 无 Apple 日历」是测得出来的。
    let integrationRegistry: IntegrationRegistry
    /// N53：Teams 只读会议。nil 时这一页只说明功能（列表演示、没有 Teams 的测试）。
    private let teams: TeamsService?
    let teamsEnabled = NSButton()
    /// N67：Entra 应用注册的 client_id。公开值，明文显示、明文存本机偏好（不进 Keychain）。
    let teamsClientID = NSTextField()
    let teamsLogin = NSButton()
    let teamsAccount = NSTextField(labelWithString: "")
    let teamsStatus = NSTextField(wrappingLabelWithString: "")
    let teamsReload = NSButton()
    /// N71：退出登录（换账号用）。只在已登录时出现——空态不堆按钮。
    let teamsLogout = NSButton()
    let remindersEnabled = NSButton()
    let remindersSound = NSButton()
    let permissionLabel = NSTextField(labelWithString: "")
    let coverageLabel = NSTextField(wrappingLabelWithString: "")
    let authorizeButton = NSButton()
    let openSystemButton = NSButton()
    /// C5：开机时启动（SMAppService.mainApp，测试里是替身）。只在用户拨动开关时注册。
    private let loginItem: LoginItemControlling?
    let launchAtLogin = NSButton()
    let loginStatus = NSTextField(wrappingLabelWithString: "")
    let openLoginItems = NSButton()
    /// C5：菜单栏图标开关；改了以后由应用装上或拿掉图标。
    private let statusItemPreference: StatusItemPreference
    let showStatusItem = NSButton()
    /// 「在今天列表中分组」（K4，Things → 设置 → 常规）：存在核心里。
    let groupToday = NSButton()
    public var onStatusItemVisible: ((Bool) -> Void)?
    /// 应用图标上的数字（N36，Things → 设置 → 通用 → Badge Count）；选了以后由应用更新图标。
    private let badgePreference: AppBadgePreference
    let badgeCount = NSPopUpButton()
    public var onBadgeMode: (() -> Void)?
    /// 系统不让显示时的说明和「打开系统设置」。
    let badgeBlocked = NSStackView()
    /// 系统允许了（刚补上权限，或用户从系统设置回来）。
    public var onBadgeAllowed: (() -> Void)?
    private var keyObserver: NSObjectProtocol?

    /// 切到某一页（资源键作标识，例如首次录制快捷键时打开「快速添加」）。
    /// N68：日历／Jira／Teams／外部添加四个旧 key 映射到「集成」页，并**选中对应那一行**
    /// （右详情就是它的配置 pane）；刷新钩子照旧按原 key 走。
    func select(tab key: String) {
        guard let tabs else { return }
        let plugin = Self.integrationPluginIDs[key]
        let target = plugin == nil ? key : "settings.tab.integrations"
        guard let i = tabs.tabViewItems.firstIndex(where: { $0.identifier as? String == target }) else { return }
        tabs.selectedTabViewItemIndex = i
        if key == "settings.tab.calendar" {
            calendar?.settingsOpened()
            refreshCalendar()
        }
        if key == "settings.tab.jira" { refreshJira() }
        if key == "settings.tab.teams" { refreshTeams() }
        if let plugin { selectIntegration(plugin) }
    }

    /// 选中左列表的某一行：右详情换成它的配置 pane。nil＝不选（右详情空着）。
    /// 传进来的 id 已经被移出面板时先加回来——旧入口（快速查找、菜单栏、select(tab:)）不能变成死路。
    func selectIntegration(_ id: String?) {
        // 这个平台没有它（windows 上的 Apple 日历）：不选，落到剩下的第一行。
        var target = id
        if let id, integrationRegistry.plugin(id: id) == nil { target = integrationRegistry.members.first?.id }
        if let target, !integrationRegistry.members.contains(where: { $0.id == target }) {
            integrationRegistry.add(id: target)
            reloadIntegrationRows()
        }
        // N69：切走选中行＝丢弃它的暂存（不静默写盘，也不弹模态）。切回来看到的就是已保存值。
        if let old = selectedIntegration, old != target { discardDraft(for: old) }
        selectedIntegration = target
        showDetail(for: target)
        syncIntegrationRows()
    }

    /// 右详情：选中那一行的配置 pane（复用现有构造器，控件是同一批）。没选中就空着。
    private func showDetail(for id: String?) {
        guard let id, let plugin = integrationRegistry.plugin(id: id) else {
            integrationDetailScroll.documentView = nil
            return
        }
        let pane = plugin.makePane()
        guard integrationDetailScroll.documentView !== pane else { return }
        // 换 pane 前把上一个从父视图摘掉：AppKit 不会自动把旧 documentView 拿走。
        integrationDetailScroll.documentView?.removeFromSuperview()
        pane.translatesAutoresizingMaskIntoConstraints = false
        integrationDetailScroll.documentView = pane
        NSLayoutConstraint.activate([
            pane.leadingAnchor.constraint(equalTo: integrationDetailScroll.contentView.leadingAnchor),
            pane.topAnchor.constraint(equalTo: integrationDetailScroll.contentView.topAnchor),
            pane.widthAnchor.constraint(equalTo: integrationDetailScroll.contentView.widthAnchor),
        ])
        // 换 pane 后回到顶上：上一个 pane 可能已经被滚下去了。
        integrationDetailScroll.contentView.scroll(to: .zero)
        integrationDetailScroll.reflectScrolledClipView(integrationDetailScroll.contentView)
    }

    var tabsForTesting: NSTabViewController? { tabs }

    public init(store: CoreTaskStore, paths: AppPaths, localizer: Localizer, quickAdd: QuickAddCoordinator? = nil,
                reminders: ReminderService? = nil, loginItem: LoginItemControlling? = nil,
                statusItemPreference: StatusItemPreference = StatusItemPreference(),
                badgePreference: AppBadgePreference = AppBadgePreference(),
                calendar: CalendarService? = nil, jira: JiraService? = nil, teams: TeamsService? = nil,
                secrets: SecretStore = KeychainSecretStore(),
                integrationDefaults: UserDefaults = .standard, integrationLibrary: URL? = nil,
                integrationPlatform: IntegrationPlatform = .macOS) {
        self.reminders = reminders
        self.calendar = calendar
        self.jira = jira
        self.teams = teams
        self.secrets = secrets
        self.loginItem = loginItem
        self.statusItemPreference = statusItemPreference
        self.badgePreference = badgePreference
        self.store = store
        self.paths = paths
        self.localizer = localizer
        self.quickAdd = quickAdd
        backups = BackupListModel(store: store, localizer: { localizer[$0] })
        integrationRegistry = IntegrationRegistry(plugins: [], platform: integrationPlatform,
                                                  preferences: IntegrationPanelPreferences(defaults: integrationDefaults,
                                                                                           library: integrationLibrary))
        // N68：集成页改成 master-detail（左 220pt ＋ 1pt 分隔 ＋ 右详情），右详情要装得下
        // 现有 Jira/Teams pane 的「标签 96 ＋ 间距 8 ＋ 输入框 320 ＋ 左右各 24」＝472pt，
        // 所以窗口从 560 加宽到 700（右详情 479pt）。pane 构造器一个字节没改。
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 440),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = localizer["command.app.settings"].replacingOccurrences(of: "…", with: "")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        // 描述符包住的是**这个窗口**现有的 pane 构造器和启用态，所以 super.init 之后才装。
        integrationRegistry.setPlugins(integrationDescriptors())
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.addTabViewItem(item("settings.tab.general", "gearshape", generalPane()))
        if quickAdd != nil {
            tabs.addTabViewItem(item("settings.tab.quick_add", "keyboard", quickAddPane()))
        }
        tabs.addTabViewItem(item("settings.tab.reminders", "bell", remindersPane()))
        tabs.addTabViewItem(item("settings.tab.integrations", "link", integrationsPane()))
        tabs.addTabViewItem(item("settings.tab.advanced", "externaldrive", advancedPane()))
        window.contentViewController = tabs
        self.tabs = tabs
        window.setContentSize(NSSize(width: 700, height: 440))
        checkBadge(request: false)
        // 用户可能刚在系统设置里改了：回到这个窗口时重读。
        keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkBadge(request: false)
                // 用户可能刚在系统设置里改了日历权限：回到这个窗口时重读。
                self?.refreshCalendar()
                self?.refreshJira()
                self?.refreshTeams()
            }
        }
        calendar?.onStatus = { [weak self] in self?.refreshCalendar() }
        // 状态行是 onStatus 的唯一消费者（侧边栏走多路订阅，不占这个槽）。
        jira?.onStatus = { [weak self] in self?.refreshJira() }
        teams?.onStatus = { [weak self] in self?.refreshTeams() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func item(_ key: String, _ symbol: String, _ view: NSView) -> NSTabViewItem {
        let vc = NSViewController()
        vc.view = view
        let item = NSTabViewItem(viewController: vc)
        item.label = localizer[key]
        item.identifier = key
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    // MARK: 常规

    private func generalPane() -> NSView {
        let label = NSTextField(labelWithString: localizer["settings.log_mode"])
        for mode in LogMode.allCases {
            logMode.addItem(withTitle: localizer["settings.log_mode.\(mode.rawValue)"])
            logMode.lastItem?.representedObject = mode.rawValue
        }
        if let current = try? store.logMode(), let index = LogMode.allCases.firstIndex(of: current) {
            logMode.selectItem(at: index)
        }
        logMode.target = self
        logMode.action = #selector(logModeChanged)
        let note = NSTextField(wrappingLabelWithString: localizer["settings.log_mode.note"])
        note.textColor = .secondaryLabelColor
        let row = NSStackView(views: [label, logMode])
        groupToday.setButtonType(.switch)
        groupToday.title = localizer["settings.group_today"]
        groupToday.state = (try? store.groupToday()) == true ? .on : .off
        groupToday.target = self
        groupToday.action = #selector(groupTodayChanged)
        for mode in AppBadgeMode.allCases { badgeCount.addItem(withTitle: localizer["settings.badge.\(mode.rawValue)"]) }
        badgeCount.selectItem(at: AppBadgeMode.allCases.firstIndex(of: badgePreference.mode)!)
        badgeCount.setAccessibilityLabel(localizer["settings.badge"])
        badgeCount.target = self
        badgeCount.action = #selector(badgeCountChanged)
        let blocked = NSTextField(wrappingLabelWithString: localizer["settings.badge.blocked"])
        blocked.textColor = .secondaryLabelColor
        blocked.widthAnchor.constraint(lessThanOrEqualToConstant: 500).isActive = true
        badgeBlocked.setViews([blocked, NSButton(title: localizer["settings.reminders.open_system"], target: self,
                                                 action: #selector(openSystemSettings))], in: .leading)
        badgeBlocked.orientation = .vertical
        badgeBlocked.alignment = .leading
        badgeBlocked.setHuggingPriority(.required, for: .vertical)
        badgeBlocked.isHidden = true
        let badgeRow = NSStackView(views: [NSTextField(labelWithString: localizer["settings.badge"]), badgeCount])
        showStatusItem.setButtonType(.switch)
        showStatusItem.title = localizer["settings.status_item"]
        showStatusItem.state = statusItemPreference.isVisible ? .on : .off
        showStatusItem.target = self
        showStatusItem.action = #selector(showStatusItemChanged)
        let statusNote = NSTextField(wrappingLabelWithString: localizer["settings.status_item.note"])
        statusNote.textColor = .secondaryLabelColor
        for v in [note, statusNote] { v.widthAnchor.constraint(lessThanOrEqualToConstant: 500).isActive = true }
        let stack = NSStackView(views: [row, note, groupToday, badgeRow, badgeBlocked, showStatusItem, statusNote])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.frame = NSRect(x: 0, y: 0, width: 560, height: 380)
        return stack
    }

    @objc func groupTodayChanged() {
        do { try store.setGroupToday(groupToday.state == .on) } catch { onError?(error) }
    }

    @objc private func badgeCountChanged() {
        badgePreference.mode = AppBadgeMode.allCases[badgeCount.indexOfSelectedItem]
        onBadgeMode?()
        checkBadge(request: true)
    }

    /// 系统会不会显示图标上的数字；不会时说明。选了「无」就不问系统。
    private func checkBadge(request: Bool) {
        guard badgePreference.mode != .off, let reminders else {
            badgeBlocked.isHidden = true
            return
        }
        Task { [weak self] in
            let allowed = await reminders.badgeAllowed(request: request)
            guard let self, badgePreference.mode != .off else { return }
            badgeBlocked.isHidden = allowed
            if allowed { onBadgeAllowed?() }
        }
    }

    @objc func showStatusItemChanged() {
        let visible = showStatusItem.state == .on
        statusItemPreference.isVisible = visible
        onStatusItemVisible?(visible)
    }

    @objc private func logModeChanged() {
        guard let raw = logMode.selectedItem?.representedObject as? String, let mode = LogMode(rawValue: raw) else { return }
        do { try store.setLogMode(mode) } catch { onError?(error) }
    }

    // MARK: 快速添加：全局快捷键（ui-design §7 规则 3）

    private func quickAddPane() -> NSView {
        let record = NSButton(title: localizer["settings.hotkey.record"], target: self, action: #selector(startRecording))
        let clear = NSButton(title: localizer["settings.hotkey.clear"], target: self, action: #selector(clearHotKey))
        let row = NSStackView(views: [NSTextField(labelWithString: localizer["settings.hotkey"]), hotKeyLabel, record, clear])
        let recordAutofill = NSButton(title: localizer["settings.hotkey.record"], target: self, action: #selector(startRecordingAutofill))
        let clearAutofill = NSButton(title: localizer["settings.hotkey.clear"], target: self, action: #selector(clearAutofillHotKey))
        let autofillRow = NSStackView(views: [NSTextField(labelWithString: localizer["settings.hotkey.autofill"]), autofillHotKeyLabel,
                                              recordAutofill, clearAutofill])
        let autofillNote = NSTextField(wrappingLabelWithString: localizer["settings.hotkey.autofill.note"])
        autofillNote.textColor = .secondaryLabelColor
        hotKeyStatus.textColor = .secondaryLabelColor
        hotKeyStatus.stringValue = localizer["settings.hotkey.note"]
        refreshHotKey()
        return pane([row, autofillRow, hotKeyStatus, autofillNote])
    }

    private func refreshHotKey() {
        hotKeyLabel.stringValue = quickAdd?.binding.combo?.display ?? localizer["settings.hotkey.none"]
        hotKeyLabel.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        autofillHotKeyLabel.stringValue = quickAdd?.autofillBinding.combo?.display ?? localizer["settings.hotkey.none"]
        autofillHotKeyLabel.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
    }

    /// 下一次按键就是新的快捷键；Esc 取消。录制期间本窗口的按键不往下传。
    @objc private func startRecording() {
        recordingAutofill = false
        beginRecording()
    }

    @objc private func startRecordingAutofill() {
        recordingAutofill = true
        beginRecording()
    }

    private func beginRecording() {
        hotKeyStatus.stringValue = localizer["settings.hotkey.recording"]
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.recorded(event) }
            return nil
        }
    }

    private func recorded(_ event: NSEvent) {
        if let recorder { NSEvent.removeMonitor(recorder) }
        recorder = nil
        guard event.keyCode != 53, let quickAdd else { // Esc
            hotKeyStatus.stringValue = localizer["settings.hotkey.note"]
            return
        }
        let combo = HotKeyCombo(event: event)
        if recordingAutofill {
            showAutofill(quickAdd.autofillBinding.record(combo))
        } else {
            show(quickAdd.binding.record(combo))
        }
    }

    /// 自动填充键的录制结果；冲突说明和快速添加的一样。
    func showAutofill(_ outcome: HotKeyBinding.Outcome) {
        show(outcome)
    }

    @objc func clearAutofillHotKey() {
        quickAdd?.autofillBinding.clear()
        refreshHotKey()
    }

    func show(_ outcome: HotKeyBinding.Outcome) {
        switch outcome {
        case .bound: hotKeyStatus.stringValue = localizer["settings.hotkey.note"]
        case .conflict(let combo, _): hotKeyStatus.stringValue = String(format: localizer["settings.hotkey.conflict"], combo.display)
        case .needsModifier: hotKeyStatus.stringValue = localizer["settings.hotkey.needs_modifier"]
        }
        refreshHotKey()
    }

    @objc private func clearHotKey() {
        quickAdd?.binding.clear()
        refreshHotKey()
    }

    // MARK: 提醒（ui-design §5.10）：通知开关、声音、系统通知权限状态

    private func remindersPane() -> NSView {
        remindersEnabled.setButtonType(.switch)
        remindersEnabled.title = localizer["settings.reminders.enabled"]
        remindersEnabled.state = ReminderPreferences.enabled ? .on : .off
        remindersEnabled.target = self
        remindersEnabled.action = #selector(remindersEnabledChanged)
        remindersSound.setButtonType(.switch)
        remindersSound.title = localizer["settings.reminders.sound"]
        remindersSound.state = ReminderPreferences.sound ? .on : .off
        remindersSound.target = self
        remindersSound.action = #selector(remindersSoundChanged)
        permissionLabel.setAccessibilityIdentifier("settings.reminders.permission")
        authorizeButton.title = localizer["settings.reminders.authorize"]
        authorizeButton.target = self
        authorizeButton.action = #selector(authorize)
        openSystemButton.title = localizer["settings.reminders.open_system"]
        openSystemButton.target = self
        openSystemButton.action = #selector(openSystemSettings)
        let retry = NSButton(title: localizer["settings.reminders.retry"], target: self, action: #selector(reconcileNow))
        let permission = NSStackView(views: [NSTextField(labelWithString: localizer["settings.reminders.permission"]), permissionLabel,
                                             authorizeButton, openSystemButton])
        coverageLabel.textColor = .secondaryLabelColor
        let note = NSTextField(wrappingLabelWithString: localizer["settings.reminders.note"])
        note.textColor = .secondaryLabelColor
        showReminderStatus(reminders?.status ?? ReminderStatus())
        var views: [NSView] = [remindersEnabled, remindersSound, permission, coverageLabel, retry, note]
        if loginItem != nil { views.append(loginRow()) }
        return pane(views)
    }

    // MARK: 开机时启动（ui-design §5.10 提醒分页；默认关）

    private func loginRow() -> NSView {
        launchAtLogin.setButtonType(.switch)
        launchAtLogin.title = localizer["settings.login"]
        launchAtLogin.target = self
        launchAtLogin.action = #selector(launchAtLoginChanged)
        openLoginItems.title = localizer["settings.login.open_system"]
        openLoginItems.target = self
        openLoginItems.action = #selector(openLoginItemSettings)
        loginStatus.textColor = .secondaryLabelColor
        loginStatus.setAccessibilityIdentifier("settings.login.status")
        refreshLogin()
        let row = NSStackView(views: [launchAtLogin, loginStatus, openLoginItems])
        row.alignment = .firstBaseline
        return row
    }

    /// 只反映系统状态，从不在这里注册。等待批准也算「开着」，旁边说明要去系统设置里允许。
    private func refreshLogin(failure: Error? = nil) {
        guard let loginItem else { return }
        let status = loginItem.status
        launchAtLogin.state = status == .enabled || status == .requiresApproval ? .on : .off
        loginStatus.stringValue = failure.map { String(format: localizer["settings.login.failed"], $0.localizedDescription) }
            ?? LoginItemText.status(status, localizer: localizer)
        openLoginItems.isHidden = status != .requiresApproval
    }

    @objc func launchAtLoginChanged() {
        guard let loginItem else { return }
        do {
            if launchAtLogin.state == .on { try loginItem.register() } else { try loginItem.unregister() }
            refreshLogin()
        } catch {
            ErrandApplication.log("login item: \(error)")
            refreshLogin(failure: error)
        }
    }

    @objc private func openLoginItemSettings() { loginItem?.openSystemSettings() }

    /// 权限：未决定 → 去授权（请求挂起时「等待授权」）；被拒 → 未覆盖 + 打开系统设置。
    func showReminderStatus(_ status: ReminderStatus) {
        let permission: String = switch status.permission {
        case .authorized: "authorized"
        case .provisional: "provisional"
        case .notDetermined: "not_determined"
        case .denied: "denied"
        }
        let key = status.awaitingPermission ? "waiting" : permission
        permissionLabel.stringValue = localizer["settings.reminders.permission.\(key)"]
        permissionLabel.textColor = status.permission == .denied ? .systemRed : .labelColor
        authorizeButton.isHidden = status.permission != .notDetermined || status.awaitingPermission
        openSystemButton.isHidden = status.permission != .denied
        var coverage = String(format: localizer["settings.reminders.coverage"], status.covered, status.uncovered)
        if let earliest = status.earliestUncovered, status.uncovered > 0 {
            coverage += "\n" + String(format: localizer["settings.reminders.coverage_earliest"],
                                       ReminderBannerText.when(earliest, today: store.today))
        }
        if status.uncovered > 0, let gap = status.gap {
            coverage += "\n" + localizer["settings.reminders.gap.\(gap == .rejected && status.willRetry ? "retrying" : gap.rawValue)"]
        }
        coverageLabel.stringValue = coverage
    }

    @objc private func remindersEnabledChanged() {
        ReminderPreferences.enabled = remindersEnabled.state == .on
        reminders?.trigger(.settings)
    }

    @objc private func remindersSoundChanged() {
        ReminderPreferences.sound = remindersSound.state == .on
        reminders?.trigger(.settings)
    }

    @objc private func authorize() { reminders?.requestPermission() }

    @objc private func reconcileNow() { reminders?.trigger(.settings) }

    @objc private func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")
            ?? URL(string: "x-apple.systempreferences:com.apple.preference.notifications")!
        NSWorkspace.shared.open(url)
    }

    // MARK: 集成 › 日历事件（N45，Things → 设置 → Calendar Events；N64 起是集成页的一节）

    /// 总开关 + 勾选的日历（支持文章 2803583：「Check the box for Show Calendar Events in Today and Upcoming
    /// lists」，再「Check the boxes for the calendars you'd like to see」）。账户分组和颜色点是 Errand 自己加的，
    /// 文章里没有这一页的图。
    private func calendarPane() -> NSStackView {
        calendarEnabled.setButtonType(.switch)
        calendarEnabled.title = localizer["settings.calendar.enabled"]
        calendarEnabled.target = self
        calendarEnabled.action = #selector(calendarEnabledChanged)
        let note = NSTextField(wrappingLabelWithString: localizer["settings.calendar.note"])
        note.textColor = .secondaryLabelColor
        calendarPermission.setAccessibilityIdentifier("settings.calendar.permission")
        calendarAuthorize.title = localizer["settings.calendar.authorize"]
        calendarAuthorize.target = self
        calendarAuthorize.action = #selector(calendarAuthorizePressed)
        calendarOpenSystem.title = localizer["settings.calendar.open_system"]
        calendarOpenSystem.target = self
        calendarOpenSystem.action = #selector(openCalendarSettings)
        let permission = NSStackView(views: [NSTextField(labelWithString: localizer["settings.calendar.permission"]),
                                             calendarPermission, calendarAuthorize, calendarOpenSystem])
        calendarBlocked.textColor = .secondaryLabelColor
        calendarBlocked.isHidden = true
        calendarHeader.stringValue = localizer["settings.calendar.calendars"]
        calendarHeader.font = .systemFont(ofSize: 13, weight: .semibold)
        calendarList.orientation = .vertical
        calendarList.alignment = .leading
        calendarList.spacing = 6
        calendarList.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        calendarList.translatesAutoresizingMaskIntoConstraints = false
        calendarScroll.documentView = calendarList
        NSLayoutConstraint.activate([
            calendarList.leadingAnchor.constraint(equalTo: calendarScroll.contentView.leadingAnchor),
            calendarList.topAnchor.constraint(equalTo: calendarScroll.contentView.topAnchor),
            calendarList.widthAnchor.constraint(equalTo: calendarScroll.contentView.widthAnchor),
        ])
        calendarScroll.hasVerticalScroller = true
        calendarScroll.borderType = .bezelBorder
        calendarScroll.heightAnchor.constraint(equalToConstant: 150).isActive = true
        calendarEmpty.textColor = .secondaryLabelColor
        let reload = NSButton(title: localizer["settings.calendar.reload"], target: self, action: #selector(calendarReload))
        let views: [NSView] = [calendarEnabled, note, permission, calendarBlocked, calendarHeader, calendarScroll, calendarEmpty, reload]
        let stack = pane(views)
        calendarScroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true
        for v in [note, calendarBlocked, calendarEmpty] { v.widthAnchor.constraint(lessThanOrEqualToConstant: 500).isActive = true }
        refreshCalendar()
        return stack
    }

    /// 重画这一页：开关、权限、日历列表。打开这一页时如果功能开着而系统还没决定过，问一次权限。
    func refreshCalendar() {
        guard let calendar else { return }
        calendarEnabled.state = calendar.isEnabled ? .on : .off
        let permission: String = switch calendar.access {
        case .granted: "granted"
        case .notDetermined: "not_determined"
        case .denied: "denied"
        case .restricted: "restricted"
        }
        let key = calendar.isRequesting ? "waiting" : permission
        calendarPermission.stringValue = localizer["settings.calendar.permission.\(key)"]
        calendarPermission.textColor = calendar.access == .denied || calendar.access == .restricted ? .systemRed : .labelColor
        calendarAuthorize.isHidden = calendar.access != .notDetermined || calendar.isRequesting
        calendarOpenSystem.isHidden = calendar.access != .denied
        calendarBlocked.isHidden = calendar.access != .denied && calendar.access != .restricted
        calendarBlocked.stringValue = localizer[calendar.access == .restricted ? "settings.calendar.restricted" : "settings.calendar.denied"]
        let calendars = calendar.calendars()
        // N69：画的是暂存（没有暂存就是已保存值）。
        let selection = displayedCalendarSelection()
        var rows: [NSView] = []
        var source = ""
        for info in calendars {
            if info.sourceTitle != source {
                source = info.sourceTitle
                let title = NSTextField(labelWithString: source)
                title.font = .systemFont(ofSize: 11, weight: .semibold)
                title.textColor = .secondaryLabelColor
                rows.append(title)
            }
            rows.append(calendarRow(info, on: selection.contains(info.id)))
        }
        calendarList.setViews(rows, in: .leading)
        // 读不到日历（还没授权、被拒、受限）时不列日历，也不说「去添加账户」：上面已经说明了权限。
        let readable = calendar.access.allowsReading
        calendarHeader.isHidden = !readable
        calendarScroll.isHidden = !readable || calendars.isEmpty
        calendarEmpty.isHidden = !readable
        if calendars.isEmpty {
            calendarEmpty.stringValue = localizer["settings.calendar.no_calendars"]
        } else if !calendars.contains(where: { selection.contains($0.id) }) {
            calendarEmpty.stringValue = localizer["settings.calendar.none_selected"]
        } else {
            calendarEmpty.stringValue = ""
        }
        syncIntegrationRows()
    }

    /// 一个日历一行：颜色点 + 勾选框。
    private func calendarRow(_ info: CalendarInfo, on: Bool) -> NSView {
        let dot = ThemedBackgroundView(color: Theme.calendarInk(info.color))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 8).isActive = true
        let box = NSButton()
        box.setButtonType(.switch)
        box.title = info.title
        box.state = on ? .on : .off
        box.target = self
        box.action = #selector(calendarToggled(_:))
        box.identifier = NSUserInterfaceItemIdentifier(info.id)
        box.setAccessibilityLabel(info.title)
        let row = NSStackView(views: [dot, box])
        row.spacing = 6
        return row
    }

    @objc private func calendarEnabledChanged() {
        calendar?.setEnabled(calendarEnabled.state == .on)
        refreshCalendar()
    }

    /// N69：勾选先入暂存——不写偏好、不作废事件缓存（列表里的事件照旧）。保存才落盘。
    @objc private func calendarToggled(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, calendar != nil else { return }
        var selection = displayedCalendarSelection()
        if sender.state == .on { selection.insert(id) } else { selection.remove(id) }
        calendarDraft = selection
        refreshCalendar()
    }

    @objc private func calendarAuthorizePressed() {
        calendar?.setEnabled(true)
        refreshCalendar()
    }

    @objc private func calendarReload() {
        calendar?.reload()
        refreshCalendar()
    }

    /// 用户自己点的按钮才打开系统设置（日历那一栏）。应用从不自己打开它。
    @objc private func openCalendarSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!
        NSWorkspace.shared.open(url)
    }

    // MARK: 集成 › Jira（N51，只读工单；N64 起是集成页的一节）

    /// 总开关 ＋ 站点／邮箱／API token／JQL ＋「验证／刷新」＋ 状态行。结构照 calendarPane。
    /// token 是秘密：写 Keychain（SecretStore），**不**写 UserDefaults、不写核心设置表；
    /// 也不把存着的 token 读回输入框（占位文字说明它存着）。
    private func jiraPane() -> NSStackView {
        jiraEnabled.setButtonType(.switch)
        jiraEnabled.title = localizer["settings.jira.enabled"]
        jiraEnabled.target = self
        jiraEnabled.action = #selector(jiraEnabledChanged)
        let note = NSTextField(wrappingLabelWithString: localizer["settings.jira.note"])
        note.textColor = .secondaryLabelColor
        for (field, key) in [(jiraSite, "settings.jira.site"), (jiraEmail, "settings.jira.email"),
                             (jiraToken, "settings.jira.token")] {
            field.identifier = NSUserInterfaceItemIdentifier(key)
            field.placeholderString = localizer[key]
            field.target = self
            field.action = #selector(jiraFieldEdited(_:))
            field.delegate = self
            field.setAccessibilityLabel(localizer[key])
            field.widthAnchor.constraint(equalToConstant: 320).isActive = true
        }
        func row(_ key: String, _ field: NSView) -> NSView {
            let label = NSTextField(labelWithString: localizer[key])
            label.widthAnchor.constraint(equalToConstant: 96).isActive = true
            let stack = NSStackView(views: [label, field])
            stack.spacing = 8
            return stack
        }
        let queryLabel = NSTextField(labelWithString: localizer["settings.jira.jql"])
        jiraQuery.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        // 裸的 NSTextView 文本容器宽度是 0：不这样设，写进去的 JQL 一个字也排不出来。
        jiraQuery.isVerticallyResizable = true
        jiraQuery.isHorizontallyResizable = false
        jiraQuery.autoresizingMask = [.width]
        jiraQuery.textContainer?.widthTracksTextView = true
        jiraQuery.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        jiraQuery.textContainerInset = NSSize(width: 4, height: 6)
        jiraQuery.isAutomaticQuoteSubstitutionEnabled = false
        jiraQuery.isAutomaticDashSubstitutionEnabled = false
        jiraQuery.isAutomaticTextReplacementEnabled = false
        jiraQuery.delegate = self
        jiraQuery.setAccessibilityLabel(localizer["settings.jira.jql"])
        jiraQueryScroll.documentView = jiraQuery
        jiraQueryScroll.hasVerticalScroller = true
        jiraQueryScroll.borderType = .bezelBorder
        jiraQueryScroll.heightAnchor.constraint(equalToConstant: 72).isActive = true
        jiraQueryScroll.widthAnchor.constraint(equalToConstant: 424).isActive = true
        jiraVerify.title = localizer["settings.jira.verify"]
        jiraVerify.target = self
        jiraVerify.action = #selector(jiraVerifyPressed)
        jiraStatus.setAccessibilityIdentifier("settings.jira.status")
        let views: [NSView] = [jiraEnabled, note, row("settings.jira.site", jiraSite),
                               row("settings.jira.email", jiraEmail), row("settings.jira.token", jiraToken),
                               queryLabel, jiraQueryScroll, jiraVerify, jiraStatus]
        let stack = pane(views)
        for v in [note, jiraStatus] { v.widthAnchor.constraint(lessThanOrEqualToConstant: 500).isActive = true }
        refreshJira()
        return stack
    }

    /// 重画这一页：开关、非秘密字段、token 的占位文字、状态行。
    /// 正在编辑的字段不覆盖（取数回来时 onStatus 会调到这里）。
    func refreshJira() {
        jiraEnabled.state = (jira?.isEnabled ?? false) ? .on : .off
        if let preferences = jira?.preferences {
            // N69：有暂存就显示暂存值，别拿已保存值把用户没保存的编辑盖掉。
            let draft = jiraDraft
            if jiraSite.currentEditor() == nil { jiraSite.stringValue = draft?.site ?? preferences.site }
            if jiraEmail.currentEditor() == nil { jiraEmail.stringValue = draft?.email ?? preferences.email }
            if jiraQuery.window?.firstResponder !== jiraQuery { jiraQuery.string = draft?.jql ?? preferences.jql }
        }
        let hasToken = secrets.get(service: JiraRestStore.secretService, account: JiraRestStore.secretAccount)?.isEmpty == false
        jiraToken.placeholderString = localizer[hasToken ? "settings.jira.token.saved" : "settings.jira.token.placeholder"]
        jiraStatus.stringValue = jiraStatusText()
        jiraStatus.textColor = isErrorStatus ? .systemRed : .secondaryLabelColor
        jiraVerify.isEnabled = jira != nil
        syncIntegrationRows()
    }

    private var isErrorStatus: Bool {
        if case .error = jira?.status { return true }
        return false
    }

    /// 状态行：按 JiraStatus / JiraError 分支取本地化文案。
    /// **400 原样透传 Jira 的 errorMessages**（JQL 写错时用户要看 Jira 自己的话，Review Focus 2）。
    private func jiraStatusText() -> String {
        guard let jira else { return localizer["settings.jira.status.no_service"] }
        switch jira.status {
        case .disabled: return localizer["settings.jira.status.disabled"]
        case .needsConfiguration: return localizer["settings.jira.status.not_configured"]
        case .loading: return localizer["settings.jira.status.loading"]
        case let .ready(count): return jiraText("settings.jira.status.ready", count)
        case let .error(message):
            switch jira.lastError {
            case .notConfigured: return localizer["settings.jira.status.not_configured"]
            case let .http(status, detail):
                switch status {
                case 400: return detail
                case 401, 403: return localizer["settings.jira.status.credentials"]
                case 429: return localizer["settings.jira.status.rate_limited"]
                default: return jiraText("settings.jira.status.http", status, detail)
                }
            case let .decoding(detail): return jiraText("settings.jira.status.decoding", detail)
            case let .network(detail): return jiraText("settings.jira.status.network", detail)
            case nil: return message
            }
        }
    }

    private func jiraText(_ key: String, _ args: CVarArg...) -> String {
        String(format: localizer[key], arguments: args)
    }

    @objc private func jiraEnabledChanged() {
        jira?.setEnabled(jiraEnabled.state == .on)
        refreshJira()
    }

    /// N69：站点／邮箱／token 编辑结束先入**暂存**——不写偏好、不写 Keychain、不取数。
    /// 右下「保存」才提交（commitJiraDraft）。token 的明文留在框里（NSSecureTextField 不回显），
    /// 保存或撤销时才清掉。没接 Jira 时没地方写，这一栏也就不产生暂存。
    @objc private func jiraFieldEdited(_ sender: NSTextField) {
        guard jira != nil else { return }
        let text = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var draft = jiraDraft ?? savedJiraDraft()
        switch sender {
        case jiraSite: draft.site = text
        case jiraEmail: draft.email = text
        case jiraToken: draft.token = text
        default: return
        }
        jiraDraft = draft
        syncIntegrationButtons()
    }

    /// JQL 是多行的 NSTextView：编辑结束入暂存（不是每敲一个字都算一次改动），保存才写盘＋刷新。
    func commitJiraQuery() {
        guard jira != nil else { return }
        let text = jiraQuery.string.trimmingCharacters(in: .whitespacesAndNewlines)
        var draft = jiraDraft ?? savedJiraDraft()
        guard text != draft.jql else { return }
        draft.jql = text
        jiraDraft = draft
        syncIntegrationButtons()
    }

    /// 「验证／刷新」只重取一遍，**不提交暂存**：保存是唯一的显式提交点（N69）。
    @objc private func jiraVerifyPressed() {
        jira?.reload()
        refreshJira()
    }

    // MARK: 集成 › Teams（N53，只读会议；N64 起是集成页的一节）

    /// 总开关 ＋ client_id ＋「登录 Microsoft」＋ 账号/状态行 ＋ 退出登录（N71，已登录才出现）＋ 刷新。
    /// 结构照 calendarPane / jiraPane。
    /// **登录只由这里的按钮显式触发**（F2）：拨开关不弹浏览器，没登录就是空态＋这一页给登录入口。
    /// 令牌不在这一页读写：GraphAuthenticator 存 Keychain（N52），这里只显示登录状态。
    /// N67：client_id 在这一页填。它是公开值（登录时就明摆在浏览器地址栏里），所以显示当前值、
    /// 明文可编辑、写本机偏好；**不进 Keychain、不进会随库同步的核心设置表**。
    private func teamsPane() -> NSStackView {
        teamsEnabled.setButtonType(.switch)
        teamsEnabled.title = localizer["settings.teams.enabled"]
        teamsEnabled.target = self
        teamsEnabled.action = #selector(teamsEnabledChanged)
        let note = NSTextField(wrappingLabelWithString: localizer["settings.teams.note"])
        note.textColor = .secondaryLabelColor
        teamsClientID.identifier = NSUserInterfaceItemIdentifier("settings.teams.client_id")
        teamsClientID.placeholderString = localizer["settings.teams.client_id.placeholder"]
        teamsClientID.target = self
        teamsClientID.action = #selector(teamsClientIDEdited(_:))
        teamsClientID.delegate = self
        teamsClientID.setAccessibilityLabel(localizer["settings.teams.client_id"])
        teamsClientID.widthAnchor.constraint(equalToConstant: 320).isActive = true
        let clientIDLabel = NSTextField(labelWithString: localizer["settings.teams.client_id"])
        clientIDLabel.widthAnchor.constraint(equalToConstant: 96).isActive = true
        let clientID = NSStackView(views: [clientIDLabel, teamsClientID])
        clientID.spacing = 8
        let accountLabel = NSTextField(labelWithString: localizer["settings.teams.account"])
        teamsAccount.setAccessibilityIdentifier("settings.teams.account")
        let account = NSStackView(views: [accountLabel, teamsAccount])
        account.spacing = 8
        teamsLogin.target = self
        teamsLogin.action = #selector(teamsLoginPressed)
        teamsLogout.title = localizer["settings.teams.logout"]
        teamsLogout.target = self
        teamsLogout.action = #selector(teamsLogoutPressed)
        teamsLogout.setAccessibilityIdentifier("settings.teams.logout")
        teamsReload.title = localizer["settings.teams.reload"]
        teamsReload.target = self
        teamsReload.action = #selector(teamsReloadPressed)
        let buttons = NSStackView(views: [teamsLogin, teamsLogout, teamsReload])
        buttons.spacing = 8
        teamsStatus.setAccessibilityIdentifier("settings.teams.status")
        let stack = pane([teamsEnabled, note, clientID, account, buttons, teamsStatus])
        for v in [note, teamsStatus] { v.widthAnchor.constraint(lessThanOrEqualToConstant: 500).isActive = true }
        refreshTeams()
        return stack
    }

    /// 重画这一页：开关、client_id、账号行、登录按钮的标题、退出按钮的显隐（N71）、状态行。
    /// 取数回来时 onStatus 会调到这里。
    func refreshTeams() {
        teamsEnabled.state = (teams?.isEnabled ?? false) ? .on : .off
        // 正在编辑时不覆盖（取数回来时 onStatus 会调到这里，照 refreshJira）。
        // N69：有暂存就显示暂存值（启用开关重画时也不盖掉它）。
        if teamsClientID.currentEditor() == nil {
            teamsClientID.stringValue = teamsClientIDDraft ?? teams?.preferences.clientID ?? ""
        }
        teamsClientID.isEnabled = teams != nil
        let signedIn = teams?.isSignedIn ?? false
        teamsAccount.stringValue = localizer[signedIn ? "settings.teams.account.signed_in"
                                                      : "settings.teams.account.signed_out"]
        teamsLogin.title = localizer[signedIn ? "settings.teams.relogin" : "settings.teams.login"]
        teamsLogin.isEnabled = teams != nil
        // N71：退出按钮只在已登录时摆出来（teams == nil 时 signedIn 是 false，自然藏着）。
        teamsLogout.isHidden = !signedIn
        teamsLogout.isEnabled = teams != nil
        teamsReload.isEnabled = teams != nil
        teamsStatus.stringValue = teamsStatusText()
        teamsStatus.textColor = isTeamsErrorStatus ? .systemRed : .secondaryLabelColor
        syncIntegrationRows()
    }

    private var isTeamsErrorStatus: Bool {
        if case .error = teams?.status { return true }
        return false
    }

    /// 状态行：按 TeamsStatus / lastError 分支取本地化文案。
    /// **401/403 和 noRefreshToken 是「需要重新登录」**，不是「加载失败」；
    /// 别的状态码原样透传 Graph 自己的话（排错要看服务端说了什么）。
    private func teamsStatusText() -> String {
        guard let teams else { return localizer["settings.teams.status.no_service"] }
        switch teams.status {
        case .disabled: return localizer["settings.teams.status.disabled"]
        case .needsConfiguration: return localizer["settings.teams.status.needs_configuration"]
        case .needsLogin: return localizer["settings.teams.status.needs_login"]
        case .loading: return localizer["settings.teams.status.loading"]
        case .ready: return localizer["settings.teams.status.ready"]
        case let .error(message):
            switch teams.lastError {
            case let error as TeamsGraphError:
                switch error {
                case let .http(status, detail):
                    switch status {
                    case 401, 403: return localizer["settings.teams.status.credentials"]
                    case 429: return localizer["settings.teams.status.rate_limited"]
                    default: return teamsText("settings.teams.status.http", status, detail)
                    }
                case let .decoding(detail): return teamsText("settings.teams.status.decoding", detail)
                }
            case let error as GraphAuthError:
                switch error {
                case .noRefreshToken: return localizer["settings.teams.status.credentials"]
                case .cancelled: return localizer["settings.teams.status.needs_login"]
                case let .tokenExchange(detail): return teamsText("settings.teams.status.token_exchange", detail)
                case let .callbackError(detail): return teamsText("settings.teams.status.callback", detail)
                }
            case let error as URLError:
                return teamsText("settings.teams.status.network", error.localizedDescription)
            default: return message
            }
        }
    }

    private func teamsText(_ key: String, _ args: CVarArg...) -> String {
        String(format: localizer[key], arguments: args)
    }

    @objc private func teamsEnabledChanged() {
        teams?.setEnabled(teamsEnabled.state == .on)
        refreshTeams()
    }

    /// N69：client_id 编辑结束先入**暂存**，不写偏好、不重估状态。右下「保存」才写本机偏好
    /// （公开值，不进 Keychain）＋重估状态＋重画这一节（commitTeamsDraft）。**不登录**（F2）。
    /// 不重启也生效：OAuthConfig 是用的时候才读偏好的（见 AppServices.teamsOAuthConfig）。
    @objc private func teamsClientIDEdited(_ sender: NSTextField) {
        guard sender === teamsClientID, teams != nil else { return }
        teamsClientIDDraft = sender.stringValue
        syncIntegrationButtons()
    }

    /// 唯一开浏览器的地方（F2）。登录是异步的：排出去就返回，状态行随 onStatus 更新。
    @objc private func teamsLoginPressed() {
        guard let teams else { return }
        Task { await teams.login() }
    }

    /// N71：退出登录（换账号）。清凭证＋作废缓存，**不关总开关、不开浏览器**（退出≠关闭，F2）。
    /// 不弹确认框：重新登录只是一次点击，而且这个按钮只在已登录时出现。
    @objc private func teamsLogoutPressed() {
        teams?.logout()
        refreshTeams()
    }

    @objc private func teamsReloadPressed() {
        teams?.reload()
        refreshTeams()
    }

    // MARK: 集成配置的暂存（N69：编辑先入暂存，保存才写盘）

    /// N70：右详情顶上那一条：「使用教程」靠右。文档讲 CLI 与 errand:// 的用法和参数，
    /// 以及「允许外部添加」的含义——原来摆在外部添加那一页的 cli 示例行搬进了文档。
    private func buildIntegrationHeader() -> NSStackView {
        integrationGuideButton.title = localizer["settings.integrations.guide"]
        integrationGuideButton.bezelStyle = .rounded
        integrationGuideButton.target = self
        integrationGuideButton.action = #selector(openUsageGuide)
        integrationGuideButton.setAccessibilityLabel(localizer["settings.integrations.guide"])
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [spacer, integrationGuideButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.distribution = .fill
        header.spacing = 8
        header.edgeInsets = NSEdgeInsets(top: 4, left: 24, bottom: 4, right: 24)
        header.translatesAutoresizingMaskIntoConstraints = false
        return header
    }

    /// 打开使用教程：只 orderFront，不 makeKey、不激活应用（设置窗口该是 key 还是 key）。
    @objc private func openUsageGuide() {
        if usageGuide == nil {
            usageGuide = UsageGuideWindowController(localizer: localizer)
        }
        guard let window = usageGuide?.window else { return }
        if !window.isVisible { window.center() }
        window.orderFront(nil)
    }

    /// 右详情底部那一条：分隔线下面，撤销在左、保存在右，都贴着右边缘（照 Bob）。
    private func buildIntegrationFooter() {
        for (button, key, action) in [
            (integrationRevertButton, "settings.integrations.revert", #selector(revertIntegrationPressed)),
            (integrationSaveButton, "settings.integrations.save", #selector(saveIntegrationPressed)),
        ] {
            button.title = localizer[key]
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            button.setAccessibilityIdentifier(key)
            button.translatesAutoresizingMaskIntoConstraints = false
        }
        // 左边一个撑开的空白：两个按钮靠右。
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        integrationFooter.orientation = .horizontal
        integrationFooter.alignment = .centerY
        integrationFooter.distribution = .fill
        integrationFooter.spacing = 8
        integrationFooter.edgeInsets = NSEdgeInsets(top: 6, left: 24, bottom: 12, right: 24)
        integrationFooter.translatesAutoresizingMaskIntoConstraints = false
        integrationFooter.addArrangedSubview(spacer)
        integrationFooter.addArrangedSubview(integrationRevertButton)
        integrationFooter.addArrangedSubview(integrationSaveButton)
    }

    /// Jira 那一页的暂存：三个文本栏 ＋ JQL。token 是 nil＝这一栏没动过，""＝要清空。
    private struct JiraDraft {
        var site: String
        var email: String
        var jql: String
        var token: String?
    }

    /// 已保存的那一份（暂存的起点，也是「有没有改动」的比较基准）。
    private func savedJiraDraft() -> JiraDraft {
        JiraDraft(site: jira?.preferences.site ?? "", email: jira?.preferences.email ?? "",
                  jql: jira?.preferences.jql ?? "", token: nil)
    }

    /// 已保存的勾选集合。偏好里 nil＝还没勾过，按全选算（CalendarPreferences.isSelected 的语义）。
    private func savedCalendarSelection() -> Set<String> {
        guard let calendar else { return [] }
        return calendar.preferences.selectedIDs ?? Set(calendar.calendars().map(\.id))
    }

    /// 界面上该显示的勾选集合：有暂存就用暂存的。
    private func displayedCalendarSelection() -> Set<String> { calendarDraft ?? savedCalendarSelection() }

    /// 这一个插件有没有未保存改动。空白不算改动；token 和存着的一样也不算。
    private func hasDraft(_ id: String) -> Bool {
        switch id {
        case "jira":
            guard jira != nil, let draft = jiraDraft else { return false }
            let saved = savedJiraDraft()
            if draft.site != saved.site || draft.email != saved.email || draft.jql != saved.jql { return true }
            if let token = draft.token {
                return token != (secrets.get(service: JiraRestStore.secretService, account: JiraRestStore.secretAccount) ?? "")
            }
            return false
        case "teams":
            guard let teams, let draft = teamsClientIDDraft else { return false }
            return draft.trimmingCharacters(in: .whitespacesAndNewlines) != teams.preferences.clientID
        case "calendar":
            guard calendar != nil, let draft = calendarDraft else { return false }
            return draft != savedCalendarSelection()
        default:
            // 外部添加只有一个即时启用开关，没有暂存字段。
            return false
        }
    }

    /// 两个按钮的可用性：只看**当前选中**那一个插件有没有未保存改动。
    private func syncIntegrationButtons() {
        let dirty = selectedIntegration.map(hasDraft) ?? false
        integrationSaveButton.isEnabled = dirty
        integrationRevertButton.isEnabled = dirty
    }

    /// 保存：把选中那一个插件的暂存写进偏好／Keychain／服务，然后重估状态＋重画。
    @objc private func saveIntegrationPressed() {
        guard let id = selectedIntegration, hasDraft(id) else { return }
        switch id {
        case "jira": commitJiraDraft()
        case "teams": commitTeamsDraft()
        case "calendar": commitCalendarDraft()
        default: break
        }
        syncIntegrationButtons()
    }

    /// 撤销：丢掉选中那一个插件的暂存，字段回到上次已保存值（一个字节都不写盘）。
    @objc private func revertIntegrationPressed() {
        guard let id = selectedIntegration else { return }
        discardDraft(for: id)
    }

    /// 丢掉一个插件的暂存并重画它（撤销、切走选中行、把它移出面板都走这里）。
    private func discardDraft(for id: String) {
        switch id {
        case "jira":
            jiraDraft = nil
            jiraToken.stringValue = ""
            refreshJira()
        case "teams":
            teamsClientIDDraft = nil
            refreshTeams()
        case "calendar":
            calendarDraft = nil
            refreshCalendar()
        default:
            break
        }
        syncIntegrationButtons()
    }

    private func commitJiraDraft() {
        guard let jira, let draft = jiraDraft else { return }
        jira.preferences.site = draft.site
        jira.preferences.email = draft.email
        jira.preferences.jql = draft.jql
        // token 是秘密：写 Keychain（清空就删掉），**不**写 UserDefaults、不写核心设置表。
        if let token = draft.token {
            do {
                if token.isEmpty {
                    try secrets.delete(service: JiraRestStore.secretService, account: JiraRestStore.secretAccount)
                } else {
                    try secrets.set(token, service: JiraRestStore.secretService, account: JiraRestStore.secretAccount)
                }
            } catch { onError?(error) }
            jiraToken.stringValue = ""
        }
        jiraDraft = nil
        jira.reload()
        refreshJira()
    }

    private func commitTeamsDraft() {
        guard let teams, let draft = teamsClientIDDraft else { return }
        teams.preferences.clientID = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        teamsClientIDDraft = nil
        teams.reload()
        refreshTeams()
    }

    private func commitCalendarDraft() {
        guard let calendar, let draft = calendarDraft else { return }
        // 只动真的变了的那几个：select 会作废事件缓存并通知列表，没变的不用再抖一次。
        for id in calendar.calendars().map(\.id) where draft.contains(id) != calendar.preferences.isSelected(id) {
            calendar.select(id, draft.contains(id))
        }
        calendarDraft = nil
        refreshCalendar()
    }

    // MARK: 集成插件的注册表（N68）

    /// 内部注册表的四条描述符，顺序就是目录顺序。**服务接线零变化**：启用态和配置 pane
    /// 都是现有那几份（calendar/jira/teams 服务、核心的「允许外部添加」、四个 pane 构造器）。
    /// 日历声明只支持 macOS——Apple 日历在 windows 上没有，目录和面板都按这一条过滤。
    private func integrationDescriptors() -> [IntegrationDescriptor] {
        let all: Set<IntegrationPlatform> = [.macOS, .windows]
        return [
            IntegrationDescriptor(id: "calendar", nameKey: "settings.tab.calendar", symbolName: "calendar",
                                  platforms: [.macOS],
                                  enabled: { [weak self] in self?.calendar?.isEnabled ?? false },
                                  setEnabled: { [weak self] on in
                                      self?.calendar?.setEnabled(on)
                                      self?.refreshCalendar()
                                  },
                                  pane: { [weak self] in self?.integrationPane(for: "calendar") ?? NSView() }),
            IntegrationDescriptor(id: "jira", nameKey: "settings.tab.jira", symbolName: "checklist",
                                  platforms: all,
                                  enabled: { [weak self] in self?.jira?.isEnabled ?? false },
                                  setEnabled: { [weak self] on in
                                      self?.jira?.setEnabled(on)
                                      self?.refreshJira()
                                  },
                                  pane: { [weak self] in self?.integrationPane(for: "jira") ?? NSView() }),
            IntegrationDescriptor(id: "teams", nameKey: "settings.tab.teams", symbolName: "person.2",
                                  platforms: all,
                                  enabled: { [weak self] in self?.teams?.isEnabled ?? false },
                                  setEnabled: { [weak self] on in
                                      self?.teams?.setEnabled(on)
                                      self?.refreshTeams()
                                  },
                                  pane: { [weak self] in self?.integrationPane(for: "teams") ?? NSView() }),
            IntegrationDescriptor(id: "external_add", nameKey: "settings.external_add.section", symbolName: "link",
                                  platforms: all,
                                  enabled: { [weak self] in (try? self?.store.externalAddAllowed()) ?? false },
                                  setEnabled: { [weak self] on in
                                      guard let self else { return }
                                      do { try self.store.setExternalAddAllowed(on) } catch { self.onError?(error) }
                                  },
                                  pane: { [weak self] in self?.integrationPane(for: "external_add") ?? NSView() }),
        ]
    }

    /// 一个集成一份配置 pane：控件是同一批（不是每次选中都新造一套），所以状态、输入、
    /// 焦点都还在原处。构造器本身一个字节没改。
    private func integrationPane(for id: String) -> NSView {
        if let pane = integrationPanes[id] { return pane }
        let pane: NSView = switch id {
        case "calendar": calendarPane()
        case "jira": jiraPane()
        case "teams": teamsPane()
        default: externalAddPane()
        }
        integrationPanes[id] = pane
        return pane
    }

    // MARK: 集成（N68：master-detail——左列表选一个集成，右详情是它的配置 pane）

    /// 左 220pt 的列表 ＋ 右边的详情。左边一行一个已加进面板的集成（图标＋名字＋徽章＋启用 switch），
    /// 底部 ＋/−；右边是选中那一行的配置 pane（复用 calendarPane/jiraPane/teamsPane/externalAddPane）。
    /// 取代 N64 的四节纵向滚动页；四个 pane 构造器一个字节没改（N69 的暂存钩子长在事件处理器和
    /// 重画函数里，控件本身没动）。N69：右半边下面多一条 44pt 的「撤销／保存」底栏，详情宽度不变。
    private func integrationsPane() -> NSView {
        let page = NSStackView()
        page.orientation = .horizontal
        page.alignment = .top
        page.spacing = 0
        page.distribution = .fill
        // 根视图照旧用 autoresizing（NSTabViewController 直接给它 frame）；里面各块用约束。
        page.autoresizingMask = [.width, .height]
        page.frame = NSRect(x: 0, y: 0, width: 700, height: 440)

        buildIntegrationMaster()
        integrationDetailScroll.hasVerticalScroller = true
        integrationDetailScroll.hasHorizontalScroller = false
        integrationDetailScroll.drawsBackground = false
        integrationDetailScroll.borderType = .noBorder
        integrationDetailScroll.translatesAutoresizingMaskIntoConstraints = false

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        // N69：右半边＝上面的配置详情 ＋ 下面一条「撤销／保存」（照 Bob：按钮在右下）。
        // 详情本身还是那个滚动视图，宽度一个点没变（479pt），只是高度让出底栏那 45pt。
        let detailColumn = NSStackView()
        detailColumn.orientation = .vertical
        detailColumn.alignment = .leading
        detailColumn.spacing = 0
        detailColumn.translatesAutoresizingMaskIntoConstraints = false
        buildIntegrationFooter()
        // N70：右半边顶上多一条 32pt 的窄条，「使用教程」靠右（右边缘 24pt，和底部「保存」对称）。
        // 左列表整列到底、右详情宽度都不变，只是详情的高度让出这 32pt。
        let detailHeader = buildIntegrationHeader()
        let detailSeparator = NSBox()
        detailSeparator.boxType = .separator
        detailSeparator.translatesAutoresizingMaskIntoConstraints = false
        detailColumn.addArrangedSubview(detailHeader)
        detailColumn.addArrangedSubview(integrationDetailScroll)
        detailColumn.addArrangedSubview(detailSeparator)
        detailColumn.addArrangedSubview(integrationFooter)

        page.addArrangedSubview(integrationMaster)
        page.addArrangedSubview(divider)
        page.addArrangedSubview(detailColumn)
        NSLayoutConstraint.activate([
            integrationMaster.widthAnchor.constraint(equalToConstant: 220),
            divider.widthAnchor.constraint(equalToConstant: 1),
            integrationMaster.heightAnchor.constraint(equalTo: page.heightAnchor),
            divider.heightAnchor.constraint(equalTo: page.heightAnchor),
            detailColumn.heightAnchor.constraint(equalTo: page.heightAnchor),
            detailColumn.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -221),
            integrationDetailScroll.widthAnchor.constraint(equalTo: detailColumn.widthAnchor),
            detailSeparator.widthAnchor.constraint(equalTo: detailColumn.widthAnchor),
            integrationFooter.widthAnchor.constraint(equalTo: detailColumn.widthAnchor),
            integrationFooter.heightAnchor.constraint(equalToConstant: 44),
            detailHeader.widthAnchor.constraint(equalTo: detailColumn.widthAnchor),
            detailHeader.heightAnchor.constraint(equalToConstant: 32),
            integrationDetailScroll.heightAnchor.constraint(equalTo: detailColumn.heightAnchor, constant: -77),
        ])
        // 四个 pane 都在建窗口时就造好（照 N64）：控件的 target/action、状态行、刷新钩子
        // 从那一刻就接上，不等到用户第一次选中那一行。右详情只是把其中一个放进去显示。
        for plugin in integrationRegistry.catalog() { _ = integrationPane(for: plugin.id) }
        reloadIntegrationRows()
        return page
    }

    /// 左列：分隔线上面是可滚的行列表，下面是 ＋/− 那一条（照侧边栏底栏的做法）。
    private func buildIntegrationMaster() {
        integrationRowsStack.orientation = .vertical
        integrationRowsStack.alignment = .leading
        integrationRowsStack.spacing = 0
        integrationRowsStack.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        integrationRowsStack.translatesAutoresizingMaskIntoConstraints = false
        integrationRowsScroll.documentView = integrationRowsStack
        integrationRowsScroll.hasVerticalScroller = true
        integrationRowsScroll.hasHorizontalScroller = false
        integrationRowsScroll.drawsBackground = false
        integrationRowsScroll.borderType = .noBorder
        integrationRowsScroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            integrationRowsStack.leadingAnchor.constraint(equalTo: integrationRowsScroll.contentView.leadingAnchor),
            integrationRowsStack.topAnchor.constraint(equalTo: integrationRowsScroll.contentView.topAnchor),
            integrationRowsStack.widthAnchor.constraint(equalTo: integrationRowsScroll.contentView.widthAnchor),
        ])

        for (button, symbol, key, action) in [
            (integrationAddButton, "plus", "settings.integrations.add", #selector(addIntegrationPressed)),
            (integrationRemoveButton, "minus", "settings.integrations.remove", #selector(removeIntegrationPressed)),
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: localizer[key])
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.toolTip = localizer[key]
            button.setAccessibilityLabel(localizer[key])
            button.target = self
            button.action = action
            button.translatesAutoresizingMaskIntoConstraints = false
        }
        integrationAddMenu.autoenablesItems = false
        let buttons = NSStackView(views: [integrationAddButton, integrationRemoveButton])
        buttons.orientation = .horizontal
        buttons.spacing = 4
        buttons.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        buttons.translatesAutoresizingMaskIntoConstraints = false
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        let bar = NSStackView(views: [separator, buttons])
        bar.orientation = .vertical
        bar.alignment = .leading
        bar.spacing = 4
        bar.translatesAutoresizingMaskIntoConstraints = false

        integrationMaster.orientation = .vertical
        integrationMaster.alignment = .leading
        integrationMaster.spacing = 0
        integrationMaster.translatesAutoresizingMaskIntoConstraints = false
        integrationMaster.addArrangedSubview(integrationRowsScroll)
        integrationMaster.addArrangedSubview(bar)
        NSLayoutConstraint.activate([
            integrationRowsScroll.widthAnchor.constraint(equalTo: integrationMaster.widthAnchor),
            bar.widthAnchor.constraint(equalTo: integrationMaster.widthAnchor),
            separator.widthAnchor.constraint(equalTo: bar.widthAnchor),
            buttons.heightAnchor.constraint(equalToConstant: 28),
            integrationRowsScroll.heightAnchor.constraint(equalTo: integrationMaster.heightAnchor, constant: -37),
        ])
    }

    /// 按面板成员重画左列表（加/移除之后调）。选中那一行还在就留着选中，不在就落到剩下的第一行。
    func reloadIntegrationRows() {
        let members = integrationRegistry.members
        for row in integrationRowViews { row.view.removeFromSuperview() }
        integrationRowViews = members.map { integrationRow($0) }
        integrationRowsStack.setViews(integrationRowViews.map(\.view), in: .leading)
        for row in integrationRowViews {
            row.view.widthAnchor.constraint(equalTo: integrationRowsStack.widthAnchor).isActive = true
        }
        if let selected = selectedIntegration, !members.contains(where: { $0.id == selected }) {
            discardDraft(for: selected)
            selectedIntegration = members.first?.id
        }
        showDetail(for: selectedIntegration)
        syncIntegrationRows()
    }

    /// 一行：图标 ＋ 名字 ＋ 徽章 ＋ 启用 switch。switch 即时生效（拨一下就写服务/核心）。
    private func integrationRow(_ plugin: IntegrationDescriptor) -> IntegrationRow {
        let icon = NSImageView()
        icon.image = plugin.icon
        icon.imageScaling = .scaleProportionallyDown
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        let name = NSTextField(labelWithString: localizer[plugin.nameKey])
        name.lineBreakMode = .byTruncatingTail
        name.font = .systemFont(ofSize: 13)
        let badge = NSTextField(labelWithString: localizer[plugin.badge.nameKey])
        badge.font = .systemFont(ofSize: 10)
        badge.textColor = .secondaryLabelColor
        badge.lineBreakMode = .byTruncatingTail
        let toggle = NSSwitch()
        toggle.state = plugin.isEnabled ? .on : .off
        toggle.target = self
        toggle.action = #selector(integrationRowToggled(_:))
        toggle.identifier = NSUserInterfaceItemIdentifier(plugin.id)
        toggle.setAccessibilityLabel(localizer[plugin.nameKey])
        toggle.toolTip = localizer[plugin.nameKey]
        toggle.translatesAutoresizingMaskIntoConstraints = false
        let row = IntegrationRowView(views: [icon, name, badge, toggle])
        row.pluginID = plugin.id
        row.onSelect = { [weak self] id in self?.selectIntegration(id) }
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.identifier = NSUserInterfaceItemIdentifier(plugin.id)
        row.setAccessibilityIdentifier(plugin.id)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            toggle.widthAnchor.constraint(equalToConstant: 38),
            toggle.heightAnchor.constraint(equalToConstant: 22),
        ])
        // 名字占剩下的宽度：徽章和 switch 靠右，名字长了截断而不是把它们挤出去。
        name.setContentHuggingPriority(.defaultLow, for: .horizontal)
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        return IntegrationRow(pluginID: plugin.id, view: row, icon: icon, name: name, badge: badge, toggle: toggle)
    }

    /// 左行的选中底、switch 状态、＋/− 可用性：一次对齐到当前模型。
    private func syncIntegrationRows() {
        for row in integrationRowViews {
            let plugin = integrationRegistry.plugin(id: row.pluginID)
            row.toggle.state = (plugin?.isEnabled ?? false) ? .on : .off
            row.view.wantsLayer = true
            row.view.layer?.cornerRadius = 6
            row.view.layer?.backgroundColor = row.pluginID == selectedIntegration
                ? Theme.sidebarSelection.cgColor : NSColor.clear.cgColor
        }
        integrationRemoveButton.isEnabled = selectedIntegration != nil && !integrationRowViews.isEmpty
        integrationAddButton.isEnabled = true
        syncIntegrationButtons()
    }

    @objc private func integrationRowToggled(_ sender: NSSwitch) {
        guard let id = sender.identifier?.rawValue, let plugin = integrationRegistry.plugin(id: id) else { return }
        plugin.setEnabled(sender.state == .on)
        syncIntegrationRows()
    }

    /// ＋：弹「目录减去已加」的选择器。一个都不剩时给一条不可点的说明（不是空菜单）。
    @objc private func addIntegrationPressed() {
        integrationAddMenu.removeAllItems()
        let addable = integrationRegistry.addable
        if addable.isEmpty {
            let item = NSMenuItem(title: localizer["settings.integrations.add.none"], action: nil, keyEquivalent: "")
            item.isEnabled = false
            integrationAddMenu.addItem(item)
        } else {
            for plugin in addable {
                let item = NSMenuItem(title: localizer[plugin.nameKey], action: #selector(addIntegrationChosen(_:)),
                                      keyEquivalent: "")
                item.target = self
                item.representedObject = plugin.id
                item.image = plugin.icon
                integrationAddMenu.addItem(item)
            }
        }
        presentIntegrationAddMenu(integrationAddMenu, integrationAddButton)
    }

    @objc private func addIntegrationChosen(_ sender: NSMenuItem) {
        addIntegrationFromMenu(sender)
    }

    /// 选中菜单里那一项：加进面板（每种最多一个）并选中它，右详情跟着换。
    func addIntegrationFromMenu(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        integrationRegistry.add(id: id)
        reloadIntegrationRows()
        selectIntegration(id)
    }

    /// −：把选中那一个移出面板。右详情落到剩下的第一行；面板空了就空着。
    @objc private func removeIntegrationPressed() {
        guard let id = selectedIntegration else { return }
        discardDraft(for: id)
        integrationRegistry.remove(id: id)
        reloadIntegrationRows()
    }

    // MARK: 集成 › 外部添加（design.md §9.1，默认关闭）

    private func externalAddPane() -> NSStackView {
        externalAddToggle.setButtonType(.switch)
        externalAddToggle.title = localizer["settings.external_add"]
        externalAddToggle.state = ((try? store.externalAddAllowed()) ?? false) ? .on : .off
        externalAddToggle.target = self
        externalAddToggle.action = #selector(externalAddChanged)
        let note = NSTextField(wrappingLabelWithString: localizer["settings.external_add.note"])
        note.textColor = .secondaryLabelColor
        // N70：原来这里还有一行 monospace 的 cli 示例（`errand add "标题" --when fri`）。
        // 命令行与链接的用法归「使用教程」（本页右上的入口），这一页只留开关＋安全说明。
        return pane([externalAddToggle, note])
    }

    @objc private func externalAddChanged() {
        do { try store.setExternalAddAllowed(externalAddToggle.state == .on) } catch { onError?(error) }
        syncIntegrationRows()
    }

    private func pane(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.frame = NSRect(x: 0, y: 0, width: 560, height: 380)
        for v in views where v is NSTextField {
            v.widthAnchor.constraint(lessThanOrEqualToConstant: 500).isActive = true
        }
        return stack
    }

    // MARK: 高级

    private func advancedPane() -> NSView {
        let location = NSTextField(labelWithString: "\(localizer["settings.data_location"])  \(paths.directory.path)")
        location.lineBreakMode = .byTruncatingMiddle
        location.isSelectable = true
        let reveal = NSButton(title: localizer["settings.reveal"], target: self, action: #selector(revealData))
        let header = NSTextField(labelWithString: localizer["settings.backup.title"])
        header.font = .systemFont(ofSize: 13, weight: .semibold)

        let column = NSTableColumn(identifier: .init("snapshot"))
        column.title = localizer["settings.backup.title"]
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(localizer["settings.backup.title"])
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 200).isActive = true

        restoreButton.title = localizer["settings.backup.restore"]
        restoreButton.bezelStyle = .rounded
        restoreButton.target = self
        restoreButton.action = #selector(restoreSelected)
        restoreButton.isEnabled = false
        let now = NSButton(title: localizer["settings.backup.now"], target: self, action: #selector(backUpNow))
        status.textColor = .secondaryLabelColor
        let buttons = NSStackView(views: [now, restoreButton, status])

        let stack = NSStackView(views: [location, reveal, header, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true
        stack.frame = NSRect(x: 0, y: 0, width: 560, height: 380)
        backups.reload()
        table.reloadData()
        return stack
    }

    public override func showWindow(_ sender: Any?) {
        backups.reload()
        table.reloadData()
        if selectedIntegration == "calendar", let tabs, tabs.tabViewItems.indices.contains(tabs.selectedTabViewItemIndex),
           tabs.tabViewItems[tabs.selectedTabViewItemIndex].identifier as? String == "settings.tab.integrations" {
            calendar?.settingsOpened()
        }
        refreshCalendar()
        refreshTeams()
        super.showWindow(sender)
    }

    @objc private func revealData() {
        NSWorkspace.shared.activateFileViewerSelecting([paths.library])
    }

    @objc private func backUpNow() {
        do {
            try backups.backUpNow()
            table.reloadData()
            status.stringValue = localizer["settings.backup.done"]
        } catch {
            onError?(error)
        }
    }

    @objc private func restoreSelected() {
        let row = table.selectedRow
        guard backups.entries.indices.contains(row) else { return }
        do {
            try backups.restore(backups.entries[row], confirm: confirm)
            table.reloadData()
            status.stringValue = localizer["settings.backup.restored"]
        } catch {
            onError?(error)
        }
    }

    // MARK: 表格

    public func numberOfRows(in tableView: NSTableView) -> Int { backups.entries.count }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let label = NSTextField(labelWithString: backups.entries[row].title)
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        restoreButton.isEnabled = table.selectedRow >= 0
    }
}

extension SettingsWindowController: NSTextFieldDelegate, NSTextViewDelegate {
    /// 站点／邮箱／token／Teams 的 client_id 编辑结束（回车、Tab、点到别处）才写盘＋刷新。
    public func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === teamsClientID {
            teamsClientIDEdited(field)
            return
        }
        jiraFieldEdited(field)
    }

    /// JQL 那个多行框同理。
    public func textDidEndEditing(_ notification: Notification) {
        guard (notification.object as? NSTextView) === jiraQuery else { return }
        commitJiraQuery()
    }
}

/// 左列表的一行：点名字/图标/徽章那一块就选中它（switch 自己吃掉点击，不会顺带选中）。
/// 用 NSTableView 的话选中行会把整行连 switch 一起画成高亮底，所以这里是普通的行视图。
@MainActor
final class IntegrationRowView: NSStackView {
    var pluginID: String = ""
    var onSelect: ((String) -> Void)?

    override func mouseDown(with event: NSEvent) {
        onSelect?(pluginID)
    }
}

