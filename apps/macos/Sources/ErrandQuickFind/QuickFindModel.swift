// 快速查找的状态（ui-design.md §5.13）。纯 Swift：查询、分组、选择和请求序号都在这里，
// 控制器只负责发起异步搜索、把结果交回来。
//
// 数据来源：
// - 列表（系统视图）与快速跳转：平台层静态表，中英文名都参与匹配。
// - 领域、项目、分组标题、标签、任务：核心 `Core::search(query, QuickFind)`，经 `TaskSearching` 注入，
//   按 `kind` 分组（C3 换掉了 B4 的 StaticQuickFindSources 占位）。

import ErrandCommands
import Foundation

public enum QuickJump: String, Sendable, CaseIterable {
    case tomorrow, deadlines, repeating, allProjects = "all_projects", loggedProjects = "logged_projects", notes
    /// Jira／Teams／日历（N65，用户拍板）：外部源不在侧边栏放图标，搜索里各有单独一页。
    /// **只在启用时显示**（N73，用户拍板：集成关掉就不再展示它的页面），见 setHiddenJumps。设置仍是最后一项。
    case jira, teams, calendar
    case settings

    public var resourceKey: String { "jump.\(rawValue)" }

    /// 名字以外也能找到它的说法（N17：用户「搜索的时候 ddl 也能搜出来」）。和名字一样折叠后按包含匹配；
    /// 中英文名已经由各语言的资源参与匹配，这里只放两种名字都不含的。
    public var aliases: [String] {
        switch self {
        case .deadlines: ["ddl"]
        case .jira: ["工单", "issue"]
        case .teams: ["会议", "meeting"]
        case .calendar: ["事件", "event"]
        default: []
        }
    }
}

public enum QuickFindDestination: Hashable, Sendable {
    case list(ListKind)
    case quickJump(QuickJump)
    /// 某一天的页（N34），`YYYY-MM-DD`。
    case day(String)
    case area(String)
    case project(String)
    case heading(String, project: String)
    case tag(String)
    case todo(String)
    /// 扩大到备注、清单和日志，不含垃圾箱（`SearchScope::Full`）。
    case continueSearch(String)
}

/// 输入的字是一个日期（N34，Errand 自己的）：今天、明天是它们自己的列表，再往后是那一天的页（`title` 是它的标题）。
public enum TypedDay: Equatable, Sendable {
    case today, tomorrow
    case page(String, title: String)
}

/// 核心搜索结果的平台层形状，与 `SearchHit` 一一对应。
public struct TaskHit: Equatable, Sendable {
    public enum Kind: String, Sendable { case area, project, heading, tag, todo, note }

    public let id: String
    public let kind: Kind
    public let title: String
    public let isOpen: Bool
    public let inTitle: Bool
    /// 分组标题所在的项目（跳转用）。
    public let projectID: String?
    /// 所在的项目或领域的名字：任务、分组标题下面灰色的一行（N38，Things 一样）。
    public let container: String?

    public init(id: String, kind: Kind, title: String, isOpen: Bool, inTitle: Bool, projectID: String? = nil, container: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.isOpen = isOpen
        self.inTitle = inTitle
        self.projectID = projectID
        self.container = container
    }
}

/// 列表名匹配用的折叠：全角→半角、大小写、重音（N65 起和外部页的页内筛选共用 `TextMatch`）。
/// 任务搜索的规范化在核心（design.md §4.7）。
func fold(_ text: String) -> String { TextMatch.fold(text) }

func matches(_ title: String, _ needle: String) -> Bool { TextMatch.matches(title, needle) }

public struct QuickFindModel: Sendable {
    public enum SectionKind: Sendable {
        case lists, quickJump, headings, tags, todos, continueSearch
    }

    public struct Item: Equatable, Sendable {
        public let destination: QuickFindDestination
        public let title: String
        /// 键位提示（列表的 ⌘1…⌘7），来自与菜单相同的键位表。
        public let shortcut: String?
        /// 标题下面灰色的一行：所在的项目或领域。
        public var detail: String?
        /// `.todo` 里的笔记：图标不是复选框。
        public var isNote = false
    }

    public struct Section: Equatable, Sendable {
        public let kind: SectionKind
        public let items: [Item]
    }

    /// 一次对核心的搜索。`sequence` 单调递增，只接受最新一次的结果。
    public struct Request: Equatable, Sendable {
        public let sequence: UInt64
        public let query: String
    }

    public static let maxTodos = 8
    static let systemLists: [(ListKind, String)] = [
        (.inbox, "nav.inbox"), (.today, "nav.today"), (.upcoming, "nav.upcoming"), (.anytime, "nav.anytime"),
        (.someday, "nav.someday"), (.logbook, "nav.logbook"), (.trash, "nav.trash"),
    ]

    public let localizer: Localizer
    let keymap: MacKeymap
    let catalog: CommandCatalog
    /// 名称匹配同时用这几种语言，所以中文界面输入 "Tomo" 也能找到明天（§5.13）。
    let matchLocalizers: [Localizer]

    public private(set) var query = ""
    public private(set) var sections: [Section] = []
    public private(set) var selectedIndex = 0
    /// 已发出、还没收到结果的最新请求。
    public private(set) var pendingSearch: Request?
    private var sequence: UInt64 = 0
    private var hits: [TaskHit] = []
    private var day: TypedDay?
    private var hiddenJumps: Set<QuickJump> = []
    /// 用户用 ↑↓ 选过的项：结果刷新后仍选中它；查询文字变了就清掉，回到第一项。
    private var picked: QuickFindDestination?

    public init(localizer: Localizer, keymap: MacKeymap = .standard, catalog: CommandCatalog = .shared) {
        self.localizer = localizer
        self.keymap = keymap
        self.catalog = catalog
        matchLocalizers = [localizer, Localizer(languages: ["en"]), Localizer(languages: ["zh-Hans"])]
        rebuild()
    }

    /// 现在不该出现的快速跳转（N73：关掉的集成）。启用态由控制器问外面，这个模块不认识任何服务。
    public mutating func setHiddenJumps(_ hidden: Set<QuickJump>) {
        guard hidden != hiddenJumps else { return }
        hiddenJumps = hidden
        rebuild()
    }

    public var items: [Item] { sections.flatMap(\.items) }
    public var selected: Item? { items.indices.contains(selectedIndex) ? items[selectedIndex] : nil }

    /// 查找框文字变化。组字期间不刷新结果、不发请求（§5.11）；返回需要发给核心的搜索。
    /// `day`：这些字是一个日期时，它的页。
    public mutating func setQuery(_ text: String, composing: Bool, day: TypedDay? = nil) -> Request? {
        guard !composing else { return nil }
        if text != query { picked = nil }
        query = text
        self.day = day
        hits = []
        sequence += 1
        if text.trimmingCharacters(in: .whitespaces).isEmpty {
            pendingSearch = nil
        } else {
            pendingSearch = Request(sequence: sequence, query: text)
        }
        rebuild()
        return pendingSearch
    }

    /// 核心返回结果。不是最新请求的结果直接丢弃：旧查询晚到不能覆盖新查询（UX21）。
    public mutating func receive(_ hits: [TaskHit], for request: Request) {
        guard request == pendingSearch else { return }
        pendingSearch = nil
        self.hits = hits
        rebuild()
    }

    /// 搜索失败：保留本地分组和「继续搜索」。
    public mutating func searchFailed(for request: Request) {
        receive([], for: request)
    }

    public mutating func moveSelection(by delta: Int) {
        guard !items.isEmpty else { return }
        selectedIndex = min(max(selectedIndex + delta, 0), items.count - 1)
        picked = items[selectedIndex].destination
    }

    public func confirm() -> QuickFindDestination? { selected?.destination }

    /// Return：组字期间用于选字，不跳转。
    public func confirmIfNotComposing(composing: Bool) -> QuickFindDestination? {
        composing ? nil : confirm()
    }

    // MARK: -

    private mutating func rebuild() {
        let needle = fold(query.trimmingCharacters(in: .whitespaces))
        var result: [Section] = []
        func add(_ kind: SectionKind, _ items: [Item]) {
            if !items.isEmpty { result.append(Section(kind: kind, items: items)) }
        }

        let lists = Self.systemLists.map { kind, commandID in
            Item(destination: .list(kind), title: localizer["command.\(commandID)"],
                 shortcut: keymap.binding(for: commandID)?.chords.first?.display)
        }
        func jumpItem(_ jump: QuickJump) -> Item {
            Item(destination: .quickJump(jump), title: localizer[jump.resourceKey], shortcut: nil)
        }
        let jumps = QuickJump.allCases.filter { !hiddenJumps.contains($0) }.map(jumpItem)

        if needle.isEmpty {
            add(.lists, lists)
            add(.quickJump, jumps)
        } else {
            let localizers = matchLocalizers
            let nameMatches = { (key: String) in localizers.contains { matches($0[key], needle) } }
            var listItems = zip(lists, Self.systemLists).filter { nameMatches("command.\($1.1)") }.map(\.0)
            listItems += jumps.filter { item in
                guard case .quickJump(let jump) = item.destination else { return false }
                return nameMatches(jump.resourceKey) || jump.aliases.contains { matches($0, needle) }
            }
            if let day {
                // 日期排在最前面，回车就去；今天、明天是那两个列表自己的行，名字也匹配时不重复。
                let item = switch day {
                case .today: lists[1]
                case .tomorrow: jumpItem(.tomorrow)
                case .page(let key, let title): Item(destination: .day(key), title: String(format: localizer["quickfind.go_to_day"], title), shortcut: nil)
                }
                listItems = [item] + listItems.filter { $0 != item }
            }
            listItems += hits.filter { $0.kind == .area }.map { Item(destination: .area($0.id), title: $0.title, shortcut: nil) }
            listItems += hits.filter { $0.kind == .project }
                .map { Item(destination: .project($0.id), title: $0.title, shortcut: nil) }
            add(.lists, listItems)
            add(.headings, hits.filter { $0.kind == .heading }.map {
                Item(destination: .heading($0.id, project: $0.projectID ?? ""), title: $0.title, shortcut: nil, detail: $0.container)
            })
            add(.tags, hits.filter { $0.kind == .tag }.map { Item(destination: .tag($0.id), title: $0.title, shortcut: nil) })
            add(.todos, hits.filter { $0.kind == .todo || $0.kind == .note }.prefix(Self.maxTodos)
                .map { Item(destination: .todo($0.id), title: $0.title, shortcut: nil, detail: $0.container, isNote: $0.kind == .note) })
            add(.continueSearch, [Item(destination: .continueSearch(query), title: localizer["quickfind.continue"], shortcut: nil)])
        }
        sections = result
        let all = result.flatMap(\.items)
        selectedIndex = picked.flatMap { d in all.firstIndex { $0.destination == d } } ?? 0
    }
}
