// 菜单栏图标与开机自启（requirements §2.3a、design.md §5「菜单栏 / 托盘：NSStatusItem」）。
// 两样都放在小协议后面：应用用系统实现，测试用替身，不碰真的菜单栏和 SMAppService。
// 开机自启只在用户拨动设置里的开关时注册，启动、冒烟、测试都不会。

import AppKit
import ServiceManagement

/// 菜单栏上的一个图标和它的菜单。
@MainActor
public protocol StatusItemHosting: AnyObject {
    var isInstalled: Bool { get }
    func install(menu: NSMenu, accessibilityLabel: String)
    func remove()
}

/// NSStatusItem，模板 SF Symbol（随菜单栏的浅色、深色自动着色）。
@MainActor
public final class SystemStatusItem: StatusItemHosting {
    public static let symbol = "checkmark.circle"
    private var item: NSStatusItem?

    public init() {}

    public var isInstalled: Bool { item != nil }

    public func install(menu: NSMenu, accessibilityLabel: String) {
        if item == nil { item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) }
        let image = NSImage(systemSymbolName: Self.symbol, accessibilityDescription: accessibilityLabel)
        image?.isTemplate = true
        item?.button?.image = image
        item?.button?.setAccessibilityLabel(accessibilityLabel)
        item?.button?.toolTip = accessibilityLabel
        item?.menu = menu
    }

    public func remove() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }
}

/// `SMAppService.Status` 的四种状态。
public enum LoginItemStatus: String, Sendable {
    case enabled
    case notRegistered = "not_registered"
    /// 已注册，等用户在 系统设置 › 通用 › 登录项 里允许。
    case requiresApproval = "requires_approval"
    /// 这份应用不能注册（例如不在 /Applications、签名不对）。
    case notFound = "not_found"
}

@MainActor
public protocol LoginItemControlling: AnyObject {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
    /// 打开 系统设置 › 通用 › 登录项。
    func openSystemSettings()
}

/// `SMAppService.mainApp`。
@MainActor
public final class SystemLoginItem: LoginItemControlling {
    public init() {}

    public var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        default: .notRegistered
        }
    }

    public func register() throws { try SMAppService.mainApp.register() }
    public func unregister() throws { try SMAppService.mainApp.unregister() }
    public func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
