// N68：集成插件的规范与注册表（内部注册表；第三方动态加载留以后）。
//
// 一个集成＝一个描述符：稳定 id、显示名文案键、图标、徽章（内置／插件）、支持平台、
// 启用态 get/set、配置 pane 构造。**服务接线不在这里重造**：描述符只是把现有的
// CalendarService / JiraService / TeamsService / 核心的「允许外部添加」包一层，
// 谁注入的还是谁注入（ErrandApplication 那几个工厂一个字节没动）。
//
// 每种集成**单实例**（用户拍板）：面板成员是一份 id 名单，不是一个可重复的对象列表。
// 名单存本机偏好（IntegrationPanelPreferences，UserDefaults ＋ 试用库前缀，照 TeamsPreferences）。
//
// 平台 gating 落在描述符自己身上（supports(_:)），目录只是按它过滤一次：
// Apple 日历只有 macOS 有，所以 windows 的目录里没有它，也加不进面板。
// 平台值可注入（integrationPlatform:），所以「windows 无日历」是真的测出来的。

import AppKit
import CryptoKit
import ErrandCommands
import ErrandList
import Foundation

/// 支持的平台。现在只有 macOS 跑得起来，windows 这一格是给平台 gating 用的可注入值。
public enum IntegrationPlatform: String, CaseIterable, Sendable {
    case macOS
    case windows
}

/// 外部集成的接入文档（N73）。＋ 菜单的「外部集成…」打开它；仓库里就是 `path` 那一份，README 也链接它。
public enum IntegrationDocs {
    public static let path = "docs/integrations.md"
    public static let url = URL(string: "https://github.com/zouchao/things/blob/main/\(path)")!
}

/// 徽章：内置的还是外部插件。现在四个都是内置的，插件那一格留给以后的动态加载（docs/integrations.md）。
public enum IntegrationBadge: Sendable {
    case builtIn
    case plugin

    /// 文案键（zh-Hans／en 两边都有）。
    public var nameKey: String {
        switch self {
        case .builtIn: return "settings.integrations.badge.builtin"
        case .plugin: return "settings.integrations.badge.plugin"
        }
    }
}

/// 一个集成的描述符。未来新集成 conform 它就能进目录，不用改设置窗口的布局代码。
@MainActor
public protocol IntegrationPlugin: AnyObject {
    /// 稳定 id：面板成员名单、select(tab:) 的映射都按它，改了就等于换了一个集成。
    var id: String { get }
    /// 显示名的文案键（复用旧 tab 的键，不新造同义词）。
    var nameKey: String { get }
    /// SF Symbol 名。
    var symbolName: String { get }
    var badge: IntegrationBadge { get }
    /// 支持的平台。目录按当前平台过滤它。
    var platforms: Set<IntegrationPlatform> { get }
    /// 启用态：读的是现有服务/核心的那一份，不另存一份。
    var isEnabled: Bool { get }
    func setEnabled(_ on: Bool)
    /// 配置 pane：右边详情放的就是它（现有 calendarPane/jiraPane/teamsPane/externalAddPane 的产物）。
    func makePane() -> NSView
    /// 使用教程的节（UsageGuide.Section.id，N73）。空＝没有教程，配置页上就不摆按钮。
    var guideSections: [String] { get }
}

@MainActor
public extension IntegrationPlugin {
    var name: String { L10n[nameKey] }
    var icon: NSImage? { NSImage(systemSymbolName: symbolName, accessibilityDescription: name) }
    func supports(_ platform: IntegrationPlatform) -> Bool { platforms.contains(platform) }
}

/// 把一个集成包成描述符：id／文案／图标／徽章／平台是数据，启用态和 pane 是闭包
/// （闭包包住现有服务和现有 pane 构造器，服务接线照旧）。
@MainActor
public final class IntegrationDescriptor: IntegrationPlugin {
    public let id: String
    public let nameKey: String
    public let symbolName: String
    public let badge: IntegrationBadge
    public let platforms: Set<IntegrationPlatform>
    public let guideSections: [String]
    private let enabled: () -> Bool
    private let setEnabled: (Bool) -> Void
    private let pane: () -> NSView

    public init(id: String, nameKey: String, symbolName: String, badge: IntegrationBadge = .builtIn,
                platforms: Set<IntegrationPlatform>, guideSections: [String] = [], enabled: @escaping () -> Bool,
                setEnabled: @escaping (Bool) -> Void, pane: @escaping () -> NSView) {
        self.id = id
        self.nameKey = nameKey
        self.symbolName = symbolName
        self.badge = badge
        self.platforms = platforms
        self.guideSections = guideSections
        self.enabled = enabled
        self.setEnabled = setEnabled
        self.pane = pane
    }

    public var isEnabled: Bool { enabled() }
    public func setEnabled(_ on: Bool) { setEnabled(on) }
    public func makePane() -> NSView { pane() }
}

/// 面板成员：哪些集成已经加进面板。存本机偏好，模式逐字照 TeamsPreferences／JiraPreferences
/// （UserDefaults.standard ＋ 试用库按库路径算的 SHA256 前缀，不另建套件，N40）。
/// nil＝没存过，用默认名单；[]＝用户把面板清空了，和「没存过」分得开。
public struct IntegrationPanelPreferences {
    private let defaults: UserDefaults
    private let prefix: String
    private static let key = "integrations.panel"

    public init(defaults: UserDefaults = .standard, library: URL? = nil) {
        self.defaults = defaults
        guard let library else {
            prefix = ""
            return
        }
        let path = library.standardizedFileURL.resolvingSymlinksInPath().path
        let digest = SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        prefix = "lib-\(digest)/"
    }

    public var members: [String]? {
        get { defaults.stringArray(forKey: prefix + Self.key) }
        nonmutating set {
            if let newValue { defaults.set(newValue, forKey: prefix + Self.key) }
            else { defaults.removeObject(forKey: prefix + Self.key) }
        }
    }
}

/// 目录 ＋ 面板成员。目录有序（日历 → Jira → Teams → 外部添加），按当前平台过滤；
/// 成员是目录的一个子集，顺序跟目录走，每种最多一个。
@MainActor
public final class IntegrationRegistry {
    /// 默认面板＝现有四个（老用户看到的还是同一组）。
    public static let defaultMembers = ["calendar", "jira", "teams", "external_add"]

    private var plugins: [IntegrationDescriptor]
    private let preferences: IntegrationPanelPreferences
    public let platform: IntegrationPlatform

    public init(plugins: [IntegrationDescriptor] = [], platform: IntegrationPlatform = .macOS,
                preferences: IntegrationPanelPreferences = IntegrationPanelPreferences()) {
        self.plugins = plugins
        self.platform = platform
        self.preferences = preferences
    }

    /// 装上目录。设置窗口先建空目录，`super.init` 之后才装——描述符包住的是那个窗口自己的
    /// pane 构造器和服务，构造期间还不能引用 self。
    public func setPlugins(_ plugins: [IntegrationDescriptor]) { self.plugins = plugins }

    /// 当前平台支持的全部集成，按注册顺序。
    public func catalog() -> [IntegrationDescriptor] { plugins.filter { $0.supports(platform) } }

    public func plugin(id: String) -> IntegrationDescriptor? { catalog().first { $0.id == id } }

    /// 已加进面板的集成，按目录顺序（存着的名单里的次序不影响显示次序）。
    public var members: [IntegrationDescriptor] {
        let stored = Set(preferences.members ?? Self.defaultMembers)
        return catalog().filter { stored.contains($0.id) }
    }

    /// ＋ 的候选：目录减去已加。
    public var addable: [IntegrationDescriptor] {
        let stored = Set(members.map(\.id))
        return catalog().filter { !stored.contains($0.id) }
    }

    /// 加一个。已经在面板里、或这个平台没有它：no-op，返回 false（每种最多一个实例）。
    @discardableResult
    public func add(id: String) -> Bool {
        guard plugin(id: id) != nil else { return false }
        var ids = members.map(\.id)
        guard !ids.contains(id) else { return false }
        ids.append(id)
        preferences.members = ids
        return true
    }

    /// 移除一个＝先关再移（N75）：开着的先 setEnabled(false)，停同步、藏页面都由它带出来；已经关着的不再调一次。
    /// 配置和凭证不动，加回来时是关着的。不在面板里：no-op，返回 false。
    /// 关不掉（外部添加写设置失败，错误由它自己报）：留在面板里，返回 false——不能让一个还开着的集成从面板里消失。
    @discardableResult
    public func remove(id: String) -> Bool {
        let current = members
        guard let plugin = current.first(where: { $0.id == id }) else { return false }
        if plugin.isEnabled {
            plugin.setEnabled(false)
            guard !plugin.isEnabled else { return false }
        }
        preferences.members = current.map(\.id).filter { $0 != id }
        return true
    }
}