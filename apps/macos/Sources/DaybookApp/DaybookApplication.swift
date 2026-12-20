// 应用启动（design.md §5、§6.1、§4.2）：
// 1. 建数据目录，打开磁盘库（迁移、收尾被打断的恢复由核心负责）；
// 2. 装主菜单（B4 的 CommandMenuBuilder）和按键监视器，FocusContext 由主窗口填写；
// 3. DayClock：Launch（补归档、每日快照）、每分钟 Tick、唤醒、时区变化；
// 4. 显示主窗口，但不激活应用、不抢前台。
// 启动日志写到 stderr（`daybook:` 前缀），开发包验证和人工排查都看它。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookList
import DaybookPlatform
import DaybookStore

@MainActor
public final class DaybookApplication: NSObject, NSApplicationDelegate {
    public let paths: AppPaths
    public let localizer: Localizer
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
    /// 启动完成前到达的链接（冷启动时系统先发 kAEGetURL），启动后依次处理。
    private var pendingURLs: [String] = []
    /// `--smoke`：打开库、跑一遍完整流程后退出（开发包验证用，不显示窗口）。
    private let smoke: Bool
    /// `--no-window-state`：正常启动，但不记忆窗口尺寸和侧边栏状态。冒烟脚本在后台启动应用时用它：
    /// 测试和正式应用共用 bundle ID，也就共用偏好，不能把测试时的尺寸留给用户。
    private let remembersWindowState: Bool

    public init(paths: AppPaths = .standard(), localizer: Localizer = .system,
                arguments: [String] = CommandLine.arguments) {
        self.paths = paths
        self.localizer = localizer
        smoke = arguments.contains { $0.hasPrefix("--smoke") }
        remembersWindowState = !smoke && !arguments.contains("--no-window-state")
        super.init()
    }

    public static func log(_ message: String) {
        FileHandle.standardError.write(Data("daybook: \(message)\n".utf8))
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try launch()
        } catch {
            Self.log("launch failed: \(error)")
            let alert = NSAlert()
            let code = (error as? StoreError)?.code ?? "unknown"
            alert.messageText = localizer["error.\(code)"] == "error.\(code)" ? localizer["error.unknown"] : localizer["error.\(code)"]
            alert.informativeText = paths.library.path
            if !smoke { alert.runModal() }
            NSApp.terminate(nil)
        }
    }

    /// 链接事件在 didFinishLaunching 之前就会到，处理者必须更早装上（design.md §4.6 同理）。
    public func applicationWillFinishLaunching(_ notification: Notification) {
        // 冒烟测试不碰通知中心：不装代理、不读权限、不弹授权请求。
        if !smoke {
            let standard = AppPaths.standard(environment: [:]).library.standardizedFileURL.resolvingSymlinksInPath()
            let library = paths.library.standardizedFileURL.resolvingSymlinksInPath()
            reminders = ReminderService(customLibrary: library == standard ? nil : library)
        }
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleURL(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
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
            NSApp.terminate(nil)
            return
        }

        L10n.current = localizer
        let catalog = CommandCatalog.shared
        let keymap = MacKeymap.standard
        let dispatcher = KeyDispatcher(catalog: catalog, keymap: keymap)
        // 冒烟测试和正式应用共用 bundle ID 和偏好：测试时不记忆窗口尺寸，免得把测试的尺寸留给用户。
        let main = MainWindowController(store: store, localizer: localizer, dispatcher: dispatcher,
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
        self.router = router
        NSApp.mainMenu = CommandMenuBuilder(catalog: catalog, keymap: keymap, localizer: localizer)
            .buildMainMenu(appName: "Daybook", router: router)
        keyMonitor = router.installKeyMonitor()

        let clock = DayClockDriver { [weak self] event in self?.dayClockEvent(event) }
        dayClock = clock
        clock.start()

        startEntryPoints(store: store, main: main)
        startReminders(store: store, main: main)

        // 只放到前面，不激活应用、不抢用户当前的键盘焦点。
        main.window?.orderFront(nil)
    }

    /// 快速添加面板与全局快捷键、`daybook://`、CLI socket（C2）。
    private func startEntryPoints(store: CoreTaskStore, main: MainWindowController) {
        let quickAdd = QuickAddCoordinator(store: store, localizer: localizer)
        quickAdd.start()
        self.quickAdd = quickAdd
        main.handler.showQuickAdd = { [weak quickAdd] in quickAdd?.show() }
        Self.log("quick add hotkey \(quickAdd.binding.combo?.display ?? "not set")")

        let urls = URLHandler(store: store, window: main, report: { [weak main] in main?.report($0) })
        self.urls = urls
        for url in pendingURLs { urls.open(url) }
        pendingURLs = []

        // CLI 连这个 socket；另一个 Daybook 已在服务同一数据目录时不接管（design.md §9.1：不另开写者）。
        let socket = paths.directory.appendingPathComponent("daybook.sock")
        do {
            ipc = try store.startIPC(socket: socket)
            Self.log("cli socket \(socket.path)")
        } catch {
            Self.log("cli socket unavailable: \(error)")
        }
    }

    /// 提醒对账（C4）：启动后第一次对账不请求权限；点击通知定位到任务。
    private func startReminders(store: CoreTaskStore, main: MainWindowController) {
        guard let reminders else { return }
        reminders.reveal = { [weak main] id in main?.reveal(id) }
        reminders.report = { [weak main] in main?.report($0) }
        reminders.onStatus = { [weak self] status in
            self?.main?.showReminderStatus(status)
            self?.settings?.showReminderStatus(status)
        }
        main.reminders = reminders
        main.onReminderSettings = { [weak self] in self?.showSettings(tab: "settings.tab.reminders") }
        reminders.start(store: store)
    }

    /// 首次启用：用户切到 Daybook 时提示录制全局快捷键，可跳过（ui-design §7）。启动时不弹，免得抢前台。
    public func applicationDidBecomeActive(_ notification: Notification) {
        guard let quickAdd, quickAdd.binding.shouldOfferFirstRecording, let window = main?.window else { return }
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
                                                    reminders: reminders)
            settings.onError = { [weak self] in self?.main?.report($0) }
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

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    public func applicationWillTerminate(_ notification: Notification) {
        // 正常退出：先把卡片里的修改提交（T03 "正常退出刷盘"），再断开核心。
        main?.list.commitDraft()
        dayClock?.stop()
        reminders?.stop()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        ipc?.stop()
        store?.close()
        Self.log("quit")
    }
}
