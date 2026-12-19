// A1 ③④ 的验证 App：快速添加面板 + 全局快捷键 + 系统预约通知。
// 由 scripts/build-app.sh 组装成 build/DaybookSpike.app（通知必须有 bundle 才能用）。
//
//   open -g build/DaybookSpike.app                                    主窗口，⌃⌥Space 唤起快速添加
//   open -g build/DaybookSpike.app --args --measure-quickadd 21       测面板显示耗时后退出
//   open -g build/DaybookSpike.app --args --schedule-reminder 60      建任务、预约通知后退出
//   open -g build/DaybookSpike.app --args --status                    打印权限和待触发预约后退出
//
// 所有结果写进 ~/Library/Logs/DaybookSpike.log（通过 open 启动时看不到标准输出）。
// 核心目前只有内存库（openInMemory），所以重启后任务本身不在；通知里的任务 ID 是回跳要读的东西。

import AppKit
import DaybookCore
import DaybookPlatform

enum SpikeLog {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/DaybookSpike.log")

    static func write(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) [\(ProcessInfo.processInfo.processIdentifier)] \(message)\n"
        print(line, terminator: "")
        let data = Data(line.utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}

func ms(_ seconds: TimeInterval) -> String { String(format: "%.2fms", seconds * 1000) }

func median(_ values: [TimeInterval]) -> TimeInterval {
    let sorted = values.sorted()
    let mid = sorted.count / 2
    return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
}

@MainActor
final class SpikeApp: NSObject, NSApplicationDelegate {
    enum Mode {
        case interactive
        case measureQuickAdd(count: Int)
        case scheduleReminder(seconds: Int)
        case status
    }

    let mode: Mode
    let core: DaybookCore
    var scheduler: ReminderScheduler!
    var panel: QuickAddPanelController!
    var hotKey: GlobalHotKey?
    var window: NSWindow?
    let statusLabel = NSTextField(wrappingLabelWithString: "")
    let openedLabel = NSTextField(labelWithString: "")
    private var samples: [QuickAddPanelController.Latency] = []

    init(mode: Mode) throws {
        self.mode = mode
        let now = Date()
        let day = now.formatted(.iso8601.year().month().day())
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        core = try DaybookCore.openInMemory(day: day, time: formatter.string(from: now))
        super.init()
        // 必须在 app.run() 之前成为通知代理：点击通知冷启动时，系统在启动过程中就投递 didReceive
        scheduler = ReminderScheduler { [weak self] taskID in self?.openedFromNotification(taskID) }
        // 启动时就建好面板，快捷键只负责显示（design.md §4.5）
        panel = QuickAddPanelController(
            create: { [core] title in
                let id = try core.createTodo(title: title)
                let inbox = try core.query(view: "inbox")
                SpikeLog.write("quickadd created id=\(id) title=\(title) inbox=\(inbox.map(\.title))")
            },
            onLatency: { [weak self] latency in self?.recordLatency(latency) }
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        SpikeLog.write("launched mode=\(mode) bundle=\(Bundle.main.bundleIdentifier ?? "nil")")
        switch mode {
        case .interactive:
            registerHotKey()
            showMainWindow()
            Task { await refreshStatus() }
        case .measureQuickAdd(let count):
            measureNext(remaining: count)
        case .scheduleReminder(let seconds):
            Task {
                await scheduleReminder(in: seconds)
                await logPending()
                SpikeLog.write("quitting after schedule (verifies delivery with the app not running)")
                NSApp.terminate(nil)
            }
        case .status:
            Task {
                let raw = await scheduler.rawAuthorizationStatus()
                SpikeLog.write("authorization=\(ReminderAuthorization(raw)) raw=\(raw.rawValue)")
                await logPending()
                NSApp.terminate(nil)
            }
        }
    }

    // MARK: - 快速添加

    func registerHotKey() {
        do {
            hotKey = try GlobalHotKey.controlOptionSpace { [weak self] eventTime in
                // 从 Carbon 事件的时间戳算起，包含事件投递到我们手里的时间
                self?.panel.requestShow(at: eventTime)
            }
            SpikeLog.write("hotkey ⌃⌥Space registered")
        } catch {
            SpikeLog.write("hotkey registration failed: \(error)")
        }
    }

    func recordLatency(_ latency: QuickAddPanelController.Latency) {
        SpikeLog.write("quickadd shown: request→focus \(ms(latency.focus)), request→next runloop \(ms(latency.painted))")
        samples.append(latency)
    }

    /// 连续显示 / 隐藏面板 N 次。第一次单列（首次上屏要建图层），其余取中位数。
    func measureNext(remaining: Int) {
        guard remaining > 0 else {
            reportMeasurements()
            NSApp.terminate(nil)
            return
        }
        let before = samples.count
        panel.requestShow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.samples.count == before { SpikeLog.write("quickadd: input never became first responder") }
                self.panel.cancel()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    MainActor.assumeIsolated { self.measureNext(remaining: remaining - 1) }
                }
            }
        }
    }

    func reportMeasurements() {
        guard let first = samples.first else {
            SpikeLog.write("quickadd measure: no samples")
            return
        }
        let rest = samples.dropFirst()
        let focus = rest.map(\.focus), painted = rest.map(\.painted)
        SpikeLog.write("""
            quickadd measure n=\(samples.count): first focus=\(ms(first.focus)) painted=\(ms(first.painted)); \
            rest median focus=\(ms(median(focus))) max=\(ms(focus.max() ?? 0)); \
            median painted=\(ms(median(painted))) max=\(ms(painted.max() ?? 0))
            """)
    }

    // MARK: - 通知

    func scheduleReminder(in seconds: Int) async {
        do {
            let title = "A1 提醒验证 \(Date().formatted(date: .omitted, time: .standard))"
            let id = try core.createTodo(title: title)
            let request = ReminderRequest(taskID: id, title: title, fireAt: Date().addingTimeInterval(TimeInterval(seconds)))
            let outcome = await scheduler.schedule(request) { [statusLabel] in
                SpikeLog.write("requesting notification permission; waiting for the user to answer the system prompt")
                statusLabel.stringValue = "等待通知授权：请在系统弹窗里选择"
            }
            switch outcome {
            case .scheduled(let identifier):
                SpikeLog.write("reminder scheduled id=\(identifier) taskID=\(id) components=\(request.fireComponents)")
            case .notAllowed(let auth):
                SpikeLog.write("reminder NOT scheduled: \(auth.explanation)")
            case .failed(let message):
                SpikeLog.write("reminder NOT scheduled: system refused: \(message)")
            }
            statusLabel.stringValue = "\(outcome)"
        } catch {
            SpikeLog.write("reminder NOT scheduled: createTodo failed: \(error)")
        }
    }

    func logPending() async {
        let pending = await scheduler.pending()
        SpikeLog.write("pending (\(pending.count)): \(pending.map(\.description))")
    }

    func openedFromNotification(_ taskID: String) {
        SpikeLog.write("opened from notification taskID=\(taskID)")
        openedLabel.stringValue = "从通知打开：\(taskID)"
        // 用户点了通知，此时激活应用是用户的意图，不算抢前台
        if window == nil { showMainWindow() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// `daybook://show?id=<uuid>`（Info.plist 注册了 scheme）。通知点击走 didReceive，
    /// 这条路径给外部入口用（design.md §9.1），也让回跳的后半段不用手点就能验证。
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let taskID = DeepLink.taskID(from: url) else {
                SpikeLog.write("ignored url \(url)")
                continue
            }
            SpikeLog.write("opened from url taskID=\(taskID)")
            openedLabel.stringValue = "从链接打开：\(taskID)"
        }
    }

    // MARK: - 主窗口

    func refreshStatus() async {
        let auth = await scheduler.authorization()
        let pending = await scheduler.pending()
        statusLabel.stringValue = "\(auth.explanation)；待触发预约 \(pending.count) 条"
    }

    func showMainWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 220),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false
        )
        window.title = "Daybook · A1 快速添加与提醒"
        window.isReleasedWhenClosed = false
        let hint = NSTextField(wrappingLabelWithString: "⌃⌥Space 唤起快速添加：回车创建，Esc 取消。")
        let quickAdd = NSButton(title: "显示快速添加", target: self, action: #selector(showQuickAdd))
        let remind = NSButton(title: "预约 60 秒后的提醒", target: self, action: #selector(scheduleSoon))
        let stack = NSStackView(views: [hint, quickAdd, remind, statusLabel, openedLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        window.contentView = stack
        window.center()
        // 不调用 activate：用 open -g 启动时留在后台，不抢用户屏幕
        window.orderFront(nil)
        self.window = window
    }

    @objc func showQuickAdd() { panel.requestShow() }

    @objc func scheduleSoon() {
        Task {
            await scheduleReminder(in: 60)
            await refreshStatus()
        }
    }
}

func parseMode(_ arguments: [String]) -> SpikeApp.Mode {
    func value(after flag: String, default fallback: Int) -> Int? {
        guard let index = arguments.firstIndex(of: flag) else { return nil }
        return arguments.dropFirst(index + 1).first.flatMap(Int.init) ?? fallback
    }
    if let n = value(after: "--measure-quickadd", default: 21) { return .measureQuickAdd(count: n) }
    if let s = value(after: "--schedule-reminder", default: 60) { return .scheduleReminder(seconds: s) }
    if arguments.contains("--status") { return .status }
    return .interactive
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate: SpikeApp
do {
    delegate = try SpikeApp(mode: parseMode(CommandLine.arguments))
} catch {
    SpikeLog.write("core failed to open: \(error)")
    exit(1)
}
app.delegate = delegate
app.run()
