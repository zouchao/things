// 内存模拟端：只用来驱动界面，B2 交付后换成真实核心。
// 视图成员按 ViewRules（requirements.md §2.2）推导，入日志按 §2.3，排序用浮点排序值，
// 与 design.md §3 的 sort_order / today_order 同形，方便对照核心的行为。

import Foundation

/// 设置「移入日志」（requirements.md §2.3）。
public enum LogMode: Sendable {
    case immediate, nextDay, manual
}

@MainActor
public final class MockTaskStore: TaskStore {
    struct Item {
        let id: TaskID
        var title: String
        var notes: String
        var status: TaskStatus = .open
        var when: When
        var deadline: LocalDay?
        var container: Container
        var sortOrder: Double
        var todayOrder: Double?
        var closedDay: LocalDay?
        var closedSeq = 0
        var logged = false
        var trashed = false
    }

    struct Project {
        let id: String
        var title: String
        var areaID: String?
        var when: When
        var status: TaskStatus = .open
    }

    /// 一次 `edit` 调用，测试用它确认"只提交一次、只改原任务"。
    public struct EditRecord: Equatable, Sendable {
        public let id: TaskID
        public let title: String?
        public let notes: String?

        public init(id: TaskID, title: String?, notes: String?) {
            self.id = id
            self.title = title
            self.notes = notes
        }
    }

    public private(set) var today: LocalDay
    public let logMode: LogMode
    /// 成功提交的命令数（一个命令 = 一个撤销组）。
    public private(set) var commandCount = 0
    public private(set) var edits: [EditRecord] = []

    private var items: [TaskID: Item] = [:]
    private var projects: [Project] = []
    private var areas: [AreaSummary] = []
    private var nextID = 1
    private var nextSort = 1.0
    private var closeSeq = 0
    private var revision: UInt64 = 0
    private var listeners: [(UInt64, @MainActor (StoreChange) -> Void)] = []
    private var nextToken: UInt64 = 1

    public init(today: LocalDay, logMode: LogMode = .nextDay) {
        self.today = today
        self.logMode = logMode
    }

    // MARK: 准备数据（不属于协议，真实核心里是项目/领域命令）

    @discardableResult
    public func addArea(_ title: String) -> String {
        let id = "a\(takeID())"
        areas.append(AreaSummary(id: id, title: title))
        return id
    }

    @discardableResult
    public func addProject(_ title: String, area: String? = nil, when: When = .anytime) -> String {
        let id = "p\(takeID())"
        projects.append(Project(id: id, title: title, areaID: area, when: when))
        return id
    }

    /// 测试与演示：直接读一行。
    public func task(_ id: TaskID) throws -> TaskRow {
        guard let item = items[id] else { throw StoreError.notFound(id) }
        return row(item)
    }

    /// 模拟 DayClock：跨零点、唤醒后推进本地日（design.md §4.2）。
    public func advance(to day: LocalDay) {
        let before = allViews()
        today = day
        if logMode == .nextDay {
            for (id, item) in items where item.status != .open && !item.logged {
                if let closed = item.closedDay, closed < day { items[id]?.logged = true }
            }
        }
        let after = allViews()
        var views = Set<ViewID>()
        for id in Set(before.keys).union(after.keys) where before[id] != after[id] {
            views.formUnion(before[id] ?? [])
            views.formUnion(after[id] ?? [])
        }
        // 计划视图的分组随日期变化，今天的计数也一样，总是重查
        views.formUnion([.today, .upcoming])
        publish(ids: Set(items.keys), views: views)
    }

    // MARK: 查询

    public func query(_ view: ViewID) throws -> ViewResult {
        try validate(view)
        let members = items.values.filter { facts($0).map { ViewRules.views(for: $0, today: today).contains(view) } ?? false }
        let sections: [TaskSection]
        switch view {
        case .today:
            let sorted = members.sorted { todayKey($0) < todayKey($1) }
            let evening = sorted.filter { ViewRules.isEvening($0.when, today: today) }
            let plain = sorted.filter { !ViewRules.isEvening($0.when, today: today) }
            sections = [TaskSection(kind: .plain, rows: plain.map(row))]
                + (evening.isEmpty ? [] : [TaskSection(kind: .evening, rows: evening.map(row))])
        case .upcoming:
            sections = upcomingSections(members)
        case .logbook:
            let sorted = members.sorted { ($0.closedDay!, $0.closedSeq) > ($1.closedDay!, $1.closedSeq) }
            var groups: [TaskSection] = []
            for item in sorted {
                if groups.last?.kind == .closedOn(item.closedDay!) {
                    groups[groups.count - 1].rows.append(row(item))
                } else {
                    groups.append(TaskSection(kind: .closedOn(item.closedDay!), rows: [row(item)]))
                }
            }
            sections = groups
        default:
            sections = [TaskSection(kind: .plain, rows: members.sorted { $0.sortOrder < $1.sortOrder }.map(row))]
        }
        return ViewResult(view: view, title: title(of: view), sections: sections)
    }

    public func sidebar() throws -> SidebarSnapshot {
        var counts: [ViewID: Int] = [:]
        for item in items.values where item.status == .open {
            for view in facts(item).map({ ViewRules.views(for: $0, today: today) }) ?? [] {
                counts[view, default: 0] += 1
            }
        }
        for view in ViewID.system where counts[view] == nil { counts[view] = 0 }
        // 休眠或已关闭的项目不在侧边栏；无领域的项目在前，其余按领域顺序
        let visible = projects.filter { $0.status == .open && !isDormant($0) }
        let ordered = visible.filter { $0.areaID == nil }
            + areas.flatMap { area in visible.filter { $0.areaID == area.id } }
        let summaries = ordered.map { p in
            let children = items.values.filter { $0.container == .project(p.id) && !$0.trashed }
            return ProjectSummary(id: p.id, title: p.title, areaID: p.areaID,
                                  openCount: children.filter { $0.status == .open }.count,
                                  doneCount: children.filter { $0.status == .completed }.count)
        }
        return SidebarSnapshot(counts: counts, projects: summaries, areas: areas)
    }

    // MARK: 命令

    public func create(title: String, notes: String, in view: ViewID, after: TaskID?) throws -> TaskID {
        try validate(view)
        guard view.allowsCreate else { throw StoreError.invalid("cannot create in \(view)") }
        if let after, items[after] == nil { throw StoreError.notFound(after) }
        let when: When
        var container = Container.none
        switch view {
        case .inbox: when = .inbox
        case .today: when = .on(today, evening: false)
        case .upcoming: when = .on(today.adding(days: 1), evening: false)
        case .someday: when = .someday
        case .project(let id): when = .anytime; container = .project(id)
        case .area(let id): when = .anytime; container = .area(id)
        default: when = .anytime
        }
        let id = "t\(takeID())"
        let before = viewsOf([])
        items[id] = Item(id: id, title: title, notes: notes, when: when, container: container, sortOrder: takeSort())
        if let after, view.allowsManualOrder {
            let result = try query(view)
            if let section = result.sections.first(where: { $0.rows.contains { $0.id == after } }) {
                let rows = section.rows.map(\.id).filter { $0 != id }
                let next = rows.firstIndex(of: after).flatMap { $0 + 1 < rows.count ? rows[$0 + 1] : nil }
                reorder([id], in: view, section: section.kind, after: after, before: next)
            }
        }
        commit(ids: [id], before: before)
        return id
    }

    public func edit(_ id: TaskID, title: String?, notes: String?) throws {
        guard items[id] != nil else { throw StoreError.notFound(id) }
        let before = viewsOf([id])
        if let title { items[id]?.title = title }
        if let notes { items[id]?.notes = notes }
        edits.append(EditRecord(id: id, title: title, notes: notes))
        commit(ids: [id], before: before)
    }

    public func setStatus(_ ids: [TaskID], _ status: TaskStatus) throws {
        try validate(ids)
        let before = viewsOf(ids)
        for id in ids {
            guard var item = items[id] else { continue }
            if status == .open {
                item.status = .open
                item.closedDay = nil
                item.logged = false
            } else if item.status != status {
                item.status = status
                item.closedDay = today
                closeSeq += 1
                item.closedSeq = closeSeq
                item.logged = logMode == .immediate
            }
            items[id] = item
        }
        commit(ids: Set(ids), before: before)
    }

    public func setWhen(_ ids: [TaskID], _ when: When) throws {
        try validate(ids)
        // 收件箱是"未整理"，不是排期；回收件箱用 move(to: .inbox)
        guard when != .inbox else { throw StoreError.invalid("use move(to: .inbox) to unfile") }
        let before = viewsOf(ids)
        for id in ids { items[id]?.when = when }
        commit(ids: Set(ids), before: before)
    }

    public func setDeadline(_ ids: [TaskID], _ deadline: LocalDay?) throws {
        try validate(ids)
        let before = viewsOf(ids)
        for id in ids {
            items[id]?.deadline = deadline
            // Daybook 边界：仅给收件箱项设截止日时转为随时
            if deadline != nil, items[id]?.when == .inbox { items[id]?.when = .anytime }
        }
        commit(ids: Set(ids), before: before)
    }

    public func move(_ ids: [TaskID], in view: ViewID, to section: TaskSection.Kind,
                     after: TaskID?, before next: TaskID?) throws {
        try validate(ids)
        try validate(view)
        let before = viewsOf(ids)
        switch (view, section) {
        case (.upcoming, .day), (.upcoming, .month):
            let start = ViewRules.startDay(droppingInto: section, today: today)!
            for id in ids {
                let evening = if case .on(_, let e) = items[id]!.when { e } else { false }
                items[id]?.when = .on(start, evening: evening && start == today)
            }
        case (.today, .evening), (.today, .plain):
            let evening = section == .evening
            for id in ids {
                switch items[id]!.when {
                case .on(let day, _) where day <= today:
                    items[id]?.when = .on(today, evening: evening)
                case .on:
                    // 截止日带进今天的未来项：拖进今晚也就是今天开始
                    if evening { items[id]?.when = .on(today, evening: true) }
                default:
                    if evening { items[id]?.when = .on(today, evening: true) }
                }
            }
            reorder(ids, in: view, section: section, after: after, before: next)
        case (_, .plain) where view.allowsManualOrder:
            reorder(ids, in: view, section: section, after: after, before: next)
        default:
            throw StoreError.invalid("cannot reorder in \(view)")
        }
        commit(ids: Set(ids), before: before)
    }

    public func move(_ ids: [TaskID], to destination: MoveDestination) throws {
        try validate(ids)
        switch destination {
        case .project(let p): guard projects.contains(where: { $0.id == p }) else { throw StoreError.notFound(p) }
        case .area(let a): guard areas.contains(where: { $0.id == a }) else { throw StoreError.notFound(a) }
        default: break
        }
        let before = viewsOf(ids)
        for id in ids {
            guard var item = items[id] else { continue }
            if destination != .trash { item.trashed = false }
            switch destination {
            case .inbox:
                item.when = .inbox
                item.container = .none
            case .today:
                if case .on(let day, let evening) = item.when, day == today {
                    item.when = .on(today, evening: evening)
                } else {
                    item.when = .on(today, evening: false)
                }
            case .anytime: item.when = .anytime
            case .someday: item.when = .someday
            case .trash: item.trashed = true
            case .project(let p):
                item.container = .project(p)
                item.sortOrder = takeSort()
                if item.when == .inbox { item.when = .anytime }
            case .area(let a):
                item.container = .area(a)
                item.sortOrder = takeSort()
                if item.when == .inbox { item.when = .anytime }
            }
            items[id] = item
        }
        commit(ids: Set(ids), before: before)
    }

    public func archiveCompleted() throws {
        let pending = items.values.filter { $0.status != .open && !$0.logged }.map(\.id)
        let before = viewsOf(pending)
        for id in pending { items[id]?.logged = true }
        commit(ids: Set(pending), before: before)
    }

    // MARK: 变更

    public func subscribe(_ listener: @escaping @MainActor (StoreChange) -> Void) -> UInt64 {
        let token = nextToken
        nextToken += 1
        listeners.append((token, listener))
        return token
    }

    @discardableResult
    public func unsubscribe(_ token: UInt64) -> Bool {
        let count = listeners.count
        listeners.removeAll { $0.0 == token }
        return listeners.count != count
    }

    // MARK: 内部

    private func takeID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    private func takeSort() -> Double {
        defer { nextSort += 1 }
        return nextSort
    }

    private func validate(_ ids: [TaskID]) throws {
        guard !ids.isEmpty else { throw StoreError.invalid("no tasks given") }
        if let missing = ids.first(where: { items[$0] == nil }) { throw StoreError.notFound(missing) }
    }

    private func validate(_ view: ViewID) throws {
        switch view {
        case .project(let p) where !projects.contains { $0.id == p }: throw StoreError.notFound(p)
        case .area(let a) where !areas.contains { $0.id == a }: throw StoreError.notFound(a)
        default: break
        }
    }

    private func isDormant(_ project: Project) -> Bool {
        switch project.when {
        case .someday: true
        case .on(let day, _): day > today
        default: false
        }
    }

    private func facts(_ item: Item) -> TaskFacts? {
        var facts = TaskFacts(when: item.when, deadline: item.deadline, container: item.container,
                              status: item.status, closedDay: item.status == .open ? nil : item.closedDay,
                              logged: item.logged, trashed: item.trashed)
        if case .project(let p) = item.container, let project = projects.first(where: { $0.id == p }) {
            facts.parentDormant = isDormant(project)
            facts.parentClosed = project.status != .open
        }
        return facts
    }

    private func views(of item: Item) -> Set<ViewID> {
        facts(item).map { ViewRules.views(for: $0, today: today) } ?? []
    }

    private func allViews() -> [TaskID: Set<ViewID>] {
        items.mapValues(views(of:))
    }

    private func viewsOf(_ ids: [TaskID]) -> Set<ViewID> {
        Set(ids.compactMap { items[$0] }.flatMap(views(of:)))
    }

    private func commit(ids: Set<TaskID>, before: Set<ViewID>) {
        commandCount += 1
        let after = Set(ids.compactMap { items[$0] }.flatMap(views(of:)))
        publish(ids: ids, views: before.union(after))
    }

    private func publish(ids: Set<TaskID>, views: Set<ViewID>) {
        revision += 1
        let change = StoreChange(revision: revision, ids: ids, views: views)
        for (_, listener) in listeners { listener(change) }
    }

    private func todayKey(_ item: Item) -> (Double, Double) {
        // 和 design.md §4.1 一样：有 today_order 的在前，其余按容器顺序
        (item.todayOrder ?? .greatestFiniteMagnitude, item.sortOrder)
    }

    /// 把 `ids` 放到 `after` 与 `before` 之间，只改这个视图使用的排序值。
    private func reorder(_ ids: [TaskID], in view: ViewID, section: TaskSection.Kind, after: TaskID?, before: TaskID?) {
        let isToday = view == .today
        if isToday {
            // 第一次在今天排序时把当前顺序固定下来，之后项目内排序不再影响今天（T08）
            let current = (try? query(.today).rows.map(\.id)) ?? []
            for (offset, id) in current.enumerated() { items[id]?.todayOrder = Double(offset) }
        }
        func key(_ id: TaskID) -> Double { isToday ? items[id]!.todayOrder! : items[id]!.sortOrder }

        let moving = ids.sorted { a, b in
            // 被移动的行保持它们在列表里的相对顺序
            isToday ? todayKey(items[a]!) < todayKey(items[b]!) : items[a]!.sortOrder < items[b]!.sortOrder
        }
        let sectionRows = ((try? query(view).sections.first { $0.kind == section }?.rows.map(\.id)) ?? [])
            .filter { !ids.contains($0) }
        let n = Double(moving.count)
        let lo: Double
        let hi: Double
        switch (after.map(key), before.map(key)) {
        case let (a?, b?): lo = a; hi = b
        case let (a?, nil): lo = a; hi = a + n + 1
        case let (nil, b?): lo = b - n - 1; hi = b
        case (nil, nil):
            lo = sectionRows.last.map(key) ?? (isToday ? 0 : nextSort)
            hi = lo + n + 1
        }
        for (i, id) in moving.enumerated() {
            let value = lo + (hi - lo) * Double(i + 1) / (n + 1)
            if isToday { items[id]?.todayOrder = value } else { items[id]?.sortOrder = value }
        }
    }

    private func upcomingSections(_ members: [Item]) -> [TaskSection] {
        var byKind: [TaskSection.Kind: [Item]] = [:]
        for item in members {
            guard let facts = facts(item), let day = ViewRules.upcomingDay(for: facts, today: today) else { continue }
            byKind[ViewRules.upcomingSection(for: day, today: today), default: []].append(item)
        }
        // 未来 7 天总是逐日显示；当前月之后两个月即使为空也留一个放置目标（ui-design.md §5.14）
        var kinds = (1...7).map { TaskSection.Kind.day(today.adding(days: $0)) }
        let months = Set(byKind.keys.compactMap { kind -> LocalDay? in
            if case .month(let m) = kind { return m }
            return nil
        }).union([today.firstOfMonth.adding(months: 1), today.firstOfMonth.adding(months: 2)])
        kinds += months.sorted().map { .month($0) }
        return kinds.map { kind in
            let rows = (byKind[kind] ?? []).sorted { a, b in
                (upcomingStart(a), a.sortOrder) < (upcomingStart(b), b.sortOrder)
            }
            return TaskSection(kind: kind, rows: rows.map(row))
        }
    }

    private func upcomingStart(_ item: Item) -> LocalDay {
        facts(item).flatMap { ViewRules.upcomingDay(for: $0, today: today) } ?? today
    }

    private func title(of view: ViewID) -> String {
        switch view {
        case .inbox: "收件箱"
        case .today: "今天"
        case .upcoming: "计划"
        case .anytime: "随时"
        case .someday: "某天"
        case .logbook: "日志"
        case .trash: "垃圾箱"
        case .project(let p): projects.first { $0.id == p }?.title ?? ""
        case .area(let a): areas.first { $0.id == a }?.title ?? ""
        }
    }

    private func row(_ item: Item) -> TaskRow {
        let containerTitle: String? = switch item.container {
        case .none: nil
        case .project(let p): projects.first { $0.id == p }?.title
        case .area(let a): areas.first { $0.id == a }?.title
        }
        return TaskRow(id: item.id, title: item.title, notes: item.notes, status: item.status, when: item.when,
                       deadline: item.deadline, container: item.container, containerTitle: containerTitle,
                       isInToday: views(of: item).contains(.today))
    }
}
