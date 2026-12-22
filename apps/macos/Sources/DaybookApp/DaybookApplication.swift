// 应用启动（design.md §5、§6.1、§4.2）：
// 1. 建数据目录，拿数据目录的锁（C5：同一库只运行一个实例，拿不到就让已运行的那个显示主窗口后退出），
//    打开磁盘库（迁移、收尾被打断的恢复由核心负责）；
// 2. 装主菜单（B4 的 CommandMenuBuilder）和按键监视器，FocusContext 由主窗口填写；
// 3. DayClock：Launch（补归档、每日快照）、每分钟 Tick、唤醒、时区变化；
// 4. 显示主窗口，但不激活应用、不抢前台。
// 启动日志写到 stderr（`daybook:` 前缀），开发包验证和人工排查都看它。
//
// C5 常驻（requirements §2.3a）：关掉主窗口只是隐藏它，控制器、数据源、DayClock、提醒、CLI socket 和全局
// 快捷键都留着；Dock 图标、菜单栏图标、第二个实例、`daybook show` 都把它重新显示出来。⌘Q 才退出，
// 退出时先停提醒和入口，最后关库。

import AppKit
import DaybookCommands
import DaybookCore
import DaybookCoreStore
import DaybookList
import DaybookPlatform
import DaybookStore

/// 会碰到系统的部分：测试换成替身（不碰真的菜单栏、登录项、通知中心、全局快捷键，不激活、不退出进程）。
@MainActor
public struct AppServices {
    public var defaults: UserDefaults = .standard
    public var hotKeys: HotKeyRegistering = CarbonHotKeyRegistrar()
    public var statusItem: () -> StatusItemHosting = { SystemStatusItem() }
    public var loginItem: LoginItemControlling = SystemLoginItem()
    /// 参数是非默认库的路径（默认库为 nil），见 ReminderService。
    public var reminders: (URL?) -> ReminderService = { ReminderService(customLibrary: $0) }
    /// 装主菜单和按键监视器（测试里不装：主菜单是进程全局的）。
    public var installsMenu = true
    public var activate: () -> Void = { NSApp.activate(ignoringOtherApps: true) }
    public var terminate: () -> Void = { NSApp.terminate(nil) }

    public init() {}
}

@MainActor
public final class DaybookApplication: NSObject, NSApplicationDelegate {
    public let paths: AppPaths
    public let localizer: Localizer
    public var services: AppServices
    public private(set) var store: CoreTaskStore?
    public private(set) var main: MainWindowController?
    public private(set) var router: CommandRouter?
    private var keyMonitor: Any?
    private var dayClock: DayClockDriver?
    private var settings: SettingsWindowController?
    private var help: ShortcutHelpWindowController?
    /// C2：全局快速添加、`daybook://`、CLI 的本地 socket。
    public private(set) var quickAdd: QuickAddCoordinator?
    private var urls: URLHandler?
    private var ipc: IPCServerHandle?
    /// C4：通知中心与提醒对账。代理在 applicationWillFinishLaunching 里装上（design.md §4.6）。
    public private(set) var reminders: ReminderService?
    /// C5：数据目录的锁（同一库一个实例）与菜单栏图标。
    private var lock: LibraryLock?
    private var statusItem: StatusItemHosting?
    private var statusMenu: StatusMenuController?
    private lazy var statusItemPreference = StatusItemPreference(defaults: services.defaults)
    /// 退出时依次做了哪些事；测试检查顺序（先停提醒，最后关库）。
    public private(set) var shutdownSteps: [String] = []
    private var isShutDown = false
    /// 启动完成前到达的链接（冷启动时系统先发 kAEGetURL），启动后依次处理。
    private var pendingURLs: [String] = []
    /// `--smoke`：打开库、跑一遍完整流程后退出（开发包验证用，不显示窗口）。
    private let smoke: Bool
    /// `--no-window-state`：正常启动，但不记忆窗口尺寸和侧边栏状态。冒烟脚本在后台启动应用时用它：
    /// 测试和正式应用共用 bundle ID，也就共用偏好，不能把测试时的尺寸留给用户。
    private let remembersWindowState: Bool
    /// 另一个实例已经在服务这个库：本实例什么都不打开，只把请求转过去然后退出。
    private var isSecondInstance = false

    public init(paths: AppPaths = .standard(), localizer: Localizer = .system,
                arguments: [String] = CommandLine.arguments, services: AppServices = AppServices()) {
        self.paths = paths
        self.localizer = localizer
        self.services = services
        smoke = arguments.contains { $0.hasPrefix("--smoke") }
        remembersWindowState = !smoke && !arguments.contains("--no-window-state")
        super.init()
    }

    public static func log(_ message: String) {
        FileHandle.standardError.write(Data("daybook: \(message)\n".utf8))
    }

    var socket: URL { paths.directory.appendingPathComponent("daybook.sock") }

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
            Self.log("another Daybook is using \(paths.directory.path) (pid \(LibraryLock.holder(in: paths.directory).map(String.init) ?? "?"))")
            return
        }
        // 冒烟测试不碰通知中心：不装代理、不读权限、不弹授权请求。
        if !smoke {
            let standard = AppPaths.standard(environment: [:]).library.standardizedFileURL.resolvingSymlinksInPath()
            let library = paths.library.standardizedFileURL.resolvingSymlinksInPath()
            reminders = services.reminders(library == standard ? nil : library)
        }
    }

    /// 第二个实例：经 CLI socket 请第一个显示今天并激活（它刚启动时 socket 可能还没起来，稍等重试），
    /// 带着的链接也转过去；然后退出，不打开库。socket 一直连不上时按 pid 激活那个进程。
    private func handOffToTheRunningInstance() {
        let path = socket.path
        let requests = pendingURLs.isEmpty ? ["daybook://show?view=today"] : pendingURLs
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
        if let urls { urls.open(url) } else { pendingURLs.append(url) }
    }

    func launch() throws {
        try paths.prepare()
        let store = try CoreTaskStore.open(at: paths.library)
        self.store = store
        Self.log("opened \(paths.library.path) today=\(store.today)")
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
                                        frameAutosaveName: remembersWindowState ? "DaybookMain" : nil)
        self.main = main
        main.onSettings = { [weak self] in self?.showSettings() }
        main.onShortcutHelp = { [weak self] in self?.showHelp() }

        let router = CommandRouter(
            dispatcher: dispatcher,
            context: { [weak main] in main?.focusContext ?? FocusContext(view: .today, listFocused: false) },
            perform: { [weak main] id in main?.handler.perform(id) },
            typeTravel: { [weak main] text in main?.openQuickFind(typing: text) })
        // ⌃ + 标签快捷键开关选中项的标签，⌃⌥ + 快捷键按标签筛选（ui-design §7 标签分组）。
        router.unclaimed = { [weak main] press in
            guard let main, case .character(let key) = press.key else { return false }
            return press.modifiers.contains(.option) ? main.handler.filterTag(shortcut: key) : main.handler.toggleTag(shortcut: key)
        }
        // 路由器按主窗口的焦点上下文分派，只管主窗口的按键；快速添加面板、设置、帮助窗口各自处理。
        router.routesWindow = { [weak main] window in window == nil || window === main?.window }
        // 备注有焦点时 Markdown 键归备注（J2）：只看主窗口的第一响应者。
        router.responder = { [weak main] in main?.window?.firstResponder }
        self.router = router
        if services.installsMenu {
            NSApp.mainMenu = CommandMenuBuilder(catalog: catalog, keymap: keymap, localizer: localizer)
                .buildMainMenu(appName: "Daybook", router: router)
            keyMonitor = router.installKeyMonitor()
        }

        let clock = DayClockDriver { [weak self] event in self?.dayClockEvent(event) }
        dayClock = clock
        clock.start()

        startEntryPoints(store: store, main: main)
        startReminders(store: store, main: main)
        startStatusItem(store: store)

        // 只放到前面，不激活应用、不抢用户当前的键盘焦点。
        main.window?.orderFront(nil)
    }

    /// 快速添加面板与全局快捷键、`daybook://`、CLI socket（C2）。
    private func startEntryPoints(store: CoreTaskStore, main: MainWindowController) {
        let quickAdd = QuickAddCoordinator(store: store, localizer: localizer, defaults: services.defaults,
                                           registrar: services.hotKeys)
        quickAdd.start()
        self.quickAdd = quickAdd
        main.handler.showQuickAdd = { [weak quickAdd] in quickAdd?.show() }
        main.handler.showAutofill = { [weak quickAdd] in quickAdd?.showAutofill() }
        Self.log("quick add hotkey \(quickAdd.binding.combo?.display ?? "not set"), "
            + "autofill \(quickAdd.autofillBinding.combo?.display ?? "not set")")

        let urls = URLHandler(store: store, window: main, report: { [weak main] in main?.report($0) })
        self.urls = urls
        for url in pendingURLs { urls.open(url) }
        pendingURLs = []

        // CLI 连这个 socket；另一个 Daybook 已在服务同一数据目录时不接管（design.md §9.1：不另开写者）。
        // 经 socket 来的请求（`daybook show`、第二个实例）在这里显示并激活主窗口（C5）。
        do {
            ipc = try store.startIPC(socket: socket) { [weak self] outcome in self?.revealFromSocket(outcome) }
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
            main?.reveal(id)
        case .showView(let view):
            showMainWindow()
            main?.show(view)
        }
    }

    /// 提醒对账（C4）：启动后第一次对账不请求权限；点击通知定位到任务。
    private func startReminders(store: CoreTaskStore, main: MainWindowController) {
        guard let reminders else { return }
        reminders.reveal = { [weak self] id in
            self?.showMainWindow()
            self?.main?.reveal(id)
        }
        reminders.report = { [weak main] in main?.report($0) }
        reminders.onStatus = { [weak self] status in
            self?.main?.showReminderStatus(status)
            self?.settings?.showReminderStatus(status)
            self?.statusMenu?.showReminderStatus(status)
        }
        main.reminders = reminders
        main.onReminderSettings = { [weak self] in self?.showSettings(tab: "settings.tab.reminders") }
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

    /// 显示主窗口并激活应用（Dock 图标、菜单栏、第二个实例、通知点击）。
    public func showMainWindow() {
        guard let window = main?.window else { return }
        window.makeKeyAndOrderFront(nil)
        services.activate()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if main?.window?.isVisible != true { showMainWindow() }
        return true
    }

    /// 关掉最后一个窗口不退出：全局快速添加、CLI、DayClock 和提醒照常工作（requirements §2.3a）。
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    public var isDayClockRunning: Bool { dayClock?.isRunning ?? false }
    public var isServingCLI: Bool { ipc != nil }

    /// 首次启用：用户切到 Daybook 时提示录制全局快捷键，可跳过（ui-design §7）。启动时不弹，免得抢前台。
    public func applicationDidBecomeActive(_ notification: Notification) {
        guard let quickAdd, quickAdd.binding.shouldOfferFirstRecording, let window = main?.window, window.isVisible else { return }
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

    private func dayClockEvent(_ event: SystemEvent) {
        guard let store else { return }
        do {
            let report = try store.notify(event)
            // 跨日、唤醒、时区变化即使没有数据变更也要重算触发时刻（design.md §4.2 第 2 步）。
            if report.reconcileReminders {
                reminders?.trigger(event == .timeZoneChanged ? .timeZone : event == .wake ? .wake
                    : report.dayChanged ? .dayChanged : .launch)
            }
            if event != .tick || report.dayChanged {
                Self.log("day clock \(event.rawValue): today=\(report.today) changed=\(report.dayChanged) "
                    + "archived=\(report.archived.count) snapshot=\(report.snapshot?.path ?? "-")"
                    + (report.snapshotError.map { " snapshot_error=\($0)" } ?? ""))
            }
            if let error = report.snapshotError {
                main?.report(StoreError(code: error, message: "daily snapshot failed", retryable: true))
            }
        } catch {
            Self.log("day clock \(event.rawValue) failed: \(error)")
        }
    }

    private func showSettings(tab: String? = nil) {
        guard let store else { return }
        if settings == nil {
            let settings = SettingsWindowController(store: store, paths: paths, localizer: localizer, quickAdd: quickAdd,
                                                    reminders: reminders, loginItem: services.loginItem,
                                                    statusItemPreference: statusItemPreference)
            settings.onError = { [weak self] in self?.main?.report($0) }
            settings.onStatusItemVisible = { [weak self] in self?.setStatusItemVisible($0) }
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
        if let main { step("draft") { main.list.commitDraft() } }
        if let dayClock { step("day_clock") { dayClock.stop() } }
        if let reminders { step("reminders") { reminders.stop() } }
        if let quickAdd { step("hotkeys") { quickAdd.stop() } }
        if let statusMenu { step("status_item") { statusMenu.stop(); statusItem?.remove(); statusItem = nil } }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let ipc { step("ipc") { ipc.stop() } }
        ipc = nil
        if let store { step("store") { store.close() } }
        if let lock { step("lock") { lock.release() } }
        lock = nil
        if !isSecondInstance { Self.log("quit") }
    }
}
