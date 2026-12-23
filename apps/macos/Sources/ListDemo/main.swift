// B3 列表模块的演示 App：侧边栏 + 任务列表 + 移动弹窗，接内存里的真实核心（B5 起不再有模拟端）。
// 运行：swift run ListDemo（在 apps/macos 下）。窗口不抢前台，到 Dock 里点它。示例数据不是用户数据。

import AppKit
import DaybookCoreStore
import DaybookList
import DaybookSidebar
import DaybookStore

@MainActor
final class DemoWindowController: NSWindowController, NSWindowDelegate {
    let store: CoreTaskStore
    let sidebar: SidebarController
    let list: TaskListController
    private let panel = AnchoredPanel()

    init() {
        store = Self.sampleStore()
        sidebar = SidebarController(store: store)
        list = TaskListController(store: store, view: .today)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Daybook · B3 列表"
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 560, height: 420) // ui-design.md §3
        super.init(window: window)
        window.delegate = self

        let split = NSSplitViewController()
        let side = NSSplitViewItem(sidebarWithViewController: sidebar)
        side.minimumThickness = 200
        side.maximumThickness = 320
        split.addSplitViewItem(side)
        split.addSplitViewItem(NSSplitViewItem(viewController: list))
        window.contentViewController = split
        window.setContentSize(NSSize(width: 960, height: 640))

        sidebar.select(.today)
        sidebar.onSelect = { [weak self] view in self?.list.show(view) }
        list.onRequestMove = { [weak self] ids in self?.showMove(ids) }
        list.onError = { NSSound.beep(); print("daybook: \($0)") }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func showMove(_ ids: [TaskID]) {
        guard let snapshot = try? store.sidebar() else { return }
        guard let window else { return }
        let move = QuickMoveController(snapshot: snapshot, ids: ids, onConfirm: { [weak self] ids, destination in
            self?.panel.hide()
            self?.list.move(ids, to: destination)
        }, onCancel: { [weak self] in self?.panel.hide() })
        move.preferredContentSize = NSSize(width: 260, height: 300)
        // 和应用里一样没有箭头的面板（L4），挂在列表顶部正中。
        panel.show(move, in: window, placement: .centered, style: .standard) { [weak self] in
            guard let anchor = self?.list.view, let window = anchor.window else { return nil }
            let top = NSRect(x: anchor.bounds.midX - 1, y: anchor.bounds.maxY - 40, width: 2, height: 2)
            return window.convertToScreen(anchor.convert(top, to: nil))
        }
    }

    func windowWillClose(_ notification: Notification) {
        list.detach()
        sidebar.detach()
        NSApp.terminate(nil)
    }

    /// ⌘1…⌘7 切换系统视图（ui-design.md §7）。
    func go(_ view: ViewID) {
        sidebar.select(view)
    }

    static func sampleStore() -> CoreTaskStore {
        let today = LocalDay.today()
        let store = try! CoreTaskStore.inMemory(today: today)
        let reading = (try? store.createProject("读书")) ?? ""
        let work = (try? store.createArea("工作")) ?? ""
        let launch = (try? store.createProject("发布 1.0", area: work)) ?? ""
        let move = (try? store.createProject("搬家", area: work)) ?? ""
        let home = (try? store.createArea("家")) ?? ""
        _ = try? store.createProject("装修", area: home)
        func add(_ title: String, _ view: ViewID, notes: String = "") -> TaskID {
            (try? store.create(title: title, notes: notes, in: view, after: nil)) ?? ""
        }
        _ = add("报销单拍照", .inbox)
        _ = add("想想周末去哪", .inbox)
        let review = add("回复设计评审意见", .project(launch), notes: "重点看 §5.2 卡片")
        let room = add("订周五的会议室", .project(launch))
        let notes = add("写发布说明", .project(launch))
        let box = add("买纸箱", .project(move))
        let ch4 = add("读完第 4 章", .project(reading))
        let read = add("整理读书笔记", .project(reading))
        _ = add("学吉他", .someday)
        try? store.setWhen([review, room, ch4], .on(today, evening: false))
        try? store.setWhen([ch4], .on(today, evening: true))
        try? store.setDeadline([room], today.adding(days: 1))
        try? store.setDeadline([notes], today.adding(days: -1))
        try? store.setWhen([box], .on(today.adding(days: 2), evening: false))
        try? store.setDeadline([read], today.adding(days: 12))
        for i in 1...40 { _ = add("示例任务 \(i)", .project(move)) }
        return store
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: DemoWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = DemoWindowController()
        self.controller = controller
        if CommandLine.arguments.contains("--smoke") {
            // 不显示窗口：确认接线后打印各列表的行数并退出
            for view in ViewID.system {
                controller.go(view)
                let rows = (try? controller.store.query(view).rows.count) ?? -1
                print("smoke \(view) rows=\(rows) sidebar=\(controller.sidebar.selectedView) list=\(controller.list.currentView.map(String.init(describing:)) ?? "-")")
            }
            NSApp.terminate(nil)
            return
        }
        installMenu(controller)
        controller.window?.center()
        // 只放到前面，不激活应用、不抢用户当前的键盘焦点
        controller.window?.orderFront(nil)
    }

    private func installMenu(_ controller: DemoWindowController) {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let goItem = NSMenuItem()
        let goMenu = NSMenu(title: "前往")
        for (i, view) in ViewID.system.enumerated() {
            let item = NSMenuItem(title: SidebarModel.systemTitles[view]!, action: #selector(go(_:)), keyEquivalent: "\(i + 1)")
            item.target = self
            item.tag = i
            goMenu.addItem(item)
        }
        goItem.submenu = goMenu
        main.addItem(goItem)
        NSApp.mainMenu = main
    }

    @objc private func go(_ sender: NSMenuItem) {
        controller?.go(ViewID.system[sender.tag])
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
