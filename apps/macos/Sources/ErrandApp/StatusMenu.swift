// 菜单栏图标的菜单（requirements §2.3a）：快速添加、打开 Daybook、今天 N 项未完成、
// 提醒覆盖（只在有未交给系统的提醒时出现，点了打开设置 › 提醒）、偏好设置、退出。
// 今天的数量跟着数据源的变更通知刷新（命令、撤销、DayClock 跨日、CLI 都经它），不轮询。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookList
import DaybookPlatform
import DaybookStore

@MainActor
public final class StatusMenuController: NSObject {
    public let menu = NSMenu()
    private let store: CoreTaskStore
    private let localizer: Localizer
    private var token: UInt64?
    private let today = NSMenuItem()
    private let reminders = NSMenuItem()

    public var onQuickAdd: (() -> Void)?
    public var onOpen: (() -> Void)?
    /// 打开设置；参数是要切到的页（资源键），nil 表示上次的页。
    public var onSettings: ((String?) -> Void)?
    public var onQuit: (() -> Void)?

    public init(store: CoreTaskStore, localizer: Localizer) {
        self.store = store
        self.localizer = localizer
        super.init()
        menu.autoenablesItems = false
        menu.addItem(item("status.quick_add", localizer["command.quick_add.show"], #selector(quickAdd)))
        menu.addItem(item("status.open", localizer["status_item.open"], #selector(open)))
        menu.addItem(.separator())
        today.identifier = NSUserInterfaceItemIdentifier("status.today")
        today.isEnabled = false
        today.image = ListIcon.today.image(size: ListIcon.sidebarSize)
        menu.addItem(today)
        reminders.identifier = NSUserInterfaceItemIdentifier("status.reminders")
        reminders.target = self
        reminders.action = #selector(reminderSettings)
        reminders.image = NSImage(systemSymbolName: "bell.slash", accessibilityDescription: nil)
        reminders.isHidden = true
        menu.addItem(reminders)
        menu.addItem(.separator())
        menu.addItem(item("status.settings", localizer["status_item.settings"], #selector(settings)))
        menu.addItem(item("status.quit", localizer["status_item.quit"], #selector(quit)))
        refreshToday()
        token = store.subscribe { [weak self] _ in self?.refreshToday() }
    }

    /// 应用退出、关库之前调用。
    public func stop() {
        if let token { store.unsubscribe(token) }
        token = nil
    }

    private func item(_ id: String, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier(id)
        item.target = self
        return item
    }

    private func refreshToday() {
        let count = (try? store.sidebar().counts[.today]) ?? 0
        today.title = String(format: localizer["status_item.today"], count)
    }

    /// 提醒对账的状态（C4 的 ReminderService.onStatus）。
    public func showReminderStatus(_ status: ReminderStatus) {
        reminders.isHidden = status.uncovered == 0
        reminders.title = String(format: localizer["status_item.reminders_uncovered"], status.uncovered)
    }

    @objc private func quickAdd() { onQuickAdd?() }
    @objc private func open() { onOpen?() }
    @objc private func settings() { onSettings?(nil) }
    @objc private func reminderSettings() { onSettings?("settings.tab.reminders") }
    @objc private func quit() { onQuit?() }
}

/// 菜单栏图标的显示设置（默认显示）。关掉图标后关窗口仍不退出（requirements §2.3a）。
public struct StatusItemPreference {
    static let key = "statusItem.visible"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var isVisible: Bool {
        get { defaults.object(forKey: Self.key) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.key) }
    }
}

/// 设置里「开机时启动」旁边的状态行。
public enum LoginItemText {
    public static func status(_ status: LoginItemStatus, localizer: Localizer) -> String {
        localizer["settings.login.status.\(status.rawValue)"]
    }
}
