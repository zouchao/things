// 界面和数据源之间传递的值类型。它们对应核心将来导出的 DTO（design.md §2 第 5 点），
// 字段名尽量和 design.md §3 的列一致，B2 接上真实核心时只做类型转换。

import Foundation

public typealias TaskID = String

/// 本地日历日（design.md §3：日期按本地日存储，不带时区）。
public struct LocalDay: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// 解析 `YYYY-MM-DD`。
    public init?(_ text: String) {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    /// 用公历和 UTC 做日期运算，只算日历日，不受夏令时影响。
    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private var date: Date {
        Self.calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private init(_ date: Date) {
        let c = Self.calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: c.year!, month: c.month!, day: c.day!)
    }

    public func adding(days: Int) -> LocalDay {
        LocalDay(Self.calendar.date(byAdding: .day, value: days, to: date)!)
    }

    /// 从这天到 `other` 有几天（`other` 在前时为负）。
    public func days(until other: LocalDay) -> Int {
        Self.calendar.dateComponents([.day], from: date, to: other.date).day ?? 0
    }

    public func adding(months: Int) -> LocalDay {
        LocalDay(Self.calendar.date(byAdding: .month, value: months, to: date)!)
    }

    public var firstOfMonth: LocalDay { LocalDay(year: year, month: month, day: 1) }

    /// 1 = 周日 … 7 = 周六（与 Calendar 一致）。
    public var weekday: Int { Self.calendar.component(.weekday, from: date) }

    public static func < (a: LocalDay, b: LocalDay) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }

    public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    /// 用户所在时区的今天。
    public static func today(in timeZone: TimeZone = .current, now: Date = Date()) -> LocalDay {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        let parts = c.dateComponents([.year, .month, .day], from: now)
        return LocalDay(year: parts.year!, month: parts.month!, day: parts.day!)
    }
}

/// When（计划日期），对应 `start_bucket` + `start_date` + `evening`。
public enum When: Hashable, Sendable {
    case inbox
    case anytime
    case someday
    case on(LocalDay, evening: Bool)
}

/// 任务的归属容器。任务只能直接属于一个项目或一个领域，或都不属于。
public enum Container: Hashable, Sendable {
    case none
    case project(String)
    case area(String)
}

public enum TaskStatus: String, Hashable, Sendable {
    case open, completed, canceled
}

/// 列表。系统视图七个，加上某个项目或领域。
public enum ViewID: Hashable, Sendable, CustomStringConvertible {
    case inbox, today, upcoming, anytime, someday, logbook, trash
    case project(String)
    case area(String)
    case heading(String)
    /// 全应用范围的标签过滤视图（快速查找的标签结果，ui-design.md §5.13），只读。
    case tag(String)
    /// 「重复」列表（Quick Find 的 repeating，I4）：全部重复模板，按领域、项目分组，暂停的在最后。只读。
    case repeating
    /// 「有截止日期」（Quick Find 的 Deadlines，N17）：带截止日的任务和项目，按截止日分组；有标签筛选。只读。
    case deadlines
    /// 「所有项目」（Quick Find 的 All Projects，K3）：项目按领域分组，以后的、已归档的折在后面。只读。
    case allProjects
    /// 「已归档项目」（Quick Find 的 Logged Projects，K3）：只有已关闭的项目。只读。
    case loggedProjects
    /// 「明天」（N34，Things 的 Tomorrow）：计划里明天那一组，单独一页；能新建、能排序。过了零点就是新的一天。
    case tomorrow
    /// 某一天的页（N34，Errand 自己的）：和「明天」一样，只是固定在这一天。今天和明天用它们自己的列表。
    case day(LocalDay)
    /// 「笔记」（N34，Errand 自己的）：全部没收起来的笔记，按领域、项目分组。只读。
    case notes
    /// 特殊列表（N44，Things 的 Show Items 传多项）：成员就是这几项，按给定顺序。只读，重启不恢复。
    case items([String])
    /// 「Jira」（N51）：只读的外部工单列表。**核心不服务它**——行由应用层的 JiraPresentation 给
    /// （loadPage 对 .jira 短路），标题走 RowFormat.listTitle 的回退。只读：不能新建、不能排序。
    /// N65 起不在侧边栏里，入口是快速查找的 jira。
    case jira
    /// 「Teams」（N65）：只读的会议列表，窗口内的 Teams 会议按天分组。和 .jira 一样核心不服务它
    /// （loadPage 短路、行由 TeamsPresentation 给、标题走 RowFormat.listTitle 的回退）。
    case teams
    /// 「日历」（N65）：只读的 Apple 日历事件列表，同一个窗口按天分组。形状照 .teams。
    case calendar

    public static let system: [ViewID] = [.inbox, .today, .upcoming, .anytime, .someday, .logbook, .trash]

    /// 与核心 `View::parse` 对应的字符串，例如 `today`、`project:<id>`。
    public var description: String {
        switch self {
        case .inbox: "inbox"
        case .today: "today"
        case .upcoming: "upcoming"
        case .anytime: "anytime"
        case .someday: "someday"
        case .logbook: "logbook"
        case .trash: "trash"
        case .project(let id): "project:\(id)"
        case .area(let id): "area:\(id)"
        case .heading(let id): "heading:\(id)"
        case .tag(let id): "tag:\(id)"
        case .repeating: "repeating"
        case .deadlines: "deadlines"
        case .allProjects: "all_projects"
        case .loggedProjects: "logged_projects"
        case .tomorrow: "tomorrow"
        case .day(let day): "day:\(day)"
        case .notes: "notes"
        case .items(let ids): "items:\(ids.joined(separator: ","))"
        case .jira: "jira"
        case .teams: "teams"
        case .calendar: "calendar"
        }
    }

    /// 解析 `description` 的格式；不认识的返回 nil。
    public init?(key: String) {
        if let system = Self.system.first(where: { $0.description == key }) {
            self = system
            return
        }
        if let list = [ViewID.repeating, .deadlines, .allProjects, .loggedProjects, .tomorrow, .notes, .jira, .teams, .calendar].first(where: { $0.description == key }) {
            self = list
            return
        }
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        switch parts[0] {
        case "project": self = .project(parts[1])
        case "area": self = .area(parts[1])
        case "heading": self = .heading(parts[1])
        case "tag": self = .tag(parts[1])
        case "items":
            let ids = parts[1].split(separator: ",").map(String.init).filter { !$0.isEmpty }
            guard !ids.isEmpty else { return nil }
            self = .items(ids)
        case "day":
            guard let day = LocalDay(parts[1]) else { return nil }
            self = .day(day)
        default: return nil
        }
    }

    /// 只读列表：不能新建、不能手动排序（日志、垃圾箱按时间排；计划按日期排）。
    public var allowsManualOrder: Bool {
        switch self {
        case .upcoming, .logbook, .trash, .tag, .repeating, .deadlines, .allProjects, .loggedProjects, .notes, .items, .jira, .teams, .calendar: false
        default: true
        }
    }

    public var allowsCreate: Bool {
        switch self {
        case .logbook, .trash, .tag, .repeating, .deadlines, .allProjects, .loggedProjects, .notes, .items, .jira, .teams, .calendar: false
        default: true
        }
    }

    /// 只列一天的页（明天、某一天）是哪一天：新建、拖进来的项都放在这一天。
    public func day(today: LocalDay) -> LocalDay? {
        switch self {
        case .tomorrow: today.adding(days: 1)
        case .day(let day): day
        default: nil
        }
    }

    /// 外部数据页（N51 的 Jira、N65 的 Teams／日历）：核心不服务这个键，行由应用层的 presentation 给
    /// （`loadPage` 短路），标题走 `RowFormat.listTitle` 的回退。只读，入口在快速查找里，不在侧边栏。
    public var isExternalPage: Bool {
        switch self {
        case .jira, .teams, .calendar: true
        default: false
        }
    }

    /// 项目和领域里才有「隐藏以后的项」（ui-design.md §5.18）。
    public var hasLaterItems: Bool {
        switch self {
        case .project, .area: true
        default: false
        }
    }
}

/// 项目的进度：未完成 / 已完成的任务，不含已取消的（侧边栏和项目行同一个口径）。
public struct ProjectProgress: Hashable, Sendable {
    public var open: Int
    public var done: Int

    public init(open: Int, done: Int) {
        self.open = open
        self.done = done
    }

    /// 饼图填满的比例；没有任务时是 0。
    public var fraction: Double {
        open + done == 0 ? 0 : Double(done) / Double(open + done)
    }
}

/// 一行任务。核心算好视图成员和分组，界面只负责显示。
public struct TaskRow: Hashable, Sendable {
    public let id: TaskID
    public var title: String
    public var notes: String
    public var status: TaskStatus
    public var when: When
    public var deadline: LocalDay?
    public var container: Container
    /// 所属项目或领域的名字；聚合视图（今天、随时等）显示在行尾。
    public var containerTitle: String?
    /// 是否属于今天（视图决策表）。非今天视图据此显示黄星。
    public var isInToday: Bool
    /// 今晚组只在计划日当晚成立（核心算好，界面不再自己推导）。
    public var isEveningToday: Bool
    /// 乐观并发的对象版本（design.md §2.1），写命令可以带上它。
    public var version: Int64
    /// 项目本身也会作为一行出现在随时、某天、垃圾箱等列表里。
    public var isProject: Bool
    /// 列表里的笔记（N31）：没有复选框、截止日期、提醒、重复和清单，也不算任务。
    public var isNote = false
    /// 重复：模板、副本或计划视图里的预测行（C1）；普通项为 nil。
    public var repeatBadge: RepeatBadge? = nil
    /// 标签，按标签窗口的顺序（T16）。
    public var tagIDs: [String]
    /// 从所在领域、项目继承的标签（K4），不含 `tagIDs` 里已有的。快捷指令的 All Matching Tags 要它（N43）。
    public var inheritedTagIDs: [String] = []
    /// 清单进度，任务行显示「2/5」（T15）；没有清单时为 nil。
    public var checklist: ChecklistProgress?
    /// 所属分组标题（项目里）。
    public var headingID: String?
    /// 提醒时刻 `HH:MM`（T17）；挂在 When 日期上，没有日期就没有提醒。
    public var reminderTime: String? = nil
    /// 项目行的进度（H2：某天里的项目行画饼图、右边灰色的剩余数）；任务行为 nil。
    public var projectProgress: ProjectProgress? = nil
    /// 模板的下一次出现日（I4）：只在「重复」列表里有值，行首的灰色日期「9月2日」「周四」。
    public var nextAppear: LocalDay? = nil
    /// 关闭日（完成或取消的那一天）：日志行首的蓝字日期（N34c，Things）。未关闭的项为 nil。
    public var closedDay: LocalDay? = nil
    /// 已经移入日志。完成了还没归档的项是 false。
    public var isLogged = false

    public init(id: TaskID, title: String, notes: String = "", status: TaskStatus = .open, when: When = .inbox,
                deadline: LocalDay? = nil, container: Container = .none, containerTitle: String? = nil,
                isInToday: Bool = false, isEveningToday: Bool = false, version: Int64 = 0, isProject: Bool = false,
                tagIDs: [String] = [], checklist: ChecklistProgress? = nil, headingID: String? = nil) {
        self.id = id
        self.title = title
        self.notes = notes
        self.status = status
        self.when = when
        self.deadline = deadline
        self.container = container
        self.containerTitle = containerTitle
        self.isInToday = isInToday
        self.isEveningToday = isEveningToday
        self.version = version
        self.isProject = isProject
        self.tagIDs = tagIDs
        self.checklist = checklist
        self.headingID = headingID
    }

    /// 开始日晚于截止日（requirements §2.2：提示冲突，确认后两个值都保留）。核心保留两个值，
    /// 由界面比较后提示（B2 报告 §8 第 2 条）。
    public var dateConflict: DateConflict? {
        guard case .on(let start, _) = when, let deadline, start > deadline else { return nil }
        return DateConflict(start: start, deadline: deadline)
    }
}

public struct DateConflict: Hashable, Sendable {
    public let start: LocalDay
    public let deadline: LocalDay

    public init(start: LocalDay, deadline: LocalDay) {
        self.start = start
        self.deadline = deadline
    }
}

/// 列表里的一个分组。没有标题的分组不画标题行。
public struct TaskSection: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// 今天的普通组、收件箱、随时等不分组的列表。
        case plain
        /// 今天视图的今晚组。拖进来 = 设为今晚。
        case evening
        /// 计划视图中的某一天。拖进来 = 开始日改为这天（ui-design.md §5.14）。
        case day(LocalDay)
        /// 计划视图中的某个月（值为该月 1 日）。
        case month(LocalDay)
        /// 日志里今天或昨天关闭的项（N34c）；更早的按月。
        case closedOn(LocalDay)
        /// 项目里的一个分组标题。
        case heading(id: String, title: String)
        /// 随时、某天里的一个领域或项目（F1，Things 的分组）。拖进来 = 移到这个领域或项目。
        case container(ContainerKind, id: String, title: String)
        /// 分组的今天（K4）里今晚之后的领域或项目组：和白天的同名组分开，拖进来 = 设为今晚。
        case eveningGroup(ContainerKind, id: String, title: String)
        /// 「重复」列表最后的灰色「已暂停」组：暂停的和等待中的模板（I4）。
        case paused
        /// 「所有项目」里一个领域（nil 是不在领域里的）以后的项目，折在「显示另外 N 个以后的项目」后面（K3）。
        case later(area: String?)
        /// 「所有项目」最后的已归档项目，折在「显示已归档项目」后面（K3）；项目页最后的已归档任务，
        /// 折在「显示已归档的项」后面（L3，Things 的 Show logged items）。
        case logged
        /// 某天里活动项目的组前面的标记（L3，Things 的「Hide items from active projects」），没有行。
        case activeProjects
        /// 领域页里开始日在以后的项（N8，Things：带计划图标的「Upcoming」标题），按开始日。不能拖进来。
        case upcoming
        /// 领域页最后的某天的项（N8）。不能拖进来。
        case someday
        /// 「有截止日期」（N17）最前面：截止日已经过去的项。
        case overdue
        /// 「有截止日期」里 12 个月以后的一年（值为该年 1 月 1 日）。
        case year(LocalDay)

        /// 计划里拖进这一组的项改到哪天（ui-design §5.14）：那一天；月份是该月 1 日，已过则是明天。别的组为 nil。
        public func plannedDay(today: LocalDay) -> LocalDay? {
            switch self {
            case .day(let day): day
            case .month(let first): first > today ? first : today.adding(days: 1)
            default: nil
            }
        }
    }

    /// 分组是领域还是项目：标题前的图标不同（立方体 / 进度饼）。
    public enum ContainerKind: Hashable, Sendable { case area, project }

    public let kind: Kind
    public var rows: [TaskRow]

    public init(kind: Kind, rows: [TaskRow]) {
        self.kind = kind
        self.rows = rows
    }

    /// 分组的稳定 ID，界面用来识别"放进了哪个分组"。
    public var id: String {
        switch kind {
        case .plain: "plain"
        case .evening: "evening"
        case .day(let d): "day:\(d)"
        case .month(let d): "month:\(d)"
        case .closedOn(let d): "closed:\(d)"
        case .heading(let id, _): "heading:\(id)"
        case .container(.area, let id, _): "area:\(id)"
        case .container(.project, let id, _): "project:\(id)"
        case .eveningGroup(.area, let id, _): "evening:area:\(id)"
        case .eveningGroup(.project, let id, _): "evening:project:\(id)"
        case .paused: "paused"
        case .later(let area): "later:\(area ?? "")"
        case .logged: "logged"
        case .activeProjects: "active_projects"
        case .upcoming: "upcoming"
        case .someday: "someday"
        case .overdue: "overdue"
        case .year(let d): "year:\(d)"
        }
    }
}

/// 一个视图的查询结果。
public struct ViewResult: Hashable, Sendable {
    public let view: ViewID
    public var title: String
    public var sections: [TaskSection]

    public init(view: ViewID, title: String, sections: [TaskSection]) {
        self.view = view
        self.title = title
        self.sections = sections
    }

    public var rows: [TaskRow] { sections.flatMap(\.rows) }
}

/// "移动到…"和拖到侧边栏的目标（T08、T26b）。
public enum MoveDestination: Hashable, Sendable {
    case inbox, today, anytime, someday, trash
    case project(String)
    case area(String)

    /// 放下就是改计划日期的目标（今天、随时、某天）；移动、删除为 nil。
    public func when(today: LocalDay) -> When? {
        switch self {
        case .today: .on(today, evening: false)
        case .anytime: .anytime
        case .someday: .someday
        case .inbox, .trash, .project, .area: nil
        }
    }

    /// 侧边栏上可以放下任务的视图。计划和日志不是放置目标。
    public init?(_ view: ViewID) {
        switch view {
        case .inbox: self = .inbox
        case .today: self = .today
        case .anytime: self = .anytime
        case .someday: self = .someday
        case .trash: self = .trash
        case .project(let id): self = .project(id)
        case .area(let id): self = .area(id)
        case .upcoming, .logbook, .heading, .tag, .repeating, .deadlines, .allProjects, .loggedProjects, .tomorrow, .day, .notes, .items, .jira, .teams, .calendar:
            return nil
        }
    }
}

/// 移动菜单（I2）的目标。比 MoveDestination 多了「无项目」「分组标题」「新建项目」：这些只在移动菜单里出现。
public enum MoveTarget: Hashable, Sendable {
    case inbox
    /// 去掉项目和领域，计划日期不变（Things 的 No Project；移动项目时是 No Area）。
    case noProject
    case area(String)
    case project(String)
    case heading(id: String, project: String)
    /// 没有匹配时的最后一行：新建这个名字的项目（不属于领域），把选中项移进去。
    case newProject(String)
}

public struct ProjectSummary: Hashable, Sendable {
    public let id: String
    public var title: String
    public var areaID: String?
    public var openCount: Int
    public var doneCount: Int
    /// 截止日（L3）：侧边栏右边的「今天」「还剩 4 天」「5/16」（Things 的 sidebar-deadlines-mac.png）。
    public var deadline: LocalDay?
    /// 放在某天（L3）：饼画虚线圈（someday-dashed-mac-dark.png）。
    public var isSomeday: Bool
    /// 项目已完成或取消、还没入日志（L2，Things：侧边栏里灰色的勾）。
    public var isClosed: Bool

    /// 侧边栏、项目行、移动弹窗都从这里取进度，别再各自拼 open/done（口径见 ProjectProgress）。
    public var progress: ProjectProgress { ProjectProgress(open: openCount, done: doneCount) }

    public init(id: String, title: String, areaID: String?, openCount: Int, doneCount: Int,
                deadline: LocalDay? = nil, isSomeday: Bool = false, isClosed: Bool = false) {
        self.id = id
        self.title = title
        self.areaID = areaID
        self.openCount = openCount
        self.doneCount = doneCount
        self.deadline = deadline
        self.isSomeday = isSomeday
        self.isClosed = isClosed
    }
}

public struct AreaSummary: Hashable, Sendable {
    public let id: String
    public var title: String
    /// 领域自己的标签（K4）：里面的任务都继承，标题旁显示。
    public var tagIDs: [String]

    public init(id: String, title: String, tagIDs: [String] = []) {
        self.id = id
        self.title = title
        self.tagIDs = tagIDs
    }
}

/// 侧边栏需要的全部数据：各视图未完成计数（今天也数项目，N36）、领域与项目树（休眠项目不在其中）。
public struct SidebarSnapshot: Hashable, Sendable {
    public var counts: [ViewID: Int]
    /// 按侧边栏顺序：先是不属于领域的项目，再按领域顺序。
    public var projects: [ProjectSummary]
    public var areas: [AreaSummary]
    /// 今天里截止日期是今天或已过期的未完成任务和项目数：今天旁边的红色数字（H2，Things）。
    public var todayDue: Int
    /// 收件箱里截止日期是今天或已过期的未完成任务数：收件箱旁边的红色数字（N36）。它们同时在今天里。
    public var inboxDue: Int
    /// 以后的项目（某天、开始日在以后），侧边栏顺序（L3）：侧边栏不显示，移动菜单折在
    /// 每个领域末尾的「显示另外 N 个以后的项目」后面（move-mac-basics-sheet.jpg）。
    public var laterProjects: [ProjectSummary]
    /// 垃圾箱视图的行数，不论完成与否（N16）：为 0 时侧边栏不显示垃圾箱。
    public var trashCount: Int

    public init(counts: [ViewID: Int], projects: [ProjectSummary], areas: [AreaSummary], todayDue: Int = 0, inboxDue: Int = 0,
                laterProjects: [ProjectSummary] = [], trashCount: Int = 0) {
        self.counts = counts
        self.projects = projects
        self.areas = areas
        self.todayDue = todayDue
        self.inboxDue = inboxDue
        self.laterProjects = laterProjects
        self.trashCount = trashCount
    }
}

/// 一次已提交命令的变更通知，对应核心的 `ChangeSet(revision, ids, views)`。
public struct StoreChange: Hashable, Sendable {
    public let revision: UInt64
    public let ids: Set<TaskID>
    /// 成员或顺序可能变化的视图；界面只需重查这些。
    public let views: Set<ViewID>

    public init(revision: UInt64, ids: Set<TaskID>, views: Set<ViewID>) {
        self.revision = revision
        self.ids = ids
        self.views = views
    }
}

/// 设置「移入日志」（requirements.md §2.3）。
public enum LogMode: String, Sendable, CaseIterable {
    case immediate
    case nextDay = "next_day"
    case manual
}

/// 从垃圾箱放回到哪里（UX08）。原归属不存在时数据源报 `restore_target_missing`，界面让用户选择。
public enum RestoreTarget: Hashable, Sendable {
    case inbox
    /// 不属于任何项目或领域，排期不变。
    case noList
    case project(String)
    case area(String)
}

/// 撤销/重做菜单的状态：标签是命令 ID，界面按资源键生成「撤销完成」。
public struct UndoHistory: Hashable, Sendable {
    public var undoCommandID: String?
    public var redoCommandID: String?
    public var canUndo: Bool { undoCommandID != nil }
    public var canRedo: Bool { redoCommandID != nil }

    public init(undoCommandID: String?, redoCommandID: String?) {
        self.undoCommandID = undoCommandID
        self.redoCommandID = redoCommandID
    }
}

/// 显示简介（N26，Things 的 Get Info）：一项的几个时间，核心存的原值。
public struct ItemInfo: Hashable, Sendable {
    public let id: TaskID
    public let isProject: Bool
    public var isNote = false
    public let title: String
    public let status: TaskStatus
    public let createdAt: Date
    public let updatedAt: Date
    /// 完成或取消的时间，是哪一个看 `status`。
    public let closedAt: Date?
    public let loggedAt: Date?
    public let trashedAt: Date?

    public init(id: TaskID, isProject: Bool, title: String, status: TaskStatus, createdAt: Date, updatedAt: Date,
                closedAt: Date? = nil, loggedAt: Date? = nil, trashedAt: Date? = nil) {
        self.id = id
        self.isProject = isProject
        self.title = title
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.closedAt = closedAt
        self.loggedAt = loggedAt
        self.trashedAt = trashedAt
    }
}

/// 一份快照（design.md §6.1），设置 → 高级 → 备份与恢复列出它们。
public struct SnapshotRecord: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case daily
        case preMigration = "pre_migration"
        case preRestore = "pre_restore"
    }

    public let path: String
    public let kind: Kind
    public let appVersion: String
    public let schemaVersion: Int64
    public let createdAt: Date
    public let localDay: LocalDay?
    public var id: String { path }

    public init(path: String, kind: Kind, appVersion: String, schemaVersion: Int64, createdAt: Date, localDay: LocalDay?) {
        self.path = path
        self.kind = kind
        self.appVersion = appVersion
        self.schemaVersion = schemaVersion
        self.createdAt = createdAt
        self.localDay = localDay
    }
}

/// DayClock 转交的系统事件（design.md §4.2）。
public enum SystemEvent: String, Sendable {
    case launch, tick, wake
    case timeZoneChanged = "time_zone_changed"
}

/// 一次 DayClock 事件的结果。
public struct DayReport: Hashable, Sendable {
    public let today: LocalDay
    public let dayChanged: Bool
    public let archived: [TaskID]
    public let snapshot: SnapshotRecord?
    /// 每日快照失败的错误码（磁盘满等），界面提示；不影响跨日处理。
    public let snapshotError: String?
    /// 本次补生成的重复副本（C1）。
    public var generated: [TaskID] = []
    /// 需要重新对账提醒：跨日、唤醒、时区变化、启动（C4、design.md §4.2）。
    public var reconcileReminders = false

    public init(today: LocalDay, dayChanged: Bool, archived: [TaskID], snapshot: SnapshotRecord?, snapshotError: String?) {
        self.today = today
        self.dayChanged = dayChanged
        self.archived = archived
        self.snapshot = snapshot
        self.snapshotError = snapshotError
    }
}

/// 与 FfiError 同形：错误码稳定，界面按错误码选文案。
public struct StoreError: Error, Hashable, Sendable {
    public let code: String
    public let message: String
    public let retryable: Bool

    public init(code: String, message: String, retryable: Bool = false) {
        self.code = code
        self.message = message
        self.retryable = retryable
    }

    public static func invalid(_ message: String) -> StoreError {
        StoreError(code: "invalid_argument", message: message)
    }

    public static func notFound(_ id: String) -> StoreError {
        StoreError(code: "not_found", message: "no task or list `\(id)`")
    }
}

// MARK: - 组织（C3）

/// 任务行的「2/5」。
public struct ChecklistProgress: Hashable, Sendable {
    public let done: Int
    public let total: Int

    public init(done: Int, total: Int) {
        self.done = done
        self.total = total
    }
}

public struct ChecklistItem: Hashable, Sendable, Identifiable {
    public let id: String
    public var title: String
    public var isDone: Bool

    public init(id: String, title: String, isDone: Bool) {
        self.id = id
        self.title = title
        self.isDone = isDone
    }
}

/// 粘贴到哪里（ui-design.md §5.19）。
public enum PasteTarget: String, Sendable {
    case checklist, notes
}

/// 一个标签：最多嵌套一层，`shortcut` 是单个小写字符（⌃ + 它开关标签）。
public struct TagInfo: Hashable, Sendable, Identifiable {
    public let id: String
    public var title: String
    public var parentID: String?
    public var shortcut: String?

    public init(id: String, title: String, parentID: String? = nil, shortcut: String? = nil) {
        self.id = id
        self.title = title
        self.parentID = parentID
        self.shortcut = shortcut
    }
}

/// 多选编辑标签时一个标签的状态（UX09）。
public struct TagState: Hashable, Sendable {
    public let tagID: String
    /// 选中项里部分有：标签窗口显示混合态。
    public let isMixed: Bool

    public init(tagID: String, isMixed: Bool) {
        self.tagID = tagID
        self.isMixed = isMixed
    }
}

/// 项目里的一个分组标题，含已归档的（ui-design.md §5.16）。
public struct HeadingInfo: Hashable, Sendable, Identifiable {
    public let id: String
    public let projectID: String
    public var title: String
    public var isArchived: Bool
    /// 未关闭的任务数；为 0 且有任务时标题右侧常驻「归档」。
    public var open: Int
    public var total: Int
    public var version: Int64

    public init(id: String, projectID: String, title: String, isArchived: Bool, open: Int, total: Int, version: Int64) {
        self.id = id
        self.projectID = projectID
        self.title = title
        self.isArchived = isArchived
        self.open = open
        self.total = total
        self.version = version
    }
}

/// 关闭项目或归档分组时，剩余未关闭子项怎么处理（requirements.md §2.3 末尾）。
/// 「取消操作」就是不发命令。
public enum RemainingChoice: String, Sendable {
    case completeAll = "complete_all"
    case cancelAll = "cancel_all"
}

/// 列表顶部的标签筛选和隐藏以后的项。
public struct ListFilter: Hashable, Sendable {
    /// 只显示同时带这些标签的行（N44，Things：⌘-点按加选，「contain all the tags you've selected」）。
    /// 空数组＝不筛选；一个标签时和以前一样。
    public var tags: [String]
    public var hideLater: Bool

    public init(tags: [String] = [], hideLater: Bool = false) {
        self.tags = tags
        self.hideLater = hideLater
    }
}

/// 筛选条上的一次点按（N44）：「全部」清空；标签普通点按＝只按它筛，⌘-点按（`additive`）＝加选 / 取消它。
public enum TagFilterPick: Equatable, Sendable {
    case all
    case tag(String, additive: Bool)
}

/// 一页列表：查询结果、筛选条里的标签、以后的项的数量。
public struct ListPage: Hashable, Sendable {
    public var result: ViewResult
    public var tags: [String]
    public var hiddenLater: Int

    public init(result: ViewResult, tags: [String] = [], hiddenLater: Int = 0) {
        self.result = result
        self.tags = tags
        self.hiddenLater = hiddenLater
    }
}

/// 一条搜索结果（核心的 SearchHit）。`kind`：`area` `project` `heading` `tag` `todo` `note`。
public struct SearchResult: Hashable, Sendable {
    public let id: String
    public let kind: String
    public let title: String
    public let isDone: Bool
    public let inTitle: Bool
    /// 分组标题所在的项目，或任务所在的项目。
    public let projectID: String?
    public let isLogged: Bool
    /// 标题里的高亮（UTF-16，字素边界）。
    public let titleRanges: [NSRange]
    /// 正文命中：命中的那一行原文与高亮。
    public let snippet: String?
    public let snippetRanges: [NSRange]

    public init(id: String, kind: String, title: String, isDone: Bool = false, inTitle: Bool = true,
                projectID: String? = nil, isLogged: Bool = false, titleRanges: [NSRange] = [],
                snippet: String? = nil, snippetRanges: [NSRange] = []) {
        self.id = id
        self.kind = kind
        self.title = title
        self.isDone = isDone
        self.inTitle = inTitle
        self.projectID = projectID
        self.isLogged = isLogged
        self.titleRanges = titleRanges
        self.snippet = snippet
        self.snippetRanges = snippetRanges
    }
}
