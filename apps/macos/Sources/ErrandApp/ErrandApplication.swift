// 应用启动（design.md §5、§6.1、§4.2）：
// 1. 建数据目录，拿数据目录的锁（C5：同一库只运行一个实例，拿不到就让已运行的那个显示主窗口后退出），
//    打开磁盘库（迁移、收尾被打断的恢复由核心负责）；
// 2. 装主菜单（B4 的 CommandMenuBuilder）和按键监视器，FocusContext 由主窗口填写；
// 3. DayClock：Launch（补归档、每日快照）、每分钟 Tick、唤醒、时区变化；
// 4. 显示主窗口，但不激活应用、不抢前台。
// 启动日志写到 stderr（`errand:` 前缀），开发包验证和人工排查都看它。
//
// C5 常驻（requirements §2.3a）：关掉主窗口只是隐藏它，控制器、数据源、DayClock、提醒、CLI socket 和全局
// 快捷键都留着；Dock 图标、菜单栏图标、第二个实例、`errand show` 都把它重新显示出来。⌘Q 才退出，
// 退出时先停提醒和入口，最后关库。
//
// M2 多窗口（Things 的 New Window）：⌃⌘N、窗口右上角的按钮和各处「在新窗口打开」再开完整的主窗口，
// 共用一个数据源（各自订阅变更）。按键、菜单命令、链接、提醒点击交给活动窗口：最近成为 key 的那个，
// 它关了就是别的还开着的窗口，最后是第一个窗口。第一个窗口照旧关了只隐藏；多开的窗口关了就释放。
//
// N2 重启后恢复窗口：开着的主窗口（列表、位置大小、屏幕、Slim Mode、侧边栏宽度、叠放顺序）存在核心的
// window_state 表里，开关窗口、移动、缩放、换列表时合并成一次写入，退出时再写一次。启动时按它重建窗口，
// key 窗口在最上面；跑出屏幕的挪回可见的屏幕。只有 Errand 自己恢复：主窗口不交给系统的窗口恢复。

import AppKit
// N53：Teams 登录的浏览器会话要一个 presentation anchor（ASPresentationAnchor）。
import AuthenticationServices
import ErrandCommands
import ErrandCore
import ErrandCoreStore
import ErrandIntents
import ErrandList
import ErrandPlatform
import ErrandSidebar
import ErrandStore
import ErrandWidgets

/// `UserDefaults` 本身线程安全（Apple 文档），但 SDK 没给它标 `Sendable`。
/// N67 的 client_id 闭包要跨隔离域读偏好，所以包这一层；只给这一处用。
private struct DefaultsBox: @unchecked Sendable {
    let defaults: UserDefaults
}

/// 会碰到系统的部分：测试换成替身（不碰真的菜单栏、登录项、通知中心、全局快捷键，不激活、不退出进程）。
@MainActor
public struct AppServices {
    public var defaults: UserDefaults = .standard
    /// 设置页读 API token 用的秘密存储（N66）。生产走用户真的钥匙串；测试注入 `InMemorySecretStore()`，
    /// 单元测试不该去读用户的秘密（ad-hoc 重签的测试宿主认不出钥匙串 ACL，会弹授权框）。
    public var secrets: SecretStore = KeychainSecretStore()
    public var hotKeys: HotKeyRegistering = CarbonHotKeyRegistrar()
    public var statusItem: () -> StatusItemHosting = { SystemStatusItem() }
    /// Dock 图标上的数字（N36）；nil 是没有。
    public var setBadge: (String?) -> Void = { NSApp.dockTile.badgeLabel = $0 }
    public var loginItem: LoginItemControlling = SystemLoginItem()
    /// 参数是非默认库的路径（默认库为 nil），见 ReminderService。
    public var reminders: (URL?) -> ReminderService = { ReminderService(customLibrary: $0) }
    /// N45：日历事件。参数同上（非默认库的偏好另存一个域）。
    public var calendars: (URL?) -> CalendarService = { CalendarService(customLibrary: $0) }
    /// N51：Jira 只读工单。参数同上。退避只包一层（JiraRestStore 认得出 RetryingHTTPClient，不会重复包）。
    public var jira: (URL?) -> JiraService = {
        JiraService(store: JiraRestStore(http: RetryingHTTPClient(inner: URLSessionHTTPClient()),
                                         secrets: KeychainSecretStore(),
                                         preferences: JiraPreferences(library: $0)),
                    preferences: JiraPreferences(library: $0))
    }
    /// N53：Teams 只读会议。第一个参数同上（非默认库的偏好另存一个域）；第二个给 OAuth 的浏览器会话
    /// 一个 presentation anchor（macOS 上 ASWebAuthenticationSession 必须挂在窗口上，这里传设置窗口）。
    /// 退避只包一层：TeamsGraphStore 认得出 RetryingHTTPClient，不会重复包。
    /// N67：client_id 从这个库的本机偏好读，而且是**用的时候**才读——设置里填完不用重启就能登录。
    public var teams: (URL?, @escaping () -> NSWindow?) -> TeamsService = { library, anchor in
        let config = AppServices.teamsOAuthConfig(library: library)
        let http = RetryingHTTPClient(inner: URLSessionHTTPClient())
        let auth = GraphAuthenticator(
            tokenClient: GraphTokenClient(http: http, config: config),
            web: ASWebAuthenticator(anchor: {
                anchor() ?? NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
            }),
            secrets: KeychainSecretStore(), config: config)
        let store = TeamsGraphStore(http: http, auth: auth, zone: .current)
        return TeamsService(store: store, auth: auth, preferences: TeamsPreferences(library: library))
    }
    /// 建造期的 client_id 占位：Entra 会拒绝它（AADSTS700038）。真身在 `OAuthConfig.placeholderClientID`，
    /// 这里只是别名——占位串全仓只有一处定义。
    nonisolated public static let teamsClientIDPlaceholder = OAuthConfig.placeholderClientID

    /// client_id 的读序（N67）：**本机偏好非空 → 环境变量 → 占位**。
    /// 偏好是 GUI 唯一可行的入口：从 Finder／open 启动的应用**不继承 shell 环境**，
    /// 所以 N53 只读环境变量对正常用法无效（拿占位去登录，换回来的是 AADSTS700038）。
    /// 环境变量保留给 dev／测试。client_id 是公开值，进 UserDefaults（按库路径前缀），
    /// **不进 Keychain、不进会随库同步的核心 settings 表**；token 照旧只在 Keychain。
    nonisolated public static func teamsClientID(
        library: URL? = nil, defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        let stored = TeamsPreferences(defaults: defaults, library: library).clientID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !stored.isEmpty { return stored }
        let injected = environment["ERRAND_TEAMS_CLIENT_ID"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return injected.isEmpty ? teamsClientIDPlaceholder : injected
    }

    /// 工厂给 OAuth 的 config：client_id 用的时候才读，所以设置里填完立刻生效（N67）。
    nonisolated public static func teamsOAuthConfig(
        library: URL?, defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment) -> OAuthConfig {
        let box = DefaultsBox(defaults: defaults)
        return OAuthConfig(clientID: { teamsClientID(library: library, defaults: box.defaults, environment: environment) })
    }

    /// 装主菜单和按键监视器（测试里不装：主菜单是进程全局的）。
    public var installsMenu = true
    public var activate: () -> Void = { NSApp.activate(ignoringOtherApps: true) }
    public var terminate: () -> Void = { NSApp.terminate(nil) }

    public init() {}
}

@MainActor
public final class ErrandApplication: NSObject, NSApplicationDelegate {
    public let paths: AppPaths
    public let localizer: Localizer
    public var services: AppServices
    public private(set) var store: CoreTaskStore?
    /// 第一个窗口：只有它记忆窗口尺寸，关了只隐藏，Dock 图标重新打开它。
    public private(set) var main: MainWindowController?
    /// 全部主窗口，第一个窗口在最前；多开的窗口关了就从这里拿掉。
    public private(set) var windows: [MainWindowController] = []
    /// 最近成为 key 的主窗口（快速查找、日期面板是子窗口，它们是 key 时命令仍归这个窗口）。
    private weak var lastKey: MainWindowController?
    public private(set) var router: CommandRouter?
    private var keyMonitor: Any?
    private var dayClock: DayClockDriver?
    private(set) var settings: SettingsWindowController?
    private var help: ShortcutHelpWindowController?
    /// C2：全局快速添加、`errand://`、CLI 的本地 socket。
    public private(set) var quickAdd: QuickAddCoordinator?
    private var urls: URLHandler?
    private var ipc: IPCServerHandle?
    /// C4：通知中心与提醒对账。代理在 applicationWillFinishLaunching 里装上（design.md §4.6）。
    public private(set) var reminders: ReminderService?
    /// N45：日历事件（只读的系统数据，不入库）。冒烟测试不构造它：不读日历、不弹权限框。
    public private(set) var calendar: CalendarService?
    /// N51：Jira 工单（只读的外部数据，不入库）。冒烟测试不构造它：不读钥匙串、不出网。
    public private(set) var jira: JiraService?
    /// N53：Teams 会议（只读的外部数据，不入库）。冒烟测试不构造它：不读钥匙串、不出网、不开浏览器。
    public private(set) var teams: TeamsService?
    /// N53：列表接的那一个事件来源＝Apple 日历＋Teams 合并。全部窗口共用它（各自订阅同一个 composite）。
    public private(set) var combinedCalendars: CalendarEventsProviding?
    /// C5：数据目录的锁（同一库一个实例）与菜单栏图标。
    private var lock: LibraryLock?
    private var statusItem: StatusItemHosting?
    private var statusMenu: StatusMenuController?
    private lazy var statusItemPreference = StatusItemPreference(defaults: services.defaults)
    /// N36：应用图标上的数字。
    private var badge: AppBadgeController?
    private var widgetShare: WidgetShareController?
    private lazy var badgePreference = AppBadgePreference(defaults: services.defaults)
    /// 退出时依次做了哪些事；测试检查顺序（先停提醒，最后关库）。
    public private(set) var shutdownSteps: [String] = []
    private var isShutDown = false
    /// 启动完成前到达的链接（冷启动时系统先发 kAEGetURL），启动后依次处理。
    private var pendingURLs: [String] = []
    /// `--smoke`：打开库、跑一遍完整流程后退出（开发包验证用，不显示窗口）。
    private let smoke: Bool
    /// `--no-window-state`：正常启动，但不记忆窗口尺寸和侧边栏状态。冒烟脚本在后台启动应用时用它：
    /// 测试和正式应用共用 bundle ID，也就共用偏好，不能把测试时的尺寸留给用户。
    /// 它同时关掉窗口布局的存取（N2）；布局在库里，不在偏好里，所以 `--restore-windows` 可以在临时库上单独打开它。
    private let remembersWindowState: Bool
    /// N2：存取核心里的窗口布局。正式启动都开；`--no-window-state`（冒烟脚本、测试）关，
    /// 测试要在自己的临时库里试恢复时加 `--restore-windows`。
    private let restoresWindows: Bool
    /// 布局变了以后等多久再写（秒）：拖动、缩放时只写最后一次。0 表示立即写（测试用）。
    public var windowLayoutSaveDelay: TimeInterval = 0.5
    private var pendingLayoutSave: DispatchWorkItem?
    /// 正在按布局建窗口：这期间的变动不写回去。
    private var isRestoringWindows = false
    /// N41：启动后等这么久再把窗口放到前面。系统为了跑快捷指令动作把应用拉起来时，动作在这段时间里
    /// 开始，窗口就不摆了（不抢用户的键盘焦点，也不把上次的窗口恢复到脸上）。0 表示立刻判断（测试用）。
    public var launchPresentationDelay: TimeInterval = 0.4
    /// 这次启动没摆窗口（后台跑动作）。
    public private(set) var launchPresentationWasSkipped = false
    private var pendingLaunchPresentation: DispatchWorkItem?
    /// 摆窗口这一步已经做完（摆出来了，或者用户自己的动作已经打开过窗口）。
    private var launchPresentationDone = false
    /// 按布局还原出来的窗口数；0 表示没有布局，摆第一个窗口就行。
    private var restoredWindowCount = 0
    /// 写了几次布局（测试检查合并）。
    public private(set) var windowLayoutSaves = 0
    /// 另一个实例已经在服务这个库：本实例什么都不打开，只把请求转过去然后退出。
    private var isSecondInstance = false

    public init(paths: AppPaths = .standard(), localizer: Localizer = .system,
                arguments: [String] = CommandLine.arguments, services: AppServices = AppServices()) {
        self.paths = paths
        self.localizer = localizer
        self.services = services
        smoke = arguments.contains { $0.hasPrefix("--smoke") }
        remembersWindowState = !smoke && !arguments.contains("--no-window-state")
        restoresWindows = !smoke && (remembersWindowState || arguments.contains("--restore-windows"))
        super.init()
    }

    /// 应用名（N1 定名）。菜单里的「关于/隐藏/退出 Errand」、窗口标题都用它；中文界面也不翻译。
    public static let name = "Errand"

    public static func log(_ message: String) {
        FileHandle.standardError.write(Data("errand: \(message)\n".utf8))
    }

    var socket: URL { paths.directory.appendingPathComponent("errand.sock") }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        if isSecondInstance {
            handOffToTheRunningInstance()
            return
        }
        do {
            try launch()
        } catch {
            Self.log("launch failed: \(error)")
            let alert = NSAlert()
            let code = (error as? StoreError)?.code ?? "unknown"
            alert.messageText = localizer["error.\(code)"] == "error.\(code)" ? localizer["error.unknown"] : localizer["error.\(code)"]
            alert.informativeText = paths.library.path
            if !smoke { alert.runModal() }
            services.terminate()
        }
    }

    /// 链接事件在 didFinishLaunching 之前就会到，处理者必须更早装上（design.md §4.6 同理）。
    /// 锁也在这里拿：拿不到就是第二个实例，不创建 ReminderService（不碰通知中心、不装通知代理）。
    public func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleURL(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        do {
            try paths.prepare()
            lock = try LibraryLock.acquire(in: paths.directory)
            isSecondInstance = lock == nil
        } catch {
            // 锁文件建不了（只读目录等）：照旧启动，打开库时会给出明确错误。
            Self.log("library lock unavailable: \(error)")
        }
        if isSecondInstance {
            Self.log("another Errand is using \(paths.directory.path) (pid \(LibraryLock.holder(in: paths.directory).map(String.init) ?? "?"))")
            return
        }
        // 冒烟测试不碰通知中心：不装代理、不读权限、不弹授权请求。
        if !smoke {
            let standard = AppPaths.standard(environment: [:]).library.standardizedFileURL.resolvingSymlinksInPath()
            let library = paths.library.standardizedFileURL.resolvingSymlinksInPath()
            reminders = services.reminders(library == standard ? nil : library)
            calendar = services.calendars(library == standard ? nil : library)
            jira = services.jira(library == standard ? nil : library)
            teams = services.teams(library == standard ? nil : library, { [weak self] in self?.settings?.window })
            // 列表只接一个 provider：Apple 日历＋Teams 合并（N53）。没有日历时至少接 Teams。
            if let calendar {
                combinedCalendars = CombinedEventsProvider(apple: calendar, teams: teams)
            } else {
                combinedCalendars = teams
            }
            hidePagesWhenTurnedOff()
        }
    }

    /// 集成关掉就不再展示它的页面（N73）：每个正停在那一页的窗口都切到收件箱，开着的快速查找也重算。
    /// 选收件箱是因为它永远在、和外部来源无关；今天／计划里本来就混着日历和会议。
    /// 服务是全局的、窗口有好几个，所以在应用这一层订阅一次，不是每个窗口各管各的。
    private func hidePagesWhenTurnedOff() {
        // 服务由应用持有，订阅又由服务持有：这里必须弱引用 self，不然应用放不掉。
        _ = jira?.subscribe { [weak self] in self?.sourceChanged(.jira, isEnabled: self?.jira?.isEnabled ?? false) }
        _ = teams?.subscribe { [weak self] in self?.sourceChanged(.teams, isEnabled: self?.teams?.isEnabled ?? false) }
        _ = calendar?.subscribe { [weak self] in self?.sourceChanged(.calendar, isEnabled: self?.calendar?.isEnabled ?? false) }
    }

    private func sourceChanged(_ view: ViewID, isEnabled: Bool) {
        for window in windows {
            if !isEnabled, window.currentView == view { window.show(.inbox) }
            window.quickFind.refreshJumps()
        }
    }

    /// 第二个实例：经 CLI socket 请第一个显示今天并激活（它刚启动时 socket 可能还没起来，稍等重试），
    /// 带着的链接也转过去；然后退出，不打开库。socket 一直连不上时按 pid 激活那个进程。
    private func handOffToTheRunningInstance() {
        let path = socket.path
        let requests = pendingURLs.isEmpty ? ["errand://show?view=today"] : pendingURLs
        pendingURLs = []
        var delivered = false
        for attempt in 0..<20 {
            do {
                for url in requests { _ = try sendIpc(socket: path, url: url) }
                delivered = true
                break
            } catch let FfiError.Failed(code, message, _) where code == "not_running" {
                if attempt == 0 { Self.log("waiting for the running instance's socket: \(message)") }
                Thread.sleep(forTimeInterval: 0.1)
            } catch {
                // 第一个实例拒绝了链接（参数错误等）：它已经显示了窗口，这里只记下来。
                Self.log("the running instance refused the request: \(error)")
                delivered = true
                break
            }
        }
        if !delivered, let pid = LibraryLock.holder(in: paths.directory),
           let running = NSRunningApplication(processIdentifier: pid) {
            running.activate()
        }
        Self.log("handed off to the running instance; exiting")
        services.terminate()
    }

    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let url = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue else { return }
        openURL(url)
    }

    func launch() throws {
        try paths.prepare()
        let store = try CoreTaskStore.open(at: paths.library)
        self.store = store
        Self.log("opened \(paths.library.path) today=\(store.today)")
        if let aside = store.setAsideLibrary {
            // 正式版之前改了库结构（N10）：旧库打不开就清空，旧文件留在旁边。
            Self.log("the old library is not compatible with this version; moved it to \(aside.path) and started a new one")
        }
        if smoke {
            try SmokeRun(store: store).run()
            services.terminate()
            return
        }

        L10n.current = localizer
        // 新库带 Things 的五个默认标签（G2），只建一次；名字跟界面语言。
        do {
            try store.seedDefaultTags(localizer["tags.default_names"].split(separator: ",").map(String.init))
        } catch {
            Self.log("default tags not seeded: \(error)")
        }
        let catalog = CommandCatalog.shared
        let keymap = MacKeymap.standard
        let dispatcher = KeyDispatcher(catalog: catalog, keymap: keymap)
        // 冒烟测试和正式应用共用 bundle ID 和偏好：测试时不记忆窗口尺寸，免得把测试的尺寸留给用户。
        let main = MainWindowController(store: store, localizer: localizer, dispatcher: dispatcher,
                                        defaults: services.defaults,
                                        frameAutosaveName: remembersWindowState ? "ErrandMain" : nil)
        self.main = main
        windows = [main]
        lastKey = main
        main.window?.isRestorable = false

        // 路由器按活动窗口的焦点上下文分派，交给活动窗口执行。
        let router = CommandRouter(
            dispatcher: dispatcher,
            context: { [weak self] in
                var context = self?.activeWindow?.focusContext ?? FocusContext(view: .today, listFocused: false)
                context.isQuickEntryOpen = self?.quickAdd?.panel.isVisible ?? false
                return context
            },
            perform: { [weak self] id in self?.activeWindow?.handler.perform(id) },
            typeTravel: { [weak self] text in self?.activeWindow?.openQuickFind(typing: text) })
        // ⌃ + 标签快捷键开关选中项的标签，⌃⌥ + 快捷键按标签筛选（ui-design §7 标签分组）。
        router.unclaimed = { [weak self] press in
            guard let main = self?.activeWindow, case .character(let key) = press.key else { return false }
            return press.modifiers.contains(.option) ? main.handler.filterTag(shortcut: key) : main.handler.toggleTag(shortcut: key)
        }
        // 路由器只管主窗口（每一个）的按键；快速添加面板、设置、帮助窗口各自处理。
        router.routesWindow = { [weak self] window in
            window == nil || (self?.windows.contains { $0.window === window } ?? false)
        }
        // 备注有焦点时 Markdown 键归备注（J2）：只看活动窗口的第一响应者。
        router.responder = { [weak self] in self?.activeWindow?.window?.firstResponder }
        self.router = router
        if services.installsMenu {
            NSApp.mainMenu = CommandMenuBuilder(catalog: catalog, keymap: keymap, localizer: localizer)
                .buildMainMenu(appName: Self.name, router: router, listIcon: AppCommandHandler.icon(for:))
            keyMonitor = router.installKeyMonitor()
        }

        let clock = DayClockDriver { [weak self] event in self?.dayClockEvent(event) }
        dayClock = clock
        clock.start()

        startEntryPoints(store: store)
        startReminders(store: store)
        startStatusItem(store: store)
        badge = AppBadgeController(store: store, preference: badgePreference, show: services.setBadge)
        // N42：把库发布给桌面小组件（扩展沙盒化，读不到应用的库目录），每次提交后重画。
        widgetShare = WidgetShareController(store: store, library: .forApp(dataDirectory: paths.directory),
                                          report: { Self.log($0) })
        wire(main)

        // N41：动作的运行时（快捷指令、Siri）。窗口经 AppIntentPresenter 交回活动窗口。
        installIntentRuntime(store: store)
        // 只放到前面，不激活应用、不抢用户当前的键盘焦点；后台跑动作时连前面也不放（N41）。
        restoredWindowCount = restoreWindows(store: store)
        scheduleLaunchPresentation()
        // 启动前到达的链接在窗口恢复之后打开，不然恢复会把列表换回上次的（N26）。
        for url in pendingURLs { openURL(url) }
        pendingURLs = []
        scheduleWindowLayoutSave()
    }

    // MARK: 重启后恢复窗口（N2）

    /// 按上次存下的布局重建窗口：第一个用已经建好的第一个窗口，其余新建；按叠放顺序依次放到前面，
    /// 最后一个是 key 窗口。没有布局（新库、上次都关了）返回 false，照旧显示一个默认窗口。
    private func restoreWindows(store: CoreTaskStore) -> Int {
        guard restoresWindows, let main else { return 0 }
        let layout: [SavedWindow]
        do {
            layout = try store.windowLayout()
        } catch {
            Self.log("window layout not restored: \(error)")
            return 0
        }
        guard !layout.isEmpty else { return 0 }
        isRestoringWindows = true
        defer { isRestoringWindows = false }
        var restored = 0
        for (i, saved) in layout.enumerated() {
            guard let controller = i == 0 ? main : makeWindow() else { break }
            controller.setSidebarHidden(saved.sidebarHidden)
            controller.show(saved.view)
            if let window = controller.window {
                let screens = NSScreen.screens
                let preferred = screens.first { Self.number(of: $0) == saved.screen }
                window.setFrame(Self.clamp(saved.frame, into: screens.map(\.visibleFrame), preferred: preferred?.visibleFrame),
                                display: false)
            }
            controller.setSidebarWidth(saved.sidebarWidth)
            restored += 1
        }
        lastKey = windows.last
        Self.log("restored \(restored) window(s)")
        return restored
    }

    // MARK: 启动时摆窗口（N41）

    /// 等一小会儿再摆：这段时间里有快捷指令动作在跑，就认定是后台启动，窗口不摆。
    private func scheduleLaunchPresentation() {
        guard launchPresentationDelay > 0 else { return finishLaunchPresentation() }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.finishLaunchPresentation() } }
        pendingLaunchPresentation = work
        DispatchQueue.main.asyncAfter(deadline: .now() + launchPresentationDelay, execute: work)
    }

    /// 摆窗口，或者认定这次是后台启动。用户自己的动作（Dock、链接、通知、CLI）直接调它，不等。
    private func finishLaunchPresentation() {
        pendingLaunchPresentation?.cancel()
        pendingLaunchPresentation = nil
        guard !launchPresentationDone else { return }
        launchPresentationDone = true
        if IntentActivity.isBackgroundRun {
            launchPresentationWasSkipped = true
            Self.log("background launch for a shortcut: windows stay hidden")
            return
        }
        presentLaunchWindows()
    }

    /// 只放到前面，不激活应用（和以前一样）。还原过的按叠放顺序摆，最后一个是 key 窗口。
    private func presentLaunchWindows() {
        guard restoredWindowCount > 0 else {
            main?.window?.orderFront(nil)
            return
        }
        for controller in windows.prefix(restoredWindowCount) { controller.window?.orderFront(nil) }
        windows.prefix(restoredWindowCount).last?.window?.makeKey()
    }

    /// 还没摆过窗口就退出：布局照旧要存下来，不能存成空（窗口已经建好、只是没放到前面）。
    private var awaitingLaunchPresentation: Bool { !launchPresentationDone && !launchPresentationWasSkipped }

    private static func number(of screen: NSScreen) -> String? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue
    }

    /// 把窗口放进一块可见区域：已经整个在某块屏幕里就不动；否则放进交叠最多的那块（都不交叠时是存它时的屏幕，
    /// 再不然是第一块），太大就缩到这块的大小，再推回里面。
    static func clamp(_ frame: NSRect, into visible: [NSRect], preferred: NSRect?) -> NSRect {
        guard !visible.isEmpty else { return frame }
        if visible.contains(where: { $0.contains(frame) }) { return frame }
        let overlap = { (v: NSRect) -> CGFloat in let i = v.intersection(frame); return i.isNull ? 0 : i.width * i.height }
        let best = visible.max { overlap($0) < overlap($1) }!
        let target = overlap(best) > 0 ? best : preferred ?? visible[0]
        var out = frame
        out.size.width = min(out.width, target.width)
        out.size.height = min(out.height, target.height)
        out.origin.x = min(max(out.minX, target.minX), target.maxX - out.width)
        out.origin.y = min(max(out.minY, target.minY), target.maxY - out.height)
        return out
    }

    /// 存布局时窗口的顺序：从后到前，key 窗口在最后（AppKit 的 orderedWindows 是从前到后）。
    /// 看不见的（关掉、隐藏的第一个窗口）不存。
    var openWindowsBackToFront: [MainWindowController] {
        let open = windows.filter { $0.window?.isVisible == true || awaitingLaunchPresentation }
        let ordered = NSApp.orderedWindows
        var result = open.sorted { a, b in
            let i = ordered.firstIndex { $0 === a.window } ?? Int.max
            let j = ordered.firstIndex { $0 === b.window } ?? Int.max
            return i > j
        }
        if let key = lastKey, let i = result.firstIndex(where: { $0 === key }) {
            result.append(result.remove(at: i))
        }
        return result
    }

    /// 测试用：要存的列表顺序。
    var windowLayoutStackOrder: [ViewID] { openWindowsBackToFront.map(\.currentView) }

    /// 布局变了：等一会儿再写，拖动、缩放、连着换列表时只写最后一次。
    func scheduleWindowLayoutSave() {
        guard restoresWindows, !isRestoringWindows, !isShutDown else { return }
        pendingLayoutSave?.cancel()
        guard windowLayoutSaveDelay > 0 else { return saveWindowLayoutNow() }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveWindowLayoutNow() } }
        pendingLayoutSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + windowLayoutSaveDelay, execute: work)
    }

    /// 立即写一次（退出时、测试）。都关了就存空布局：下次启动是一个默认窗口。
    public func saveWindowLayoutNow() {
        pendingLayoutSave?.cancel()
        pendingLayoutSave = nil
        guard restoresWindows, let store else { return }
        // N41：后台跑动作那次启动窗口一直没摆出来，退出时别把用户上次的布局存成空。
        guard !launchPresentationWasSkipped || windows.contains(where: { $0.window?.isVisible == true }) else {
            Self.log("window layout kept: this launch only ran a shortcut")
            return
        }
        do {
            try store.saveWindowLayout(openWindowsBackToFront.compactMap(\.savedWindow))
            windowLayoutSaves += 1
        } catch {
            Self.log("window layout not saved: \(error)")
        }
    }

    // MARK: 多窗口（M2）

    /// 按键、菜单命令、链接和提醒交给它：最近成为 key 的主窗口；它关了（或隐藏了）就是别的还开着的窗口，
    /// 最后是第一个窗口。
    public var activeWindow: MainWindowController? {
        let open = windows.filter { $0.window?.isVisible == true }
        if let lastKey, open.contains(where: { $0 === lastKey }) { return lastKey }
        return open.last ?? main
    }

    /// 再开一个完整的主窗口显示 `view`：从活动窗口错开一点（Things 一样），不记忆尺寸（只有第一个窗口记）。
    @discardableResult
    public func newWindow(showing view: ViewID) -> MainWindowController? {
        let from = activeWindow?.window
        guard let controller = makeWindow() else { return nil }
        if let from, let window = controller.window {
            window.setFrame(Self.cascaded(from: from.frame, on: from.screen ?? window.screen), display: false)
        }
        controller.show(view)
        lastKey = controller
        controller.window?.makeKeyAndOrderFront(nil)
        scheduleWindowLayoutSave()
        return controller
    }

    /// 多开的窗口：不记忆尺寸（只有第一个窗口记），关了就释放。
    private func makeWindow() -> MainWindowController? {
        guard let store, let dispatcher = router?.dispatcher else { return nil }
        let controller = MainWindowController(store: store, localizer: localizer, dispatcher: dispatcher,
                                              defaults: services.defaults, frameAutosaveName: nil, releasesOnClose: true)
        windows.append(controller)
        wire(controller)
        return controller
    }

    /// 往右下错开 22pt；出了屏幕就回到屏幕左上角。
    static func cascaded(from frame: NSRect, on screen: NSScreen?) -> NSRect {
        var next = frame.offsetBy(dx: 22, dy: -22)
        if let visible = screen?.visibleFrame, !visible.contains(next) {
            next.origin = NSPoint(x: visible.minX, y: visible.maxY - next.height)
        }
        return next
    }

    /// 每个主窗口都要的接线：设置、帮助、快速添加、提醒，新窗口和窗口的开关。
    private func wire(_ window: MainWindowController) {
        window.onSettings = { [weak self] in self?.showSettings() }
        window.onShortcutHelp = { [weak self] in self?.showHelp() }
        window.handler.showQuickAdd = { [weak quickAdd] in quickAdd?.show() }
        window.handler.showAutofill = { [weak quickAdd] in quickAdd?.showAutofill() }
        window.reminders = reminders
        // N53：注入合并后的事件来源（原来是直接注入 calendar）。Jira 的接线照旧。
        window.list.calendar = combinedCalendars
        window.list.jira = jira
        // N65：搜索里的 Teams／日历两页各自只问自己那一侧（合并源仍供今天／计划／某一天用）。
        window.list.teams = teams
        window.list.appleCalendar = calendar
        window.onReminderSettings = { [weak self] in self?.showSettings(tab: "settings.tab.reminders") }
        if let status = reminders?.status { window.showReminderStatus(status) }
        window.onNewWindow = { [weak self] view in self?.newWindow(showing: view) }
        window.onBecomeKey = { [weak self] window in self?.lastKey = window; self?.scheduleWindowLayoutSave() }
        window.onClose = { [weak self] window in
            self?.windows.removeAll { $0 === window }
            self?.scheduleWindowLayoutSave()
        }
        window.onHide = { [weak self] in self?.scheduleWindowLayoutSave() }
        window.onLayoutChange = { [weak self] _ in self?.scheduleWindowLayoutSave() }
    }

    /// 快速添加面板与全局快捷键、`errand://`、CLI socket（C2）。
    private func startEntryPoints(store: CoreTaskStore) {
        let quickAdd = QuickAddCoordinator(store: store, localizer: localizer, defaults: services.defaults,
                                           registrar: services.hotKeys)
        quickAdd.start()
        self.quickAdd = quickAdd
        Self.log("quick add hotkey \(quickAdd.binding.combo?.display ?? "not set"), "
            + "autofill \(quickAdd.autofillBinding.combo?.display ?? "not set")")

        let urls = URLHandler(store: store, window: { [weak self] in self?.activeWindow },
                              report: { [weak self] in self?.activeWindow?.report($0) })
        self.urls = urls

        // CLI 连这个 socket；另一个 Errand 已在服务同一数据目录时不接管（design.md §9.1：不另开写者）。
        // 经 socket 来的请求（`errand show`、第二个实例）在这里显示并激活主窗口（C5）。
        do {
            ipc = try store.startIPC(socket: socket, deadlineLabel: L10n["copy_as.deadline"]) { [weak self] outcome in
                self?.revealFromSocket(outcome)
            }
            Self.log("cli socket \(socket.path)")
        } catch {
            Self.log("cli socket unavailable: \(error)")
        }
    }

    /// socket 处理完一个请求：`show` 显示主窗口并激活（新建、来自 CLI 的 add 不抢前台）。
    private func revealFromSocket(_ outcome: URLOutcome) {
        switch outcome {
        case .created: return
        case .showItem(let id):
            showMainWindow()
            activeWindow?.reveal(id)
        case .showView(let view):
            showMainWindow()
            activeWindow?.show(view)
        }
    }

    /// 系统交来的 `errand://` 链接（kAEGetURL）：在活动窗口里打开。
    public func openURL(_ url: String) {
        if urls != nil { finishLaunchPresentation() }
        if let urls { urls.open(url) } else { pendingURLs.append(url) }
    }

    /// 提醒对账（C4）：启动后第一次对账不请求权限；点击通知定位到任务。
    private func startReminders(store: CoreTaskStore) {
        guard let reminders else { return }
        let file = DiagnosticLog(directory: paths.directory)
        let build = Bundle.main.object(forInfoDictionaryKey: "ErrandCommit") as? String ?? "?"
        reminders.log = { Self.log($0); file.write($0) }
        reminders.log("reminders start: build=\(build) enabled=\(ReminderPreferences.enabled)")
        reminders.reveal = { [weak self] id in
            self?.showMainWindow()
            self?.activeWindow?.reveal(id)
        }
        reminders.report = { [weak self] in self?.activeWindow?.report($0) }
        reminders.onStatus = { [weak self] status in
            self?.windows.forEach { $0.showReminderStatus(status) }
            self?.settings?.showReminderStatus(status)
            self?.statusMenu?.showReminderStatus(status)
        }
        reminders.start(store: store)
    }

    // MARK: 菜单栏图标（requirements §2.3a）

    private func startStatusItem(store: CoreTaskStore) {
        let menu = StatusMenuController(store: store, localizer: localizer)
        menu.onQuickAdd = { [weak self] in self?.quickAdd?.show() }
        menu.onOpen = { [weak self] in self?.showMainWindow() }
        menu.onSettings = { [weak self] tab in
            self?.services.activate()
            self?.showSettings(tab: tab)
        }
        menu.onQuit = { [weak self] in self?.services.terminate() }
        if let status = reminders?.status { menu.showReminderStatus(status) }
        statusMenu = menu
        setStatusItemVisible(statusItemPreference.isVisible)
    }

    /// 设置里的「在菜单栏显示图标」。关掉图标不改变关窗口的行为。
    public func setStatusItemVisible(_ visible: Bool) {
        guard let menu = statusMenu else { return }
        if visible {
            let item = statusItem ?? services.statusItem()
            item.install(menu: menu.menu, accessibilityLabel: localizer["status_item.accessibility"])
            statusItem = item
        } else {
            statusItem?.remove()
            statusItem = nil
        }
    }

    // MARK: 窗口：关掉不退出，重新打开是同一个

    /// 显示活动窗口（都关了就是第一个窗口）并激活应用（Dock 图标、菜单栏、第二个实例、通知点击）。
    public func showMainWindow() {
        finishLaunchPresentation()
        guard let window = activeWindow?.window else { return }
        window.makeKeyAndOrderFront(nil)
        services.activate()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !windows.contains(where: { $0.window?.isVisible == true }) { showMainWindow() }
        return true
    }

    /// 关掉最后一个窗口不退出：全局快速添加、CLI、DayClock 和提醒照常工作（requirements §2.3a）。
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    public var isDayClockRunning: Bool { dayClock?.isRunning ?? false }
    public var isServingCLI: Bool { ipc != nil }

    /// 首次启用：用户切到 Errand 时提示录制全局快捷键，可跳过（ui-design §7）。启动时不弹，免得抢前台。
    public func applicationDidBecomeActive(_ notification: Notification) {
        guard let quickAdd, quickAdd.binding.shouldOfferFirstRecording, let window = activeWindow?.window, window.isVisible else { return }
        let alert = NSAlert()
        alert.messageText = localizer["command.quick_add.show"]
        alert.informativeText = localizer["settings.hotkey.first_run"]
        alert.addButton(withTitle: localizer["settings.hotkey.record"])
        alert.addButton(withTitle: localizer["settings.hotkey.skip"])
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                if response == .alertFirstButtonReturn {
                    self?.showSettings(tab: "settings.tab.quick_add")
                } else {
                    quickAdd.binding.skipFirstRecording()
                }
            }
        }
    }

    /// Jira（N51）在 DayClock 每一跳要做的两件事：把事件转给服务（它自己判断到没到轮询间隔，
    /// 默认 5 分钟；.wake/.timeZoneChanged/.launch 立刻取），过了零点另外换天（到期日按本地日显示）。
    /// 单独一个方法：跨日这一支要能在不改系统时钟的情况下测到。
    func jiraClock(_ event: SystemEvent, dayChanged: Bool) {
        jira?.clock(event)
        if dayChanged { jira?.dayChanged() }
    }

    /// Teams（N53）在 DayClock 每一跳要做的两件事：把事件转给服务（它自己判断到没到轮询间隔，
    /// 默认 5 分钟；.wake/.timeZoneChanged/.launch 立刻取），过了零点另外换天（滚动窗口跟着滚）。
    /// 单独一个方法：跨日这一支要能在不改系统时钟的情况下测到。
    func teamsClock(_ event: SystemEvent, dayChanged: Bool) {
        teams?.clock(event)
        if dayChanged { teams?.dayChanged() }
    }

    /// DayClock 的每一跳。测试直接调它（不必等真的 60 秒计时器）。
    func dayClockEvent(_ event: SystemEvent) {
        guard let store else { return }
        do {
            let report = try store.notify(event)
            // 跨日、唤醒、时区变化即使没有数据变更也要重算触发时刻（design.md §4.2 第 2 步）。
            if report.reconcileReminders {
                reminders?.trigger(event == .timeZoneChanged ? .timeZone : event == .wake ? .wake
                    : report.dayChanged ? .dayChanged : .launch)
            }
            // 过了零点、唤醒、时区变化：日历事件也要换到新的一天（N45）。
            if report.dayChanged || event == .wake || event == .timeZoneChanged { calendar?.dayChanged() }
            jiraClock(event, dayChanged: report.dayChanged)
            teamsClock(event, dayChanged: report.dayChanged)
            if event != .tick || report.dayChanged {
                Self.log("day clock \(event.rawValue): today=\(report.today) changed=\(report.dayChanged) "
                    + "archived=\(report.archived.count) snapshot=\(report.snapshot?.path ?? "-")"
                    + (report.snapshotError.map { " snapshot_error=\($0)" } ?? ""))
            }
            if let error = report.snapshotError {
                activeWindow?.report(StoreError(code: error, message: "daily snapshot failed", retryable: true))
            }
        } catch {
            Self.log("day clock \(event.rawValue) failed: \(error)")
        }
    }

    private func showSettings(tab: String? = nil) {
        guard let store else { return }
        // 面板成员按库另存一份（照日历/Jira/Teams）：默认库不带前缀，试用库带库路径的 SHA256 前缀。
        let standardLibrary = AppPaths.standard(environment: [:]).library.standardizedFileURL.resolvingSymlinksInPath()
        let library = paths.library.standardizedFileURL.resolvingSymlinksInPath()
        let integrationLibrary = library == standardLibrary ? nil : library
        if settings == nil {
            let settings = SettingsWindowController(store: store, paths: paths, localizer: localizer, quickAdd: quickAdd,
                                                    reminders: reminders, loginItem: services.loginItem,
                                                    statusItemPreference: statusItemPreference,
                                                    badgePreference: badgePreference, calendar: calendar,
                                                    jira: jira, teams: teams, secrets: services.secrets,
                                                    integrationDefaults: services.defaults,
                                                    integrationLibrary: integrationLibrary)
            settings.onError = { [weak self] in self?.activeWindow?.report($0) }
            settings.onStatusItemVisible = { [weak self] in self?.setStatusItemVisible($0) }
            settings.onBadgeMode = { [weak self] in self?.badge?.refresh() }
            settings.onBadgeAllowed = { [weak self] in self?.badge?.reapply() }
            self.settings = settings
        }
        settings?.showWindow(nil)
        settings?.window?.makeKeyAndOrderFront(nil)
        if let tab { settings?.select(tab: tab) }
    }

    private func showHelp() {
        if help == nil {
            let catalog = CommandCatalog.shared
            help = ShortcutHelpWindowController(help: ShortcutHelp(catalog: catalog, keymap: .standard), localizer: localizer)
        }
        help?.window?.center()
        help?.showWindow(nil)
    }

    public func applicationWillTerminate(_ notification: Notification) {
        shutdown()
    }

    /// ⌘Q 的关闭顺序：先把卡片里的修改提交（T03 "正常退出刷盘"），再停时钟、提醒（之后不会再对账）和入口
    /// （全局快捷键、CLI socket 删掉文件），最后断开核心、放开数据目录的锁。只做一次。
    public func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        let step = { [unowned self] (name: String, work: () -> Void) in
            work()
            shutdownSteps.append(name)
        }
        if !windows.isEmpty { step("draft") { windows.forEach { $0.list.commitDraft() } } }
        // N2：库关之前写下最后的布局。
        if restoresWindows, store != nil { step("window_layout") { saveWindowLayoutNow() } }
        if let dayClock { step("day_clock") { dayClock.stop() } }
        if let reminders { step("reminders") { reminders.stop() } }
        if let quickAdd { step("hotkeys") { quickAdd.stop() } }
        if let statusMenu { step("status_item") { statusMenu.stop(); statusItem?.remove(); statusItem = nil } }
        if let badge { step("badge") { badge.stop() } }
        if let widgetShare { step("widgets") { widgetShare.stop() } }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let ipc { step("ipc") { ipc.stop() } }
        ipc = nil
        // N41：库关了以后不能再有动作用它。
        ErrandIntentRuntime.shared = nil
        if let store { step("store") { store.close() } }
        if let lock { step("lock") { lock.release() } }
        lock = nil
        if !isSecondInstance { Self.log("quit") }
    }
}
