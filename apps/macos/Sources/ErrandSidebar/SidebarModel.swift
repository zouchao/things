// 侧边栏的纯 Swift 模型：七个系统视图 + 领域/项目树、计数、领域折叠（持久化）、拖放目标。

import ErrandList
import ErrandStore
import Foundation

/// 领域折叠状态，存在 UserDefaults（T02："折叠状态持久化"）。
/// design.md §3 的 areas.collapsed 列是将来的归宿；核心提供后改成命令，这里只做本机偏好。
public struct SidebarCollapseState {
    private let defaults: UserDefaults
    private static let key = "errand.sidebar.collapsedAreas"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func isCollapsed(_ area: String) -> Bool {
        collapsed.contains(area)
    }

    public func set(_ area: String, collapsed value: Bool) {
        var set = collapsed
        if value { set.insert(area) } else { set.remove(area) }
        defaults.set(set.sorted(), forKey: Self.key)
    }

    private var collapsed: Set<String> {
        Set(defaults.stringArray(forKey: Self.key) ?? [])
    }
}

public struct SidebarModel {
    public struct Item: Equatable, Sendable {
        public let view: ViewID
        public let title: String
        /// 侧边栏只给收件箱和今天显示数字（ui-design.md §3 草图）；其余为 nil。
        public let count: Int?
        public let depth: Int
        /// 项目进度（已完成 / 总数，不含已取消），用于进度环。
        public let progress: Double?
        public let isCollapsed: Bool
        /// 彩色列表图标（I1）；项目行画进度饼图，不用它。
        public let icon: ListIcon
        /// 今天：截止日期是今天或已过期的数，红色小块（H2，Things）；其余为 nil。
        public var dueCount: Int? = nil
        /// 项目的截止日（L3，sidebar-deadlines-mac.png），右边的「今天」「还剩 4 天」「5/16」；没有截止日为 nil。
        public var deadline: RowFormat.Deadline? = nil
        /// 项目已完成、还没入日志（L2）：灰色的勾代替进度饼。
        public var isClosed = false
    }

    /// 表格里的一行：一项，或组与组之间的空行（H2，Things 的分组间距）。
    public struct Row: Equatable, Sendable {
        public enum Shape: Equatable, Sendable {
            case item(ViewID)
            case gap
        }

        public let item: Item?
        public var shape: Shape { item.map { .item($0.view) } ?? .gap }

        static let gap = Row(item: nil)
    }

    /// 可以选中的项，按显示顺序（没有空行）。
    public private(set) var items: [Item] = []
    /// 显示用的行：分组之间插入空行。
    public private(set) var rows: [Row] = []
    private var snapshot: SidebarSnapshot
    private let collapse: SidebarCollapseState
    /// 项目截止日「还剩 N 天」从哪天算（L3）。
    private var today: LocalDay

    public init(snapshot: SidebarSnapshot, collapse: SidebarCollapseState, today: LocalDay = .today()) {
        self.snapshot = snapshot
        self.collapse = collapse
        self.today = today
        rebuild()
    }

    /// 侧边栏里正在起名的新列表（N4）：名字提交前只是一行，不在库里。
    public enum Draft: Equatable, Sendable {
        /// 新项目，放在这个领域（nil 是不属于领域的项目）的最后。
        case project(area: String?)
        /// 新领域，放在最后。
        case area
    }

    /// 起名那一行的占位视图（不是真实的 ID）。
    public static let draftProject = ViewID.project("new:project")
    public static let draftArea = ViewID.area("new:area")

    public var draft: Draft? {
        didSet { if draft != oldValue { rebuild() } }
    }

    public mutating func update(_ snapshot: SidebarSnapshot, today: LocalDay? = nil) {
        self.snapshot = snapshot
        if let today { self.today = today }
        rebuild()
    }

    /// 点折叠箭头时按着的键（K4，Things 的快捷键表「Expand/Collapse all areas ⌘ + click」
    /// 「Expand single area and collapse all others ⌥⌘ + click」）。
    public enum ToggleScope: Sendable {
        /// 只翻转这一个领域（普通点击、← / →）。
        case one
        /// ⌘ + 点击：全部领域跟着这个领域一起翻转。
        case all
        /// ⌥⌘ + 点击：只展开这一个，别的都折叠。
        case only
    }

    public mutating func toggle(area: String, modifiers scope: ToggleScope = .one) {
        let areas = snapshot.areas.map(\.id)
        switch scope {
        case .one:
            collapse.set(area, collapsed: !collapse.isCollapsed(area))
        case .all:
            let collapsed = !collapse.isCollapsed(area)
            for a in areas { collapse.set(a, collapsed: collapsed) }
        case .only:
            for a in areas { collapse.set(a, collapsed: a != area) }
        }
        rebuild()
    }

    public static var systemTitles: [ViewID: String] {
        Dictionary(uniqueKeysWithValues: ViewID.system.map { ($0, L10n["view.\($0.description)"]) })
    }

    /// ⌘1…⌘7（ui-design.md §7）。
    public static func view(forShortcut key: String) -> ViewID? {
        guard let n = Int(key), (1...ViewID.system.count).contains(n) else { return nil }
        return ViewID.system[n - 1]
    }

    /// 拖到侧边栏某一项时的移动目标；不能放的项返回 nil。
    public func destination(for view: ViewID) -> MoveDestination? {
        MoveDestination(view)
    }

    /// 把任务拖到侧边栏某一项上（T08）。返回是否接受。
    @MainActor
    public func drop(_ ids: [TaskID], on view: ViewID, store: TaskStore) throws -> Bool {
        guard !ids.isEmpty, let destination = destination(for: view) else { return false }
        try store.move(ids, to: destination)
        return true
    }

    /// Things 的分组（sidebar-project-mac.png）：[收件箱] · [今天、计划、随时、某天] · [日志、垃圾箱] ·
    /// 不属于领域的项目 · 每个领域和它的项目各一组。组之间空一行，组里紧挨着。
    private mutating func rebuild() {
        func system(_ view: ViewID) -> Item {
            let count = view == .inbox || view == .today ? snapshot.counts[view] ?? 0 : nil
            var item = Item(view: view, title: Self.systemTitles[view]!, count: count, depth: 0, progress: nil,
                            isCollapsed: false, icon: ListIcon(view)!)
            if view == .today { item.dueCount = snapshot.todayDue }
            return item
        }
        func project(_ p: ProjectSummary, depth: Int) -> Item {
            var item = Item(view: .project(p.id), title: p.title, count: nil, depth: depth,
                            progress: ProjectProgress(open: p.openCount, done: p.doneCount).fraction, isCollapsed: false,
                            icon: .project)
            item.deadline = p.deadline.map { RowFormat.sidebarDeadline($0, today: today) }
            item.isClosed = p.isClosed
            return item
        }
        func draftProject(depth: Int) -> Item {
            Item(view: Self.draftProject, title: "", count: nil, depth: depth, progress: 0, isCollapsed: false, icon: .project)
        }
        var loose = snapshot.projects.filter { $0.areaID == nil }.map { project($0, depth: 0) }
        if draft == .project(area: nil) { loose.append(draftProject(depth: 0)) }
        var groups: [[Item]] = [
            [system(.inbox)],
            [system(.today), system(.upcoming), system(.anytime), system(.someday)],
            [system(.logbook), system(.trash)],
            loose,
        ]
        for area in snapshot.areas {
            // 在折叠的领域里新建项目：展开它，新的一行才看得见。
            let collapsed = collapse.isCollapsed(area.id) && draft != .project(area: area.id)
            var group = [Item(view: .area(area.id), title: area.title, count: nil, depth: 0, progress: nil,
                              isCollapsed: collapsed, icon: .area)]
            if !collapsed {
                group += snapshot.projects.filter { $0.areaID == area.id }.map { project($0, depth: 1) }
                if draft == .project(area: area.id) { group.append(draftProject(depth: 1)) }
            }
            groups.append(group)
        }
        if draft == .area {
            groups.append([Item(view: Self.draftArea, title: "", count: nil, depth: 0, progress: nil, isCollapsed: false,
                                icon: .area)])
        }
        groups = groups.filter { !$0.isEmpty }
        items = groups.flatMap { $0 }
        rows = groups.enumerated().flatMap { i, group in
            (i == 0 ? [] : [Row.gap]) + group.map { Row(item: $0) }
        }
    }
}

/// 移动弹窗（ui-design.md §5.15）：输入过滤，↑↓ 选择，Return 确认。
public struct QuickMoveModel: Sendable {
    public struct Target: Equatable, Sendable {
        public let destination: MoveDestination
        public let title: String
        public let depth: Int

        public init(destination: MoveDestination, title: String, depth: Int) {
            self.destination = destination
            self.title = title
            self.depth = depth
        }
    }

    public let targets: [Target]
    /// 要移动的任务数，用于标题「移动 2 项到…」。
    public let count: Int
    public private(set) var query = ""
    public private(set) var visible: [Target]
    public private(set) var highlightedIndex: Int?

    public init(targets: [Target], count: Int) {
        self.targets = targets
        self.count = count
        visible = targets
        highlightedIndex = targets.isEmpty ? nil : 0
    }

    /// 顺序与侧边栏一致：收件箱 → 无领域的项目 → 领域及其项目（缩进）。
    public init(snapshot: SidebarSnapshot, count: Int) {
        var targets = [Target(destination: .inbox, title: L10n["view.inbox"], depth: 0)]
        targets += snapshot.projects.filter { $0.areaID == nil }
            .map { Target(destination: .project($0.id), title: $0.title, depth: 0) }
        for area in snapshot.areas {
            targets.append(Target(destination: .area(area.id), title: area.title, depth: 0))
            targets += snapshot.projects.filter { $0.areaID == area.id }
                .map { Target(destination: .project($0.id), title: $0.title, depth: 1) }
        }
        self.init(targets: targets, count: count)
    }

    public var heading: String { count > 1 ? L10n.format("move.heading_many", count) : L10n["command.todo.move"] }

    public var highlighted: Target? { highlightedIndex.map { visible[$0] } }

    /// 输入变化。输入法组字期间不过滤（§5.11），组字结束再按最终文字过滤。
    public mutating func setQuery(_ text: String, composing: Bool) {
        guard !composing else { return }
        query = text
        let needle = text.trimmingCharacters(in: .whitespaces)
        visible = needle.isEmpty ? targets : targets.filter {
            $0.title.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
        }
        highlightedIndex = visible.isEmpty ? nil : 0
    }

    public mutating func moveHighlight(by delta: Int) {
        guard !visible.isEmpty else { return }
        highlightedIndex = min(max((highlightedIndex ?? 0) + delta, 0), visible.count - 1)
    }

    public mutating func highlight(_ index: Int) {
        guard visible.indices.contains(index) else { return }
        highlightedIndex = index
    }

    /// Return：组字期间不响应。
    public func confirm(composing: Bool) -> MoveDestination? {
        composing ? nil : highlighted?.destination
    }
}
