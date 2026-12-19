// 快速查找的状态（ui-design.md §5.13）。纯 Swift：查询、分组、选择和请求序号都在这里，
// 控制器只负责发起异步搜索、把结果交回来。
//
// 数据来源：
// - 列表（系统视图）与快速跳转：平台层静态表，中英文名都参与匹配。
// - 项目、任务：核心 `Core::search(query, QuickFind)`，经 `TaskSearching` 注入。
// - 领域、分组标题、标签：核心还没建模（B1/B2），先由 `QuickFindSources` 提供，默认为空。

import DaybookCommands
import Foundation

public enum QuickJump: String, Sendable, CaseIterable {
    case tomorrow, deadlines, repeating, allProjects = "all_projects", loggedProjects = "logged_projects", settings

    public var resourceKey: String { "jump.\(rawValue)" }
}

public enum QuickFindDestination: Hashable, Sendable {
    case list(ListKind)
    case quickJump(QuickJump)
    case area(String)
    case project(String)
    case heading(String, project: String)
    case tag(String)
    case todo(String)
    /// 扩大到备注、清单和日志，不含垃圾箱（`SearchScope::Full`）。
    case continueSearch(String)
}

/// 核心搜索结果的平台层形状，与 `SearchHit` 一一对应。
public struct TaskHit: Equatable, Sendable {
    public enum Kind: String, Sendable { case todo, project }

    public let id: String
    public let kind: Kind
    public let title: String
    public let isOpen: Bool
    public let inTitle: Bool

    public init(id: String, kind: Kind, title: String, isOpen: Bool, inTitle: Bool) {
        self.id = id
        self.kind = kind
        self.title = title
        self.isOpen = isOpen
        self.inTitle = inTitle
    }
}

/// 核心还没提供的数据：领域、分组标题、标签。B1/B2 交付后换成核心查询。
public protocol QuickFindSources: Sendable {
    func areas(matching needle: String) -> [QuickFindSourceItem]
    func headings(matching needle: String) -> [QuickFindSourceItem]
    func tags(matching needle: String) -> [QuickFindSourceItem]
}

public struct QuickFindSourceItem: Equatable, Sendable {
    public let id: String
    public let title: String
    /// 分组标题所在的项目。
    public let projectID: String?

    public init(id: String, title: String, projectID: String? = nil) {
        self.id = id
        self.title = title
        self.projectID = projectID
    }
}

/// 占位实现：固定的数组，按标题子串匹配。默认全空。
public struct StaticQuickFindSources: QuickFindSources {
    public var areaItems: [QuickFindSourceItem]
    public var headingItems: [QuickFindSourceItem]
    public var tagItems: [QuickFindSourceItem]

    public init(areas: [QuickFindSourceItem] = [], headings: [QuickFindSourceItem] = [], tags: [QuickFindSourceItem] = []) {
        areaItems = areas
        headingItems = headings
        tagItems = tags
    }

    public func areas(matching needle: String) -> [QuickFindSourceItem] { areaItems.filter { matches($0.title, needle) } }
    public func headings(matching needle: String) -> [QuickFindSourceItem] { headingItems.filter { matches($0.title, needle) } }
    public func tags(matching needle: String) -> [QuickFindSourceItem] { tagItems.filter { matches($0.title, needle) } }
}

/// 列表名匹配用的折叠：全角→半角、大小写、重音。任务搜索的规范化在核心（design.md §4.7）。
func fold(_ text: String) -> String {
    text.applyingTransform(.fullwidthToHalfwidth, reverse: false)?
        .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        ?? text.lowercased()
}

func matches(_ title: String, _ needle: String) -> Bool {
    fold(title).contains(needle)
}

public struct QuickFindModel: Sendable {
    public enum SectionKind: Sendable {
        case lists, quickJump, headings, tags, todos, continueSearch

        var titleKey: String {
            switch self {
            case .lists: "quickfind.section.lists"
            case .quickJump: "quickfind.section.quick_jump"
            case .headings: "quickfind.section.headings"
            case .tags: "quickfind.section.tags"
            case .todos: "quickfind.section.todos"
            case .continueSearch: "quickfind.continue"
            }
        }
    }

    public struct Item: Equatable, Sendable {
        public let destination: QuickFindDestination
        public let title: String
        /// 键位提示（列表的 ⌘1…⌘7），来自与菜单相同的键位表。
        public let shortcut: String?
    }

    public struct Section: Equatable, Sendable {
        public let kind: SectionKind
        public let title: String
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
    let sources: QuickFindSources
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
    /// 用户用 ↑↓ 选过的项：结果刷新后仍选中它；查询文字变了就清掉，回到第一项。
    private var picked: QuickFindDestination?

    public init(localizer: Localizer, sources: QuickFindSources = StaticQuickFindSources(),
                keymap: MacKeymap = .standard, catalog: CommandCatalog = .shared) {
        self.localizer = localizer
        self.sources = sources
        self.keymap = keymap
        self.catalog = catalog
        matchLocalizers = [localizer, Localizer(languages: ["en"]), Localizer(languages: ["zh-Hans"])]
        rebuild()
    }

    public var items: [Item] { sections.flatMap(\.items) }
    public var selected: Item? { items.indices.contains(selectedIndex) ? items[selectedIndex] : nil }

    /// 查找框文字变化。组字期间不刷新结果、不发请求（§5.11）；返回需要发给核心的搜索。
    public mutating func setQuery(_ text: String, composing: Bool) -> Request? {
        guard !composing else { return nil }
        if text != query { picked = nil }
        query = text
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
            if !items.isEmpty { result.append(Section(kind: kind, title: localizer[kind.titleKey], items: items)) }
        }

        let lists = Self.systemLists.map { kind, commandID in
            Item(destination: .list(kind), title: localizer["command.\(commandID)"],
                 shortcut: keymap.binding(for: commandID)?.chords.first?.display)
        }
        let jumps = QuickJump.allCases.map { Item(destination: .quickJump($0), title: localizer[$0.resourceKey], shortcut: nil) }

        if needle.isEmpty {
            add(.lists, lists)
            add(.quickJump, jumps)
        } else {
            let localizers = matchLocalizers
            let nameMatches = { (key: String) in localizers.contains { matches($0[key], needle) } }
            var listItems = zip(lists, Self.systemLists).filter { nameMatches("command.\($1.1)") }.map(\.0)
            listItems += jumps.filter { item in
                guard case .quickJump(let jump) = item.destination else { return false }
                return nameMatches(jump.resourceKey)
            }
            listItems += sources.areas(matching: needle).map { Item(destination: .area($0.id), title: $0.title, shortcut: nil) }
            listItems += hits.filter { $0.kind == .project }
                .map { Item(destination: .project($0.id), title: $0.title, shortcut: nil) }
            add(.lists, listItems)
            add(.headings, sources.headings(matching: needle).map {
                Item(destination: .heading($0.id, project: $0.projectID ?? ""), title: $0.title, shortcut: nil)
            })
            add(.tags, sources.tags(matching: needle).map { Item(destination: .tag($0.id), title: $0.title, shortcut: nil) })
            add(.todos, hits.filter { $0.kind == .todo }.prefix(Self.maxTodos)
                .map { Item(destination: .todo($0.id), title: $0.title, shortcut: nil) })
            add(.continueSearch, [Item(destination: .continueSearch(query), title: localizer["quickfind.continue"], shortcut: nil)])
        }
        sections = result
        let all = result.flatMap(\.items)
        selectedIndex = picked.flatMap { d in all.firstIndex { $0.destination == d } } ?? 0
    }
}
