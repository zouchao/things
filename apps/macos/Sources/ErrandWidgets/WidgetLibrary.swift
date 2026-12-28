// N42：小组件读的那份库放在哪儿、怎么读。
//
// 扩展进程必须沙盒化（不沙盒化 pkd 直接拒绝：plug-ins must be sandboxed）。沙盒里读不到
// ~/Library/Application Support/Errand（实测 permission denied）；app group 共享容器也不行——
// 不沙盒化的应用往 ~/Library/Group Containers/<组> 里写会被系统拒掉（实测 EPERM，见 N42 报告）。
// 走得通的是这条：应用把库用 VACUUM INTO 完整复制一份到**自己数据目录下的 Widgets/**，
// 扩展凭 `com.apple.security.temporary-exception.files.home-relative-path.read-only` 只读那个子目录
// （ad-hoc 签名下实测可用）。副本是 delete 日志模式，只读打开不需要 -shm，所以只读权限就够。
// 试用时 ERRAND_WIDGET_DIR 可以把共享目录指到别处，不碰用户真的那份。

import ErrandCore
import ErrandCoreStore
import ErrandStore
import Foundation

public struct WidgetLibrary: Sendable {
    /// 放小组件副本的子目录。
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// 相对 home 的路径，和扩展权限里写的那条必须是同一个（构建脚本把同一个值写进两边的 Info.plist）。
    public static let defaultHomePath = "/Library/Application Support/Errand/Widgets/"

    /// 共享目录：`ERRAND_WIDGET_DIR` 优先（试用、测试），否则 home 加上 `ErrandWidgetPath`。
    public static func shared(homePath: String? = nil,
                              environment: [String: String] = ProcessInfo.processInfo.environment,
                              bundle: Bundle = .main) -> WidgetLibrary {
        if let custom = environment["ERRAND_WIDGET_DIR"], !custom.isEmpty {
            return WidgetLibrary(directory: URL(fileURLWithPath: custom, isDirectory: true))
        }
        let relative = homePath
            ?? (bundle.object(forInfoDictionaryKey: "ErrandWidgetPath") as? String)
            ?? defaultHomePath
        // 沙盒里 NSHomeDirectory() 和 $HOME 都是容器，不是真的 home：权限例外按真的 home 算，这里也要用真的。
        return WidgetLibrary(directory: URL(fileURLWithPath: Self.realHome, isDirectory: true)
            .appendingPathComponent(String(relative.drop(while: { $0 == "/" })), isDirectory: true))
    }

    /// 真的 home（passwd 里的那个），不受沙盒容器改写影响。
    static var realHome: String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }

    /// 应用侧的共享目录：跟着**这个应用实际用的数据目录**走（`ERRAND_DATA_DIR` 指到临时目录时，
    /// 副本也留在那个临时目录里，不往用户真的目录写）。`ERRAND_WIDGET_DIR` 仍然优先。
    /// 默认情况下它和扩展侧 `shared()` 算出来的是同一个地方。
    public static func forApp(dataDirectory: URL,
                              environment: [String: String] = ProcessInfo.processInfo.environment) -> WidgetLibrary {
        if let custom = environment["ERRAND_WIDGET_DIR"], !custom.isEmpty {
            return WidgetLibrary(directory: URL(fileURLWithPath: custom, isDirectory: true))
        }
        return WidgetLibrary(directory: dataDirectory.appendingPathComponent("Widgets", isDirectory: true))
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
