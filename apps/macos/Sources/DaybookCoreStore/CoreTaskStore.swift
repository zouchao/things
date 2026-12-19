// 真实数据源：TaskStore 契约（B3 报告 §4）接到 Rust 核心（DaybookCore，经 UniFFI）。
// 只做类型转换，规则全在核心里（design.md §2 第 1 点）：视图成员、分组、排序、入日志、DayClock。
//
// 线程：TaskStore 在主线程调用；核心的调用都是同步的（内部有锁），命令的变更通知在发命令的线程上
// 同步回调，所以主线程发的命令在返回前就通知完了（侧边栏计数同一轮刷新，T02）。别的线程
// （后台导入、将来的同步）来的变更切回主线程再转成 StoreChange。

import DaybookCore
import DaybookStore
import Foundation

@MainActor
public final class CoreTaskStore: TaskStore {
    nonisolated let core: DaybookCore
    private var listeners: [(UInt64, @MainActor (StoreChange) -> Void)] = []
    private var nextToken: UInt64 = 1
    private var bridge: ListenerBridge?
    private var bridgeToken: UInt64?
    /// 最近一次已投递的变更 revision；命令返回的 revision 也记在这里。
    public private(set) var revision: UInt64 = 0

    init(core: DaybookCore) {
        self.core = core
        let bridge = ListenerBridge(owner: self)
        self.bridge = bridge
        bridgeToken = core.subscribe(listener: bridge)
    }

    /// 打开（或新建）磁盘库：迁移、收尾被打断的恢复（B1）。`today` 为 nil 时跟随系统时钟（应用用这个）。
    public static func open(at url: URL, today: LocalDay? = nil) throws -> CoreTaskStore {
        try wrap { CoreTaskStore(core: try DaybookCore.open(path: url.path, day: today?.description)) }
    }

    /// 内存库，时钟停在 `today`：测试用；`advance(to:)` 推进。
    public static func inMemory(today: LocalDay) throws -> CoreTaskStore {
        try wrap { CoreTaskStore(core: try DaybookCore.openInMemory(day: today.description, time: "09:00")) }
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
        let sections = try Self.wrap { try core.view(key: view.description) }
        let today = self.today
        return ViewResult(view: view, title: try title(of: view), sections: sections.map { Self.section($0, today: today) })
    }

    public func sidebar() throws -> SidebarSnapshot {
        let s = try Self.wrap { try core.sidebar() }
        var counts: [ViewID: Int] = [:]
        for c in s.counts { if let v = ViewID(key: c.view) { counts[v] = Int(c.count) } }
        return SidebarSnapshot(
            counts: counts,
            projects: s.projects.map {
                ProjectSummary(id: $0.id, title: $0.title, areaID: $0.areaId, openCount: Int($0.open), doneCount: Int($0.completed))
            },
            areas: s.areas.map { AreaSummary(id: $0.id, title: $0.title) })
    }

    public func create(title: String, notes: String, in view: ViewID, after: TaskID?) throws -> TaskID {
        let target: String
        switch view {
        case .logbook, .trash: throw StoreError.invalid("cannot create in \(view)")
        default: target = view.description
        }
        let outcome = try execute(.create(title: title, notes: notes, target: target, after: after))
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
        case .completed: try execute(.complete(ids: ids))
        case .canceled: try execute(.cancel(ids: ids))
        }
    }

    public func setWhen(_ ids: [TaskID], _ when: When) throws {
        try execute(Self.setWhen(ids, when, today: today))
    }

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
        switch (view, section) {
        case (.upcoming, .day(let day)):
            try execute(.setWhen(ids: ids, when: "on", date: day.description))
        case (.upcoming, .month(let first)):
            // ui-design §5.14：拖到月份是该月 1 日，1 日已过则改为明天（由调用方计算，B2 §7）。
            let start = first > today ? first : today.adding(days: 1)
            try execute(.setWhen(ids: ids, when: "on", date: start.description))
        case (.today, .evening):
            try execute(.reorder(ids: ids, list: "evening", after: after, before: before))
        case (.project, .heading(let id, _)):
            try execute(.reorder(ids: ids, list: "heading:\(id)", after: after, before: before))
        case (_, .plain) where view.allowsManualOrder:
            try execute(.reorder(ids: ids, list: view.description, after: after, before: before))
        default:
            throw StoreError.invalid("cannot reorder in \(view)")
        }
    }

    public func move(_ ids: [TaskID], to destination: MoveDestination) throws {
        switch destination {
        case .inbox: try execute(.move(ids: ids, to: "inbox"))
        case .today: try execute(.setWhen(ids: ids, when: "today", date: nil))
        case .anytime: try execute(.setWhen(ids: ids, when: "anytime", date: nil))
        case .someday: try execute(.setWhen(ids: ids, when: "someday", date: nil))
        case .trash: try execute(.delete(ids: ids))
        case .project(let id): try execute(.move(ids: ids, to: "project:\(id)"))
        case .area(let id): try execute(.move(ids: ids, to: "area:\(id)"))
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

    /// 移到项目里的某个分组标题下（放在末尾）。
    public func move(_ ids: [TaskID], toHeading heading: String) throws {
        try execute(.move(ids: ids, to: "heading:\(heading)"))
    }

    /// 开始日期 ±1 天 / ±1 周（⌃] ⌃[ ⌃⇧] ⌃⇧[）；没有开始日期的从今天算。
    public func shiftWhen(_ ids: [TaskID], days: Int) throws {
        try execute(.shiftWhen(ids: ids, step: Self.step(days)))
    }

    /// 截止日期 ±1 天 / ±1 周（⌃. ⌃, ⌃⇧. ⌃⇧,）。
    public func shiftDeadline(_ ids: [TaskID], days: Int) throws {
        try execute(.shiftDeadline(ids: ids, step: Self.step(days)))
    }

    private static func step(_ days: Int) -> String {
        switch days {
        case 1: "next_day"
        case -1: "prev_day"
        case 7: "next_week"
        default: "prev_week"
        }
    }

    /// 一行的当前值（含版本号）。
    public func task(_ id: TaskID) throws -> TaskRow {
        Self.row(try Self.wrap { try core.item(id: id) }, today: today)
    }

    /// 从垃圾箱放回。`to` 为 nil 时回原归属；原归属不存在时抛 `restore_target_missing`（UX08）。
    public func restore(_ ids: [TaskID], to target: RestoreTarget?) throws {
        let to: String? = switch target {
        case nil: nil
        case .inbox: "inbox"
        case .noList: "no_list"
        case .project(let id): "project:\(id)"
        case .area(let id): "area:\(id)"
        }
        try execute(.restore(ids: ids, to: to))
    }

    /// 删除前的影响说明（UX07）：项目会连同子任务和分组标题一起进垃圾箱。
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
        try Self.wrap { try core.setLogMode(mode: mode.rawValue) }
    }

    public func logMode() throws -> LogMode {
        LogMode(rawValue: try Self.wrap { try core.logMode() }) ?? .nextDay
    }

    /// DayClock（design.md §4.2）：启动、每分钟、唤醒、时区变化时由应用调用。
    @discardableResult
    public func notify(_ event: SystemEvent) throws -> DayReport {
        let r = try Self.wrap { try core.notifySystemEvent(event: event.rawValue) }
        return DayReport(today: LocalDay(r.today) ?? today, dayChanged: r.dayChanged, archived: r.archived,
                         snapshot: r.snapshot.map(Self.snapshot), snapshotError: r.snapshotError)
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

    /// 快速查找（B4 的 TaskSearching）：`full` 为继续搜索。核心句柄内部有锁，可以在后台线程调用。
    public nonisolated func search(_ query: String, full: Bool = false) throws -> [(id: String, kind: String, title: String, done: Bool, inTitle: Bool)] {
        try Self.wrap { try core.search(query: query, scope: full ? "full" : "quick_find") }
            .map { ($0.id, $0.kind, $0.title, $0.status != "open", $0.inTitle) }
    }

    var coreForTesting: DaybookCore { core }

    // MARK: 变更投递

    fileprivate func deliver(_ change: FfiChange) {
        revision = max(revision, change.revision)
        var views = Set(change.views.compactMap(ViewID.init(key:)))
        views.formUnion(change.lists.compactMap(ViewID.init(key:)))
        let storeChange = StoreChange(revision: change.revision, ids: Set(change.ids), views: views)
        for (_, listener) in listeners { listener(storeChange) }
    }

    // MARK: 转换

    @discardableResult
    private func execute(_ command: FfiCommand) throws -> FfiOutcome {
        try Self.wrap { try core.execute(command: command, expected: []) }
    }

    private func title(of view: ViewID) throws -> String {
        switch view {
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
        case .inbox: .move(ids: ids, to: "inbox")
        case .anytime: .setWhen(ids: ids, when: "anytime", date: nil)
        case .someday: .setWhen(ids: ids, when: "someday", date: nil)
        case .on(let day, true) where day == today: .setWhen(ids: ids, when: "evening", date: nil)
        case .on(let day, _) where day == today: .setWhen(ids: ids, when: "today", date: nil)
        case .on(let day, _): .setWhen(ids: ids, when: "on", date: day.description)
        }
    }

    static func section(_ s: FfiSection, today: LocalDay) -> TaskSection {
        let day = s.date.flatMap(LocalDay.init)
        let kind: TaskSection.Kind = switch s.kind {
        case "evening": .evening
        case "day": day.map { .day($0) } ?? .plain
        case "month": day.map { .month($0) } ?? .plain
        case "closed_on": day.map { .closedOn($0) } ?? .plain
        case "heading": .heading(id: s.headingId ?? "", title: s.headingTitle ?? "")
        default: .plain
        }
        return TaskSection(kind: kind, rows: s.rows.map { row($0, today: today) })
    }

    static func row(_ r: FfiItemRow, today: LocalDay) -> TaskRow {
        let when: When = switch r.startBucket {
        case "anytime": .anytime
        case "someday": .someday
        case "dated": r.startDate.flatMap(LocalDay.init).map { .on($0, evening: r.evening) } ?? .anytime
        default: .inbox
        }
        let container: Container = if let p = r.projectId { .project(p) } else if let a = r.areaId { .area(a) } else { .none }
        return TaskRow(id: r.id, title: r.title, notes: r.notes, status: TaskStatus(rawValue: r.status) ?? .open,
                       when: when, deadline: r.deadline.flatMap(LocalDay.init), container: container,
                       containerTitle: r.containerTitle, isInToday: r.inToday,
                       // 今晚组只在计划日当晚（核心的 is_evening_today 用的是同一个比较）。
                       isEveningToday: r.evening && r.startDate == today.description, version: r.version,
                       isProject: r.kind == "project")
    }

    static func snapshot(_ s: FfiSnapshot) -> SnapshotRecord {
        SnapshotRecord(path: s.path, kind: SnapshotRecord.Kind(rawValue: s.kind) ?? .daily, appVersion: s.appVersion,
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
