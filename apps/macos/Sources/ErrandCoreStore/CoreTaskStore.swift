// 真实数据源：TaskStore 契约（B3 报告 §4）接到 Rust 核心（ErrandCore，经 UniFFI）。
// 只做类型转换，规则全在核心里（design.md §2 第 1 点）：视图成员、分组、排序、入日志、DayClock。
//
// 线程：TaskStore 在主线程调用；核心的调用都是同步的（内部有锁），命令的变更通知在发命令的线程上
// 同步回调，所以主线程发的命令在返回前就通知完了（侧边栏计数同一轮刷新，T02）。别的线程
// （后台导入、将来的同步）来的变更切回主线程再转成 StoreChange。

import ErrandCore
import ErrandStore
import Foundation

@MainActor
public final class CoreTaskStore: TaskStore {
    nonisolated let core: ErrandCore
    private var listeners: [(UInt64, @MainActor (StoreChange) -> Void)] = []
    private var nextToken: UInt64 = 1
    private var bridge: ListenerBridge?
    private var bridgeToken: UInt64?
    /// 最近一次已投递的变更 revision；命令返回的 revision 也记在这里。
    public private(set) var revision: UInt64 = 0

    init(core: ErrandCore) {
        self.core = core
        let bridge = ListenerBridge(owner: self)
        self.bridge = bridge
        bridgeToken = core.subscribe(listener: bridge)
    }

    /// 打开（或新建）磁盘库：迁移、收尾被打断的恢复（B1）。`today` 为 nil 时跟随系统时钟（应用用这个）。
    public static func open(at url: URL, today: LocalDay? = nil) throws -> CoreTaskStore {
        try wrap { CoreTaskStore(core: try ErrandCore.open(path: url.path, day: today?.description)) }
    }

    /// 打开时原来的库因结构和这个版本不兼容（正式版之前的旧库）被移到了哪里（N10）；没有移是 nil。
    /// 原位置已经是一个新的空库，旧文件留着不删。
    public var setAsideLibrary: URL? {
        core.setAsideLibrary().map { URL(fileURLWithPath: $0) }
    }

    /// 只读打开一个已经存在的库（N42：小组件读共享容器里的副本）。查询照常，写命令抛 `storage`；
    /// 不新建、不迁移、不动文件。`today` 为 nil 时跟随系统时钟。
    public static func openReadOnly(at url: URL, today: LocalDay?) throws -> CoreTaskStore {
        try wrap { CoreTaskStore(core: try ErrandCore.openReadOnly(path: url.path, day: today?.description)) }
    }

    /// 把当前库完整地写一份到 `to`（N42：发布给小组件的副本）。原库照常读写。
    public func writeCopy(to url: URL) throws {
        try Self.wrap { try core.writeCopy(to: url.path) }
    }

    /// 内存库，时钟停在 `today`：测试用；`advance(to:)` 推进。
    public static func inMemory(today: LocalDay) throws -> CoreTaskStore {
        try wrap { CoreTaskStore(core: try ErrandCore.openInMemory(day: today.description, time: "09:00")) }
    }

    /// 应用退出或窗口销毁时调用：断开核心的回调。
    public func close() {
        if let bridgeToken { _ = core.unsubscribe(token: bridgeToken) }
        bridgeToken = nil
        bridge = nil
        listeners.removeAll()
    }

    // MARK: TaskStore

    public var today: LocalDay { LocalDay(core.today()) ?? LocalDay.today() }

    public func query(_ view: ViewID) throws -> ViewResult {
        switch view {
        case .tag, .deadlines, .tomorrow, .day, .notes, .loggedProjects, .items: return try page(view, filter: ListFilter()).result
        default: break
        }
        if view == .repeating {
            let today = self.today
            let sections = try Self.wrap { try core.repeatingList() }
            return ViewResult(view: view, title: "", sections: sections.map { Self.section($0, today: today) })
        }
        if view == .allProjects {
            let today = self.today
            let sections = try Self.wrap { try core.allProjects() }
            return ViewResult(view: view, title: "", sections: sections.map { Self.section($0, today: today) })
        }
        let sections = try Self.wrap { try core.view(key: Self.viewKey(view)) }
        let today = self.today
        return ViewResult(view: view, title: try title(of: view), sections: sections.map { Self.section($0, today: today) })
    }

    public func sidebar() throws -> SidebarSnapshot {
        let s = try Self.wrap { try core.sidebar() }
        var counts: [ViewID: Int] = [:]
        for c in s.counts { if let v = ViewID(key: c.view) { counts[v] = Int(c.count) } }
        return SidebarSnapshot(
            counts: counts,
            projects: s.projects.map(Self.project),
            areas: s.areas.map { AreaSummary(id: $0.id, title: $0.title, tagIDs: $0.tagIds) },
            todayDue: Int(s.todayDue),
            inboxDue: Int(s.inboxDue),
            laterProjects: s.laterProjects.map(Self.project),
            trashCount: Int(s.trashItems))
    }

    static func project(_ p: FfiProject) -> ProjectSummary {
        ProjectSummary(id: p.id, title: p.title, areaID: p.areaId, openCount: Int(p.open), doneCount: Int(p.completed),
                       deadline: p.deadline.flatMap(LocalDay.init), isSomeday: p.someday, isClosed: p.closed)
    }

    public func create(title: String, notes: String, in view: ViewID, after: TaskID?) throws -> TaskID {
        try create(.create(title: title, notes: notes, target: try createTarget(view), after: Self.neighbour(after)))
    }

    /// 列表里的笔记（N31）。
    public func createNote(title: String, notes: String, in view: ViewID, after: TaskID?) throws -> TaskID {
        try create(.createNote(title: title, notes: notes, target: try createTarget(view), after: Self.neighbour(after)))
    }

    /// 新建目标（N57：类型化，不再拼 `day:<日期>` / `project:<id>` 字符串交给核心解析）。
    func createTarget(_ view: ViewID) throws -> FfiCreateTarget {
        switch view {
        case .inbox: return .inbox
        case .today: return .today
        case .upcoming: return .upcoming
        case .anytime: return .anytime
        case .someday: return .someday
        case .project(let id): return .project(id: id)
        case .area(let id): return .area(id: id)
        case .heading(let id): return .heading(id: id)
        case .tomorrow, .day:
            guard let day = view.day(today: today) else { break }
            return .on(date: day.description)
        case .logbook, .trash, .tag, .repeating, .deadlines, .allProjects, .loggedProjects, .notes, .items, .jira, .teams, .calendar:
            break
        }
        throw StoreError.invalid("cannot create in \(view)")
    }

    /// 手动排序的列表（N57）。和 `createTarget` 是两套封闭集合：计划、日志、标签结果等不能排序。
    func orderList(_ view: ViewID) throws -> FfiOrderList {
        switch view {
        case .inbox: return .inbox
        case .today: return .today
        case .anytime: return .anytime
        case .someday: return .someday
        case .project(let id): return .project(id: id)
        case .area(let id): return .area(id: id)
        case .heading(let id): return .heading(id: id)
        case .tomorrow, .day:
            guard let day = view.day(today: today) else { break }
            return .on(date: day.description)
        case .upcoming, .logbook, .trash, .tag, .repeating, .deadlines, .allProjects, .loggedProjects, .notes, .items, .jira, .teams, .calendar:
            break
        }
        throw StoreError.invalid("cannot reorder in \(view)")
    }

    /// 重复的下一期（`模板ID@期次`）没有对应的任务，不能当邻居；它总在一天的最后，没有邻居就是放在它前面。
    static func neighbour(_ id: TaskID?) -> TaskID? {
        id.flatMap { forecastKey($0) == nil ? $0 : nil }
    }

    private func create(_ command: FfiCommand) throws -> TaskID {
        let outcome = try execute(command)
        // 空白新建不入库（UX01）：界面照常展开卡片，等有了标题再建。没有 ID 就是没建。
        guard let id = outcome.createdId else { throw StoreError(code: "unchanged", message: "blank to-do was not stored") }
        return id
    }

    public func edit(_ id: TaskID, title: String?, notes: String?) throws {
        try execute(.edit(id: id, title: title, notes: notes))
    }

    public func setStatus(_ ids: [TaskID], _ status: TaskStatus) throws {
        switch status {
        case .open: try execute(.reopen(ids: ids))
        case .completed:
            // 计划视图里的预测行没有对应的任务：勾选即「按期次取出或建副本 + 完成」（C1）。
            // 是不是预测行、是哪一期，由核心合成的行说（N56），不在这里解析 ID。
            if ids.count == 1,
               let badge = Self.repeatBadge(try Self.wrap({ try core.itemOrForecast(id: ids[0]) })),
               case .forecast(let template, let day) = badge {
                try execute(.completeOccurrence(id: template, date: day.description))
            } else {
                try execute(.complete(ids: ids))
            }
        case .canceled: try execute(.cancel(ids: ids))
        }
    }

    public func setWhen(_ ids: [TaskID], _ when: When) throws { try redate(ids, .when(when)) }

    public func setDeadline(_ ids: [TaskID], _ deadline: LocalDay?) throws {
        if let deadline {
            try execute(.setDeadline(ids: ids, deadline: deadline.description))
        } else {
            try execute(.clearDeadline(ids: ids))
        }
    }

    public func move(_ ids: [TaskID], in view: ViewID, to section: TaskSection.Kind,
                     after: TaskID?, before: TaskID?) throws {
        // 契约：被移动的行保持它们在列表里的相对顺序。核心按参数顺序放，所以先按当前顺序排好。
        let order = try query(view).rows.map(\.id)
        let ids = ids.sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
        if view == .upcoming, let day = section.plannedDay(today: today) {
            try setWhen(ids, .on(day, evening: false))
            return
        }
        switch (view, section) {
        // 今天只给一个邻居（K4）：分组的今天里，组内相邻的两行在今天的整体顺序里不一定相邻；
        // 「放在它前面 / 后面」在不分组时也一样。拖进别的领域、项目组只改今天的顺序，不改归属。
        case (.today, .evening), (.today, .eveningGroup):
            try execute(.reorder(ids: ids, list: .evening, after: before == nil ? after : nil, before: before))
        case (.today, .plain), (.today, .container):
            try execute(.reorder(ids: ids, list: .today, after: before == nil ? after : nil, before: before))
        case (.anytime, .plain), (.someday, .plain):
            // 随时、某天按领域和项目分组（F1）：每组单独排序，从别的组拖进来就移到那个领域或项目。
            let list: FfiOrderList = view == .anytime ? .anytimeGroup(group: nil) : .somedayGroup(group: nil)
            try execute(.reorder(ids: ids, list: list, after: after, before: before))
        case (.anytime, .container(let kind, let id, _)), (.someday, .container(let kind, let id, _)):
            let group = Self.orderGroup(kind, id: id)
            let list: FfiOrderList = view == .anytime ? .anytimeGroup(group: group) : .somedayGroup(group: group)
            try execute(.reorder(ids: ids, list: list, after: after, before: before))
        case (.project, .heading(let id, _)):
            try execute(.reorder(ids: ids, list: .heading(id: id), after: after, before: before))
        case (.tomorrow, .plain), (.day, .plain):
            // 从别的列表拖来的由核心改成这一天（N34），同一个撤销组。
            try execute(.reorder(ids: ids, list: try orderList(view), after: Self.neighbour(after), before: Self.neighbour(before)))
        case (_, .plain) where view.allowsManualOrder:
            try execute(.reorder(ids: ids, list: try orderList(view), after: after, before: before))
        default:
            throw StoreError.invalid("cannot reorder in \(view)")
        }
    }

    public func move(_ ids: [TaskID], to destination: MoveDestination) throws {
        switch destination {
        case .inbox: try execute(.move(ids: ids, to: .inbox))
        case .today: try setWhen(ids, .on(today, evening: false))
        case .anytime: try setWhen(ids, .anytime)
        case .someday: try setWhen(ids, .someday)
        case .trash: try execute(.delete(ids: ids))
        case .project(let id): try execute(.move(ids: ids, to: .project(id: id)))
        case .area(let id): try execute(.move(ids: ids, to: .area(id: id)))
        }
    }

    public func archiveCompleted() throws {
        try execute(.logCompleted)
    }

    public func subscribe(_ listener: @escaping @MainActor (StoreChange) -> Void) -> UInt64 {
        let token = nextToken
        nextToken += 1
        listeners.append((token, listener))
        return token
    }

    /// 订阅者个数：关掉多开的窗口后它要退订（M2 的测试）。
    public var listenerCount: Int { listeners.count }

    @discardableResult
    public func unsubscribe(_ token: UInt64) -> Bool {
        let count = listeners.count
        listeners.removeAll { $0.0 == token }
        return listeners.count != count
    }

    // MARK: 契约以外的核心命令

    @discardableResult
    public func createProject(_ title: String, area: String? = nil, when: When = .anytime) throws -> String {
        let outcome = try execute(.createProject(title: title, notes: "", area: area))
        guard let id = outcome.createdId else { throw StoreError.invalid("blank project title") }
        if when != .anytime { try setWhen([id], when) }
        return id
    }

    @discardableResult
    public func createArea(_ title: String) throws -> String {
        let outcome = try execute(.createArea(title: title))
        guard let id = outcome.createdId else { throw StoreError.invalid("blank area title") }
        return id
    }

    @discardableResult
    public func createHeading(_ title: String, in project: String) throws -> String {
        let outcome = try execute(.createHeading(project: project, title: title))
        guard let id = outcome.createdId else { throw StoreError.invalid("blank heading title") }
        return id
    }

    /// 原地新建的分组标题（N4）：名字回车时才建，放在 `before` 前面（nil 在最后），`ids` 移进去；一次撤销。
    @discardableResult
    public func createHeading(_ title: String, in project: String, before: String?, moving ids: [TaskID]) throws -> String {
        let outcome = try execute(.createHeadingAt(project: project, title: title, before: before, ids: ids))
        guard let id = outcome.createdId else { throw StoreError.invalid("blank heading title") }
        return id
    }

    /// 移到项目里的某个分组标题下（放在末尾）。
    public func move(_ ids: [TaskID], toHeading heading: String) throws {
        try execute(.move(ids: ids, to: .heading(id: heading)))
    }

    /// 截止日期 ±1 天 / ±1 周（⌃. ⌃, ⌃⇧. ⌃⇧,）。
    public func shiftDeadline(_ ids: [TaskID], days: Int) throws {
        try execute(.shiftDeadline(ids: ids, step: Self.step(days)))
    }

    private static func step(_ days: Int) -> FfiDayStep {
        switch days {
        case 1: .nextDay
        case -1: .prevDay
        case 7: .nextWeek
        default: .prevWeek
        }
    }

    /// 一行的当前值（含版本号）。
    public func task(_ id: TaskID) throws -> TaskRow {
        Self.row(try Self.wrap { try core.item(id: id) }, today: today)
    }

    /// 选中行的当前值：预测行（`模板ID@期次`）没有对应的任务，核心用模板的内容和这一期的日子合成
    /// （提前天数、截止日、提醒都在核心算，N56）；模板的日子是它下一期的（改日期作用于那一期，N27），
    /// 核心只读它自己那条规则。
    public func row(of id: TaskID) throws -> TaskRow {
        var row = Self.row(try Self.wrap { try core.itemOrForecast(id: id) }, today: today)
        if row.repeatBadge?.isTemplate == true,
           let next = try Self.wrap({ try core.nextAppear(id: id) }).flatMap(LocalDay.init) {
            row.when = .on(next, evening: false)
        }
        return row
    }

    /// 显示简介（N26）：创建、修改、完成或取消、归档、回收的时间，只读。
    public func itemInfo(_ id: TaskID) throws -> ItemInfo {
        let i = try Self.wrap { try core.itemInfo(id: id) }
        func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }
        let flags = Self.itemFlags(from: i.kind)
        var info = ItemInfo(id: i.id, isProject: flags.isProject, title: i.title, status: Self.taskStatus(from: i.status),
                        createdAt: date(i.createdAt), updatedAt: date(i.updatedAt), closedAt: i.closedAt.map(date),
                        loggedAt: i.loggedAt.map(date), trashedAt: i.trashedAt.map(date))
        info.isNote = flags.isNote
        return info
    }

    public func copyAsText(_ ids: [TaskID], deadlineLabel: String) throws -> String {
        try Self.wrap { try core.copyAsText(ids: ids, deadlineLabel: deadlineLabel) }
    }

    public func copyAsJSON(_ ids: [TaskID]) throws -> String { try Self.wrap { try core.copyAsJson(ids: ids) } }

    /// 从垃圾箱放回。`to` 为 nil 时回原归属；原归属不存在时抛 `restore_target_missing`（UX08）。
    public func restore(_ ids: [TaskID], to target: RestoreTarget?) throws {
        let to: FfiListTarget? = switch target {
        case nil: nil
        case .inbox: .inbox
        case .noList: .noList
        case .project(let id): .project(id: id)
        case .area(let id): .area(id: id)
        }
        try execute(.restore(ids: ids, to: to))
    }

    /// 删除前的影响说明（UX07）：项目会连同子任务和分组标题一起进垃圾箱。
    /// 领域改名（L2）。
    public func renameArea(_ id: String, to title: String) throws {
        try execute(.renameArea(id: id, title: title))
    }

    /// 侧边栏里拖动领域（N6）：项目跟着走。
    public func reorderArea(_ id: String, after: String?, before: String?) throws {
        try execute(.reorderArea(id: id, after: after, before: before))
    }

    /// 侧边栏里拖动项目（N6）：换领域和排序是一个命令。
    public func reorderProject(_ id: String, area: String?, after: String?, before: String?) throws {
        try execute(.reorderProject(id: id, area: area, after: after, before: before))
    }

    /// 删除领域（L2）：项目和任务进垃圾箱。先用 `deletePreview([领域 ID])` 确认数量。
    public func deleteArea(_ id: String) throws {
        try execute(.deleteArea(id: id))
    }

    /// 复制项目（L2，Things 的模板做法）：返回副本 ID。
    @discardableResult
    public func duplicateProject(_ id: String) throws -> String {
        guard let copy = try execute(.duplicateProject(id: id)).createdId else { throw StoreError.invalid("nothing duplicated") }
        return copy
    }

    /// ⌘D（L2）：每项复制一份放在下面，带清单、备注、标签；返回第一份副本的 ID。
    @discardableResult
    public func duplicate(_ ids: [TaskID]) throws -> TaskID? {
        try execute(.duplicate(ids: ids)).createdId
    }

    public func deletePreview(_ ids: [TaskID]) throws -> (items: Int, headings: Int) {
        let p = try Self.wrap { try core.deletePreview(ids: ids) }
        return (Int(p.items), Int(p.headings))
    }

    public func undo() throws { try execute(.undo) }
    public func redo() throws { try execute(.redo) }

    public var history: UndoHistory {
        let h = core.history()
        return UndoHistory(undoCommandID: h.undoLabel, redoCommandID: h.redoLabel)
    }

    public func setLogMode(_ mode: LogMode) throws {
        try Self.wrap { try core.setLogMode(mode: Self.logMode(mode)) }
    }

    public func logMode() throws -> LogMode {
        Self.logMode(from: try Self.wrap { try core.logMode() })
    }

    public func hasUnlogged() throws -> Bool { try Self.wrap { try core.hasUnlogged() } }

    /// 设置 → 常规「在今天列表中分组」（K4）：偏好存在核心里，改了以后通知订阅者重查今天。
    public func setGroupToday(_ on: Bool) throws {
        try Self.wrap { try core.setGroupToday(on: on) }
        // 偏好不是命令，核心不发通知：同一个 revision 投递一次今天，列表照常重查。
        let change = StoreChange(revision: revision, ids: [], views: [.today])
        for (_, listener) in listeners { listener(change) }
    }

    public func groupToday() throws -> Bool { try Self.wrap { try core.groupToday() } }

    /// DayClock（design.md §4.2）：启动、每分钟、唤醒、时区变化时由应用调用。
    @discardableResult
    public func notify(_ event: SystemEvent) throws -> DayReport {
        let r = try Self.wrap { try core.notifySystemEvent(event: Self.systemEvent(event)) }
        var report = DayReport(today: LocalDay(r.today) ?? today, dayChanged: r.dayChanged, archived: r.archived,
                               snapshot: r.snapshot.map(Self.snapshot), snapshotError: r.snapshotError)
        report.generated = r.generated
        report.reconcileReminders = r.reconcileReminders
        return report
    }

    /// 测试：把时钟改到 `day` 再发一次 Tick（跨零点、唤醒后的效果）。
    public func advance(to day: LocalDay) throws {
        try Self.wrap { try core.setToday(day: day.description) }
        try notify(.tick)
    }

    /// 已发布的快照，新的在前。
    public func snapshots() throws -> [SnapshotRecord] {
        try Self.wrap { try core.snapshots() }.map(Self.snapshot).sorted { $0.createdAt > $1.createdAt }
    }

    /// 立即做一份每日快照。
    @discardableResult
    public func snapshotNow() throws -> SnapshotRecord {
        Self.snapshot(try Self.wrap { try core.snapshot() })
    }

    /// 用快照替换当前库。成功后全部视图重载，撤销栈清空。
    public func restore(snapshot: SnapshotRecord) throws {
        _ = try Self.wrap { try core.restore(path: snapshot.path) }
    }

    var coreForTesting: ErrandCore { core }

    // MARK: 重复（C1，requirements §2.4）

    /// 设置重复：任务或项目变成模板（⇧⌘R）。今天就有的期次随命令一起生成。
    public func setRepeat(_ id: TaskID, _ setting: RepeatSetting) throws {
        try execute(.setRepeat(id: id, spec: Self.spec(setting)))
    }

    /// 改规则（模板或副本均可），只影响未生成的期次。不能批量（§2.4）。
    public func editRepeat(_ id: TaskID, _ setting: RepeatSetting) throws {
        try execute(.editRepeat(id: id, spec: Self.spec(setting)))
    }

    public func pauseRepeat(_ ids: [TaskID]) throws { try execute(.pauseRepeat(ids: ids)) }

    /// 恢复。`next`：完成后模式取消后暂停的，恢复时选的下一日（默认今天）。
    public func resumeRepeat(_ ids: [TaskID], next: LocalDay? = nil) throws {
        try execute(.resumeRepeat(ids: ids, next: next?.description))
    }

    /// 停止：模板转普通项，保留已有副本。
    public func stopRepeat(_ ids: [TaskID]) throws { try execute(.stopRepeat(ids: ids)) }

    /// 创建下一份，返回副本 ID。
    @discardableResult
    public func createNextOccurrence(_ id: TaskID) throws -> TaskID {
        guard let made = try execute(.createNextOccurrence(id: id)).createdId else {
            throw StoreError.invalid("no next occurrence")
        }
        return made
    }

    /// 跳过期次 `day`（期次键，不是出现日）。
    public func skipOccurrence(_ id: TaskID, on day: LocalDay) throws {
        try execute(.skipOccurrence(id: id, date: day.description))
    }

    /// 提前完成期次 `day`：按期次键取出或建副本并完成，返回副本 ID。
    @discardableResult
    public func completeOccurrence(_ id: TaskID, on day: LocalDay) throws -> TaskID? {
        try execute(.completeOccurrence(id: id, date: day.description)).createdId
    }

    /// 改日期前要不要问「仅此一次 / 更新规则」（N27）；nil 直接改。只读。
    public func rescheduleQuestion(_ ids: [TaskID], _ to: RedateTarget) throws -> RescheduleQuestion? {
        guard let q = try Self.wrap({ try core.rescheduleQuestion(ids: ids, to: rescheduleTo(to)) }),
              let from = LocalDay(q.from), let day = LocalDay(q.to), let after = LocalDay(q.occurrenceAfter) else { return nil }
        return RescheduleQuestion(templateID: q.templateId, title: q.title, from: from, to: day, occurrenceAfter: after)
    }

    /// 改日期。预测行、模板先落实那一期的副本（仅此一次），返回新副本的 ID。一个撤销组。
    @discardableResult
    public func redate(_ ids: [TaskID], _ to: RedateTarget) throws -> TaskID? {
        let command: FfiCommand = switch to {
        case .when(let when): Self.setWhen(ids, when, today: today)
        case .step(let days): .shiftWhen(ids: ids, step: Self.step(days))
        case .text(let text): .jumpStart(ids: ids, text: text)
        }
        return try execute(command).createdId
    }

    /// 更新规则（N27）：那一期挪过去，以后的都跟着走；选中的其他项照常改日期。一个撤销组。
    /// 挪到今天时当场生成，返回那一份的 ID。
    @discardableResult
    public func updateRule(_ ids: [TaskID], _ to: RedateTarget) throws -> TaskID? {
        try execute(.rescheduleRule(ids: ids, to: rescheduleTo(to))).createdId
    }

    private func rescheduleTo(_ to: RedateTarget) -> FfiRescheduleTo {
        switch to {
        case .step(let days): return .step(step: Self.step(days))
        case .text(let text): return .text(text: text)
        case .when(let when):
            switch when {
            case .inbox, .anytime: return .when(when: .anytime)
            case .someday: return .when(when: .someday)
            case .on(let day, let evening) where day == today: return .when(when: evening ? .evening : .today)
            case .on(let day, _): return .when(when: .on(date: day.description))
            }
        }
    }

    /// 模板或副本的规则；普通项抛 `not_found`。
    public func repeatRule(_ id: TaskID) throws -> RepeatRuleInfo {
        let r = try Self.wrap { try core.repeatRule(id: id) }
        return RepeatRuleInfo(
            id: r.id, templateID: r.templateId, state: Self.repeatState(from: r.state),
            setting: RepeatSetting(mode: Self.repeatMode(from: r.mode), rule: r.rrule,
                                   anchor: LocalDay(r.anchorDate), leadDays: r.leadDays.map(Int.init), reminderTime: r.reminderTime),
            until: r.untilDate.flatMap(LocalDay.init), remaining: r.remainingCount.map(Int.init),
            nextDate: r.nextDate.flatMap(LocalDay.init))
    }

    /// 一个模板（或副本所属模板）已生成的副本，按期次。
    public func repeatCopies(of id: TaskID) throws -> [TaskRow] {
        let rule = try repeatRule(id)
        let today = self.today
        return try Self.wrap { try core.repeatCopies(ruleId: rule.id) }.map { Self.row($0, today: today) }
    }

    /// 「重复任务」列表：未回收的模板。
    public func repeatTemplates() throws -> [TaskRow] {
        let today = self.today
        return try Self.wrap { try core.repeatTemplates() }.map { Self.row($0, today: today) }
    }

    /// RepeatPicker 实时预览：固定日程最多 4 次；完成后模式一次（今天完成 → 下次）。
    public func repeatPreview(_ setting: RepeatSetting) throws -> [RepeatPreviewItem] {
        try Self.wrap { try core.repeatPreview(spec: Self.spec(setting)) }.compactMap { p in
            guard let o = LocalDay(p.occurrenceDate), let a = LocalDay(p.appear) else { return nil }
            return RepeatPreviewItem(occurrence: o, appear: a, deadline: p.deadline.flatMap(LocalDay.init))
        }
    }

    /// 提醒排期（C4）：出现日在 `[from, to]` 内、尚未生成也未跳过的期次。
    public func occurrences(from: LocalDay, to: LocalDay) throws -> [RepeatOccurrence] {
        try Self.wrap { try core.occurrencesBetween(from: from.description, to: to.description) }.compactMap { o in
            guard let key = LocalDay(o.occurrenceDate), let appear = LocalDay(o.appear) else { return nil }
            return RepeatOccurrence(ruleID: o.ruleId, templateID: o.templateId, title: o.title, occurrence: key, appear: appear,
                                    deadline: o.deadline.flatMap(LocalDay.init), reminderTime: o.reminderTime)
        }
    }

    /// 测试：只改时钟，不发 DayClock 事件。
    public func setToday(_ day: LocalDay) throws {
        try Self.wrap { try core.setToday(day: day.description) }
    }

    private static func spec(_ s: RepeatSetting) -> FfiRepeatSpec {
        FfiRepeatSpec(mode: Self.repeatMode(s.mode), rrule: s.rule, anchor: s.anchor?.description,
                      leadDays: s.leadDays.map(Int64.init), reminderTime: s.reminderTime)
    }

    // MARK: 变更投递

    fileprivate func deliver(_ change: FfiChange) {
        revision = max(revision, change.revision)
        // 扇出规则在核心里（N59：ChangeSet::derived）：「重复」「明天」「所有项目」没有自己的视图键，
        // 计划视图变动要带上前两个，项目/领域列表变动要带上第三个。这里只把三类键映射成 ViewID。
        var views = Set(change.views.map(Self.systemView))
        views.formUnion(change.lists.map(Self.listView))
        views.formUnion(change.derived.map(Self.derivedView))
        let storeChange = StoreChange(revision: change.revision, ids: Set(change.ids), views: views)
        for (_, listener) in listeners { listener(storeChange) }
    }

    // MARK: 转换

    @discardableResult
    func execute(_ command: FfiCommand) throws -> FfiOutcome {
        try Self.wrap { try core.execute(command: command, expected: []) }
    }

    func title(of view: ViewID) throws -> String {
        switch view {
        case .tag(let id):
            return try tags().first { $0.id == id }?.title ?? ""
        case .project(let id), .area(let id), .heading(let id):
            // 列表标题：项目取它自己那一行，领域从侧边栏里找。
            if case .area = view { return try sidebar().areas.first { $0.id == id }?.title ?? "" }
            return (try? Self.wrap { try core.item(id: id) })?.title ?? ""
        default:
            return ""
        }
    }

    static func setWhen(_ ids: [TaskID], _ when: When, today: LocalDay) -> FfiCommand {
        switch when {
        case .inbox: .move(ids: ids, to: .inbox)
        case .anytime: .setWhen(ids: ids, when: .anytime)
        case .someday: .setWhen(ids: ids, when: .someday)
        case .on(let day, true) where day == today: .setWhen(ids: ids, when: .evening)
        case .on(let day, _) where day == today: .setWhen(ids: ids, when: .today)
        case .on(let day, _): .setWhen(ids: ids, when: .on(date: day.description))
        }
    }

    // MARK: DTO → FFI 枚举（N57）
    // ErrandStore 的 DTO 保持免 FFI（mock 可测），映射只在这个适配器里，穷尽 switch：
    // DTO 加一个 case 这里就编译报错，不会悄悄落到 default。

    static func repeatMode(_ mode: RepeatMode) -> FfiRepeatMode {
        switch mode {
        case .schedule: .schedule
        case .afterCompletion: .afterCompletion
        }
    }

    static func itemStatus(_ status: TaskStatus) -> FfiItemStatus {
        switch status {
        case .open: .open
        case .completed: .completed
        case .canceled: .canceled
        }
    }

    static func remaining(_ choice: RemainingChoice) -> FfiRemaining {
        switch choice {
        case .completeAll: .completeAll
        case .cancelAll: .cancelAll
        }
    }

    static func logMode(_ mode: LogMode) -> FfiLogMode {
        switch mode {
        case .immediate: .immediate
        case .nextDay: .nextDay
        case .manual: .manual
        }
    }

    static func systemEvent(_ event: SystemEvent) -> FfiSystemEvent {
        switch event {
        case .launch: .launch
        case .tick: .tick
        case .wake: .wake
        case .timeZoneChanged: .timeZoneChanged
        }
    }

    /// 纯映射：粘贴解析可以在后台线程调用。
    nonisolated static func pasteTarget(_ target: PasteTarget) -> FfiPasteTarget {
        switch target {
        case .checklist: .checklist
        case .notes: .notes
        }
    }

    // MARK: ViewID → FFI 视图键（N60）
    // 同一套约定：穷尽 switch，ViewID 加一个 case 这里就编译报错。三个编码点各自的可达集合
    // 不同，不可达的 case **显式抛** `invalid_argument`——和类型化前把那个字符串交给核心
    // 解析得到的错误码一样（核心那时回 `unknown view`），不静默兜底、不假装成功。

    /// `core.view(key:)` 的键：七个系统视图＋三种容器。
    /// 其余 ViewID 在 `query()` 里走不到这：标签／截止／明天／某一天／笔记／已归档／特殊列表
    /// 转 `page()`，重复／所有项目走各自的查询，Jira／Teams／日历由 `loadPage` 短路。
    static func viewKey(_ view: ViewID) throws -> FfiViewKey {
        switch view {
        case .inbox: .system(view: .inbox)
        case .today: .system(view: .today)
        case .upcoming: .system(view: .upcoming)
        case .anytime: .system(view: .anytime)
        case .someday: .system(view: .someday)
        case .logbook: .system(view: .logbook)
        case .trash: .system(view: .trash)
        case .project(let id): .list(key: .project(id: id))
        case .area(let id): .list(key: .area(id: id))
        case .heading(let id): .list(key: .heading(id: id))
        case .tag, .repeating, .deadlines, .allProjects, .loggedProjects, .tomorrow, .day, .notes, .items, .jira, .teams, .calendar:
            throw StoreError.invalid("not a view key: \(view)")
        }
    }

    /// `core.listPage(key:)` 的键。重复、所有项目在 `page()` 上一行短路（它们不是核心的页面键），
    /// Jira／Teams／日历由 `loadPage` 短路。「明天」仍是核心的 Tomorrow（随日子走），不是固定的一天。
    /// 日期照旧 `YYYY-MM-DD` 字符串（日期边界刻意保留 String）。
    static func pageKey(_ view: ViewID) throws -> FfiPageKey {
        switch view {
        case .tag(let id): .tag(id: id)
        case .deadlines: .deadlines
        case .tomorrow: .tomorrow
        case .day(let day): .on(date: day.description)
        case .notes: .notes
        case .loggedProjects: .loggedProjects
        case .items(let ids): .items(ids: ids)
        case .inbox, .today, .upcoming, .anytime, .someday, .logbook, .trash, .project, .area, .heading:
            .view(key: try viewKey(view))
        case .repeating, .allProjects, .jira, .teams, .calendar:
            throw StoreError.invalid("not a list page: \(view)")
        }
    }

    /// 随时、某天里的一个分组（F1）：只有领域和项目，分组标题不是分组。
    static func orderGroup(_ kind: TaskSection.ContainerKind, id: String) -> FfiListKey {
        switch kind {
        case .area: .area(id: id)
        case .project: .project(id: id)
        }
    }

    // MARK: FFI 枚举 → DTO（N58）
    // 反方向同一套约定：穷尽 switch，绑定加一个变体这里就编译报错，
    // 不再 `rawValue:) ?? 兜底` 或 `== "..."` 的字符串解码。

    static func taskStatus(from s: FfiItemStatus) -> TaskStatus {
        switch s {
        case .open: .open
        case .completed: .completed
        case .canceled: .canceled
        }
    }

    /// 行的种类在 DTO 里是两个 Bool（isProject / isNote），一次映射出来。
    static func itemFlags(from k: FfiItemKind) -> (isProject: Bool, isNote: Bool) {
        switch k {
        case .todo: (false, false)
        case .project: (true, false)
        case .note: (false, true)
        }
    }

    static func repeatState(from s: FfiRepeatState) -> RepeatState {
        switch s {
        case .active: .active
        case .waiting: .waiting
        case .paused: .paused
        case .stopped: .stopped
        }
    }

    static func repeatMode(from m: FfiRepeatMode) -> RepeatMode {
        switch m {
        case .schedule: .schedule
        case .afterCompletion: .afterCompletion
        }
    }

    static func logMode(from m: FfiLogMode) -> LogMode {
        switch m {
        case .immediate: .immediate
        case .nextDay: .nextDay
        case .manual: .manual
        }
    }

    // MARK: FFI 变更键 → ViewID（N59）
    // 变更通知的三类键都是封闭枚举，穷尽 switch：绑定加一个变体这里就编译报错，
    // 不再 `ViewID.init(key:)` 解析字符串（认不出来就悄悄丢掉一个视图）。

    static func systemView(_ v: FfiView) -> ViewID {
        switch v {
        case .inbox: .inbox
        case .today: .today
        case .upcoming: .upcoming
        case .anytime: .anytime
        case .someday: .someday
        case .logbook: .logbook
        case .trash: .trash
        }
    }

    static func listView(_ l: FfiListKey) -> ViewID {
        switch l {
        case .area(let id): .area(id)
        case .project(let id): .project(id)
        case .heading(let id): .heading(id)
        }
    }

    /// 核心算好的派生列表（K3）：没有系统视图键，扇出规则不在这里。
    static func derivedView(_ d: FfiDerivedView) -> ViewID {
        switch d {
        case .repeating: .repeating
        case .tomorrow: .tomorrow
        case .allProjects: .allProjects
        }
    }

    static func snapshotKind(from k: FfiSnapshotKind) -> SnapshotRecord.Kind {
        switch k {
        case .daily: .daily
        case .preMigration: .preMigration
        case .preRestore: .preRestore
        }
    }

    /// `SearchResult.kind` 仍是字符串（下游列表、打印、快捷指令按它分派）：这里是唯一的映射点。
    nonisolated static func searchKind(from k: FfiSearchHitKind) -> String {
        switch k {
        case .todo: "todo"
        case .project: "project"
        case .note: "note"
        case .area: "area"
        case .heading: "heading"
        case .tag: "tag"
        }
    }

    static func section(_ s: FfiSection, today: LocalDay) -> TaskSection {
        // 日子仍是 `YYYY-MM-DD` 字符串（设计边界），解析不出来时照旧退回 plain。
        func day(_ text: String) -> LocalDay? { LocalDay(text) }
        let kind: TaskSection.Kind = switch s.kind {
        case .plain: .plain
        case .evening: .evening
        case .day(let d): day(d).map { .day($0) } ?? .plain
        case .month(let d): day(d).map { .month($0) } ?? .plain
        case .closedOn(let d): day(d).map { .closedOn($0) } ?? .plain
        case .heading(let id, let title): .heading(id: id, title: title)
        case .container(let k, let id, let title, let isEvening):
            isEvening ? .eveningGroup(containerKind(k), id: id, title: title)
                : .container(containerKind(k), id: id, title: title)
        case .paused: .paused
        case .later(let area): .later(area: area)
        case .logged: .logged
        case .activeProjects: .activeProjects
        case .upcoming: .upcoming
        case .someday: .someday
        case .overdue: .overdue
        case .year(let d): day(d).map { .year($0) } ?? .plain
        }
        return TaskSection(kind: kind, rows: s.rows.map { row($0, today: today) })
    }

    static func containerKind(_ k: FfiContainerKind) -> TaskSection.ContainerKind {
        switch k {
        case .area: .area
        case .project: .project
        }
    }

    static func row(_ r: FfiItemRow, today: LocalDay) -> TaskRow {
        let when: When = switch r.startBucket {
        case .inbox: .inbox
        case .anytime: .anytime
        case .someday: .someday
        case .dated: r.startDate.flatMap(LocalDay.init).map { .on($0, evening: r.evening) } ?? .anytime
        }
        let flags = itemFlags(from: r.kind)
        let container: Container = if let p = r.projectId { .project(p) } else if let a = r.areaId { .area(a) } else { .none }
        var row = TaskRow(id: r.id, title: r.title, notes: r.notes, status: taskStatus(from: r.status),
                          when: when, deadline: r.deadline.flatMap(LocalDay.init), container: container,
                          containerTitle: r.containerTitle, isInToday: r.inToday,
                          // 今晚组只在计划日当晚（核心的 is_evening_today 用的是同一个比较）。
                          isEveningToday: r.evening && r.startDate == today.description, version: r.version,
                          isProject: flags.isProject, tagIDs: r.tagIds,
                          checklist: r.checklistTotal == 0 ? nil
                              : ChecklistProgress(done: Int(r.checklistDone), total: Int(r.checklistTotal)),
                          headingID: r.headingId)
        row.inheritedTagIDs = r.inheritedTagIds
        row.isNote = flags.isNote
        row.repeatBadge = repeatBadge(r)
        row.reminderTime = r.reminderTime
        row.nextAppear = r.nextAppear.flatMap(LocalDay.init)
        row.closedDay = r.closedDay.flatMap(LocalDay.init)
        row.isLogged = r.logged
        if flags.isProject {
            row.projectProgress = ProjectProgress(open: Int(r.projectOpen), done: Int(r.projectCompleted))
        }
        return row
    }

    static func repeatBadge(_ r: FfiItemRow) -> RepeatBadge? {
        let occurrence = r.occurrenceDate.flatMap(LocalDay.init)
        switch r.repeatKind {
        case .template: return r.repeatRuleId.map { .template(ruleID: $0) }
        case .copy:
            guard let t = r.repeatTemplateId, let d = occurrence else { return nil }
            return .copy(templateID: t, occurrence: d)
        case .forecast:
            guard let t = r.repeatTemplateId, let d = occurrence else { return nil }
            return .forecast(templateID: t, occurrence: d)
        case nil: return nil
        }
    }

    /// 预测行的 ID 是 `模板ID@期次`（核心约定）。
    public static func forecastKey(_ id: TaskID) -> (TaskID, LocalDay)? {
        guard let at = id.lastIndex(of: "@"), let day = LocalDay(String(id[id.index(after: at)...])) else { return nil }
        return (String(id[..<at]), day)
    }

    static func snapshot(_ s: FfiSnapshot) -> SnapshotRecord {
        SnapshotRecord(path: s.path, kind: snapshotKind(from: s.kind), appVersion: s.appVersion,
                       schemaVersion: s.schemaVersion, createdAt: Date(timeIntervalSince1970: Double(s.createdAt) / 1000),
                       localDay: s.localDay.flatMap(LocalDay.init))
    }

    /// FfiError → StoreError（同形，B3 §4）。
    nonisolated static func wrap<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let FfiError.Failed(code, message, retryable) {
            throw StoreError(code: code, message: message, retryable: retryable)
        }
    }
}

/// 核心的回调可能在任意线程到达：主线程上直接投递（命令返回前侧边栏和列表就已刷新），
/// 其他线程切回主线程。
private final class ListenerBridge: ChangeListener, @unchecked Sendable {
    weak var owner: CoreTaskStore?

    @MainActor init(owner: CoreTaskStore) {
        self.owner = owner
    }

    func onChange(change: FfiChange) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { owner?.deliver(change) }
        } else {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.owner?.deliver(change) }
            }
        }
    }
}
