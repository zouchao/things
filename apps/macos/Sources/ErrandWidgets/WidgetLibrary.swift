// N42：小组件读的那份库放在哪儿、怎么读。
//
// 扩展进程必须沙盒化（不沙盒化 pkd 直接拒绝：plug-ins must be sandboxed），沙盒里的进程读不到
// ~/Library/Application Support/Errand（实测 permission denied）。所以走 app group 共享容器：
// 应用（不沙盒化）把库用 VACUUM INTO 完整复制一份进去，扩展只读那份副本（Core.open_read_only）。
// 试用时 ERRAND_WIDGET_DIR 可以把共享目录指到临时目录，不碰用户真的那份。

import ErrandCore
import ErrandCoreStore
import ErrandStore
import Foundation

public struct WidgetLibrary: Sendable {
    /// 共享容器里放小组件数据的子目录。
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// 没有 Developer ID 时也能用的组名：ad-hoc 签名没有团队 ID，系统不校验前缀（实测可用）。
    /// 正式签名时构建脚本会把真正的 `<TeamID>.app.errand.widgets` 写进两边的 Info.plist。
    public static let defaultGroupIdentifier = "app.errand.widgets"

    /// 共享目录：`ERRAND_WIDGET_DIR` 优先（试用、测试），否则 app group 容器里的 `Widgets/`。
    /// 组名从 Info.plist 的 `ErrandAppGroup` 读（应用和扩展两边由构建脚本写成同一个）。
    public static func shared(groupIdentifier: String? = nil,
                              environment: [String: String] = ProcessInfo.processInfo.environment,
                              bundle: Bundle = .main) -> WidgetLibrary {
        if let custom = environment["ERRAND_WIDGET_DIR"], !custom.isEmpty {
            return WidgetLibrary(directory: URL(fileURLWithPath: custom, isDirectory: true))
        }
        let group = groupIdentifier
            ?? (bundle.object(forInfoDictionaryKey: "ErrandAppGroup") as? String)
            ?? defaultGroupIdentifier
        let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Group Containers", isDirectory: true)
                .appendingPathComponent(group, isDirectory: true)
        return WidgetLibrary(directory: container.appendingPathComponent("Widgets", isDirectory: true))
    }

    public var libraryURL: URL { directory.appendingPathComponent("errand.sqlite") }

    /// 应用侧：把当前库完整地写一份进共享目录。原库照常读写。
    @MainActor
    public func publish(from store: CoreTaskStore) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try store.writeCopy(to: libraryURL)
    }

    /// 扩展侧：只读打开副本，算出这一刻的内容。没有副本、读不了、结构对不上都是 `unavailable`
    /// （画一句「打开 Errand 更新」），不是空列表——空列表是「今天真的没有事」。
    @MainActor
    public func content(_ selection: WidgetSelection, size: WidgetSize, today: LocalDay) -> WidgetContent {
        do {
            let store = try CoreTaskStore.openReadOnly(at: libraryURL, today: today)
            defer { store.close() }
            return try WidgetContentBuilder.build(selection, size: size, store: store)
        } catch {
            return WidgetContent.unavailable(selection, size: size)
        }
    }

    /// 配置面板里的选项：内置列表 + 自己的项目、领域、标签。读不到副本时只有内置列表。
    @MainActor
    public func choices() -> WidgetChoices {
        var lists = WidgetChoices.builtIn
        var tags: [WidgetChoice] = []
        if let store = try? CoreTaskStore.openReadOnly(at: libraryURL, today: nil) {
            defer { store.close() }
            if let sidebar = try? store.sidebar() {
                lists += sidebar.areas.map { WidgetChoice(key: ViewID.area($0.id).description, title: $0.title) }
                lists += sidebar.projects.map { WidgetChoice(key: ViewID.project($0.id).description, title: $0.title) }
            }
            if let all = try? store.tags() {
                tags = all.map { WidgetChoice(key: $0.id, title: $0.title) }
                lists += all.map { WidgetChoice(key: ViewID.tag($0.id).description, title: $0.title) }
            }
        }
        return WidgetChoices(lists: lists, tags: tags)
    }
}

/// 配置面板里的一个选项：`key` 是列表键（`today`、`project:p1`）或标签 ID。
public struct WidgetChoice: Hashable, Sendable, Identifiable {
    public let key: String
    public let title: String
    public var id: String { key }

    public init(key: String, title: String) {
        self.key = key
        self.title = title
    }
}

public struct WidgetChoices: Sendable {
    public var lists: [WidgetChoice]
    public var tags: [WidgetChoice]

    public init(lists: [WidgetChoice], tags: [WidgetChoice]) {
        self.lists = lists
        self.tags = tags
    }

    /// 内置列表：七个系统列表里小组件用得上的五个，加上 Quick Find 的几个（Things 的文章 2803567）。
    /// 日志和垃圾箱不放进来：小组件是「接下来做什么」，不是归档。
    public static var builtIn: [WidgetChoice] {
        [ViewID.inbox, .today, .upcoming, .anytime, .someday, .tomorrow, .deadlines, .allProjects, .repeating, .notes]
            .map { WidgetChoice(key: $0.description, title: WidgetContentBuilder.fallbackTitle($0)) }
    }
}