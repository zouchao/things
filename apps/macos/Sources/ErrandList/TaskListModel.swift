// 任务列表的交互模型：行顺序与分组、原地展开与编辑草稿、选择、拖拽排序和它的键盘等价。
// 纯 Swift，不依赖 AppKit，方便单测；NSTableView 的数据源和代理只读写这个模型。

import ErrandCommands
import ErrandStore
import Foundation

/// 一次移动的结果，交给数据源的 `move` 命令。界面只传相邻行 ID，不计算排序值（design.md §3）。
public struct MoveResult: Equatable, Sendable {
    /// 被移动的行，按移动后的列表顺序。
    public let ids: [String]
    /// 移动后紧挨在这批行之前的同组任务；在分组顶部时为 nil。
    public let after: String?
    /// 移动后紧挨在这批行之后的同组任务；在分组底部时为 nil。
    public let before: String?
    /// 放进了哪个分组（今晚、计划中的某天等）。
    public let section: TaskSection.Kind

    public init(ids: [String], before: String?, after: String?, section: TaskSection.Kind = .plain) {
        self.ids = ids
        self.before = before
        self.after = after
        self.section = section
    }
}

/// 卡片里要提交的修改；没改的字段为 nil。
public struct TaskEdit: Equatable, Sendable {
    public let id: TaskID
    public let title: String?
    public let notes: String?
    /// 还没入库的新任务（⌘N / Space）：提交时新建，`after` 是它下面要接的行。
    public let isNew: Bool
    public let after: TaskID?
    /// 新建的是笔记（N31）。
    public var isNote = false

    public init(id: TaskID, title: String?, notes: String?, isNew: Bool = false, after: TaskID? = nil) {
        self.id = id
        self.title = title
        self.notes = notes
        self.isNew = isNew
        self.after = after
    }
}

public struct TaskListModel: Sendable {
    public struct Row: Equatable, Sendable {
        /// `more`：随时里折起来的长分组末尾的「显示另外 N 项」（Things 的 Show 18 more），点它展开。
        /// `notice`：移出当前列表的项原来的位置上一条「1 项已移出收件箱 [好]」（I2，Things）。
        /// `toggle`：列表里的「显示 / 隐藏…」开关（L3）：以后的项（⇧⌘E）、项目里已归档的项、某天里活动项目的项。
        /// `event`：日历事件（N45，Things 的 Calendar Events）。只读：不能选、不能拖、不算数。
        /// `jira`：Jira 工单（N51）。同样只读，点开跳浏览器。
        public enum Kind: Equatable, Sendable { case task, header, more, notice, toggle, logNow, event, jira }

        public let id: String
        public var title: String
        public var kind: Kind = .task
        public var section: TaskSection.Kind = .plain
        public var notes: String = ""
        public var status: TaskStatus = .open
        /// 非今天视图里属于今天的任务显示黄星（ui-design.md §5.1）。
        public var showsTodayStar = false
        public var isEvening = false
        public var deadline: RowFormat.Deadline?
        /// 还没到的截止日画灰旗（N17，「有截止日期」里 Things 的「1 day left」）；别的列表的旗总是红的。
        public var greyFlagAhead = false
        /// 所属项目或领域，只在聚合视图里显示。
        public var containerTitle: String?
        /// 重复身份（ui-design §5.1，N13）：模板和计划里的期次标题前蓝色圆底箭头，副本小灰箭头。
        public var repeatStyle: RepeatStyle?
        /// 副本和期次是哪一期（读屏「12月24日这一期」）。
        public var occurrence: LocalDay?
        /// 清单进度「2/5」（T15），行上只显示清单图标，进度给读屏；没有清单时为 nil。
        public var checklistText: String?
        /// 列表里的笔记（N31）：复选框的位置画一张纸，不能完成。
        public var isNote = false
        /// 开始于某天：复选框画虚线（Things 一样）。
        public var isSomeday = false
        /// 以后的项（⇧⌘E 隐藏的那些）：未完成，开始日在以后或某天（L3）。
        public var isLater = false
        /// 标签名，行尾显示（T16）。
        public var tagTitles: [String] = []
        /// 铃铛 + HH:MM（ui-design §5.8）；只有开放的项显示，关闭的不再提醒。
        public var reminderTime: String?
        /// 项目行（某天里的休眠项目等）：饼图和右边灰色的剩余数（H2，list-someday.jpg）。
        public var projectProgress: ProjectProgress?
        /// 标题前的灰色日期块（I4、J3，Things）：一周内写星期（「周四」），否则「9月2日」。见 `dateChip(_:view:today:)`。
        public var dateChip: String?
        /// 已归档的项标题前的蓝字：完成或取消的那一天（N34c，Things）。有它的行标题不划线，除非是取消的。
        public var closedDate: String?
        /// 日志、已归档项目里的行：标题是正文色。项目页里已归档的项（project-completed-mac-dark.png）是灰的。
        public var inLogbook = false
        /// 日历事件（N45）：点它打开 Apple 日历。别的行是 nil。
        public var event: CalendarEvent?
        /// 事件行左边的时间（日历的颜色）；全天和跨天的后面几天为 nil，那里画小竖条。
        public var eventTime: String?
        public var eventColor: CalendarColor?
        /// 事件行在浅灰底块里的位置；计划里的事件没有块。
        public var eventBlock: EventBlock?
        /// 这一段事件的最后一行：下面留一段空再接任务。
        public var eventEndsGroup = false
        /// 读屏念的事件（时间、标题、日历名）。
        public var eventSpoken: String?
        /// Jira 工单（N51）：点它跳浏览器。别的行是 nil。状态色点按它的 statusCategory 取色。
        public var jira: JiraIssue?
        /// 读屏念的工单（工单号、摘要、状态，有到期再加上到期）。
        public var jiraSpoken: String?

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }

        public init(_ row: TaskRow, view: ViewID, today: LocalDay, section: TaskSection.Kind = .plain) {
            id = row.id
            title = row.title
            self.section = section
            notes = row.notes
            status = row.status
            isNote = row.isNote
            showsTodayStar = row.isInToday && view != .today && row.status == .open
            isEvening = view != .today && row.isEveningToday
            // 「有截止日期」（N17）：右边是倒数（「今天」「还剩 1 天」），别的列表照旧。
            deadline = row.deadline.map {
                view == .deadlines ? RowFormat.deadlineCountdown($0, today: today) : RowFormat.deadline($0, today: today)
            }
            greyFlagAhead = view == .deadlines
            switch view {
            // 随时、某天、笔记按领域和项目分组（F1）：分组标题就是所属，行里不再重复。
            case .project, .area, .anytime, .someday, .repeating, .allProjects, .notes: containerTitle = nil
            default: containerTitle = row.containerTitle
            }
            repeatStyle = row.repeatBadge.map(RepeatStyle.init)
            occurrence = row.repeatBadge?.occurrence
            reminderTime = row.status == .open ? row.reminderTime : nil
            checklistText = row.checklist.map { L10n.format("row.checklist_progress", $0.done, $0.total) }
            isSomeday = row.when == .someday
            if case .on(let start, _) = row.when { isLater = row.status == .open && start > today } else {
                isLater = row.status == .open && isSomeday
            }
            projectProgress = row.isProject ? row.projectProgress : nil
            inLogbook = view == .logbook || view == .loggedProjects
            // 完成了的项目一关闭就在「已归档项目」里，那时它自己可能还没归档。垃圾箱里没有日期。
            if row.isLogged || view == .loggedProjects || section == .logged, view != .trash {
                closedDate = row.closedDay.map { RowFormat.closedDate($0, today: today) }
            } else {
                dateChip = Self.dateChip(row, view: view, today: today).map { RowFormat.dateChip($0, today: today) }
            }
        }

        /// 标题前灰色日期块上的那一天（J3，Things 的 sidebar-project-mac.png「Nov 13」）：
        /// 重复列表是下一次出现日；项目、领域、随时、标签、笔记里是以后某天的开始日。
        /// 计划已按天分组，收件箱、今天、某天没有；今天、今晚的项照旧是 ⭐ / 🌙。
        /// 已归档的项没有，它们是蓝字的 `closedDate`。
        static func dateChip(_ row: TaskRow, view: ViewID, today: LocalDay) -> LocalDay? {
            switch view {
            case .repeating: return row.nextAppear
            case .project, .area, .heading, .anytime, .tag, .notes, .items:
                guard case .on(let start, _) = row.when, start > today else { return nil }
                return start
            default: return nil
            }
        }

        func with(section: TaskSection.Kind, notes: String) -> Row {
            var row = self
            row.section = section
            row.notes = notes
            return row
        }

        static func header(_ kind: TaskSection.Kind, today: LocalDay, view: ViewID? = nil) -> Row {
            let title = RowFormat.hasPlainTitles(view) ? RowFormat.plainTitle(of: kind, today: today)
                : RowFormat.title(of: kind, today: today)
            var row = Row(id: "header:\(TaskSection(kind: kind, rows: []).id)", title: title)
            row.kind = .header
            row.section = kind
            return row
        }

        static func more(_ kind: TaskSection.Kind, hidden: Int) -> Row {
            let title = switch kind {
            case .later: L10n.format("list.show_later_projects", hidden)
            case .logged: L10n["list.show_logged_projects"]
            default: L10n.format("list.show_more", hidden)
            }
            var row = Row(id: "more:\(TaskSection(kind: kind, rows: []).id)", title: title)
            row.kind = .more
            row.section = kind
            row.hiddenCount = hidden
            return row
        }

        /// 日志最下面的「显示更多」（N39，Things 的 More items）：点了再显示一页。
        static func moreItems(hidden: Int) -> Row {
            var row = Row(id: moreItemsID, title: L10n["list.more_items"])
            row.kind = .more
            row.hiddenCount = hidden
            return row
        }

        static let moreItemsID = "more:items"
        public var isMoreItems: Bool { id == Self.moreItemsID }

        /// 日志最上面的「已完成项移入日志」按钮（N39，Things 的 Log Now）。
        static var logNow: Row {
            var row = Row(id: "log_now", title: L10n["list.log_now"])
            row.kind = .logNow
            return row
        }

        static func toggle(_ toggle: ListToggle, open: Bool, hidden: Int, section: TaskSection.Kind) -> Row {
            var row = Row(id: "toggle:\(toggle.rawValue)", title: toggle.title(open: open, hidden: hidden))
            row.kind = .toggle
            row.section = section
            row.toggle = toggle
            row.hiddenCount = hidden
            return row
        }

        /// `toggle` 行是哪个开关。
        public var toggle: ListToggle?
        /// `more` 行折起来的行数。
        public var hiddenCount = 0
        /// 项目分组标题那一行的分组 ID；别的行为 nil。
        public var headingID: String? {
            if kind == .header, case .heading(let id, _) = section { id } else { nil }
        }
        /// 分组标题下面有几行任务（读屏说「没有任务」「3 项」）。
        public var sectionCount = 0
    }

    /// 卡片里正在编辑的内容。`saved*` 是最近一次提交（或展开时）的值，用来判断改没改。
    public struct Draft: Equatable, Sendable {
        public let id: TaskID
        public var title: String
        public var notes: String
        var savedTitle: String
        var savedNotes: String
    }

    /// 日历事件一行（N45，quickfind-lists-311.png：四行 64，上下各留 8）。
    public static let eventRowHeight: CGFloat = 16
    /// 浅灰底块上下各留的空。
    public static let eventBlockPadding: CGFloat = 8
    /// 灰底块下面到第一个任务（list-today.jpg）。
    public static let eventBlockGap: CGFloat = 28
    /// 计划里最后一行事件到第一个任务（list-upcoming.jpg）。
    public static let eventGroupGap: CGFloat = 8
    /// Jira 工单一行（N51）：照只读的日历事件行，13pt 的字、16pt 的行距。
    public static let jiraRowHeight: CGFloat = 16
    /// 折叠行高（ui-design.md §4.3；这里的高度都照 Things 的截图量，N38）。
    public static let rowHeight: CGFloat = 28
    /// 标题下面有所属项目 / 领域那一行灰字时的行高。
    public static let subtitledRowHeight: CGFloat = 38
    /// 打开的卡片上面、下面让开的空（Things：卡片打开时上下的行都让开）。
    public static let cardSpaceAbove: CGFloat = 30
    public static let cardSpaceBelow: CGFloat = 45
    /// 展开的那一行的高度：标题、一行备注、底部一行（没有清单时），加上卡片上下的空。备注多一行，卡片高一行（Things 一样）。
    public static let expandedHeight: CGFloat = 140 + cardSpaceAbove + cardSpaceBelow
    /// 备注一行的高度（正文字号加行距）；备注最多长到 maxNotesLines 行，再多就在框里滚动。
    public static let notesLineHeight: CGFloat = 19
    /// 日志最上面放按钮的那一行（N39）：按钮离行顶 8、高 24，下沿到第一组标题下面的线 82（Things，N38 重量）。
    public static let logNowHeight: CGFloat = 35
    public static let maxNotesLines = 8
    /// 展开的卡片里备注框的高度（按当时的宽度排出来的行数，1…maxNotesLines 行）；nil 表示一行。
    public var expandedNotesHeight: CGFloat?
    /// 清单一行（ChecklistRowView），放得下 24×24 的复选框热区。
    public static let checklistRowHeight: CGFloat = 27
    /// 展开的卡片里有几行清单（已有的项加上正在新建的那一项）；nil 表示不显示清单。
    public var expandedChecklistRows: Int?
    /// 卡片里的日期行（When、截止日）各一行，最后一行和底部的图标在同一行上，再多一行卡片高一行。
    public static let dateRowHeight: CGFloat = 20
    public static let dateRowSpacing: CGFloat = 7
    /// 展开的卡片里设置了几个日期（When、截止日：0…2）。
    public var expandedDateRows = 0
    /// 卡片里的标签行（H1、H3）：有标签时一行胶囊，在日期行上面，卡片高一行；胶囊放不下时换行，每多一行卡片高一行。
    public static let tagRowHeight: CGFloat = 18
    public static let tagLineSpacing: CGFloat = 4
    /// 展开的卡片里标签行排成几行（0 是没有标签行）。编辑标签时输入框跟在最后一个胶囊后面，也算在里面。
    public var expandedTagLines = 0

    public private(set) var rows: [Row]
    /// 同一时间只有一行展开（ui-design.md §5.2）。
    public private(set) var expandedID: String?
    public private(set) var draft: Draft?
    public private(set) var selectedIDs: Set<String> = []
    /// 选中的项目分组标题（G2，Things 一样）：⌘N 在这个分组的最前面新建。和任务的选择互斥。
    public private(set) var selectedHeading: String?
    /// 选中的是「显示更多」那一行（N39）：↓ 走得到它，回车、空格再显示一页。没有选中任何任务。
    public private(set) var selectsMoreItems = false
    public private(set) var view: ViewID?
    /// 还没入库的新任务行（核心不存空白任务，UX01）：有了标题或备注才建。
    public private(set) var pending: (id: String, after: TaskID?)?
    private var pendingSeq = 0

    public static func isPendingID(_ id: String) -> Bool { id.hasPrefix("new:") }

    public init(rows: [Row]) {
        self.rows = rows
        view = nil
    }

    /// 随时里一个项目分组最多先显示几行，其余折进「显示另外 N 项」（Things 一样）。某天全部显示。
    public static let collapsedGroupLimit = 3

    /// 项目、领域里以后的项（⇧⌘E，L3）：是不是正在隐藏、有几项。没有以后的项时 `count` 是 0，没有开关那一行。
    public struct LaterItems: Equatable, Sendable {
        public var hidden: Bool
        public var count: Int

        public init(hidden: Bool, count: Int) {
            self.hidden = hidden
            self.count = count
        }
    }

    /// 把数据源的查询结果铺成行：没有标题的普通组不画标题行。
    /// `expandedGroups` 是这次会话里点过「显示另外 N 项」的分组（`TaskSection.id`），
    /// 也记着打开了的开关（`ListToggle.logged` 等，某天的活动项目反过来：记着收起了的）。
    /// `limit`：只显示前这么多项，后面的换成「显示更多」一行（日志，N39）；`offersLogNow`：最上面放移入日志的按钮。
    public init(result: ViewResult, today: LocalDay, tagTitles: [String: String] = [:], expandedGroups: Set<String> = [],
                later: LaterItems? = nil, limit: Int? = nil, offersLogNow: Bool = false,
                calendar: CalendarPresentation = CalendarPresentation(),
                jira: JiraPresentation = JiraPresentation(),
                teams: TeamsPresentation = TeamsPresentation(),
                externalFilter: String = "") {
        view = result.view
        var room = limit ?? .max
        var sections = result.sections
        // 某天（L3）：标记后面是活动项目里的某天任务，默认展开（Things 3.7.4），收起时整段不要。
        var activeMarker: Row?
        if let i = sections.firstIndex(where: { $0.kind == .activeProjects }) {
            let open = !expandedGroups.contains(ListToggle.activeProjects.rawValue)
            activeMarker = .toggle(.activeProjects, open: open, hidden: 0, section: .activeProjects)
            if !open { sections.removeSubrange((i + 1)...) }
        }
        rows = sections.flatMap { section -> [Row] in
            if section.kind == .activeProjects { return activeMarker.map { [$0] } ?? [] }
            guard room > 0 else { return [] }
            var tasks = section.rows.prefix(room).map {
                var row = Row($0, view: result.view, today: today, section: section.kind)
                row.tagTitles = $0.tagIDs.compactMap { tagTitles[$0] }
                return row
            }
            room -= tasks.count
            guard section.kind != .plain else { return tasks }
            // 项目页最后的已归档任务（L3，Things 的「Show logged items」）：先收起来，打开后开关在它们上面。
            if section.kind == .logged, case .project = result.view {
                let open = expandedGroups.contains(ListToggle.logged.rawValue)
                return [.toggle(.logged, open: open, hidden: tasks.count, section: .logged)] + (open ? tasks : [])
            }
            // 「所有项目」（K3）：以后的、已归档的项目没有标题，先折在灰色的「显示…」一行后面，点了就地展开。
            if Self.foldsWhole(section.kind) {
                guard !expandedGroups.contains(section.id) else { return tasks }
                return [Row.more(section.kind, hidden: tasks.count)]
            }
            var header = Row.header(section.kind, today: today, view: result.view)
            header.sectionCount = section.rows.count
            if Self.folds(section, in: result.view), !expandedGroups.contains(section.id) {
                let hidden = tasks.count - Self.collapsedGroupLimit
                tasks = Array(tasks.prefix(Self.collapsedGroupLimit)) + [Row.more(section.kind, hidden: hidden)]
            }
            return [header] + tasks
        }
        if let later, later.count > 0 { placeLaterToggle(later) }
        if let limit {
            let total = sections.reduce(0) { $0 + $1.rows.count }
            if total > limit { rows.append(.moreItems(hidden: total - limit)) }
        }
        if offersLogNow { rows.insert(.logNow, at: 0) }
        placeEvents(calendar, today: today)
        let filter = externalFilter.trimmingCharacters(in: .whitespaces)
        placeJira(jira, today: today, filter: filter)
        placeTeams(teams, today: today, filter: filter)
        placeCalendarPage(calendar, today: today, filter: filter)
    }

    /// 外部页（Jira／Teams／日历）的一行说明：空态、未启用、筛选无匹配都用它（只读，不能选）。
    static func externalNotice(_ title: String, id: String) -> Row {
        var row = Row(id: id, title: title)
        row.kind = .notice
        return row
    }

    /// Jira 工单（N51）：整页都是工单。核心不服务这个视图（loadPage 短路），行全从这里来。
    /// N65：功能没开时是引导去设置的一行；页内筛选按已取回工单的 summary 过滤（服务端 JQL 搜索不在这一轮）。
    private mutating func placeJira(_ jira: JiraPresentation, today: LocalDay, filter: String) {
        guard view == .jira else { return }
        guard jira.isEnabled else {
            rows = [Self.externalNotice(L10n["jira.disabled"], id: "jira:disabled")]
            return
        }
        let needle = TextMatch.fold(filter)
        let issues = needle.isEmpty ? jira.issues : jira.issues.filter { TextMatch.matches($0.summary, needle) }
        if !needle.isEmpty, issues.isEmpty {
            rows = [Self.externalNotice(L10n.format("external.no_matches", filter), id: "jira:no_matches")]
            return
        }
        rows = JiraRows.rows(issues, section: .plain, today: today)
    }

    /// Teams 会议（N65）：窗口内的会议按天分组，整页都是会议。形状照 placeJira。
    private mutating func placeTeams(_ teams: TeamsPresentation, today: LocalDay, filter: String) {
        guard view == .teams else { return }
        rows = ExternalEventRows.rows(teams.calendar, view: .teams, today: today, key: "teams", filter: filter)
    }

    /// 日历事件（N65）：搜索里的「日历」这一页，窗口内的 Apple 事件按天分组。
    /// 今天／计划里的日历事件走 placeEvents（那条路不读 isEnabled，也不筛选）。
    private mutating func placeCalendarPage(_ calendar: CalendarPresentation, today: LocalDay, filter: String) {
        guard view == .calendar else { return }
        rows = ExternalEventRows.rows(calendar, view: .calendar, today: today, key: "calendar", filter: filter)
    }

    /// 日历事件（N45）：今天、明天、某一天的页在最上面摆一整块；计划里摆在每一天标题下面、任务上面。
    /// 别的列表不显示事件（Things 只在今天和计划里显示，明天照计划的某一天）。
    private mutating func placeEvents(_ calendar: CalendarPresentation, today: LocalDay) {
        guard let view else { return }
        switch view {
        case .today, .tomorrow, .day:
            let day = view == .today ? today : (view.day(today: today) ?? today)
            let section = rows.first?.section ?? .plain
            rows.insert(contentsOf: CalendarRows.rows(calendar.events[day] ?? [], on: day, section: section,
                                                      block: true, calendar), at: 0)
        case .upcoming:
            rows = placeUpcomingEvents(calendar, today: today)
        default: break
        }
    }

    /// 计划里每一天的标题下面摆事件。核心只给有任务的那一天；只有日历事件的那一天也要出现
    /// （Things 的计划是看一周的日程，文章 4001304：「the next seven days listed separately」）。
    /// 日子组在最前面，月份组接在后面，顺序不变。
    private func placeUpcomingEvents(_ calendar: CalendarPresentation, today: LocalDay) -> [Row] {
        func day(of row: Row) -> LocalDay? {
            if row.kind == .header, case .day(let d) = row.section { d } else { nil }
        }
        let isDay: (Row) -> Bool = { if case .day = $0.section { true } else { false } }
        let firstOther = rows.firstIndex { !isDay($0) } ?? rows.count
        let head = Array(rows[..<firstOther]), tail = Array(rows[firstOther...])
        let listed = head.compactMap(day(of:))
        let days = Set(listed).union(calendar.events.keys.filter { $0 > today }).sorted()
        var out: [Row] = []
        var index = 0
        for d in days {
            if let at = head.firstIndex(where: { day(of: $0) == d }) {
                out += head[index...at]
                index = at + 1
            } else {
                out.append(.header(.day(d), today: today, view: .upcoming))
            }
            out += CalendarRows.rows(calendar.events[d] ?? [], on: d, section: .day(d), block: false, calendar)
        }
        out += head[index...]
        return out + tail
    }

    /// ⇧⌘E 的开关（L3）：显示时放在第一个以后的项前面（核心把以后的项排在现在的项后面），
    /// 隐藏时放在列表最后（已归档的项之前）。领域页的以后的项有自己的「计划」「某天」组（N8，Things 的截图）：
    /// 开关总在最后，显示时在这两组下面。
    private mutating func placeLaterToggle(_ later: LaterItems) {
        let grouped = rows.contains { Self.isLaterSection($0.section) }
        let firstLater = grouped ? nil : rows.firstIndex { $0.kind == .task && $0.isLater }
        let logged = rows.firstIndex { $0.section == .logged }
        let at = later.hidden ? (logged ?? rows.count) : (firstLater ?? logged ?? rows.count)
        let section = at < rows.count ? rows[at].section : rows.last?.section ?? .plain
        rows.insert(.toggle(.later, open: !later.hidden, hidden: later.count, section: section), at: at)
    }

    /// 领域页的「计划」「某天」组（N8）：按日子排，不能拖进来，也不能在里面手动排序。
    public static func isLaterSection(_ kind: TaskSection.Kind) -> Bool {
        kind == .upcoming || kind == .someday
    }

    /// 整组折起来、只留「显示…」一行的分组（所有项目里以后的、已归档的项目）。
    static func foldsWhole(_ kind: TaskSection.Kind) -> Bool {
        switch kind {
        case .later, .logged: true
        default: false
        }
    }

    /// 随时里任务超过上限的项目分组折起来。
    static func folds(_ section: TaskSection, in view: ViewID) -> Bool {
        guard view == .anytime, case .container(.project, _, _) = section.kind else { return false }
        return section.rows.count > collapsedGroupLimit
    }

    public var taskRows: [Row] { rows.filter { $0.kind == .task } }

    /// 分组标题：最上面的一个，或紧跟在另一个标题下面的。
    public static let headerHeight: CGFloat = 38
    /// 上面还有任务时多留的空（组与组之间），所有列表一样；今晚前面再大一点（list-today.jpg）。
    public static let headerGap: CGFloat = 29
    public static let eveningGap: CGFloat = 40
    /// 计划的日、月标题：线在字的上面。
    public static let dayHeaderHeight: CGFloat = 39
    public static let dayHeaderGap: CGFloat = 40
    /// 领域页里项目和任务之间空的一段（checklist-done-mac.png）。
    public static let projectsGap: CGFloat = 14
    /// 「显示另外 N 项」；「隐藏以后的项」那样的开关离上面的任务再远一点（natural-language-mac-sheet.jpg）。
    public static let moreHeight: CGFloat = 36
    public static let toggleGap: CGFloat = 28

    /// 「已移出」那一条，连上下的空（list-inbox.jpg）。
    public static let noticeHeight: CGFloat = 77

    /// 在第 `index` 行之前放一条「已移出」（I2）。已经有一条时换掉它；下标超出时放到末尾。
    public mutating func insertNotice(_ title: String, at index: Int) {
        rows.removeAll { $0.kind == .notice }
        var row = Row(id: "notice:moved", title: title)
        row.kind = .notice
        let at = min(max(index, 0), rows.count)
        row.section = at < rows.count ? rows[at].section : rows.last?.section ?? .plain
        rows.insert(row, at: at)
    }

    public mutating func removeNotice() { rows.removeAll { $0.kind == .notice } }

    // MARK: 勾上后稍等再离开（L4）

    /// 刚勾上、马上要离开当前列表的行（立即移入日志，Things：勾上后约 1 秒才收起）：重查结果里已经没有它们，
    /// 这期间仍放在原来的位置，显示为已完成。
    public private(set) var leaving: [Row] = []

    /// 记下这几行（勾上之前在列表里的样子），之后重查时放回原位。
    public mutating func beginLeaving(_ ids: [TaskID], as status: TaskStatus = .completed) {
        for id in ids where !leaving.contains(where: { $0.id == id }) {
            guard var row = rows.first(where: { $0.id == id && $0.kind == .task }) else { continue }
            row.status = status
            row.reminderTime = nil
            row.showsTodayStar = false
            leaving.append(row)
        }
    }

    /// 等待结束：不再放回去，返回它们现在的下标（由大到小，表格按这个删）。和它们一起留着的分组标题（N7）也一起走。
    public mutating func finishLeaving() -> [Int] {
        let ids = Set(leaving.map(\.id)).union(heldHeaders)
        leaving = []
        heldHeaders = []
        let indexes = rows.indices.filter { ids.contains(rows[$0].id) && !rowsFromQuery.contains(rows[$0].id) }
        for i in indexes.reversed() { rows.remove(at: i) }
        selectedIDs.subtract(ids)
        return indexes.reversed()
    }

    /// 最近一次重查时核心给的行（不含放回去的离开行）。
    private var rowsFromQuery: Set<String> = []
    /// 和离开行一起放回去的分组标题（N7）：分组只剩离开的行，核心重查就不再给它的标题（今晚、计划的某天、
    /// 今天和随时里的项目组）。等的时候标题留在行上面，到时间和行一起淡出收起。
    private var heldHeaders: Set<String> = []

    /// 重查后：核心又给了、而且是未完成的离开行（等的时候重开了）不再离开；核心已不再给的按勾上前的位置放回去。
    /// 核心不再给的、紧挨在离开行上面的分组标题（分组的今天里还有再上面的「今晚」）也一起放回去。
    mutating func restoreLeaving(previous: [Row]) {
        rowsFromQuery = Set(rows.map(\.id))
        leaving.removeAll { row in rowsFromQuery.contains(row.id) && rows.first { $0.id == row.id }?.status == .open }
        let missing = leaving.filter { !rowsFromQuery.contains($0.id) }
        heldHeaders = []
        for row in missing {
            guard let old = previous.firstIndex(where: { $0.id == row.id }) else { continue }
            // 往上跳过同组的行，到这一组的标题；它和再上面连着的空分组标题核心都不给了，就留着。
            var j = old - 1
            while j >= 0, previous[j].kind != .header { j -= 1 }
            while j >= 0, previous[j].kind == .header, !rowsFromQuery.contains(previous[j].id) {
                heldHeaders.insert(previous[j].id)
                j -= 1
            }
        }
        let back = Dictionary(missing.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // 按勾上前的顺序一行行放回去：标题先放，行就接在它后面。
        let ordered = previous.compactMap { r in back[r.id] ?? (heldHeaders.contains(r.id) ? r : nil) }
            + missing.filter { r in !previous.contains { $0.id == r.id } }
        for row in ordered {
            // 放在它原来上一行的后面；上一行也不在了就放在原来的下标。
            let old = previous.firstIndex { $0.id == row.id }
            let before = old.flatMap { i in previous[..<i].last { r in rows.contains { $0.id == r.id } } }
            let at = before.flatMap { b in rows.firstIndex { $0.id == b.id }.map { $0 + 1 } } ?? min(old ?? rows.count, rows.count)
            rows.insert(row, at: at)
        }
    }

    public var notice: Row? { rows.first { $0.kind == .notice } }

    public func height(ofRowAt index: Int) -> CGFloat {
        if rows[index].kind == .event { return eventHeight(ofRowAt: index) }
        if rows[index].kind == .jira { return Self.jiraRowHeight }
        if rows[index].kind == .notice { return Self.noticeHeight }
        if rows[index].kind == .more { return Self.moreHeight }
        if rows[index].kind == .toggle { return Self.moreHeight + (index > 0 ? Self.toggleGap : 0) }
        if rows[index].kind == .logNow { return Self.logNowHeight }
        if rows[index].kind == .header {
            let afterTasks = index > 0 && rows[index - 1].kind != .header
            let (height, gap) = switch rows[index].section {
            case .day, .month, .closedOn: (Self.dayHeaderHeight, Self.dayHeaderGap)
            case .evening: (Self.headerHeight, Self.eveningGap)
            default: (Self.headerHeight, Self.headerGap)
            }
            return height + (afterTasks ? gap : 0)
        }
        guard rows[index].id == expandedID else {
            return (rows[index].containerTitle == nil ? Self.rowHeight : Self.subtitledRowHeight) + spaceBelow(rowAt: index)
        }
        // 清单每项一行（T15），没有常驻的新建一格；没有清单能力的数据源不加。
        let notes = expandedNotesHeight.map { $0 - Self.notesLineHeight } ?? 0
        let dates = CGFloat(max(0, expandedDateRows - 1)) * (Self.dateRowHeight + Self.dateRowSpacing)
        let tags = expandedTagLines == 0 ? 0
            : CGFloat(expandedTagLines) * Self.tagRowHeight + CGFloat(expandedTagLines - 1) * Self.tagLineSpacing + Self.dateRowSpacing
        return Self.expandedHeight + notes + dates + tags + (expandedChecklistRows.map { CGFloat($0) * Self.checklistRowHeight } ?? 0)
    }

    /// 事件行：一行 16，灰底块两头各加 8 的内边距，最后一行下面再加到任务的空。
    private func eventHeight(ofRowAt index: Int) -> CGFloat {
        let row = rows[index]
        var height = Self.eventRowHeight
        if let block = row.eventBlock {
            if block == .first || block == .single { height += Self.eventBlockPadding }
            if block == .last || block == .single { height += Self.eventBlockPadding }
        }
        if row.eventEndsGroup { height += row.eventBlock == nil ? Self.eventGroupGap : Self.eventBlockGap }
        return height
    }

    /// 行下面多空的一段（算在行高里）：领域页里最后一个项目和第一个任务之间。
    func spaceBelow(rowAt index: Int) -> CGFloat {
        guard case .area = view, rows[index].projectProgress != nil, index + 1 < rows.count, rows[index + 1].kind == .task,
              rows[index + 1].projectProgress == nil else { return 0 }
        return Self.projectsGap
    }

    // MARK: 选择与展开

    /// 改变选择。多选或选中别的行时收起卡片，并返回需要提交的修改（UX02）。
    @discardableResult
    public mutating func select(_ ids: Set<String>) -> TaskEdit? {
        selectedIDs = ids.filter { id in rows.contains { $0.id == id && $0.kind == .task } }
        selectedHeading = ids.count == 1 ? ids.first.flatMap { id in rows.first { $0.id == id }?.headingID } : nil
        selectsMoreItems = ids == [Row.moreItemsID] && rows.contains(where: \.isMoreItems)
        guard let expandedID, selectedIDs != [expandedID] else { return nil }
        return collapse()
    }

    /// 展开一行；之前展开的行先收起，返回它需要提交的修改。
    @discardableResult
    public mutating func expand(_ id: String) -> TaskEdit? {
        guard let row = rows.first(where: { $0.id == id && $0.kind == .task }), id != expandedID else { return nil }
        let edit = collapse()
        expandedID = id
        draft = Draft(id: id, title: row.title, notes: row.notes, savedTitle: row.title, savedNotes: row.notes)
        selectedIDs = [id]
        selectsMoreItems = false
        return edit
    }

    /// 收起卡片，返回需要提交的修改。还空着的新任务直接丢掉：不入库、不占撤销。
    @discardableResult
    public mutating func collapse() -> TaskEdit? {
        let edit = saveDraft()
        expandedID = nil
        draft = nil
        if edit == nil, let pending {
            if let i = rows.firstIndex(where: { $0.id == pending.id }) {
                rows.remove(at: i)
                droppedRow = i
            }
            selectedIDs.remove(pending.id)
            self.pending = nil
        }
        return edit
    }

    /// 收起时丢掉的那一行空白新任务的下标（还没告诉表格）。控制器每次改完模型都要取走它并删掉表格里的那一行：
    /// 否则表格还以为有这一行，下一次点击问「这一行能不能选」时越界（用户 12-21 的崩溃）。
    public private(set) var droppedRow: Int?

    /// 控制器已经让表格删掉了这一行。
    public mutating func dropDroppedRow() { droppedRow = nil }

    /// ⌘N / Space：在 `after` 下面（没有选中时在第一个分组末尾）放一行空白新任务并展开。
    /// `heading` 是选中的分组标题（G2）：放在这个分组的最前面，入库时 `after` 是分组 ID（核心据此放进分组顶部）。
    /// `note`：放的是一条新笔记（N31）。
    /// 返回之前展开的行需要提交的修改。
    @discardableResult
    public mutating func insertPending(after: TaskID?, heading: String? = nil, note: Bool = false) -> TaskEdit? {
        let edit = collapse()
        pendingSeq += 1
        let id = "new:\(pendingSeq)"
        var row = Row(id: id, title: "")
        row.isNote = note
        let index: Int
        var after = after
        // 领域页的计划、某天组（N8）：新任务没有日期，放在现在的项的最后（不然存下来后会跳出这一组）。
        let anchorSection = after.flatMap { a in rows.first { $0.id == a }?.section } ?? rows.first?.section
        if heading == nil, let anchorSection, Self.isLaterSection(anchorSection) {
            let last = rows.lastIndex { $0.section == .plain && $0.kind == .task }
            row.section = .plain
            index = last.map { $0 + 1 } ?? 0
            after = last.map { rows[$0].id }
        } else if let heading, let i = rows.firstIndex(where: { $0.headingID == heading }) {
            row.section = rows[i].section
            index = i + 1
            after = heading
        } else if let after, let i = rows.firstIndex(where: { $0.id == after }) {
            row.section = rows[i].section
            index = i + 1
        } else {
            let first = rows.first?.section ?? .plain
            row.section = first
            index = rows.lastIndex { $0.section == first }.map { $0 + 1 } ?? (rows.first?.kind == .header ? 1 : 0)
        }
        rows.insert(row, at: min(index, rows.count))
        pending = (id, after)
        expandedID = id
        draft = Draft(id: id, title: "", notes: "", savedTitle: "", savedNotes: "")
        selectedIDs = [id]
        selectedHeading = nil
        return edit
    }

    /// 新任务入库后：把占位 ID 换成核心给的 ID，卡片和草稿接着用。
    /// 如果入库的变更通知已经把真实行带进来（重查发生在 create 返回之前），同一个任务就有两行：
    /// 保留用户正在编辑的占位行（换成真实 ID），删掉重复的真实行，返回它原来的下标，
    /// 让控制器只删这一行、不重建正在编辑的单元格。没有重复时返回 nil。
    @discardableResult
    public mutating func adopt(pending id: String, as real: TaskID) -> Int? {
        guard pending?.id == id else { return nil }
        pending = nil
        var removed: Int?
        if let i = rows.firstIndex(where: { $0.id == id }) {
            if let dup = rows.firstIndex(where: { $0.id == real }) {
                // 真实行带着核心算好的字段（今天星标、所属项目等），占位行带着用户的位置：
                // 用真实行的内容、占位行的位置和分组。
                var kept = rows[dup]
                kept.section = rows[i].section
                rows[i] = kept
                rows.remove(at: dup)
                removed = dup
            } else {
                let isNote = rows[i].isNote
                rows[i] = Row(id: real, title: rows[i].title).with(section: rows[i].section, notes: rows[i].notes)
                rows[i].isNote = isNote
            }
        }
        if expandedID == id { expandedID = real }
        if let d = draft, d.id == id {
            draft = Draft(id: real, title: d.title, notes: d.notes, savedTitle: d.savedTitle, savedNotes: d.savedNotes)
        }
        if selectedIDs.remove(id) != nil { selectedIDs.insert(real) }
        return removed
    }

    /// 卡片里的输入变化。不提交，等停输、失焦或收起时由 `saveDraft` 取出。
    public mutating func updateDraft(title: String?, notes: String?) {
        if let title { draft?.title = title }
        if let notes { draft?.notes = notes }
    }

    /// 取出未提交的修改并标记为已提交；没有修改返回 nil，所以同一份修改只会提交一次。
    public mutating func saveDraft() -> TaskEdit? {
        guard var d = draft else { return nil }
        let title = d.title != d.savedTitle ? d.title : nil
        let notes = d.notes != d.savedNotes ? d.notes : nil
        guard title != nil || notes != nil else { return nil }
        d.savedTitle = d.title
        d.savedNotes = d.notes
        draft = d
        if let i = rows.firstIndex(where: { $0.id == d.id }) {
            rows[i].title = d.title
            rows[i].notes = d.notes
        }
        if let pending, pending.id == d.id {
            var edit = TaskEdit(id: d.id, title: d.title, notes: d.notes, isNew: true, after: pending.after)
            edit.isNote = rows.first { $0.id == d.id }?.isNote ?? false
            return edit
        }
        return TaskEdit(id: d.id, title: title, notes: notes)
    }

    /// 数据源发来新结果后替换行，保留选择、展开和草稿。展开的行已经不在这个列表里时收起，
    /// 返回它未提交的修改（例如在别的窗口里被移走）。
    @discardableResult
    public mutating func replace(with other: TaskListModel) -> TaskEdit? {
        // 还没入库的新任务行在重查结果里没有：放回原位置，卡片不动。
        let pendingRow = pending.flatMap { p in rows.firstIndex { $0.id == p.id }.map { (p, $0, rows[$0]) } }
        let previous = rows
        rows = other.rows
        view = other.view
        restoreLeaving(previous: previous)
        if let (p, _, row) = pendingRow {
            // `after` 也可能是分组标题的 ID（在分组最前面新建，G2）。
            let at = p.after.flatMap { a in rows.firstIndex { $0.id == a || $0.headingID == a }.map { $0 + 1 } }
                ?? rows.lastIndex { $0.section == row.section }.map { $0 + 1 } ?? rows.count
            rows.insert(row, at: min(at, rows.count))
        }
        if pendingHeading != nil { layOutPendingHeading() }
        let ids = Set(taskRows.map(\.id))
        selectedIDs = selectedIDs.intersection(ids)
        if let h = selectedHeading, !rows.contains(where: { $0.headingID == h }) { selectedHeading = nil }
        if selectsMoreItems { selectsMoreItems = rows.contains(where: \.isMoreItems) }
        guard let expandedID else { return nil }
        if ids.contains(expandedID) {
            // 正在编辑的行显示草稿内容，不被查询结果覆盖
            if let d = draft, let i = rows.firstIndex(where: { $0.id == expandedID }) {
                rows[i].title = d.title
                rows[i].notes = d.notes
            }
            return nil
        }
        return collapse()
    }

    // MARK: 原地新建分组标题（N4）

    /// 还没入库的新分组标题（核心在名字回车时才建）：放在 `before` 这个分组前面（nil 在最后），
    /// `moving` 这几行任务显示在它下面。和核心建好后的样子一样。
    public struct PendingHeading: Equatable, Sendable {
        public let before: String?
        public let moving: [TaskID]
    }

    public static let pendingHeadingID = "new:heading"
    public private(set) var pendingHeading: PendingHeading?

    /// ⇧⌘N（Things：选中最后一项再新建，分组就在它下面）：在 `anchor` 下面放一行空的分组标题，
    /// 同一分组里 `anchor` 后面的任务归到新分组；`selection`（⌥⇧⌘N）时把选中的任务归进去，分组放在它们所在的分组后面。
    /// 没有 `anchor` 时放在最后。返回卡片需要提交的修改。
    @discardableResult
    public mutating func insertPendingHeading(anchor: TaskID?, selection: [TaskID]? = nil) -> TaskEdit? {
        let edit = collapse()
        removePendingHeading()
        let anchorRow = anchor.flatMap { a in rows.firstIndex { $0.id == a && $0.kind == .task } }
        let section = anchorRow.map { rows[$0].section }
        // 散放的任务在所有分组前面；新分组放在 anchor 所在分组的下一个分组前面。
        let headings = rows.compactMap(\.headingID)
        let before: String? = section.flatMap { section in
            let current: String? = if case .heading(let id, _) = section { id } else { nil }
            guard let current else { return headings.first }
            return headings.drop { $0 != current }.dropFirst().first
        }
        var moving: [TaskID]
        if let selection {
            moving = taskRows.map(\.id).filter { selection.contains($0) && !Self.isPendingID($0) }
        } else if let anchorRow, let section {
            moving = rows[(anchorRow + 1)...].prefix { $0.section == section }.filter { $0.kind == .task }.map(\.id)
        } else {
            moving = []
        }
        moving.removeAll(where: Self.isPendingID)
        pendingHeading = PendingHeading(before: anchorRow == nil ? nil : before, moving: moving)
        selectedIDs = []
        selectedHeading = nil
        layOutPendingHeading()
        return edit
    }

    /// 放弃（Esc、空名字）或入库后：去掉占位行，任务回到原来的分组（下一次重查给出真实的样子）。
    public mutating func removePendingHeading() {
        guard pendingHeading != nil else { return }
        pendingHeading = nil
        rows.removeAll { $0.headingID == Self.pendingHeadingID }
    }

    private mutating func layOutPendingHeading() {
        guard let pending = pendingHeading else { return }
        rows.removeAll { $0.headingID == Self.pendingHeadingID }
        let section = TaskSection.Kind.heading(id: Self.pendingHeadingID, title: "")
        var moved: [Row] = []
        for id in pending.moving {
            guard let i = rows.firstIndex(where: { $0.id == id && $0.kind == .task }) else { continue }
            var row = rows.remove(at: i)
            row.section = section
            moved.append(row)
        }
        let at = pending.before.flatMap { b in rows.firstIndex { $0.headingID == b } }
            ?? rows.firstIndex { $0.section == .logged } ?? rows.count
        var header = Row(id: "header:\(Self.pendingHeadingID)", title: "")
        header.kind = .header
        header.section = section
        header.sectionCount = moved.count
        rows.insert(contentsOf: [header] + moved, at: at)
    }

    // MARK: 移动

    /// 把 `ids` 移到 `toIndex`（NSTableView 的放置位置：目标行之前的下标，可以等于行数）。
    /// 多选不连续时，被移动的行保持它们在原列表里的相对顺序。分组标题不会被移动；
    /// 放在某个标题下面就进入那个分组。
    @discardableResult
    public mutating func move(ids: [String], toIndex: Int) -> MoveResult {
        let moving = Set(ids)
        let isMoving = { (row: Row) in row.kind == .task && moving.contains(row.id) }
        var movedRows = rows.filter(isMoving)
        // 放置位置之前有几行要被搬走，插入点就要往前挪几格
        let shift = rows.prefix(toIndex).filter(isMoving).count
        var remaining = rows.filter { !isMoving($0) }
        var insertAt = toIndex - shift
        // 第一个分组有标题时，放到最顶上等于放进第一个分组
        if insertAt == 0, remaining.first?.kind == .header { insertAt = 1 }

        let section = insertAt > 0 ? remaining[insertAt - 1].section : (remaining.first?.section ?? .plain)
        for i in movedRows.indices { movedRows[i].section = section }
        remaining.insert(contentsOf: movedRows, at: insertAt)
        rows = remaining

        let previous = insertAt > 0 ? rows[insertAt - 1] : nil
        let end = insertAt + movedRows.count
        let next = end < rows.count ? rows[end] : nil
        return MoveResult(ids: movedRows.map(\.id),
                          before: next?.kind == .task ? next?.id : nil,
                          after: previous?.kind == .task ? previous?.id : nil,
                          section: section)
    }

    /// 别的窗口拖来的任务（N3）：作为行插在 `index`（NSTableView 的放置位置），接着照常 `move(ids:toIndex:)`，
    /// 分组和相邻行就和在这个列表里拖过来的一样。
    public mutating func insertRows(_ new: [Row], at index: Int) {
        guard !new.isEmpty else { return }
        let at = min(max(index, 0), rows.count)
        var inserted = new
        let section = at > 0 ? rows[at - 1].section : (rows.first?.section ?? .plain)
        for i in inserted.indices { inserted[i].section = section }
        rows.insert(contentsOf: inserted, at: at)
    }

    /// 放在 `index` 处（NSTableView 的放置位置）会进入哪个分组，拖动时用来高亮目标分组标题。
    public func section(forDropAt index: Int) -> TaskSection.Kind {
        if index > 0, index <= rows.count { return rows[index - 1].section }
        return rows.first?.section ?? .plain
    }

    /// 按列表顺序排列的选中任务，批量命令用。还没入库的新任务行不算。
    public var orderedSelection: [TaskID] {
        taskRows.map(\.id).filter { selectedIDs.contains($0) && !Self.isPendingID($0) }
    }

    /// ⌘↑ / ⌘↓：与把这批行拖到上一行之上、下一行之下完全相同（UI06、UX11）。
    /// 越过分组标题就进入相邻分组。已在最边上时返回 nil。
    @discardableResult
    public mutating func nudge(_ ids: [String], by direction: Int) -> MoveResult? {
        let indices = rows.indices.filter { rows[$0].kind == .task && ids.contains(rows[$0].id) }
        guard let first = indices.first, let last = indices.last else { return nil }
        let target = direction < 0 ? first - 1 : last + 2
        guard target >= 0, target <= rows.count, direction < 0 || last + 1 < rows.count else { return nil }
        return moveIfChanged(ids, toIndex: target)
    }

    /// ⌥⌘↑ / ⌥⌘↓：移到所在分组的顶部或底部。
    @discardableResult
    public mutating func moveToEdge(_ ids: [String], top: Bool) -> MoveResult? {
        guard let first = rows.first(where: { $0.kind == .task && ids.contains($0.id) }) else { return nil }
        let inSection = rows.indices.filter { rows[$0].section == first.section }
        guard let lo = inSection.first, let hi = inSection.last else { return nil }
        let start = rows[lo].kind == .header ? lo + 1 : lo
        return moveIfChanged(ids, toIndex: top ? start : hi + 1)
    }

    private mutating func moveIfChanged(_ ids: [String], toIndex: Int) -> MoveResult? {
        let before = rows
        let result = move(ids: ids, toIndex: toIndex)
        return rows == before ? nil : result
    }

    /// 读屏播报的新位置，例如「回复邮件，今晚第 2 项，共 3 项」（ui-design.md §9 第 3 条）。
    public func positionDescription(of id: String) -> String? {
        guard let row = rows.first(where: { $0.id == id }) else { return nil }
        let siblings = taskRows.filter { $0.section == row.section }
        guard let index = siblings.firstIndex(where: { $0.id == id }) else { return nil }
        let group = rows.first { $0.kind == .header && $0.section == row.section }?.title ?? ""
        return L10n.format("list.position", row.title, group, index + 1, siblings.count)
    }
}

/// 列表里的「显示 / 隐藏…」开关（L3，Things）。`rawValue` 记在 `expandedGroups` 里。
public enum ListToggle: String, Sendable {
    /// 项目、领域里以后的项（⇧⌘E）：全局偏好，所有项目、领域共用。
    case later = "toggle:later"
    /// 项目页最后的已归档任务。
    case logged = "toggle:logged"
    /// 某天里活动项目的某天任务。
    case activeProjects = "toggle:active_projects"

    func title(open: Bool, hidden: Int) -> String {
        switch self {
        case .later: open ? L10n["later.hide"] : L10n.format("later.show", hidden)
        case .logged: L10n[open ? "list.hide_logged_items" : "list.show_logged_items"]
        case .activeProjects: L10n[open ? "list.hide_active_projects" : "list.show_active_projects"]
        }
    }
}
